#!/usr/bin/env bash
# Regression tests for tool/check.sh argument validation and the zero-job guard,
# including the codegen-only CI leg. Runs no Flutter/Dart commands.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/dearth-check-sh.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "test_check_sh: $*" >&2; exit 1; }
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

# A disposable tree with check.sh and a no-op codegen, so --only=codegen proves
# codegen counted as work without running Flutter or touching generated files.
mkdir -p "$TMP/repo/tool"
cp "$ROOT/tool/check.sh" "$TMP/repo/tool/check.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/repo/tool/codegen.sh"
chmod +x "$TMP/repo/tool/codegen.sh"

expect_rc 0 "codegen-only run succeeds" bash "$TMP/repo/tool/check.sh" --no-pub --only=codegen
grep -q "All checks passed" "$TMP/out" || fail "codegen-only run did not report success"
expect_rc 2 "codegen with --fast is an empty selection" bash "$TMP/repo/tool/check.sh" --no-pub --fast --only=codegen
expect_rc 2 "--check-generated with --fast is refused" bash "$TMP/repo/tool/check.sh" --no-pub --fast --check-generated
grep -q "requires codegen" "$TMP/err" || fail "--check-generated --fast did not explain the missing codegen step"
expect_rc 2 "--check-generated with --only=core is refused" bash "$TMP/repo/tool/check.sh" --no-pub --only=core --check-generated
grep -q "requires codegen" "$TMP/err" || fail "--check-generated --only=core did not explain the missing codegen step"
expect_rc 2 "unknown --only step" bash "$TMP/repo/tool/check.sh" --no-pub --only=bogus
expect_rc 2 "empty --only" bash "$TMP/repo/tool/check.sh" --no-pub --only=
expect_rc 2 "--shard without app" bash "$TMP/repo/tool/check.sh" --no-pub --only=core --shard=1/4
expect_rc 2 "bad --shard" bash "$TMP/repo/tool/check.sh" --no-pub --only=app --shard=0/4
expect_rc 2 "unknown option" bash "$TMP/repo/tool/check.sh" --no-pub --bogus

# --check-generated includes tracked lockfiles: deleting the Hub-only lockfile
# must fail, not silently disappear from git status.
git -C "$TMP/repo" init -q
mkdir -p "$TMP/repo/tool/hub-build"
: > "$TMP/repo/pubspec.lock"
: > "$TMP/repo/tool/hub-build/pubspec.lock"
git -C "$TMP/repo" add pubspec.lock tool/hub-build/pubspec.lock
rm "$TMP/repo/tool/hub-build/pubspec.lock"
expect_rc 1 "--check-generated catches a deleted lockfile" bash "$TMP/repo/tool/check.sh" --no-pub --only=codegen --check-generated
grep -q "tracked lockfiles are not committed/current" "$TMP/err" || fail "--check-generated did not explain the stale lockfile"

echo "check.sh regression tests: ok"
