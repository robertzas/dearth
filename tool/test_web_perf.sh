#!/usr/bin/env bash
# Regression tests for tool/web_perf.sh: it allocates fresh loopback ports
# instead of fixed ones, requires each spawned Hub to stay alive and log the
# port it bound before trusting /api/health, and stops both Hubs afterwards.
# Uses a fake Hub, fake node and a stale health server; no browser or network.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/dearth-web-perf-test.XXXXXX")"
PIDS=()
cleanup() {
  for p in ${PIDS[@]+"${PIDS[@]}"}; do kill "$p" 2>/dev/null || true; done
  for p in ${PIDS[@]+"${PIDS[@]}"}; do wait "$p" 2>/dev/null || true; done
  rm -rf "$TMP"
}
trap cleanup EXIT

fail() { echo "test_web_perf: $*" >&2; exit 1; }

mkdir -p "$TMP/bin" "$TMP/base" "$TMP/new"
printf '<html>base</html>\n' > "$TMP/base/index.html"
printf '<html>new</html>\n' > "$TMP/new/index.html"

# A Hub stand-in that binds DEARTH_PORT with a real socket (so a stale bind
# fails like the Hub) and answers /api/health on the chosen port.
cat > "$TMP/fake_hub" <<'HUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n "${FAKE_HUB_PIDS:-}" ]]; then printf '%s\n' "$$" >> "$FAKE_HUB_PIDS"; fi
exec /usr/bin/python3 -c '
import http.server, sys
port = int(sys.argv[1])
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/api/health":
            body = b"{\"ok\":true}"
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_response(404)
            self.end_headers()
    def log_message(self, *args):
        pass
server = http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler)
print(f"Dearth Hub test listening on http://127.0.0.1:{port}", flush=True)
server.serve_forever()
' "$DEARTH_PORT"
HUB
chmod +x "$TMP/fake_hub"

cat > "$TMP/bin/node" <<'NODE'
#!/usr/bin/env bash
set -euo pipefail
printf 'BASE_URL=%s\nNEW_URL=%s\n' "${BASE_URL:-}" "${NEW_URL:-}" > "$FAKE_NODE_LOG"
NODE
chmod +x "$TMP/bin/node"

# 1. Happy path: both Hubs start on freshly allocated, distinct, non-fixed
# ports, node gets both URLs, and cleanup stops both Hubs.
node_log="$TMP/node1.log"
hub_pids="$TMP/hub1.pids"
: > "$hub_pids"
if ! env PATH="$TMP/bin:$PATH" DEARTH_HUB_BIN="$TMP/fake_hub" FAKE_HUB_PIDS="$hub_pids" \
  FAKE_NODE_LOG="$node_log" bash "$ROOT/tool/web_perf.sh" --base-dir "$TMP/base" --new-dir "$TMP/new" >"$TMP/out1" 2>&1; then
  cat "$TMP/out1" >&2
  fail "happy path failed"
fi
base_url="$(sed -n 's/^BASE_URL=//p' "$node_log")"
new_url="$(sed -n 's/^NEW_URL=//p' "$node_log")"
[[ "$base_url" == http://127.0.0.1:* && "$new_url" == http://127.0.0.1:* ]] || {
  cat "$node_log" >&2
  fail "both Hub URLs were not passed to web_perf.mjs"
}
base_port="${base_url##*:}"
new_port="${new_url##*:}"
[[ "$base_port" =~ ^[0-9]+$ && "$new_port" =~ ^[0-9]+$ ]] || fail "URLs did not carry numeric ports: $base_url $new_url"
[[ "$base_port" != "$new_port" ]] || fail "both Hubs got the same port $base_port"
[[ "$base_port" != 18611 && "$base_port" != 18612 && "$new_port" != 18611 && "$new_port" != 18612 ]] || fail "web_perf used fixed ports"
[[ "$(wc -l < "$hub_pids" | tr -d ' ')" -eq 2 ]] || fail "expected two Hub processes, got: $(cat "$hub_pids")"
while read -r pid; do
  [[ -z "$pid" ]] && continue
  kill -0 "$pid" 2>/dev/null && fail "Hub pid $pid still running after web_perf exited"
done < "$hub_pids"

# 2. Failure: a stale Hub answers /api/health on the port the allocator hands
# out, while the newly spawned Hub dies on bind. web_perf must fail rather
# than accept the stale Hub's health.
ports="$(/usr/bin/python3 - <<'PY'
import socket
def free():
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p
a = free()
b = free()
while b == a:
    b = free()
print(a, b)
PY
)"
stale_port="${ports%% *}"
other_port="${ports##* }"
FAKE_HUB_PIDS="$TMP/stale.pids" DEARTH_PORT="$stale_port" "$TMP/fake_hub" serve >"$TMP/stale.log" 2>&1 &
PIDS+=($!)
for _ in $(seq 1 50); do curl -sf "http://127.0.0.1:$stale_port/api/health" >/dev/null && break; sleep 0.1; done
curl -sf "http://127.0.0.1:$stale_port/api/health" >/dev/null || fail "stale fixture didn't start"

mkdir -p "$TMP/stubbin"
cat > "$TMP/stubbin/python3" <<'PYSH'
#!/usr/bin/env bash
set -euo pipefail
n=$(cat "$FAKE_PORT_COUNT" 2>/dev/null || echo 0)
n=$((n + 1))
printf '%s\n' "$n" > "$FAKE_PORT_COUNT"
sed -n "${n}p" "$FAKE_PORT_SEQ"
PYSH
chmod +x "$TMP/stubbin/python3"
printf '%s\n%s\n' "$stale_port" "$other_port" > "$TMP/portseq"

node_log2="$TMP/node2.log"
hub_pids2="$TMP/hub2.pids"
: > "$hub_pids2"
set +e
env PATH="$TMP/stubbin:$TMP/bin:$PATH" DEARTH_HUB_BIN="$TMP/fake_hub" FAKE_HUB_PIDS="$hub_pids2" \
  FAKE_PORT_SEQ="$TMP/portseq" FAKE_PORT_COUNT="$TMP/portcount" FAKE_NODE_LOG="$node_log2" \
  bash "$ROOT/tool/web_perf.sh" --base-dir "$TMP/base" --new-dir "$TMP/new" >"$TMP/out2" 2>&1
rc=$?
set -e
[[ $rc -eq 2 ]] || { cat "$TMP/out2" >&2; fail "stale Hub collision: expected exit 2, got $rc"; }
[[ ! -s "$node_log2" ]] || fail "web_perf.mjs ran despite the Hub failing to bind"
grep -Eq 'exited before serving|didn.t start' "$TMP/out2" || { cat "$TMP/out2" >&2; fail "no clear Hub-start failure message"; }
while read -r pid; do
  [[ -z "$pid" ]] && continue
  kill -0 "$pid" 2>/dev/null && fail "Hub pid $pid still running after failed start"
done < "$hub_pids2"

echo "web_perf port/process tests: ok"
