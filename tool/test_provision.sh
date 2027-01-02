#!/usr/bin/env bash
# Regression tests for tool/provision.sh using a fake adb: a fresh nonce is
# required for every request, stale success/refusal logs can't satisfy it,
# failures (refusal, flag mismatch, timeout, logcat unavailable, am start)
# return non-zero with a useful PROVISION_ERROR, and secrets are not logged.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/dearth-provision.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "test_provision: $*" >&2; exit 1; }
export FAKE_STATE="$TMP/state"

cat >"$TMP/adb" <<'ADB'
#!/usr/bin/env bash
# Fake adb: handles `-s SERIAL logcat ...` and `-s SERIAL shell am start ...`.
set -u
shift 2 # -s SERIAL
cmd=${1:-}
shift || true
state=${FAKE_STATE:?}
mkdir -p "$state"
case "$cmd" in
  logcat)
    case "${1:-}" in
      -c)
        if [ "${FAKE_CLEAR_FAIL:-0}" = 1 ]; then exit 1; fi
        : >"$state/log"
        exit 0
        ;;
      -d)
        if [ "${FAKE_LOGCAT_FAIL:-0}" = 1 ]; then exit 1; fi
        cat "$state/log" 2>/dev/null || true
        exit 0
        ;;
    esac
    ;;
  shell)
    if [ "${1:-}" = am ] && [ "${2:-}" = start ]; then
      if [ "${FAKE_NO_ACTIVITY:-0}" = 1 ]; then
        printf 'Error type 3\nError: Activity class {app.dearth/app.dearth.ProvisionActivity} does not exist.\n'
        exit "${FAKE_NO_ACTIVITY_RC:-1}"
      fi
      if [ "${FAKE_START_FAIL:-0}" = 1 ]; then
        echo "Error: Activity not started" >&2
        exit 1
      fi
      shift 2
      nonce="" tool_nonce="" clear=false command=false have_hub=false have_enroll=false hub=false kiosk=false
      args=("$@")
      i=0
      while [ "$i" -lt "${#args[@]}" ]; do
        case "${args[$i]}" in
          --es | --ez)
            key=${args[$((i + 1))]:-}
            val=${args[$((i + 2))]:-}
            case "$key" in
              dearth_provision_nonce) nonce=$val ;;
              dearth_tool_nonce) tool_nonce=$val ;;
              dearth_clear_kiosk) [ "$val" = true ] && clear=true ;;
              dearth_tool) command=true ;;
              dearth_hub) have_hub=true ;;
              dearth_enroll) have_enroll=true ;;
              freekiosk_api_key) kiosk=true ;;
            esac
            i=$((i + 2))
            ;;
          *) i=$((i + 1)) ;;
        esac
      done
      if [ "$have_hub" = true ] && [ "$have_enroll" = true ]; then hub=true; fi
      printf '%s' "$nonce" >"$state/nonce"
      printf '%s' "$tool_nonce" >"$state/tool_nonce"
      line="Provisioned ok $nonce uid=2000 from=com.android.shell clearKiosk=$clear command=$command hub=$hub kioskKey=$kiosk"
      case "${FAKE_MODE:-ok}" in
        ok) printf '%s\n' "$line" >>"$state/log" ;;
        stale) : ;;
        refuse) printf 'Refusing provisioning nonce=%s: caller cannot be identified on API 29\n' "$nonce" >>"$state/log" ;;
        refuse-with-success)
          printf '%s\n' "$line" >>"$state/log"
          printf 'Refusing provisioning nonce=%s: caller cannot be identified on API 29\n' "$nonce" >>"$state/log"
          ;;
        mismatch)
          printf 'Provisioned ok %s uid=2000 from=com.android.shell clearKiosk=%s command=false hub=false kioskKey=false\n' \
            "$nonce" "$([ "$clear" = true ] && echo false || echo true)" >>"$state/log"
          ;;
      esac
      if [ -n "${FAKE_TOOL_WHAT:-}" ]; then
        body=${FAKE_TOOL_BODY:-'{}'}
        body=${body//__NONCE__/$tool_nonce}
        printf 'DEARTH_TOOL %s %s\n' "$FAKE_TOOL_WHAT" "$body" >>"$state/log"
      fi
      echo "Starting: Intent { cmp=app.dearth/.ProvisionActivity }"
      exit 0
    fi
    ;;
esac
exit 0
ADB
chmod +x "$TMP/adb"

ADB="$TMP/adb"
SERIAL="test"
APP=app.dearth
adb_() { "$ADB" -s "$SERIAL" "$@"; }
# shellcheck source=tool/provision.sh
. "$ROOT/tool/provision.sh"

reset_state() { rm -rf "$FAKE_STATE"; mkdir -p "$FAKE_STATE"; }

# 1. Success carries the request's nonce + flags and never logs the secret.
reset_state
if ! PROVISION_WAIT_TENTHS=5 FAKE_MODE=ok provision_start --ez dearth_clear_kiosk true --es freekiosk_api_key "super-secret-key"; then
  fail "success: $PROVISION_ERROR"
fi
nonce1=$(cat "$FAKE_STATE/nonce")
[ -n "$nonce1" ] || fail "success: no nonce passed to am start"
tool_nonce1=$(cat "$FAKE_STATE/tool_nonce")
[ -n "$tool_nonce1" ] || fail "success: no dearth_tool_nonce passed to am start"
[ "$tool_nonce1" = "$PROVISION_TOOL_NONCE" ] || fail "success: tool nonce mismatch ($tool_nonce1 vs $PROVISION_TOOL_NONCE)"
case "$PROVISION_LOG" in
  "Provisioned ok $nonce1 uid=2000 from=com.android.shell clearKiosk=true command=false hub=false kioskKey=true") ;;
  *) fail "success: unexpected PROVISION_LOG: $PROVISION_LOG" ;;
