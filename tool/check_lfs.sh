#!/usr/bin/env bash
# CI-19: refuses pushes/PRs that change or add files tracked by Git LFS while
# the LFS budget is spent. Usage:
#
#   tool/check_lfs.sh [base-ref]
#
# The default base is origin/main when it exists, else HEAD^. Set
# DEARTH_ALLOW_LFS=1 only when the owner has approved spending budget.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
if [[ "${DEARTH_ALLOW_LFS:-0}" == "1" ]]; then echo "LFS guard: override allowed"; exit 0; fi
base="${1:-}"
if [[ -z "$base" ]]; then
  if git rev-parse --verify --quiet origin/main >/dev/null; then base="origin/main"; elif git rev-parse --verify --quiet HEAD^ >/dev/null; then base="HEAD^"; else echo "LFS guard: no base to compare"; exit 0; fi
fi
git rev-parse --verify --quiet "$base" >/dev/null || { echo "LFS guard: unknown base $base" >&2; exit 0; }
changed="$(git diff --name-only --diff-filter=AM "$base" -- 2>/dev/null || true)"
bad=()
total=0
while IFS= read -r f; do
  [[ -z "$f" ]] && continue
  attr="$(git check-attr filter -- "$f" | awk -F': ' '{print $NF}')"
  if [[ "$attr" == "lfs" ]]; then
    if [[ -f "$f" ]]; then
      size="$(wc -c < "$f" | tr -d ' ')"
      total=$((total + size))
      bad+=("$f ($size bytes)")
    else
      bad+=("$f")
    fi
  fi
done <<<"$changed"
if [[ ${#bad[@]} -gt 0 ]]; then
  echo "LFS budget is spent until 2027-01-01 (AGENTS rule 13): this change touches LFS files:" >&2
  printf '  %s\n' "${bad[@]}" >&2
  echo "Total: $total bytes. Remove them, or ask the owner; an override is DEARTH_ALLOW_LFS=1." >&2
  exit 1
fi
echo "LFS guard: ok"
