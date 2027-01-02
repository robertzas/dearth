#!/usr/bin/env bash
# Regression tests for tool/check_lfs.sh: history scan (renames, type changes,
# add-then-delete commits), .gitattributes weakening, and existing staged/
# unstaged/untracked/override/fail-closed behavior. Uses disposable Git repos
# and never runs Git LFS itself.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/dearth-check-lfs.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
# These cases exercise the active-freeze guard; fix UTC "today" before the
# 2027-01-01 expiry so they stay deterministic (expiry policy has its own test).
mkdir -p "$TMP/bin"
cat > "$TMP/bin/date" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' 2026-12-31
EOF
chmod +x "$TMP/bin/date"

fail() { echo "test_check_lfs: $*" >&2; exit 1; }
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
# Runs the guard in a disposable repo with the budget override off unless the
# caller explicitly sets DEARTH_ALLOW_LFS.
guard() { # <repo> [args...]
  local repo="$1"
  shift
  env PATH="$TMP/bin:$PATH" DEARTH_ALLOW_LFS="${DEARTH_ALLOW_LFS:-0}" bash "$repo/tool/check_lfs.sh" "$@"
}

make_repo() { # <name>; prints the repo path, base branch = initial commit
  local repo="$TMP/$1"
  mkdir -p "$repo/tool"
  cp "$ROOT/tool/check_lfs.sh" "$repo/tool/check_lfs.sh"
  git -C "$repo" init -q
  git -C "$repo" config user.name test
  git -C "$repo" config user.email test@example.invalid
  git -C "$repo" config commit.gpgsign false
  git -C "$repo" config core.autocrlf false
  printf '*.png filter=lfs diff=lfs merge=lfs -text\n' > "$repo/.gitattributes"
  printf 'base\n' > "$repo/base.txt"
  git -C "$repo" add .gitattributes base.txt tool/check_lfs.sh
  git -C "$repo" commit -qm base
  git -C "$repo" branch base
  printf '%s\n' "$repo"
}
png_bytes() { # <size> <prefix-byte>
  local n="$1" byte="$2"
  printf "%${n}s" '' | tr ' ' "$byte"
}

# 1. A modified-and-renamed LFS file shows as R in the net diff; the new path
# must still be caught.
repo="$(make_repo rename)"
png_bytes 1000 A > "$repo/old.png"
git -C "$repo" add old.png
git -C "$repo" commit -qm old
git -C "$repo" branch -f base HEAD
git -C "$repo" mv old.png new.png
{ png_bytes 990 A; png_bytes 10 B; } > "$repo/new.png"
git -C "$repo" add -u
git -C "$repo" commit -qm rename
expect_rc 1 "renamed+modified LFS file" guard "$repo" base
grep -q 'new.png' "$TMP/err" || fail "rename failure did not name new.png"

# 2. Adding an LFS file in one commit and deleting it in the next still
# uploaded its object to history.
repo="$(make_repo add-then-delete)"
printf 'PNG' > "$repo/foo.png"
git -C "$repo" add foo.png
git -C "$repo" commit -qm add
git -C "$repo" rm -q foo.png
git -C "$repo" commit -qm delete
expect_rc 1 "add-then-delete LFS file" guard "$repo" base
grep -q 'foo.png' "$TMP/err" || fail "add-then-delete failure did not name foo.png"

# 3. Removing the LFS rule in .gitattributes in the same change as a new PNG
# must not hide the binary from the guard.
repo="$(make_repo weaken-rule)"
printf '* text=auto\n' > "$repo/.gitattributes"
printf 'PNG' > "$repo/foo.png"
git -C "$repo" add .gitattributes foo.png
git -C "$repo" commit -qm weaken
expect_rc 1 "removed *.png filter=lfs rule" guard "$repo" base
grep -q 'foo.png' "$TMP/err" || fail "weakened rule failure did not name foo.png"