esac
case "$PROVISION_LOG" in
  *super-secret-key*) fail "success: secret leaked into PROVISION_LOG" ;;
esac

# 2. A stale success line from an earlier request can't satisfy a new one,
#    even when logcat -c fails; each request gets a fresh nonce.
reset_state
printf 'Provisioned ok oldnonce uid=2000 from=com.android.shell clearKiosk=false command=false hub=false kioskKey=false\n' >"$FAKE_STATE/log"
if PROVISION_WAIT_TENTHS=2 FAKE_MODE=stale FAKE_CLEAR_FAIL=1 provision_start --ez dearth_clear_kiosk true 2>/dev/null; then
  fail "stale success: accepted old confirmation"
fi
case "$PROVISION_ERROR" in
  *"didn't confirm provisioning nonce"*) ;;
  *) fail "stale success error: $PROVISION_ERROR" ;;
esac
nonce2=$(cat "$FAKE_STATE/nonce")
[ -n "$nonce2" ] && [ "$nonce2" != oldnonce ] || fail "stale success: nonce not fresh: $nonce2"

# 3. A fresh nonce is accepted even when logcat -c failed (stale log present).
reset_state
printf 'Provisioned ok oldnonce uid=2000 from=com.android.shell clearKiosk=false command=false hub=false kioskKey=false\n' >"$FAKE_STATE/log"
if ! PROVISION_WAIT_TENTHS=5 FAKE_MODE=ok FAKE_CLEAR_FAIL=1 provision_start --es dearth_tool session; then
  fail "fresh nonce with failed clear: $PROVISION_ERROR"
fi
nonce3=$(cat "$FAKE_STATE/nonce")
[ -n "$nonce3" ] && [ "$nonce3" != oldnonce ] && [ "$nonce3" != "$nonce2" ] || fail "fresh nonce reused/empty: $nonce3"
case "$PROVISION_LOG" in
  "Provisioned ok $nonce3 "*" command=true "*) ;;
  *) fail "fresh nonce log mismatch: $PROVISION_LOG" ;;
esac

