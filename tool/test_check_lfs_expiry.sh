#!/usr/bin/env bash
# Regression tests for the LFS guard expiry policy (AGENTS rule 13): the
# freeze blocks new LFS objects only before 2027-01-01 UTC and ends on that
# date; DEARTH_ALLOW_LFS=1 still overrides while active.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/dearth-lfs-expiry.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "test_check_lfs_expiry: $*" >&2; exit 1; }
expect_rc() { # <expected> <label> <command...>
  local want="$1" label="$2"
  shift 2
  set +e
  "$@" >"$TMP/out" 2>"$TMP/err"
  local got=$?
  set -e
  if [[ $got -ne $want ]]; then
    cat "$TMP/out" "$TMP/err" >&2
    fail "$label: expected exit $want, got $got"
  fi
}

REPO="$TMP/repo"
mkdir -p "$REPO/tool" "$REPO/docs/images" "$TMP/bin"
cp "$ROOT/tool/check_lfs.sh" "$REPO/tool/check_lfs.sh"
git -C "$REPO" init -q
git -C "$REPO" config user.email test@example.invalid
git -C "$REPO" config user.name Test
git -C "$REPO" config commit.gpgsign false
printf '*.png filter=lfs diff=lfs merge=lfs -text\n' > "$REPO/.gitattributes"
printf 'readme\n' > "$REPO/README.md"
git -C "$REPO" add .gitattributes README.md
git -C "$REPO" commit -q -m base
BASE="$(git -C "$REPO" rev-parse HEAD)"
printf 'new image\n' > "$REPO/docs/images/new.png"

# Fake the UTC date for the guard's `date -u +%Y-%m-%d` call.
cat > "$TMP/bin/date" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${FAKE_TODAY:?}"
EOF
chmod +x "$TMP/bin/date"

run_lfs() {
  PATH="$TMP/bin:$PATH" FAKE_TODAY="$1" bash "$REPO/tool/check_lfs.sh" "$BASE"
}

# Freeze active on 2026-12-31: an LFS change is refused and explains the date.
expect_rc 1 "LFS change refused before expiry" run_lfs 2026-12-31
grep -q "freeze is active until 2027-01-01" "$TMP/err" || fail "active freeze did not name its expiry date"
grep -q "docs/images/new.png" "$TMP/err" || fail "active freeze did not list the LFS file"

# Explicit owner override still works while the freeze is active.
set +e
PATH="$TMP/bin:$PATH" FAKE_TODAY=2026-12-31 DEARTH_ALLOW_LFS=1 bash "$REPO/tool/check_lfs.sh" "$BASE" >"$TMP/out" 2>"$TMP/err"
got=$?
set -e
[[ $got -eq 0 ]] || fail "DEARTH_ALLOW_LFS=1 should override the active freeze (got $got)"
grep -q "override allowed" "$TMP/out" || fail "override did not announce itself"

# Freeze ends on 2027-01-01 UTC (and stays off afterwards).
expect_rc 0 "LFS change allowed on expiry date" run_lfs 2027-01-01
grep -q "freeze ended 2027-01-01" "$TMP/out" || fail "expiry date did not report the freeze ended"
expect_rc 0 "LFS change allowed after expiry date" run_lfs 2027-06-01
grep -q "freeze ended 2027-01-01" "$TMP/out" || fail "post-expiry date did not report the freeze ended"

# Malformed clock output fails closed rather than guessing the date.
expect_rc 2 "invalid UTC date is an error" run_lfs not-a-date
grep -q "invalid UTC date" "$TMP/err" || fail "invalid date had no diagnostic"

# Non-LFS changes still pass while the freeze is active.
rm -f "$REPO/docs/images/new.png"
printf 'notes\n' > "$REPO/notes.txt"
expect_rc 0 "non-LFS change passes during freeze" run_lfs 2026-12-31
grep -q "LFS guard: ok" "$TMP/out" || fail "non-LFS change did not report ok"

echo "check_lfs expiry regression tests: ok"
