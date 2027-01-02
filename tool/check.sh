#!/usr/bin/env bash
# The local quality gate (docs/development.md → Testing): resolves the workspace,
# regenerates code, then analyzes everything and runs every unit-test suite
# at the same time (they're independent once the code is generated). Each
# step logs to its own file; a failing step's log is printed at the end.
#
#   tool/check.sh            # full gate
#   tool/check.sh --fast     # skip codegen
#   tool/check.sh --e2e      # also run the Playwright web E2E suite (slow)
#   tool/check.sh --serial   # one step at a time, output as it goes
#   tool/check.sh --only=analyze,app   # just these steps: codegen, analyze,
#                            # core, integrations, hub, ui, app (CI runs each
#                            # group on its own runner)
#   tool/check.sh --only=app --shard=2/16  # the app's tests split sixteen ways
#                            # (by test, not file: one file holds a fifth of
#                            # the suite's time); this runs the second
#   tool/check.sh --no-pub   # skip `flutter pub get` (CI's setup did it)
#   tool/check.sh --check-generated  # fail if codegen changes tracked generated or lock files
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

FAST=0; E2E=0; SERIAL=0; ONLY=""; ONLY_SET=0; ONLY_RAW=""; SHARD=""; PUB=1; CHECK_GEN=0
for arg in "$@"; do
  case "$arg" in
    --fast) FAST=1 ;;
    --no-pub) PUB=0 ;;
    --e2e) E2E=1 ;;
    --serial) SERIAL=1 ;;
    --check-generated) CHECK_GEN=1 ;;
    --only=*) ONLY_SET=1; ONLY_RAW="${arg#--only=}" ;;
    --shard=*) SHARD="${arg#--shard=}" ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

step() { printf '\n\033[1;34m▶ %s\033[0m\n' "$*"; }
ok() { printf '\033[1;32m✔ %s\033[0m\n' "$*"; }
bad() { printf '\033[1;31m✘ %s\033[0m\n' "$*"; }

if [[ $ONLY_SET -eq 1 ]]; then
  if [[ -z "$ONLY_RAW" ]]; then
    echo "bad --only: expected a comma-separated list of codegen, analyze, core, integrations, hub, ui, app" >&2
    exit 2
  fi
  rest="$ONLY_RAW"
  while [[ -n "$rest" ]]; do
    token="${rest%%,*}"
    if [[ "$rest" == *","* ]]; then rest="${rest#*,}"; else rest=""; fi
    if [[ -z "$token" ]]; then
      echo "bad --only: empty step in '$ONLY_RAW'" >&2
      exit 2
    fi
    # shellcheck disable=SC2194  # matching against the constant list of valid steps
    case " codegen analyze core integrations hub ui app " in
      *" $token "*) ;;
      *) echo "unknown --only step '$token' (valid: codegen, analyze, core, integrations, hub, ui, app)" >&2; exit 2 ;;
    esac
    ONLY="${ONLY},${token}"
  done
  ONLY="${ONLY},"
fi

if [[ -n "$SHARD" ]] && ! [[ "$SHARD" =~ ^([1-9][0-9]*)/([1-9][0-9]*)$ && ${BASH_REMATCH[1]} -le ${BASH_REMATCH[2]} ]]; then
  echo "bad --shard: expected N/M with 1 <= N <= M (got '$SHARD')" >&2
  exit 2
fi

# With --only, a step runs when it's named; otherwise everything runs.
wanted() { [[ -z "$ONLY" || "$ONLY" == *",$1,"* ]]; }

# --check-generated compares the tree after codegen; silently skipping it in
# --fast or a selection without codegen would let stale generated files pass.
if [[ $CHECK_GEN -eq 1 ]] && { [[ $FAST -eq 1 ]] || ! wanted codegen; }; then
  echo "--check-generated requires codegen: do not use --fast, and --only must include codegen" >&2
  exit 2
fi

if [[ -n "$SHARD" ]] && ! wanted app; then
  echo "--shard only applies to the app tests; select it with --only=app" >&2
  exit 2
fi

if [[ $PUB -eq 1 ]]; then
  step "Resolving workspace dependencies"
  flutter pub get >/dev/null
  ok "dependencies"
fi

