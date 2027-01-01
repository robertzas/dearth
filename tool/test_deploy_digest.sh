#!/usr/bin/env bash
# Regression tests for tool/deploy_frame.sh's GitHub release APK verification:
# a release without an API digest must verify against SHA256SUMS.txt, and must
# refuse (never install, even in --check) when no published SHA-256 exists or
# the downloaded APK doesn't match it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/dearth-deploy-digest.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "test_deploy_digest: $*" >&2; exit 1; }

cat >"$TMP/adb" <<'ADB'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >>"${FAKE_ADB_LOG:?}"
if [ "${1:-}" = devices ]; then
  echo "List of devices attached"
  printf '%s\tdevice\n' "${FAKE_SERIAL:-FAKE123}"
  exit 0
fi
if [ "${1:-}" = connect ]; then exit 0; fi
if [ "${1:-}" = -s ]; then shift 2; fi
cmd=${1:-}
shift || true
case "$cmd" in
  get-state) echo device ;;
  shell)
    case "$*" in
      "getprop ro.product.model") echo TestFrame ;;
      "getprop ro.build.version.sdk") echo 30 ;;
      "getprop ro.product.cpu.abi") echo arm64-v8a ;;
      "getprop ro.product.manufacturer") echo Test ;;
      "getprop ro.build.version.release") echo 11 ;;
      "id -u") echo 2000 ;;
      "dumpsys package app.dearth" | "dumpsys package com.freekiosk") : ;;
      *) : ;;
    esac
    ;;
  install) echo "Success" ;;
  *) : ;;
esac
exit 0
ADB

cat >"$TMP/curl" <<'CURL'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >>"${FAKE_CURL_LOG:?}"
out="" url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out=${2:?}; shift 2 ;;
    -*) shift ;;
    *) url=$1; shift ;;
  esac
done
[ -n "$out" ] || exit 22
case "$url" in
  https://api.github.com/repos/*/releases/latest) cp "$FAKE_RELEASE_JSON" "$out" ;;
  https://example.invalid/SHA256SUMS.txt)
    [ -n "${FAKE_SUMS_FILE:-}" ] || exit 22
    cp "$FAKE_SUMS_FILE" "$out"
    ;;
  https://example.invalid/*.apk)
    [ -n "${FAKE_APK_FILE:-}" ] || exit 22
    cp "$FAKE_APK_FILE" "$out"
    ;;
  *)
    echo "fake curl: unexpected URL $url" >&2
    exit 22
    ;;
esac
CURL
chmod +x "$TMP/adb" "$TMP/curl"

printf 'fake apk bytes\n' >"$TMP/fake.apk"
cat >"$TMP/release.json" <<'JSON'
{
  "tag_name": "v0.1.99",
  "assets": [
    {
      "name": "dearth-0.1.99-android-arm64-v8a.apk",
      "browser_download_url": "https://example.invalid/dearth-0.1.99-android-arm64-v8a.apk"
    },
    {
      "name": "SHA256SUMS.txt",
      "browser_download_url": "https://example.invalid/SHA256SUMS.txt"
    }
  ]
}
JSON
cat >"$TMP/release-nosums.json" <<'JSON'
{
  "tag_name": "v0.1.99",
  "assets": [
    {
      "name": "dearth-0.1.99-android-arm64-v8a.apk",
      "browser_download_url": "https://example.invalid/dearth-0.1.99-android-arm64-v8a.apk"
    }
  ]
}
JSON
bad_sha=$(printf '%064d' 0)
printf '%s  dearth-0.1.99-android-arm64-v8a.apk\n' "$bad_sha" >"$TMP/sums-bad.txt"

run_case() { # <label> <release json> <sums file or -> <extra deploy args...>
  local label=$1 release=$2 sums=$3
  shift 3
  local dir="$TMP/$label"
  mkdir -p "$dir/bin" "$dir/tmp"
  cp "$TMP/adb" "$dir/bin/adb"
  cp "$TMP/curl" "$dir/bin/curl"
  chmod +x "$dir/bin/adb" "$dir/bin/curl"
  : >"$dir/adb.log"
  : >"$dir/curl.log"
  local sums_env=()
  if [ "$sums" != - ]; then sums_env=(FAKE_SUMS_FILE="$sums"); fi
  set +e
  env PATH="$dir/bin:$PATH" \
    FAKE_ADB_LOG="$dir/adb.log" FAKE_CURL_LOG="$dir/curl.log" \
    FAKE_RELEASE_JSON="$release" "${sums_env[@]}" FAKE_APK_FILE="$TMP/fake.apk" \
    XDG_CACHE_HOME="$dir/cache" XDG_CONFIG_HOME="$dir/config" TMPDIR="$dir/tmp" \
    bash "$ROOT/tool/deploy_frame.sh" FAKE123 --no-kiosk "$@" >"$dir/out" 2>"$dir/err"
  local rc=$?
  set -e
  if grep -qE '(^| )install( |$)' "$dir/adb.log"; then
    fail "$label: deploy attempted an install"
  fi
  [ "$rc" -ne 0 ] || fail "$label: deploy exited 0"
  return 0
}

# 1. API digest absent, SHA256SUMS.txt published but not matching the APK:
#    refuse before installing and don't leave the unverified APK cached.
run_case mismatch "$TMP/release.json" "$TMP/sums-bad.txt"
grep -q "doesn't match its published SHA-256" "$TMP/mismatch/err" ||
  { cat "$TMP/mismatch/err" >&2; fail "mismatch: missing published-hash error"; }
grep -q 'SHA256SUMS.txt' "$TMP/mismatch/curl.log" ||
  fail "mismatch: did not fetch SHA256SUMS.txt"
[ ! -e "$TMP/mismatch/cache/dearth/releases/v0.1.99/dearth-arm64-v8a.apk" ] ||
  fail "mismatch: unverified APK left in cache"

# 2. No API digest and no SHA256SUMS.txt: --check must fail closed rather
#    than hashing the downloaded file and trusting itself.
run_case nosums "$TMP/release-nosums.json" - --check
grep -q "publishes no SHA-256" "$TMP/nosums/err" ||
  { cat "$TMP/nosums/err" >&2; fail "nosums: missing no-published-hash error"; }
if grep -q 'example.invalid/.*\.apk' "$TMP/nosums/curl.log"; then
  fail "nosums: downloaded an APK without a published hash"
fi

echo "deploy_frame.sh digest regression tests: ok"
