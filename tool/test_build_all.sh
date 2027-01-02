#!/usr/bin/env bash
# Regression tests for tool/build_all.sh's Hub bundle: it must resolve and
# build from the Hub-only workspace (hub/pubspec.workspace.yaml) with the
# pinned Hub lockfile (tool/hub-build/pubspec.lock) and --enforce-lockfile,
# exactly like CI's .github/actions/hub-build and the Dockerfile (OPS-6),
# without touching the root Flutter workspace's pubspec files. Uses fake
# flutter/dart/zip and no network or real build.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/dearth-build-all.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "test_build_all: $*" >&2; exit 1; }

repo="$TMP/repo"
bin="$TMP/bin"
log="$TMP/dart.log"
mkdir -p "$repo/tool/hub-build" "$repo/hub/dearth_hub/lib" "$repo/packages/dearth_core/lib" \
  "$repo/packages/dearth_integrations/lib" "$repo/apps/dearth_app" "$bin"
cp "$ROOT/tool/build_all.sh" "$repo/tool/build_all.sh"
chmod +x "$repo/tool/build_all.sh"

# The root and Hub resolves deliberately disagree: the fake dart below fails
# unless it sees the Hub-only pubspec and lockfile.
printf 'name: dearth_workspace\nworkspace: [apps/dearth_app]\n' > "$repo/pubspec.yaml"
printf 'root-lock: keep-me\n' > "$repo/pubspec.lock"
printf '# hub-only workspace\nname: dearth_hub_build\n' > "$repo/hub/pubspec.workspace.yaml"
printf 'hub-lock: pinned\n' > "$repo/tool/hub-build/pubspec.lock"
printf 'include: package:lints/recommended.yaml\n' > "$repo/analysis_options.yaml"
printf 'name: dearth_core\n' > "$repo/packages/dearth_core/pubspec.yaml"
printf 'name: dearth_integrations\n' > "$repo/packages/dearth_integrations/pubspec.yaml"
printf 'name: dearth_hub\n' > "$repo/hub/dearth_hub/pubspec.yaml"
mkdir -p "$repo/packages/dearth_core/.dart_tool" "$repo/hub/dearth_hub/.dart_tool"
printf 'stale\n' > "$repo/packages/dearth_core/.dart_tool/stale"
printf 'stale\n' > "$repo/hub/dearth_hub/.dart_tool/stale"
printf 'version: 1.2.3+4\n' > "$repo/apps/dearth_app/pubspec.yaml"
printf 'license\n' > "$repo/LICENSE"
printf 'services: {}\n' > "$repo/compose.yml"
printf 'DEARTH_PORT=8080\n' > "$repo/.env.example"
cp "$repo/pubspec.yaml" "$TMP/root-pubspec.yaml.before"
cp "$repo/pubspec.lock" "$TMP/root-pubspec.lock.before"

cat > "$repo/tool/build_web.sh" <<'WEB'
#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$ROOT/apps/dearth_app/build/web"
printf '<html>web</html>\n' > "$ROOT/apps/dearth_app/build/web/index.html"
WEB
chmod +x "$repo/tool/build_web.sh"

cat > "$bin/flutter" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ "${1:-}" == "pub" && "${2:-}" == "get" ]] || { echo "unexpected flutter: $*" >&2; exit 1; }
SH
cat > "$bin/zip" <<'SH'
#!/usr/bin/env bash
exit 0
SH
cat > "$bin/dart" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
log="${FAKE_DART_LOG:?}"
printf '%s|%s\n' "$PWD" "$*" >> "$log"
case "${1:-} ${2:-}" in
  "pub get")
    [[ "${3:-}" == "--enforce-lockfile" ]] || { echo "dart pub get missing --enforce-lockfile" >&2; exit 1; }
    [[ "$PWD" != "$FAKE_REPO" ]] || { echo "resolved the root Flutter workspace" >&2; exit 1; }
    cmp -s pubspec.yaml "$FAKE_REPO/hub/pubspec.workspace.yaml" || { echo "staging did not use hub/pubspec.workspace.yaml" >&2; exit 1; }
    cmp -s pubspec.lock "$FAKE_REPO/tool/hub-build/pubspec.lock" || { echo "staging did not use tool/hub-build/pubspec.lock" >&2; exit 1; }
    [[ ! -e packages/dearth_core/.dart_tool ]] || { echo "stale .dart_tool copied into staging" >&2; exit 1; }
    [[ ! -e hub/dearth_hub/.dart_tool ]] || { echo "stale .dart_tool copied into staging" >&2; exit 1; }
    ;;
  "build cli")
    out=""
    shift 2
    while [[ $# -gt 0 ]]; do
      case "$1" in
        -o) out="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    [[ -n "$out" ]] || { echo "dart build cli missing -o" >&2; exit 1; }
    mkdir -p "$out/bundle"
    ;;
  *)
    echo "unexpected dart: $*" >&2
    exit 1
    ;;
esac
SH
chmod +x "$bin/flutter" "$bin/zip" "$bin/dart"

if ! FAKE_DART_LOG="$log" FAKE_REPO="$repo" PATH="$bin:$PATH" \
  bash "$repo/tool/build_all.sh" hub >"$TMP/out" 2>&1; then
  cat "$TMP/out" >&2
  fail "tool/build_all.sh hub failed"
fi

cmp -s "$repo/pubspec.yaml" "$TMP/root-pubspec.yaml.before" || fail "build_all changed the root pubspec.yaml"
cmp -s "$repo/pubspec.lock" "$TMP/root-pubspec.lock.before" || fail "build_all changed the root pubspec.lock"
grep -q '|pub get --enforce-lockfile$' "$log" || { cat "$log" >&2; fail "dart pub get --enforce-lockfile was not used"; }
grep -q '/hub/dearth_hub|build cli -o .*hub-build$' "$log" || { cat "$log" >&2; fail "dart build cli did not run in the staged Hub"; }
archive="$(find "$repo/dist" -maxdepth 1 -name 'dearth-hub-1.2.3-local-linux-*.tar.gz' | head -n 1)"
[[ -n "$archive" ]] || fail "no Hub bundle archive was written"
tar_list="$(tar -tzf "$archive")"
grep -qx './web/index.html' <<<"$tar_list" || fail "Hub archive has no web/index.html"

echo "build_all Hub lockfile tests: ok"
