#!/usr/bin/env bash
# Regression tests for tool/deploy_frame.sh shell portability: a USB serial
# must be found even when adb devices lists many devices under pipefail, the
# release pin helper must use the portable sha256() helper (macOS has no
# sha256sum), and CI must lint nested scripts and composite actions at warning
# severity.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/dearth-deploy-portability.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "test_deploy_portability: $*" >&2; exit 1; }

cat >"$TMP/adb" <<'ADB'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >>"${FAKE_ADB_LOG:?}"
if [ "${1:-}" = devices ]; then
  echo "List of devices attached"
  printf '%s\tdevice\n' "${FAKE_SERIAL:?}"
  # More than a pipe buffer of trailing devices: if a reader exits after the
  # first match, the writer gets SIGPIPE and pipefail fails the pipeline.
  i=0
  while [ "$i" -lt 20000 ]; do
    printf 'other-device-%05d\tdevice\n' "$i"
    i=$((i + 1))
  done
  exit 0
fi
if [ "${1:-}" = connect ]; then exit 0; fi
if [ "${1:-}" = -s ]; then shift 2; fi
cmd=${1:-}
shift || true
case "$cmd" in
  get-state) echo device ;;
  logcat) exit 0 ;;
  pull) : >"${2:?}" ;;
  shell)
    case "$*" in
      "getprop ro.product.model") echo TestFrame ;;
      "getprop ro.build.version.sdk") echo 30 ;;
      "getprop ro.product.cpu.abi") echo arm64-v8a ;;
      "getprop ro.product.manufacturer") echo Test ;;
      "getprop ro.build.version.release") echo 11 ;;
      "id -u") echo 2000 ;;
      "cmd package resolve-activity "*) echo "app.dearth/.MainActivity" ;;
      "locksettings get-disabled") echo true ;;
      "settings get global policy_control") echo null ;;
      "dumpsys webviewupdate")
        echo "Current WebView package (name, version): (com.google.android.webview, 120.0)"
        ;;
      "dumpsys window") echo "mCurrentFocus=Window{abc u0 app.dearth/app.dearth.MainActivity}" ;;
      *) : ;;
    esac
    ;;
  *) : ;;
esac
exit 0
ADB
chmod +x "$TMP/adb"

mkdir -p "$TMP/bin" "$TMP/tmp"
cp "$TMP/adb" "$TMP/bin/adb"
chmod +x "$TMP/bin/adb"
: >"$TMP/adb.log"
set +e
env PATH="$TMP/bin:$PATH" FAKE_ADB_LOG="$TMP/adb.log" FAKE_SERIAL=DEV123 \
  XDG_CACHE_HOME="$TMP/cache" XDG_CONFIG_HOME="$TMP/config" TMPDIR="$TMP/tmp" \
  bash "$ROOT/tool/deploy_frame.sh" DEV123 --check --no-kiosk --no-app \
  >"$TMP/out" 2>"$TMP/err"
rc=$?
set -e
grep -qFx "Device DEV123" "$TMP/out" ||
  { cat "$TMP/out" "$TMP/err" >&2; fail "USB serial not selected from multiple adb devices (exit $rc)"; }
if grep -q "DEV123:5555" "$TMP/out" "$TMP/adb.log"; then
  fail "USB serial was mistaken for a network address"
fi

# --webview must verify downloaded files with the sha256() helper, since macOS
# has shasum -a 256 and no sha256sum.
grep -qF 'got=$(sha256 "$dir/$2")' "$ROOT/tool/deploy_frame.sh" ||
  fail "fetch_pinned still hardcodes sha256sum instead of sha256()"

# CI must lint nested tool scripts and composite actions at warning severity.
grep -q -- '--severity=warning' "$ROOT/.github/workflows/build.yml" ||
  fail "ShellCheck CI still only fails errors"
grep -q "find tool -name '\*.sh'" "$ROOT/.github/workflows/build.yml" ||
  fail "ShellCheck CI still skips nested tool scripts"
grep -q 'lint_actions.py .*\.github/actions' "$ROOT/.github/workflows/build.yml" ||
  fail "Actionlint CI still skips composite actions"

echo "deploy_frame.sh portability regression tests: ok"
