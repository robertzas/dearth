#!/usr/bin/env bash
# Refuses to build a release whose version collides with an existing tag or
# moves backwards (CI-6). Usage:
#
#   tool/version_guard.sh <candidate-semver> [existing-tags...]
#
# Tags may be passed with or without the leading v. Returns 0 when candidate
# is strictly newer than every existing numerical tag and not equal to one.
set -euo pipefail
candidate="${1:-}"
shift || true
[[ "$candidate" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version guard: bad candidate '$candidate'" >&2; exit 2; }

ver_gt() { # $1 > $2 numerically?
  local -a a b
  IFS=. read -r -a a <<<"$1"
  IFS=. read -r -a b <<<"$2"
  for i in 0 1 2; do
    if ((10#${a[i]} > 10#${b[i]})); then return 0; fi
    if ((10#${a[i]} < 10#${b[i]})); then return 1; fi
  done
  return 1
}

newest=""
for raw in "$@"; do
  tag="${raw#v}"
  [[ "$tag" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
  if [[ "$tag" == "$candidate" ]]; then
    echo "version guard: v$candidate already exists; refusing to overwrite a release tag" >&2
    exit 1
  fi
  if [[ -z "$newest" ]] || ver_gt "$tag" "$newest"; then newest="$tag"; fi
done
if [[ -n "$newest" ]] && ! ver_gt "$candidate" "$newest"; then
  echo "version guard: v$candidate is not newer than existing v$newest; refusing to move backwards" >&2
  exit 1
fi
echo "version guard: v$candidate is fresh (newest existing: ${newest:-none})"
