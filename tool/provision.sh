#!/usr/bin/env bash
# Shared provisioning helper for tool/deploy_frame.sh and tool/perf_gate.sh.
# Source this after tool/find_adb.sh and the caller's adb_()/APP setup.
#
# Starts Dearth's exported ProvisionActivity with a fresh random
# dearth_provision_nonce extra and waits for its explicit DearthProvision
# confirmation carrying that same nonce and the request's flags:
#   * "Provisioned ok <nonce> ..."        -> preferences committed; returns 0
#   * "Refusing provisioning nonce=<nonce>: ..." -> refused/prefs failed; returns 1
#   * am start failure/timeout/logcat unavailable -> returns 1
# A stale success or refusal line from an earlier call can therefore never
# satisfy a new request, even when `logcat -c` fails. On failure PROVISION_ERROR
# says why (never a secret); on success PROVISION_LOG holds the confirmation
# line (also secret-free). Callers must not report success without a 0 return.
#
# DearthTool requests (frame_tool.dart answers on logcat) get a second fresh
# dearth_tool_nonce extra every time; ProvisionActivity stores it and the app
# echoes it in `DEARTH_TOOL <what> {json}`. provision_wait_tool only accepts an
# answer carrying the current request's nonce, so stale log lines can never
# misclassify a display or confirm a failed join, even when logcat -c fails.

PROVISION_ERROR=""
PROVISION_LOG=""
PROVISION_NONCE=""
PROVISION_TOOL_NONCE=""
PROVISION_TOOL_OUT=""
PROVISION_ACTIVITY_MISSING=0

provision_nonce() {
  if command -v python3 >/dev/null 2>&1; then
    python3 -I -c 'import secrets; print(secrets.token_hex(8))'
  else
    od -An -N8 -tx1 /dev/urandom | tr -d '[:space:]'
  fi
}

