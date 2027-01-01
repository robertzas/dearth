#!/usr/bin/env bash
# Regression tests for tool/perf_gate.sh on displays running an older Dearth:
# an installed build predating ProvisionActivity can't start the activity, so
# the gate measures it as unknown without a reset instead of aborting, while a
# fresh refusal from ProvisionActivity still fails closed.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/dearth-perf-oldbuild.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "test_perf_oldbuild: $*" >&2; exit 1; }

cat >"$TMP/adb" <<'ADB'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >>"${FAKE_ADB_LOG:?}"
state=${FAKE_ADB_STATE:?}
mkdir -p "$state"
if [ "${1:-}" = connect ]; then exit 0; fi
if [ "${1:-}" = -s ]; then shift 2; fi
cmd=${1:-}
shift || true
case "$cmd" in
  get-state) echo device ;;
  logcat)
    case "${1:-}" in
      -c) : >"$state/log" ;;
      -d) cat "$state/log" 2>/dev/null || true ;;
    esac
    ;;
  pull) printf 'fake apk\n' >"${2:?}" ;;
  shell)
    if [ "${1:-}" = am ] && [ "${2:-}" = start ]; then
      if [ "${FAKE_AM_MODE:-missing}" = missing ]; then
        printf 'Error type 3\nError: Activity class {app.dearth/app.dearth.ProvisionActivity} does not exist.\n'
        exit 1
      fi
      shift 2
      nonce=""
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --es | --ez)
            if [ "${2:-}" = dearth_provision_nonce ]; then nonce=${3:-}; fi
            shift 3
            ;;
          *) shift ;;
        esac
      done
      printf 'Refusing provisioning nonce=%s: caller cannot be identified on API 29\n' "$nonce" >>"$state/log"
      echo "Starting: Intent { cmp=app.dearth/.ProvisionActivity }"
      exit 0
    fi
    case "$*" in
      "getprop ro.product.model") echo TestFrame ;;
      "getprop ro.product.cpu.abi") echo arm64-v8a ;;
      "dumpsys package app.dearth") printf 'versionName=0.1.0\nversionCode=2001\n' ;;
      "pm path app.dearth") echo "package:/data/app/base.apk" ;;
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

run_gate() { # <label> <am mode> <extra args...>
  local label=$1 mode=$2
  shift 2
  local dir="$TMP/$label"
  mkdir -p "$dir/state" "$dir/cache" "$dir/config" "$dir/tmp"
  : >"$dir/adb.log"
  set +e
  env PATH="$TMP/bin:$PATH" FAKE_ADB_LOG="$dir/adb.log" FAKE_ADB_STATE="$dir/state" \
    FAKE_AM_MODE="$mode" XDG_CACHE_HOME="$dir/cache" XDG_CONFIG_HOME="$dir/config" TMPDIR="$dir/tmp" \
    bash "$ROOT/tool/perf_gate.sh" TestFrame --no-build "$@" >"$dir/out" 2>"$dir/err"
  GATE_RC=$?
  set -e
}

# 1. No ProvisionActivity (older Dearth): continue with MODE=unknown, RESET_OK=0
#    and fail only later because --no-build has no profile APK.
run_gate missing missing
if grep -q "Stopped: couldn't start Dearth's provisioning activity" "$TMP/missing/out" "$TMP/missing/err"; then
  cat "$TMP/missing/out" "$TMP/missing/err" >&2
  fail "missing ProvisionActivity aborted the gate"
fi
grep -q "didn't say what it is" "$TMP/missing/out" ||
  { cat "$TMP/missing/out" "$TMP/missing/err" >&2; fail "old build not treated as unknown"; }
grep -q "measured without a reset" "$TMP/missing/out" ||
  fail "old build was not measured without a reset"
grep -q "no profile APK" "$TMP/missing/out" "$TMP/missing/err" ||
  fail "old build run didn't reach the profile APK step"
if grep -qE '(^| )pm clear( |$)' "$TMP/missing/adb.log"; then
  fail "old build run tried to clear app data"
fi

# 2. A real refusal from ProvisionActivity still fails closed: never treat
#    that as an old build and never continue to measure/reset.
run_gate refuse refuse
[ "$GATE_RC" -ne 0 ] || fail "refusal exited 0"
if grep -q "measured without a reset" "$TMP/refuse/out"; then
  fail "refusal was weakened into an unknown-build run"
fi
grep -q "Stopped: Dearth refused provisioning" "$TMP/refuse/out" ||
  { cat "$TMP/refuse/out" "$TMP/refuse/err" >&2; fail "refusal did not abort the gate"; }
if grep -qE '(^| )pm clear( |$)' "$TMP/refuse/adb.log"; then
  fail "refusal run tried to clear app data"
fi

echo "perf_gate.sh old-build regression tests: ok"
