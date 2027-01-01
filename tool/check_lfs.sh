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

# Committed changes from the merge-base to HEAD: inspect every commit, not
# only the net tree diff. A file added in one commit and deleted in a later
# one still uploaded its LFS object, and a modified-and-renamed file appears
# as R in the net diff (which an AM filter ignores). --no-renames reports
# renames/copies as delete+add so the new path is checked, and T catches type
# changes. Staged, unstaged and untracked files cover a local pre-commit run.
# -z + core.quotepath=false keep non-ASCII and unusual paths unquoted.
changed_file="$(mktemp "${TMPDIR:-/tmp}/dearth-lfs-changed.XXXXXX")"
trap 'rm -f "$changed_file"' EXIT
{
  git -c core.quotepath=false log --format= --name-only -z --no-renames --diff-filter=AMCT "$merge_base..HEAD" --
  git -c core.quotepath=false diff --cached --name-only -z --no-renames --diff-filter=AMCT --
  git -c core.quotepath=false diff --name-only -z --no-renames --diff-filter=AMCT --
  git -c core.quotepath=false ls-files --others --exclude-standard -z --
} | LC_ALL=C sort -zu > "$changed_file"

has_lfs_filter() { # <path> [check-attr options...]
  local f="$1"
  shift
  local attr
  attr="$(git -c core.quotepath=false check-attr -z "$@" filter -- "$f" | tr '\0' '\n' | tail -n 1)"
  [[ "$attr" == "lfs" ]]
}

bad=(); BAD_COUNT=0
total=0
while IFS= read -r -d '' f; do
  [[ -z "$f" ]] && continue
  # Evaluate LFS attributes against the merge-base, HEAD, the index and the
  # working tree: removing a filter=lfs rule from .gitattributes in the same
  # change as a new binary must not hide it from the guard.
  is_lfs=0
  for source in "$merge_base" HEAD; do
    if has_lfs_filter "$f" --source="$source"; then is_lfs=1; break; fi
  done
  if [[ $is_lfs -eq 0 ]] && has_lfs_filter "$f" --cached; then is_lfs=1; fi
  if [[ $is_lfs -eq 0 ]] && has_lfs_filter "$f"; then is_lfs=1; fi
  if [[ $is_lfs -eq 1 ]]; then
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
done < "$changed_file"
if [[ $BAD_COUNT -gt 0 ]]; then
  echo "LFS budget freeze is active until $LFS_FREEZE_UNTIL (AGENTS rule 13): this change touches LFS files:" >&2
  for ((i = 0; i < BAD_COUNT; i++)); do printf '  %s\n' "${bad[$i]}" >&2; done
  echo "Total: $total bytes. Remove them, or ask the owner; an override is DEARTH_ALLOW_LFS=1." >&2
  exit 1
fi
echo "LFS guard: ok"
