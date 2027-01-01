#!/usr/bin/env python3
"""CI-3 guard: release image tags must wait for every gate the release waits for.

`docker-manifest` moves ghcr.io latest/version tags. If it does not depend
(transitively) on a job that `release` gates on, that job can fail while the
Hub tags still move. Keep this check dependency-free: it only needs the
workflow's job graph, not PyYAML.
"""
from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
WORKFLOW = ROOT / ".github" / "workflows" / "build.yml"


def parse_needs(text: str) -> dict[str, set[str]]:
    """Extract job -> needs from build.yml's top-level `jobs:` block."""
    jobs: dict[str, set[str]] = {}
    current: str | None = None
    in_needs = False
    for raw in text.splitlines():
        line = raw.split("#", 1)[0].rstrip()
        if not line:
            continue
        job = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
        if job:
            current = job.group(1)
            jobs.setdefault(current, set())
            in_needs = False
            continue
        if not line.startswith(" "):
            current = None
            in_needs = False
            continue
        if current is None:
            continue
        need = re.match(r"^    needs:\s*(.*)$", line)
        if need:
            value = need.group(1).strip()
            if value.startswith("["):
                jobs[current].update(
                    item.strip().strip("'\"")
                    for item in value.strip("[]").split(",")
                    if item.strip()
                )
                in_needs = False
            elif value:
                jobs[current].update(value.split())
                in_needs = False
            else:
                in_needs = True
            continue
        if in_needs:
            item = re.match(r"^\s+-\s+(\S+)\s*$", line)
            if item:
                jobs[current].add(item.group(1).strip("'\""))
            else:
                in_needs = False
    return jobs


def dependency_closure(jobs: dict[str, set[str]], start: str) -> tuple[set[str], list[str]]:
    seen: set[str] = set()
    unknown: list[str] = []
    stack = list(jobs[start])
    while stack:
        job = stack.pop()
        if job in seen:
            continue
        seen.add(job)
        if job not in jobs:
            unknown.append(job)
            continue
        stack.extend(jobs[job])
    return seen, unknown


def check(text: str) -> list[str]:
    jobs = parse_needs(text)
    problems: list[str] = []
    for name in ("release", "docker-manifest"):
        if name not in jobs:
            problems.append(f"build.yml has no {name!r} job")
    if problems:
        return problems
    if "docker-manifest" not in jobs["release"]:
        problems.append("release must wait for docker-manifest so latest is tagged before the release")
    closure, unknown = dependency_closure(jobs, "docker-manifest")
    for job in sorted(unknown):
        problems.append(f"docker-manifest dependency chain names unknown job {job!r}")
    release_gates = jobs["release"] - {"docker-manifest"}
    for gate in sorted(release_gates):
        if gate not in closure:
            problems.append(
                f"docker-manifest does not wait for release gate {gate!r}; "
                "a failed build/package job could move latest/version tags"
            )
    return problems


def main() -> int:
    text = WORKFLOW.read_text(encoding="utf-8")
    problems = check(text)
    if problems:
        print("\n".join(problems), file=sys.stderr)
        return 1
    # Regression self-check: removing package from docker-manifest must fail.
    broken = re.sub(
        r"(needs: \[[^\]]*?)(, package)(\])",
        r"\1\3",
        text,
        count=1,
    )
    if broken == text or not any("package" in p for p in check(broken)):
        print("release workflow guard self-test failed: broken workflow was not rejected", file=sys.stderr)
        return 1
    print("release workflow guard: ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
