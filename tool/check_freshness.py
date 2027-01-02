#!/usr/bin/env python3
"""Allow publication when main moved only through docs-only commits (CI-3).

build.yml's paths-ignore skips pushes touching only **.md, docs/** and
skills/**. A docs commit landing while a code build is in flight therefore
starts no new build; refusing on any SHA change lost the pending release
until the next code push. Accept main == built, or built an ancestor of main
where every changed path (old and new for renames) is one of those ignored
paths. Everything else fails closed.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys

# Keep in sync with build.yml push.paths-ignore.
IGNORED_PREFIXES = ("docs/", "skills/")
COMPARE_FILE_LIMIT = 300  # GitHub's compare API truncates files beyond this.


def is_ignored_path(path: str) -> bool:
    return path.endswith(".md") or path.startswith(IGNORED_PREFIXES)


def check_payload(payload: object, built: str, main: str) -> str | None:
    """Return None if publishing built while main is at main is safe, else why not."""
    if not isinstance(payload, dict):
        return "compare response was not a JSON object"
    status = payload.get("status")
    if status == "identical":
        return None
    if status != "ahead":
        return f"main {main} is not ahead of built {built} (compare status: {status!r})"
    if payload.get("behind_by") != 0:
        return f"built {built} is not an ancestor of main {main} (behind_by: {payload.get('behind_by')!r})"
    files = payload.get("files")
    if not isinstance(files, list):
        return "compare response has no files list; cannot verify the post-build changes"
    if len(files) >= COMPARE_FILE_LIMIT:
        return (
            f"compare returned {len(files)} files (possibly truncated); "
            "refusing to guess whether main moved only docs"
        )
    for entry in files:
        if not isinstance(entry, dict) or not entry.get("filename"):
            return "compare response has a file entry without a filename"
        paths = [entry["filename"]]
        previous = entry.get("previous_filename")
        if previous is not None:
            paths.append(previous)
        for path in paths:
            if not isinstance(path, str) or not is_ignored_path(path):
                return (
                    f"main moved from {built} to {main} with non-doc change {path!r}; "
                    "a newer build must publish"
                )
    return None


def main(argv: list[str]) -> int:
    if len(argv) != 3 or not argv[1] or not argv[2]:
        print("usage: check_freshness.py <built-sha> <main-sha>", file=sys.stderr)
        return 2
    built, main = argv[1], argv[2]
    if built == main:
        print("freshness: ok (main is the built commit)")
        return 0
    repo = os.environ.get("GITHUB_REPOSITORY", "")
    if not repo:
        print("freshness: GITHUB_REPOSITORY is not set", file=sys.stderr)
        return 2
    try:
        proc = subprocess.run(
            ["gh", "api", f"repos/{repo}/compare/{built}...{main}"],
            capture_output=True,
            text=True,
            check=False,
        )
    except OSError as exc:
        print(f"freshness: couldn't run gh api: {exc}", file=sys.stderr)
        return 1
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout).strip().splitlines()
        why = detail[-1] if detail else f"exit {proc.returncode}"
        print(f"freshness: couldn't compare {built}...{main}: {why}", file=sys.stderr)
        return 1
    try:
        payload = json.loads(proc.stdout)
    except ValueError as exc:
        print(f"freshness: compare response was not JSON: {exc}", file=sys.stderr)
        return 1
    problem = check_payload(payload, built, main)
    if problem:
        print(f"freshness: {problem}", file=sys.stderr)
        return 1
    status = payload.get("status")
    if status == "ahead":
        files = payload.get("files", [])
        print(
            f"freshness: ok (main advanced {payload.get('ahead_by')} docs-only commit(s), "
            f"{len(files)} changed file(s); built commit {built} is still publishable)"
        )
    else:
        print("freshness: ok (main and built commit have identical trees)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
