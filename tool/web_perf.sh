#!/usr/bin/env bash
# The web perf check (SPEC §12.9): this web build against the previous
# release, A/B in one frame-like, limited environment (e2e/perf/web_perf.mjs
# says what it is and what fails). CI runs it on every push; a release is
# published only when it passes.
#
#   tool/web_perf.sh                       # apps/dearth_app/build/web vs the latest release
#   tool/web_perf.sh --base v0.1.163       # vs a given release
#   tool/web_perf.sh --base-dir DIR        # vs a web build on disk
#   tool/web_perf.sh --new-dir DIR         # measure another build than build/web
#   ROUNDS=5 tool/web_perf.sh              # more rounds (default 3)
#
# Needs the e2e packages (npm ci in e2e/), Chrome (CHROME_PATH or Playwright's),
# gh (for the baseline release and its SHA256SUMS.txt), and a Hub: DEARTH_HUB_BIN (CI's compiled one)
# or `dart run`. Exit codes: 0 passed, 1 slower than the baseline (or new
# errors), 2 the run failed.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NEW_DIR="$ROOT/apps/dearth_app/build/web" BASE_TAG="" BASE_DIR=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --base) BASE_TAG="$2"; shift 2 ;;
    --base-dir) BASE_DIR="$2"; shift 2 ;;
    --new-dir) NEW_DIR="$2"; shift 2 ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ -f "$NEW_DIR/index.html" ]] || { echo "no web build at $NEW_DIR (tool/build_web.sh)" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/dearth-web-perf.XXXXXX")"
PIDS=()
cleanup() {
  # Bash 3.2 treats "${PIDS[@]}" on an empty array as unbound under set -u.
  for p in ${PIDS[@]+"${PIDS[@]}"}; do kill "$p" 2>/dev/null || true; done
  for p in ${PIDS[@]+"${PIDS[@]}"}; do wait "$p" 2>/dev/null || true; done
  rm -rf "$WORK"
}
trap cleanup EXIT
sha256() {
  if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null; then shasum -a 256 "$1" | cut -d' ' -f1
  else echo "no sha256 tool: install coreutils (sha256sum) or perl (shasum)" >&2; return 1
  fi
}

# The baseline: the latest release's web app unless told otherwise.
if [[ -z "$BASE_DIR" ]]; then
  BASE_DIR="$WORK/base"
  mkdir -p "$BASE_DIR"
  if [[ -z "$BASE_TAG" ]]; then
    BASE_TAG="$(cd "$ROOT" && gh release view --json tagName --jq .tagName)"
  fi
  echo "Baseline: $BASE_TAG"
  (cd "$ROOT" && gh release download "$BASE_TAG" --pattern '*-web.zip' --pattern 'SHA256SUMS.txt' --dir "$WORK")
  # Verify the downloaded baseline before trusting it as the reference (CI-16).
  if [[ ! -f "$WORK/SHA256SUMS.txt" ]]; then
    echo "Baseline $BASE_TAG has no SHA256SUMS.txt; refusing an unverified reference" >&2
    exit 2
  fi
  zipfile="$(ls "$WORK"/*-web.zip | head -n 1)"
  want="$(awk -v f="$(basename "$zipfile")" '$2 == f || $2 == "*" f {print $1}' "$WORK/SHA256SUMS.txt")"
  got="$(sha256 "$zipfile")"
  if [[ -z "$want" || "$want" != "$got" ]]; then
    echo "Baseline web zip checksum mismatch (expected ${want:-missing}, got $got)" >&2
    exit 2
  fi
  unzip -q "$zipfile" -d "$BASE_DIR"
fi

# A free loopback port per Hub: fixed ports can silently hit a Hub left over
# from an aborted earlier run, whose /api/health would pass while the new Hub
# died on bind. Bind :0, then the Hub's own "listening" log line proves the
# chosen process owns the port.
free_port() { # [port to avoid]
  command -v python3 >/dev/null || { echo "web_perf: python3 is needed to pick free ports" >&2; exit 2; }
  python3 - "$@" <<'PY'
import socket, sys
avoid = {int(a) for a in sys.argv[1:]}
for _ in range(50):
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    finally:
        sock.close()
    if port not in avoid:
        print(port)
        break
else:
    sys.exit("could not allocate a free port")
PY
}

alive() { # pid
  kill -0 "$1" 2>/dev/null || return 1
  local stat
  stat="$(ps -o stat= -p "$1" 2>/dev/null | tr -d '[:space:]')" || return 1
  [[ -n "$stat" && "$stat" != Z* ]]
}

# One test Hub per build (demo households are local to the browser; the Hub
# only serves the files, as in production).
hub() { # name port webdir
  local data="$WORK/data-$1"
  mkdir -p "$data"
  local env=(DEARTH_DATA_DIR="$data" DEARTH_PORT="$2" DEARTH_HOST=127.0.0.1 DEARTH_FAKE_PROVIDERS=1 DEARTH_SEED_DEMO=1
    DEARTH_AUTO_APPROVE=1 DEARTH_ADMIN_PASSWORD=web-perf DEARTH_WEB_DIR="$3" DEARTH_LOG_LEVEL=info TZ=America/Denver)
  if [[ -n "${DEARTH_HUB_BIN:-}" ]]; then
    ( exec env "${env[@]}" "$DEARTH_HUB_BIN" serve ) >"$WORK/hub-$1.log" 2>&1 &
  else
    ( cd "$ROOT/hub/dearth_hub" && exec env "${env[@]}" dart run bin/dearth_hub.dart serve ) >"$WORK/hub-$1.log" 2>&1 &
  fi
  PIDS+=($!)
}

wait_hub() { # name pid port
  local name="$1" pid="$2" port="$3" i
  for i in $(seq 1 240); do
    if ! alive "$pid"; then
      echo "test Hub $name (pid $pid) exited before serving on port $port" >&2
      cat "$WORK/hub-$name.log" >&2 || true
      exit 2
    fi
    if grep -Fq "listening on http://127.0.0.1:$port" "$WORK/hub-$name.log" 2>/dev/null &&
      curl -sf "http://127.0.0.1:$port/api/health" >/dev/null; then
      alive "$pid" && return 0
    fi
    sleep 0.5
  done
  echo "test Hub $name on $port didn't start (no listening log and healthy /api/health)" >&2
  cat "$WORK/hub-$name.log" >&2 || true
  exit 2
}

BASE_PORT="$(free_port)"
NEW_PORT="$(free_port "$BASE_PORT")"
hub base "$BASE_PORT" "$BASE_DIR"
hub new "$NEW_PORT" "$NEW_DIR"
wait_hub base "${PIDS[0]}" "$BASE_PORT"
wait_hub new "${PIDS[1]}" "$NEW_PORT"

# Two cores for the browser (the frame has four slow ones); the Hubs and the
# runner itself keep the rest.
PIN=()
# shellcheck disable=SC2054  # taskset's CPU list uses commas, not array separators
if command -v taskset >/dev/null && [[ "$(nproc)" -ge 4 ]]; then PIN=(taskset -c 0,1); fi
cd "$ROOT/e2e"
set +e
BASE_URL="http://127.0.0.1:$BASE_PORT" NEW_URL="http://127.0.0.1:$NEW_PORT" OUT="${OUT:-$ROOT/e2e/web-perf}" \
  "${PIN[@]+"${PIN[@]}"}" node perf/web_perf.mjs
exit $?