# 4. A fresh refusal is checked before a success line carrying the same nonce.
reset_state
if PROVISION_WAIT_TENTHS=5 FAKE_MODE=refuse-with-success provision_start --ez dearth_clear_kiosk true 2>/dev/null; then
  fail "refusal: accepted success alongside refusal"
fi
case "$PROVISION_ERROR" in
  *"Dearth refused provisioning"*"nonce="*) ;;
  *) fail "refusal error: $PROVISION_ERROR" ;;
esac

# 5. Refusal, flag mismatch, timeout, am start failure and unavailable logcat fail.
reset_state
if PROVISION_WAIT_TENTHS=5 FAKE_MODE=refuse provision_start --es dearth_tool session 2>/dev/null; then
  fail "refusal accepted"
fi
[ "$PROVISION_ACTIVITY_MISSING" = 0 ] || fail "refusal marked missing activity"
case "$PROVISION_ERROR" in
  *"Dearth refused provisioning"*"nonce="*) ;;
  *) fail "refusal error: $PROVISION_ERROR" ;;
esac

reset_state
if PROVISION_WAIT_TENTHS=5 FAKE_MODE=mismatch provision_start --ez dearth_clear_kiosk true 2>/dev/null; then
  fail "flag mismatch accepted"
fi
case "$PROVISION_ERROR" in
  *"didn't match the requested extras"*) ;;
  *) fail "mismatch error: $PROVISION_ERROR" ;;
esac

reset_state
if PROVISION_WAIT_TENTHS=2 FAKE_MODE=stale provision_start --es dearth_tool session 2>/dev/null; then
  fail "timeout accepted"
fi
case "$PROVISION_ERROR" in
  *"didn't confirm provisioning nonce"*) ;;
  *) fail "timeout error: $PROVISION_ERROR" ;;
esac

reset_state
if PROVISION_WAIT_TENTHS=5 FAKE_MODE=ok FAKE_START_FAIL=1 provision_start --es dearth_tool session 2>/dev/null; then
  fail "am start failure accepted"
fi
[ "$PROVISION_ACTIVITY_MISSING" = 0 ] || fail "generic start failure marked missing activity"
case "$PROVISION_ERROR" in
  *"couldn't start Dearth's provisioning activity"*) ;;
  *) fail "start error: $PROVISION_ERROR" ;;
esac

# An old build predating ProvisionActivity logs "Activity class ... does not
# exist" from am start (with either exit code); only that case is flagged so
# perf_gate can measure it as unknown without a reset.
reset_state
if PROVISION_WAIT_TENTHS=5 FAKE_MODE=ok FAKE_NO_ACTIVITY=1 provision_start --es dearth_tool session 2>/dev/null; then
  fail "missing ProvisionActivity accepted"
fi
[ "$PROVISION_ACTIVITY_MISSING" = 1 ] || fail "missing ProvisionActivity not distinguished: $PROVISION_ERROR"
case "$PROVISION_ERROR" in
  *"couldn't start Dearth's provisioning activity"*"does not exist"*) ;;
  *) fail "missing activity error: $PROVISION_ERROR" ;;
esac
reset_state
if PROVISION_WAIT_TENTHS=5 FAKE_MODE=ok FAKE_NO_ACTIVITY=1 FAKE_NO_ACTIVITY_RC=0 provision_start --es dearth_tool session 2>/dev/null; then
  fail "missing ProvisionActivity accepted (exit 0)"
fi
[ "$PROVISION_ACTIVITY_MISSING" = 1 ] || fail "missing ProvisionActivity with exit 0 not distinguished"

reset_state
if PROVISION_WAIT_TENTHS=5 FAKE_MODE=ok FAKE_CLEAR_FAIL=1 FAKE_LOGCAT_FAIL=1 provision_start --es dearth_tool session 2>/dev/null; then
  fail "logcat unavailable accepted"
fi
case "$PROVISION_ERROR" in
  *"couldn't clear or read logcat"*) ;;
  *) fail "logcat error: $PROVISION_ERROR" ;;