# A per-path -filter override is the same bypass.
repo="$(make_repo weaken-path)"
printf '*.png filter=lfs diff=lfs merge=lfs -text\nfoo.png -filter -diff -merge -text\n' > "$repo/.gitattributes"
printf 'PNG' > "$repo/foo.png"
git -C "$repo" add .gitattributes foo.png
git -C "$repo" commit -qm override
expect_rc 1 "per-file -filter override" guard "$repo" base
grep -q 'foo.png' "$TMP/err" || fail "per-file override failure did not name foo.png"

# Adding a new .gitattributes exemption alongside a new binary is the same
# bypass with a pattern instead of a single path.
repo="$(make_repo weaken-exemption)"
printf '*.png filter=lfs diff=lfs merge=lfs -text\nsecret/*.png -filter -diff -merge -text\n' > "$repo/.gitattributes"
mkdir -p "$repo/secret"
printf 'PNG' > "$repo/secret/icon.png"
git -C "$repo" add .gitattributes secret/icon.png
git -C "$repo" commit -qm exempt
expect_rc 1 "new .gitattributes exemption" guard "$repo" base
grep -q 'secret/icon.png' "$TMP/err" || fail "exemption failure did not name secret/icon.png"

# 4. A type change (regular file to symlink) on an LFS-tracked path is caught.
repo="$(make_repo type-change)"
printf 'old' > "$repo/link.png"
git -C "$repo" add link.png
git -C "$repo" commit -qm old
git -C "$repo" branch -f base HEAD
git -C "$repo" rm -q link.png
ln -s target "$repo/link.png"
git -C "$repo" add -A
git -C "$repo" commit -qm type
expect_rc 1 "LFS type change" guard "$repo" base
grep -q 'link.png' "$TMP/err" || fail "type-change failure did not name link.png"

# Non-ASCII paths are not C-quoted by git, both committed and untracked.
repo="$(make_repo non-ascii)"
printf 'PNG' > "$repo/café.png"
git -C "$repo" add "café.png"
git -C "$repo" commit -qm nonascii
expect_rc 1 "non-ASCII committed LFS path" guard "$repo" base
grep -q 'café.png' "$TMP/err" || fail "non-ASCII failure did not name café.png"

printf 'PNG' > "$repo/naïve.png"
expect_rc 1 "non-ASCII untracked LFS path" guard "$repo" base
grep -q 'naïve.png' "$TMP/err" || fail "untracked non-ASCII failure did not name naïve.png"
rm "$repo/naïve.png"

# Existing behavior: text changes pass; untracked and staged LFS files fail;
# deleting an LFS file stays allowed; the explicit override passes; an
# unknown base fails closed.
repo="$(make_repo existing)"
printf 'changed\n' >> "$repo/base.txt"
git -C "$repo" add base.txt
git -C "$repo" commit -qm text
expect_rc 0 "plain text change passes" guard "$repo" base

printf 'PNG' > "$repo/untracked.png"
expect_rc 1 "untracked LFS file" guard "$repo" base
grep -q 'untracked.png' "$TMP/err" || fail "untracked failure did not name file"
rm "$repo/untracked.png"

printf 'PNG' > "$repo/staged.png"
git -C "$repo" add staged.png
expect_rc 1 "staged LFS file" guard "$repo" base
grep -q 'staged.png' "$TMP/err" || fail "staged failure did not name file"
DEARTH_ALLOW_LFS=1 expect_rc 0 "override allows LFS" guard "$repo" base
git -C "$repo" reset -q staged.png
rm "$repo/staged.png"

expect_rc 2 "unknown base fails closed" guard "$repo" no-such-ref

repo="$(make_repo delete-lfs)"
printf 'PNG' > "$repo/gone.png"
git -C "$repo" add gone.png
git -C "$repo" commit -qm add
git -C "$repo" branch -f base HEAD
git -C "$repo" rm -q gone.png
git -C "$repo" commit -qm delete
expect_rc 0 "deleting an LFS file passes" guard "$repo" base

echo "check_lfs regression tests: ok"
