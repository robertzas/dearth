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
#   tool/check.sh --only=app --shard=2/4   # the app's tests split four ways
#                            # (by test, not file: one file holds a fifth of
#                            # the suite's time); this runs the second
#   tool/check.sh --no-pub   # skip `flutter pub get` (CI's setup did it)
#   tool/check.sh --check-generated  # fail if codegen changes tracked generated files
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

FAST=0; E2E=0; SERIAL=0; ONLY=""; SHARD=""; PUB=1; CHECK_GEN=0
for arg in "$@"; do
  case "$arg" in
    --fast) FAST=1 ;;
    --no-pub) PUB=0 ;;
    --e2e) E2E=1 ;;
    --serial) SERIAL=1 ;;
    --check-generated) CHECK_GEN=1 ;;
    --only=*) ONLY=",${arg#--only=}," ;;
    --shard=*) SHARD="${arg#--shard=}" ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

step() { printf '\n\033[1;34m▶ %s\033[0m\n' "$*"; }
ok() { printf '\033[1;32m✔ %s\033[0m\n' "$*"; }
bad() { printf '\033[1;31m✘ %s\033[0m\n' "$*"; }

if [[ -n "$SHARD" ]] && ! [[ "$SHARD" =~ ^([1-9][0-9]*)/([1-9][0-9]*)$ && ${BASH_REMATCH[1]} -le ${BASH_REMATCH[2]} ]]; then
  echo "bad --shard: expected N/M with 1 <= N <= M (got '$SHARD')" >&2
  exit 2
fi

if [[ $PUB -eq 1 ]]; then
  step "Resolving workspace dependencies"
  flutter pub get >/dev/null
  ok "dependencies"
fi

# With --only, a step runs when it's named; otherwise everything runs.
wanted() { [[ -z "$ONLY" || "$ONLY" == *",$1,"* ]]; }

if [[ $FAST -eq 0 ]] && { [[ -z "$ONLY" ]] || wanted codegen; }; then
  step "Generating code"
  "$ROOT/tool/codegen.sh" >/dev/null
  ok "codegen"
  if [[ $CHECK_GEN -eq 1 ]]; then
    stale="$(git status --porcelain -- '*.g.dart' apps/dearth_app/web/drift_worker.js apps/dearth_app/web/drift_worker.version 2>/dev/null || true)"
    if [[ -n "$stale" ]]; then
      echo "$stale" >&2
      echo "Generated code is not committed/current." >&2
      exit 1
    fi
  fi
fi

# name|directory|command
JOBS=()
wanted analyze && JOBS+=("analyze|.|flutter analyze --no-pub && python3 tool/check_invariants.py")
has_tests() { compgen -G "$1/*_test.dart" >/dev/null || find "$1" -name '*_test.dart' -print -quit 2>/dev/null | grep -q .; }
for entry in core:packages/dearth_core integrations:packages/dearth_integrations hub:hub/dearth_hub; do
  name=${entry%%:*}; pkg=${entry#*:}
  if wanted "$name"; then
    has_tests "$pkg/test" || { echo "No tests found in $pkg/test" >&2; exit 1; }
    JOBS+=("$name|$pkg|dart test --reporter compact")
  fi
done
if wanted ui; then
  has_tests packages/dearth_ui/test || { echo "No tests found in packages/dearth_ui/test" >&2; exit 1; }
  JOBS+=("ui|packages/dearth_ui|flutter test --no-pub --reporter compact")
fi
if wanted app; then
  has_tests apps/dearth_app/test || { echo "No app tests found in apps/dearth_app/test" >&2; exit 1; }
  shard=""
  # A shard has the runner to itself: a test file per core, not the default
  # one per two.
  [[ -n "$SHARD" ]] && shard="--total-shards ${SHARD#*/} --shard-index $(( ${SHARD%/*} - 1 )) --concurrency $(nproc 2>/dev/null || sysctl -n hw.ncpu)"
  JOBS+=("app${SHARD:+ $SHARD}|apps/dearth_app|flutter test --no-pub --reporter compact $shard")
fi

FAILED=()
if [[ $SERIAL -eq 1 ]]; then
  for job in "${JOBS[@]}"; do
    IFS='|' read -r name dir cmd <<<"$job"
    step "$name"
    if (cd "$dir" && bash -c "$cmd"); then ok "$name"; else bad "$name"; FAILED+=("$name"); fi
  done
else
  LOGS="$(mktemp -d "${TMPDIR:-/tmp}/dearth-check.XXXXXX")"
  trap 'kill $(jobs -p) 2>/dev/null || true' INT TERM
  [[ ${#JOBS[@]} -gt 0 ]] && step "Analyzing and testing ${#JOBS[@]} things at once (logs in $LOGS)"
  declare -A NAME_OF
  declare -A PID_OF
  declare -a PIDS=()
  for job in "${JOBS[@]}"; do
    IFS='|' read -r name dir cmd <<<"$job"
    log="$LOGS/${name//[\/ ]/_}.log"
    ( set +e; start=$SECONDS; cd "$dir" && bash -c "$cmd" >"$log" 2>&1; rc=$?; echo "$rc" >"$log.rc"; echo "$((SECONDS - start))" >"$log.time"; exit $rc ) &
    pid=$!
    NAME_OF[$pid]=$name
    PID_OF[$name]=$pid
    PIDS+=("$pid")
  done
  # Report each step as it finishes, in finishing order. Portable waiter (the
  # repo supports macOS's Bash 3.2, which has no `wait -n -p`).
  remaining=("${PIDS[@]}")
  while [[ ${#remaining[@]} -gt 0 ]]; do
    next=()
    for pid in "${remaining[@]}"; do
      name=${NAME_OF[$pid]}
      rcfile="$LOGS/${name//[\/ ]/_}.log.rc"
      if [[ -f "$rcfile" ]]; then
        set +e
        wait "$pid"
        set -e
        rc=$(cat "$rcfile")
        secs=$(cat "$LOGS/${name//[\/ ]/_}.log.time" 2>/dev/null || echo '?')
        if [[ $rc -eq 0 ]]; then ok "$name (${secs}s)"; else bad "$name (${secs}s)"; FAILED+=("$name"); fi
      else
        next+=("$pid")
      fi
    done
    remaining=("${next[@]}")
    [[ ${#remaining[@]} -gt 0 ]] && sleep 0.2
  done
  for name in "${FAILED[@]}"; do
    printf '\n\033[1;31m── %s ──\033[0m\n' "$name"
    cat "$LOGS/${name//[\/ ]/_}.log"
  done
  [[ ${#FAILED[@]} -gt 0 ]] || rm -rf "$LOGS"
fi

if [[ ${#FAILED[@]} -gt 0 ]]; then
  printf '\n\033[1;31mFailed: %s\033[0m\n' "${FAILED[*]}"
  exit 1
fi

if [[ $E2E -eq 1 ]]; then
  step "Playwright web E2E"
  "$ROOT/tool/e2e.sh"
  ok "e2e"
fi

printf '\n\033[1;32mAll checks passed.\033[0m\n'
