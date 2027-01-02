#!/usr/bin/env python3
"""Guard: docs-only pushes must still run the LFS budget guard.

build.yml skips docs/** and skills/** on push, but docs/images/*.png are
tracked by Git LFS through .gitattributes. The docs workflow is the only run
for such a push, so it must fetch history and run tool/check_lfs.sh with the
push's previous commit (or the PR base commit).
"""
from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
DOCS = ROOT / ".github" / "workflows" / "docs.yml"
BUILD = ROOT / ".github" / "workflows" / "build.yml"
BASE_EXPR = "${{ github.event.pull_request.base.sha || github.event.before }}"


def check(docs: str) -> list[str]:
    problems: list[str] = []
    if "python3 tool/start.py --check" not in docs:
        problems.append("docs.yml lost the context docs check")
    if not re.search(r"paths:\s*\[[^\]]*'docs/\*\*'", docs):
        problems.append("docs.yml must trigger on docs/** so docs-only changes run it")
    checkout = re.search(
        r"- uses: actions/checkout@[0-9a-f]+[^\n]*\n(?P<body>(?:\s+.*\n?)+?)(?=\s*- |\Z)",
        docs,
    )
    if not checkout or "fetch-depth: 0" not in checkout.group("body"):
        problems.append("docs.yml checkout must use fetch-depth: 0 for the LFS merge-base diff")
    if 'tool/check_lfs.sh "$BASE"' not in docs:
        problems.append("docs.yml must run tool/check_lfs.sh for docs-only pushes")
    if f"BASE: {BASE_EXPR}" not in docs:
        problems.append("docs.yml LFS guard must use the PR base / push previous commit")
    if "0000000000000000000000000000000000000000" not in docs:
        problems.append("docs.yml LFS guard must skip an all-zero push base")
    return problems


def main() -> int:
    docs = DOCS.read_text(encoding="utf-8")
    problems = check(docs)
    if problems:
        print("\n".join(problems), file=sys.stderr)
        return 1
    # Self-test: the pre-fix docs workflow (no LFS step) must be rejected.
    broken = re.sub(r"      - name: LFS budget guard\n(?:.*\n)*?\Z", "", docs)
    if broken == docs or not any("check_lfs.sh" in p for p in check(broken)):
        print("docs workflow guard self-test failed: missing LFS step was not rejected", file=sys.stderr)
        return 1
    build = BUILD.read_text(encoding="utf-8")
    if not re.search(r"paths-ignore:\s*\[[^\]]*'docs/\*\*'", build):
        print("build.yml no longer ignores docs/**; update this docs workflow guard", file=sys.stderr)
        return 1
    print("docs workflow guard: ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