provision_start() {
  local rc=0 out="" raw="" log="" line="" waited=0 cleared=0
  local limit="${PROVISION_WAIT_TENTHS:-100}"
  local args=("$@") argc=$# i=0
  local quoted=() arg escaped
  # adb shell joins arguments and lets the device shell parse them; quote any
  # value with shell metacharacters so a Hub URL/code arrives literally.
  for arg in "$@"; do
    if [[ "$arg" =~ ^[A-Za-z0-9_./:=@+-]+$ ]]; then
      quoted+=("$arg")
    else
      escaped=${arg//\'/\'\\\'\'}
      quoted+=("'$escaped'")
    fi
  done
  local key="" value="" value_set=0
  local expect_clear=false expect_command=false expect_hub=false expect_kiosk=false
  local have_hub=false have_enroll=false flags_ok=1
  PROVISION_ERROR=""
  PROVISION_LOG=""
  PROVISION_TOOL_OUT=""
  PROVISION_ACTIVITY_MISSING=0
  PROVISION_NONCE=$(provision_nonce)
  if [ -z "$PROVISION_NONCE" ]; then
    PROVISION_ERROR="couldn't generate a provisioning request nonce"
    return 1
  fi
  PROVISION_TOOL_NONCE=$(provision_nonce)
  if [ -z "$PROVISION_TOOL_NONCE" ]; then
    PROVISION_ERROR="couldn't generate a tool request nonce"
    return 1
  fi
  # Mirror ProvisionActivity's flag logging from the extras we pass; value
  # strings (Hub URL, code, tool command, kiosk key) are never logged here.
  while [ "$i" -lt "$argc" ]; do
    case "${args[$i]}" in
      --es | --ez)
        key="${args[$((i + 1))]:-}"
        value=""
        value_set=0
        if [ $((i + 2)) -lt "$argc" ]; then
          value="${args[$((i + 2))]}"
          value_set=1
        fi
        case "$key" in
          dearth_tool)
            if [ "$value_set" -eq 1 ]; then expect_command=true; fi
            ;;
          dearth_clear_kiosk)
            case "$value" in
              [Tt][Rr][Uu][Ee]) expect_clear=true ;;
            esac
            ;;
          dearth_hub)
            if [ "$value_set" -eq 1 ]; then have_hub=true; fi
            ;;
          dearth_enroll)
            if [ "$value_set" -eq 1 ]; then have_enroll=true; fi
            ;;
          freekiosk_api_key)
            if [ "$value_set" -eq 1 ]; then expect_kiosk=true; fi
            ;;
        esac
        i=$((i + 2))
        ;;
      *) i=$((i + 1)) ;;
    esac
  done
  if [ "$have_hub" = true ] && [ "$have_enroll" = true ]; then expect_hub=true; fi
  # Clear stale activity logs before starting, then require Android to have
  # accepted the intent (`Starting:`), not merely `am start` exiting 0. If the
  # clear fails we still proceed: only a line with this call's fresh nonce can
  # confirm success, so stale logs cannot pass the check.
  if adb_ logcat -c >/dev/null 2>&1; then
    cleared=1
  fi
  out=$(adb_ shell am start -n "${APP:-app.dearth}/.ProvisionActivity" "${quoted[@]}" --es dearth_provision_nonce "$PROVISION_NONCE" --es dearth_tool_nonce "$PROVISION_TOOL_NONCE" 2>&1) || rc=$?
  out=$(printf '%s' "$out" | tr -d '\r')
  if [ "$rc" -ne 0 ] || [[ "$out" != *"Starting:"* ]]; then
    # Distinguish a build predating ProvisionActivity (its class is absent)
    # from a refusal or a transient start failure: callers may skip an older
    # app that can't be provisioned at all, but must fail on the others.
    case "$out" in
      *ProvisionActivity*"does not exist"* | *ProvisionActivity*"have you declared this activity"*)
        # shellcheck disable=SC2034  # callers read PROVISION_ACTIVITY_MISSING after sourcing
        PROVISION_ACTIVITY_MISSING=1
        ;;
    esac
    PROVISION_ERROR="couldn't start Dearth's provisioning activity (am start exit $rc): ${out:-no output}"
    return 1
  fi
  while [ "$waited" -lt "$limit" ]; do
    if raw=$(adb_ logcat -d -v raw -s DearthProvision:V 2>/dev/null); then
      log=$(printf '%s\n' "$raw" | tr -d '\r')
      # Refusals first: a fresh refusal on this nonce must never be hidden
      # behind a success line.
      line=$(printf '%s\n' "$log" | grep -F "Refusing provisioning nonce=$PROVISION_NONCE:" | tail -n 1 || true)
      if [ -n "$line" ]; then
        PROVISION_ERROR="Dearth refused provisioning: $line"
        return 1
      fi
      line=$(printf '%s\n' "$log" | grep -F "Provisioned ok $PROVISION_NONCE " | tail -n 1 || true)
      if [ -n "$line" ]; then
        flags_ok=1
        case "$line" in
          *" clearKiosk=$expect_clear "*) ;;
          *) flags_ok=0 ;;
        esac
        case "$line" in
          *" command=$expect_command "*) ;;
          *) flags_ok=0 ;;
        esac
        case "$line" in
          *" hub=$expect_hub "*) ;;
          *) flags_ok=0 ;;
        esac
        case "$line" in
          *" kioskKey=$expect_kiosk") ;;
          *) flags_ok=0 ;;
        esac
        if [ "$flags_ok" -eq 1 ]; then
          # shellcheck disable=SC2034  # callers read PROVISION_LOG after sourcing
          PROVISION_LOG="$line"
          return 0
        fi
        PROVISION_ERROR="provisioning confirmation for nonce $PROVISION_NONCE didn't match the requested extras"
        return 1
      fi
    elif [ "$cleared" -eq 0 ]; then
      PROVISION_ERROR="couldn't clear or read logcat; can't verify provisioning nonce $PROVISION_NONCE"
      return 1
    fi
    sleep 0.1
    waited=$((waited + 1))
  done
  if [ "$cleared" -eq 0 ]; then
    # shellcheck disable=SC2034  # callers read PROVISION_ERROR after sourcing
    PROVISION_ERROR="Dearth didn't confirm provisioning nonce $PROVISION_NONCE within $((limit / 10)) s and logcat couldn't be cleared (crashed or blocked?)"
  else
    # shellcheck disable=SC2034  # callers read PROVISION_ERROR after sourcing
    PROVISION_ERROR="Dearth didn't confirm provisioning nonce $PROVISION_NONCE within $((limit / 10)) s (crashed or blocked?)"
  fi
  return 1
}

# Waits [seconds] for a DearthTool answer to the current request, of the form
# `DEARTH_TOOL <what> {json}` whose JSON echoes PROVISION_TOOL_NONCE. Sets
# PROVISION_TOOL_OUT to that JSON payload and returns 0, or returns 1 on
# timeout. Stale answers (old, missing or mismatched nonce) are ignored.
provision_wait_tool() {
  local what=$1 wait=${2:-20} i=0 raw="" found=""
  PROVISION_TOOL_OUT=""
  [ -n "$what" ] && [ -n "$PROVISION_TOOL_NONCE" ] || return 1
  while [ "$i" -lt "$wait" ]; do
    if raw=$(adb_ logcat -d -v raw -s DearthTool:I 2>/dev/null); then
      found=$(printf '%s\n' "$raw" | tr -d '\r' | python3 -I -c '
import json, sys
prefix = "DEARTH_TOOL " + sys.argv[1] + " "
nonce = sys.argv[2]
found = ""
for raw_line in sys.stdin:
    line = raw_line.rstrip("\n")
    if not line.startswith(prefix):
        continue
    payload = line[len(prefix):]
    try:
        data = json.loads(payload)
    except Exception:
        continue
    if isinstance(data, dict) and data.get("nonce") == nonce:
        found = payload
sys.stdout.write(found)
' "$what" "$PROVISION_TOOL_NONCE" 2>/dev/null || true)
      if [ -n "$found" ]; then
        # shellcheck disable=SC2034  # callers read PROVISION_TOOL_OUT after sourcing
        PROVISION_TOOL_OUT="$found"
        return 0
      fi
    fi
    sleep 1
    i=$((i + 1))
  done
  return 1
}
