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

run_with_timeout() { # <label> <command...>; sets TMP_RC, captures TMP/out and TMP/err
  local label="$1"
  shift
  set +e
  "$@" >"$TMP/out" 2>"$TMP/err" &
  local pid=$!
  local loops=0
  while kill -0 "$pid" 2>/dev/null; do
    if [[ $loops -ge 50 ]]; then
      kill -KILL "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      set -e
      fail "$label: check.sh timed out (hung waiting for a dead job?)"
    fi
    sleep 0.2
    loops=$((loops + 1))
  done
  wait "$pid"
  TMP_RC=$?
  set -e
}

expect_rc_timeout() { # <expected> <label> <command...>
  local want="$1" label="$2"
  shift 2
  run_with_timeout "$label" "$@"
  if [[ $TMP_RC -ne $want ]]; then
    cat "$TMP/out" "$TMP/err" >&2
    fail "$label: expected exit $want, got $TMP_RC"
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

# Parallel result-file regressions: a fake `flutter test` exercises the job
# runner without Flutter. The fake can die before writing its result marker,
# leave an empty/garbage marker, or pass/fail normally.
mkdir -p "$TMP/bin" "$TMP/repo/apps/dearth_app/test"
: > "$TMP/repo/apps/dearth_app/test/fake_test.dart"
cat > "$TMP/bin/flutter" <<'EOF'
#!/usr/bin/env bash
kill_job_shell() {
  local p="$PPID" i=0 cmd up
  while [[ -n "$p" && "$p" =~ ^[0-9]+$ && "$p" -gt 1 && $i -lt 6 ]]; do
    cmd="$(ps -o command= -p "$p" 2>/dev/null || true)"
    case "$cmd" in
      *check.sh*) kill -KILL "$p" 2>/dev/null || true; return 0 ;;
    esac
    up="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ' || true)"
    [[ -n "$up" && "$up" != "$p" ]] || break
    p="$up"
    i=$((i + 1))
  done
  kill -KILL "$PPID" 2>/dev/null || true
}
case "${FAKE_FLUTTER_MODE:-pass}" in
  pass) exit 0 ;;
  fail) echo "fake test failure"; exit 3 ;;
  no-rc)
    kill_job_shell
    exit 0
    ;;
  empty-rc)
    for d in "${TMPDIR:-/tmp}"/dearth-check.*; do
      [[ -d "$d" ]] && : > "$d/app.log.rc"
    done
    kill_job_shell
    exit 0
    ;;
  garbage-rc)
    for d in "${TMPDIR:-/tmp}"/dearth-check.*; do
      [[ -d "$d" ]] && printf 'not-a-code\n' > "$d/app.log.rc"
    done
    kill_job_shell
    exit 0
    ;;
  *) echo "unknown FAKE_FLUTTER_MODE" >&2; exit 2 ;;
esac
EOF
chmod +x "$TMP/bin/flutter"
mkdir -p "$TMP/par-pass" "$TMP/par-fail" "$TMP/par-empty" "$TMP/par-garbage" "$TMP/par-no-rc"

expect_rc_timeout 0 "parallel pass" \
  env PATH="$TMP/bin:$PATH" TMPDIR="$TMP/par-pass" FAKE_FLUTTER_MODE=pass \
  bash "$TMP/repo/tool/check.sh" --no-pub --only=app
grep -q "All checks passed" "$TMP/out" || fail "parallel pass did not report success"
grep -q "app (0s)\|app ([0-9]" "$TMP/out" || fail "parallel pass did not report the app job"

expect_rc_timeout 1 "parallel fail" \
  env PATH="$TMP/bin:$PATH" TMPDIR="$TMP/par-fail" FAKE_FLUTTER_MODE=fail \
  bash "$TMP/repo/tool/check.sh" --no-pub --only=app
grep -q "Failed: app" "$TMP/out" || fail "parallel fail did not report the app job failed"

expect_rc_timeout 1 "empty result marker fails, not passes" \
  env PATH="$TMP/bin:$PATH" TMPDIR="$TMP/par-empty" FAKE_FLUTTER_MODE=empty-rc \
  bash "$TMP/repo/tool/check.sh" --no-pub --only=app
grep -q "Failed: app" "$TMP/out" || fail "empty result marker was not reported as failure"
grep -q "invalid or unreadable result marker" "$TMP/out" || fail "empty result marker had no diagnostic"

expect_rc_timeout 1 "garbage result marker fails" \
  env PATH="$TMP/bin:$PATH" TMPDIR="$TMP/par-garbage" FAKE_FLUTTER_MODE=garbage-rc \
  bash "$TMP/repo/tool/check.sh" --no-pub --only=app
grep -q "Failed: app" "$TMP/out" || fail "garbage result marker was not reported as failure"

expect_rc_timeout 1 "job dying without a result marker fails instead of hanging" \
  env PATH="$TMP/bin:$PATH" TMPDIR="$TMP/par-no-rc" FAKE_FLUTTER_MODE=no-rc \
  bash "$TMP/repo/tool/check.sh" --no-pub --only=app
grep -q "Failed: app" "$TMP/out" || fail "dead job without result marker was not reported as failure"
grep -q "without writing its result file" "$TMP/out" || fail "dead job without result marker had no diagnostic"

echo "check.sh regression tests: ok"
