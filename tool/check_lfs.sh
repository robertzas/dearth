#!/usr/bin/env bash
# CI-19: refuses pushes/PRs that change or add files tracked by Git LFS while
# the owner's LFS budget freeze is active. Usage:
#
#   tool/check_lfs.sh [base-ref]
#
# Compares the merge-base of <base-ref> and HEAD (so branch-behind-main changes
# don't look like ours), plus committed, staged and unstaged changes. The
# default base is origin/main when it exists, else HEAD^. Unknown bases and
# missing merge-bases fail closed. Set DEARTH_ALLOW_LFS=1 only when the owner
# has approved spending budget.
#
# The freeze ended on 2027-01-01 (AGENTS rule 13): it is active only strictly
# before LFS_FREEZE_UNTIL UTC. On or after that date new LFS objects are
# allowed again (fail-closed only while the restriction is active); bump the
# date to renew a freeze.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
if [[ "${DEARTH_ALLOW_LFS:-0}" == "1" ]]; then echo "LFS guard: override allowed"; exit 0; fi
LFS_FREEZE_UNTIL="2027-01-01"
today="$(date -u +%Y-%m-%d)"
if [[ ! "$today" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
  echo "LFS guard: invalid UTC date '$today'" >&2
  exit 2
fi
if [[ "$today" > "$LFS_FREEZE_UNTIL" || "$today" == "$LFS_FREEZE_UNTIL" ]]; then
  echo "LFS guard: freeze ended $LFS_FREEZE_UNTIL (UTC $today); new LFS objects allowed"
  exit 0
fi
base="${1:-}"
if [[ -z "$base" ]]; then
  if git rev-parse --verify --quiet refs/remotes/origin/main >/dev/null; then base="origin/main"
  elif git rev-parse --verify --quiet HEAD^ >/dev/null; then base="HEAD^"
  else echo "LFS guard: no base to compare (pass a base ref)" >&2; exit 2
  fi
fi
if ! git rev-parse --verify --quiet "${base}^{commit}" >/dev/null; then
  echo "LFS guard: unknown base $base" >&2
  exit 2
fi
if ! merge_base="$(git merge-base "$base" HEAD 2>/dev/null)"; then
  echo "LFS guard: no merge-base between $base and HEAD" >&2
  exit 2
fi

# Committed changes from the merge-base to HEAD, plus staged and unstaged
# changes (a local pre-commit run sees both). Untracked files are included so
# a new LFS binary is caught before it is even staged.
changed="$(
  {
    git diff --name-only --diff-filter=AM "$merge_base" HEAD --
    git diff --cached --name-only --diff-filter=AM --
    git diff --name-only --diff-filter=AM --
    git ls-files --others --exclude-standard --
  } | LC_ALL=C sort -u
)"
bad=(); BAD_COUNT=0
total=0
while IFS= read -r f; do
  [[ -z "$f" ]] && continue
  attr="$(git check-attr filter -- "$f" | awk -F': ' '{print $NF}')"
  if [[ "$attr" == "lfs" ]]; then
    if [[ -f "$f" ]]; then
      size="$(wc -c < "$f" | tr -d ' ')"
      total=$((total + size))
      bad[$BAD_COUNT]="$f ($size bytes)"
      BAD_COUNT=$((BAD_COUNT + 1))
    else
      bad[$BAD_COUNT]="$f"
      BAD_COUNT=$((BAD_COUNT + 1))
    fi
  fi
done <<<"$changed"
if [[ $BAD_COUNT -gt 0 ]]; then
  echo "LFS budget freeze is active until $LFS_FREEZE_UNTIL (AGENTS rule 13): this change touches LFS files:" >&2
  for ((i = 0; i < BAD_COUNT; i++)); do printf '  %s\n' "${bad[$i]}" >&2; done
  echo "Total: $total bytes. Remove them, or ask the owner; an override is DEARTH_ALLOW_LFS=1." >&2
  exit 1
fi
echo "LFS guard: ok"