esac

# 6. perf_gate must not call ask/wait_live via command substitution: the
#    globals (ASK_OUT/PROVISION_ERROR/WAIT_SYNC) only survive in the parent.
if grep -qE '\$\((ask|wait_live)( |\))' "$ROOT/tool/perf_gate.sh"; then
  fail "perf_gate.sh still captures ask/wait_live in a subshell"
fi

# 7. DearthTool answers are correlated with a fresh request nonce: a fresh
#    nonce is passed to am start, and only an answer echoing it is accepted.
reset_state
if ! PROVISION_WAIT_TENTHS=5 FAKE_MODE=ok FAKE_TOOL_WHAT=session \
  FAKE_TOOL_BODY='{"mode":"solo","nonce":"__NONCE__"}' provision_start --es dearth_tool session; then
  fail "tool nonce success: $PROVISION_ERROR"
fi
tool_nonce2=$(cat "$FAKE_STATE/tool_nonce")
[ -n "$tool_nonce2" ] && [ "$tool_nonce2" != "$tool_nonce1" ] || fail "tool nonce not fresh: $tool_nonce2"
if ! provision_wait_tool session 1; then
  fail "fresh DearthTool answer not accepted"
fi
case "$PROVISION_TOOL_OUT" in
  '{"mode":"solo","nonce":"'"$tool_nonce2"'"}') ;;
  *) fail "fresh DearthTool payload mismatch: $PROVISION_TOOL_OUT" ;;
esac

# 8. Stale DearthTool lines (no nonce or an earlier nonce) cannot answer a new
#    request, even when logcat -c failed and the stale lines remain.
reset_state
printf 'DEARTH_TOOL session {"mode":"hub","device":"old"}\n' >"$FAKE_STATE/log"
printf 'DEARTH_TOOL session {"mode":"hub","nonce":"oldnonce","device":"old"}\n' >>"$FAKE_STATE/log"
if ! PROVISION_WAIT_TENTHS=5 FAKE_MODE=ok FAKE_CLEAR_FAIL=1 provision_start --es dearth_tool session; then
  fail "stale tool log setup: $PROVISION_ERROR"
fi
if provision_wait_tool session 1; then
  fail "stale DearthTool line accepted: $PROVISION_TOOL_OUT"
fi
[ -z "$PROVISION_TOOL_OUT" ] || fail "stale tool output not empty: $PROVISION_TOOL_OUT"

# A stale line after a fresh one can't shadow the fresh answer either (the old
# tail-only reader picked the last matching line regardless of request).
reset_state
printf 'DEARTH_TOOL enroll {"hub":"old","device":"olddevice"}\n' >"$FAKE_STATE/log"
if ! PROVISION_WAIT_TENTHS=5 FAKE_MODE=ok FAKE_CLEAR_FAIL=1 \
  FAKE_TOOL_WHAT=enroll FAKE_TOOL_BODY='{"hub":"https://new","device":"dev1","nonce":"__NONCE__"}' \
  provision_start --es dearth_hub https://new --es dearth_enroll ABCD2345; then
  fail "fresh enroll log setup: $PROVISION_ERROR"
fi
printf 'DEARTH_TOOL enroll {"hub":"old","device":"stale"}\n' >>"$FAKE_STATE/log"
if ! provision_wait_tool enroll 1; then
  fail "fresh enroll answer shadowed by stale line"
fi
case "$PROVISION_TOOL_OUT" in
  *'"device":"dev1"'*'"nonce":"'"$PROVISION_TOOL_NONCE"'"'*) ;;
  *) fail "wrong enroll answer chosen: $PROVISION_TOOL_OUT" ;;
esac

# Both scripts reading DearthTool answers must use the nonce-checked helper.
for script in perf_gate.sh deploy_frame.sh; do
  grep -q 'provision_wait_tool' "$ROOT/tool/$script" ||
    fail "$script doesn't read DearthTool answers through provision_wait_tool"
done

echo "provision.sh regression tests: ok"
