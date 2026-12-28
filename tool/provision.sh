#!/usr/bin/env bash
# Shared provisioning helper for tool/deploy_frame.sh and tool/perf_gate.sh.
# Source this after tool/find_adb.sh and the caller's adb_()/APP setup.
#
# Starts Dearth's exported ProvisionActivity and waits for its explicit
# DearthProvision confirmation line:
#   * "Provisioned ok"          -> preferences committed; returns 0
#   * "Refusing provisioning"   -> caller refused or prefs failed; returns 1
#   * am start failure/timeout  -> returns 1
# On failure PROVISION_ERROR says why (never a secret); on success
# PROVISION_LOG holds the confirmation line (also secret-free). Callers must
# not report success without a 0 return.

PROVISION_ERROR=""
PROVISION_LOG=""

provision_start() {
  local rc=0 out="" log="" line="" waited=0
  local limit="${PROVISION_WAIT_TENTHS:-100}"
  PROVISION_ERROR=""
  PROVISION_LOG=""
  # Clear stale activity logs before starting, then require Android to have
  # accepted the intent (`Starting:`), not merely `am start` exiting 0.
  adb_ logcat -c >/dev/null 2>&1 || true
  out=$(adb_ shell am start -n "${APP:-app.dearth}/.ProvisionActivity" "$@" 2>&1 | tr -d '\r') || rc=$?
  if [ "$rc" -ne 0 ] || [[ "$out" != *"Starting:"* ]]; then
    PROVISION_ERROR="couldn't start Dearth's provisioning activity (am start exit $rc): ${out:-no output}"
    return 1
  fi
  while [ "$waited" -lt "$limit" ]; do
    log=$(adb_ logcat -d -v raw -s DearthProvision:V 2>/dev/null | tr -d '\r' || true)
    line=$(printf '%s\n' "$log" | grep -F "Provisioned ok" | tail -n 1 || true)
    if [ -n "$line" ]; then
      PROVISION_LOG="$line"
      return 0
    fi
    line=$(printf '%s\n' "$log" | grep -F "Refusing provisioning" | tail -n 1 || true)
    if [ -n "$line" ]; then
      PROVISION_ERROR="Dearth refused provisioning: $line"
      return 1
    fi
    sleep 0.1
    waited=$((waited + 1))
  done
  PROVISION_ERROR="Dearth's provisioning activity didn't confirm success within $((limit / 10)) s (crashed or blocked?)"
  return 1
}