DID_WORK=0
if [[ $FAST -eq 0 ]] && { [[ -z "$ONLY" ]] || wanted codegen; }; then
  step "Generating code"
  "$ROOT/tool/codegen.sh" >/dev/null
  ok "codegen"
  DID_WORK=1
  if [[ $CHECK_GEN -eq 1 ]]; then
    stale="$(git status --porcelain -- '*.g.dart' apps/dearth_app/web/drift_worker.js apps/dearth_app/web/drift_worker.version apps/dearth_app/web/sqlite3.wasm apps/dearth_app/web/sqlite3.version pubspec.lock tool/hub-build/pubspec.lock 2>/dev/null || true)"
    if [[ -n "$stale" ]]; then
      echo "$stale" >&2
      echo "Generated code or tracked lockfiles are not committed/current." >&2
      exit 1
    fi
  fi
fi

# name|directory|command
JOBS=(); JOB_COUNT=0
add_job() {
  JOBS[$JOB_COUNT]="$1|$2|$3"
  JOB_COUNT=$((JOB_COUNT + 1))
}
wanted analyze && add_job analyze . "flutter analyze --no-pub && python3 tool/check_invariants.py"
has_tests() { compgen -G "$1/*_test.dart" >/dev/null || [ -n "$(find "$1" -name '*_test.dart' -print -quit 2>/dev/null)" ]; }
for entry in core:packages/dearth_core integrations:packages/dearth_integrations hub:hub/dearth_hub; do
  name=${entry%%:*}; pkg=${entry#*:}
  if wanted "$name"; then
    has_tests "$pkg/test" || { echo "No tests found in $pkg/test" >&2; exit 1; }
    add_job "$name" "$pkg" "dart test --reporter compact"
  fi
done
if wanted ui; then
  has_tests packages/dearth_ui/test || { echo "No tests found in packages/dearth_ui/test" >&2; exit 1; }
  add_job ui packages/dearth_ui "flutter test --no-pub --reporter compact"
fi
if wanted app; then
  has_tests apps/dearth_app/test || { echo "No app tests found in apps/dearth_app/test" >&2; exit 1; }
  app_cmd="flutter test --no-pub --reporter compact"
  if [[ -n "$SHARD" ]]; then
    shard_n="${SHARD%/*}"
    shard_m="${SHARD#*/}"
    # Assign whole test files by size so every shard finishes in the hosted
    # runner window (a shard has the runner to itself: one file per core).
    shard_files="$(python3 "$ROOT/tool/shard_app_tests.py" "$shard_n" "$shard_m")" || {
      echo "could not compute app shard $SHARD" >&2
      exit 2
    }
    [[ -n "$shard_files" ]] || { echo "app shard $SHARD has no test files" >&2; exit 2; }
    shard_files="$(printf '%s\n' "$shard_files" | tr '\n' ' ')"
    app_cmd="$app_cmd --concurrency $(nproc 2>/dev/null || sysctl -n hw.ncpu) $shard_files"
  fi
  add_job "app${SHARD:+ $SHARD}" apps/dearth_app "$app_cmd"
fi

if [[ $JOB_COUNT -eq 0 && $DID_WORK -eq 0 ]]; then
  echo "no jobs selected (check --only and --fast); nothing would be tested" >&2
  exit 2
fi

FAILED=(); FAILED_COUNT=0
record_failure() {
  FAILED[$FAILED_COUNT]="$1"
  FAILED_COUNT=$((FAILED_COUNT + 1))
}
if [[ $JOB_COUNT -gt 0 ]]; then
  if [[ $SERIAL -eq 1 ]]; then
    for ((i = 0; i < JOB_COUNT; i++)); do
      job="${JOBS[$i]}"
      IFS='|' read -r name dir cmd <<<"$job"
      step "$name"
      if (cd "$dir" && bash -c "$cmd"); then ok "$name"; else bad "$name"; record_failure "$name"; fi
    done
  else
    LOGS="$(mktemp -d "${TMPDIR:-/tmp}/dearth-check.XXXXXX")"
    trap 'kill $(jobs -p) 2>/dev/null || true' INT TERM
    step "Analyzing and testing $JOB_COUNT things at once (logs in $LOGS)"
    NAMES=()
    PIDS=()
    for ((i = 0; i < JOB_COUNT; i++)); do
      job="${JOBS[$i]}"
      IFS='|' read -r name dir cmd <<<"$job"
      log="$LOGS/${name//[\/ ]/_}.log"
      # Publish the timing first, then atomically move the exit code last: the
      # waiter treats the .rc file as the completion marker, so it can never
      # observe a truncated/empty code.
      ( set +e; start=$SECONDS; cd "$dir" && bash -c "$cmd" >"$log" 2>&1; rc=$?; echo "$((SECONDS - start))" >"$log.time.tmp"; mv -f "$log.time.tmp" "$log.time"; echo "$rc" >"$log.rc.tmp"; mv -f "$log.rc.tmp" "$log.rc"; exit $rc ) &
      NAMES[$i]=$name
      PIDS[$i]=$!
    done
    # Report each step as it finishes, in finishing order. Portable waiter (the
    # repo supports macOS's Bash 3.2, which has no `wait -n -p`, no associative
    # arrays and treats empty array expansions as unbound under `set -u`).
    REMAINING=()
    for ((i = 0; i < JOB_COUNT; i++)); do REMAINING[$i]=$i; done
    REMAIN=$JOB_COUNT
    LAST_PROGRESS=$SECONDS
    while [[ $REMAIN -gt 0 ]]; do
      NEXT=(); NEXT_COUNT=0
      for idx in "${REMAINING[@]}"; do
        name="${NAMES[$idx]}"
        pid="${PIDS[$idx]}"
        logbase="$LOGS/${name//[\/ ]/_}.log"
        rcfile="$logbase.rc"
        if [[ -f "$rcfile" ]]; then
          :
        elif ! kill -0 "$pid" 2>/dev/null; then
          # The child died; recheck the marker in case it landed between the
          # -f test above and kill -0, otherwise it will never arrive.
          if [[ ! -f "$rcfile" ]]; then
            set +e
            wait "$pid"
            wait_rc=$?
            set -e
            secs=$(cat "$logbase.time" 2>/dev/null || echo '?')
            printf '\n[check.sh] job exited with status %s without writing its result file\n' "$wait_rc" >>"$logbase"
            bad "$name (${secs}s)"
            record_failure "$name"
            continue
          fi
        else
          NEXT[$NEXT_COUNT]=$idx
          NEXT_COUNT=$((NEXT_COUNT + 1))
          continue
        fi
        # The marker is moved into place after the timing and just before the
        # child exits; wait for that exit and validate the marker itself.
        set +e
        wait "$pid"
        wait_rc=$?
        set -e
        rc=""
        if [[ -r "$rcfile" ]]; then rc="$(cat "$rcfile" 2>/dev/null || true)"; fi
        secs=$(cat "$logbase.time" 2>/dev/null || echo '?')
        if [[ "$rc" == "0" && "$wait_rc" -eq 0 ]]; then
          ok "$name (${secs}s)"
        else
          if [[ ! "$rc" =~ ^[0-9]+$ ]]; then
            printf '\n[check.sh] invalid or unreadable result marker for %s (got %q)\n' "$name" "${rc:-<empty>}" >>"$logbase"
          elif [[ "$wait_rc" -ne "$rc" ]]; then
            printf '\n[check.sh] result marker %s disagrees with wait status %s for %s\n' "$rc" "$wait_rc" "$name" >>"$logbase"
          fi
          bad "$name (${secs}s)"
          record_failure "$name"
        fi
      done
      if [[ $NEXT_COUNT -gt 0 ]]; then
        REMAINING=("${NEXT[@]}")
        REMAIN=$NEXT_COUNT
        # Hosted CI runners can stop a silent step after ~10 minutes; a
        # periodic heartbeat keeps long shards alive while logs stay buffered.
        if [[ $((SECONDS - LAST_PROGRESS)) -ge 30 ]]; then
          printf '[check.sh] still running: %d job(s) remaining (%ds)\n' "$REMAIN" "$SECONDS"
          LAST_PROGRESS=$SECONDS
        fi
        sleep 0.2
      else
        REMAIN=0
      fi
    done
    for ((i = 0; i < FAILED_COUNT; i++)); do
      name="${FAILED[$i]}"
      printf '\n\033[1;31m── %s ──\033[0m\n' "$name"
      cat "$LOGS/${name//[\/ ]/_}.log"
    done
    [[ $FAILED_COUNT -gt 0 ]] || rm -rf "$LOGS"
  fi
fi

if [[ $FAILED_COUNT -gt 0 ]]; then
  names=""
  for ((i = 0; i < FAILED_COUNT; i++)); do
    names="${names:+$names, }${FAILED[$i]}"
  done
  printf '\n\033[1;31mFailed: %s\033[0m\n' "$names"
  exit 1
fi

if [[ $E2E -eq 1 ]]; then
  step "Playwright web E2E"
  "$ROOT/tool/e2e.sh"
  ok "e2e"
fi

printf '\n\033[1;32mAll checks passed.\033[0m\n'
