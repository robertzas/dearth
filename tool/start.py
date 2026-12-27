#!/usr/bin/env python3
"""What a new session needs, in one call (AGENTS.md, Session protocol).

    tool/start.py             state, latest CI run, next package with its items
    tool/start.py --item ID   one roadmap item or package (PERF-4, START-1)
    tool/start.py --check     the always-loaded docs are short and name real files
"""
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
MAX_AGENTS_BYTES = 13_000  # about 5,000 tokens, carried by every request
MAX_PROGRESS_LINES = 40
PACKAGE = re.compile(r"^\d+\. \*\*([A-Z]+-\w+)\*\* (.*?): (.*)$", re.M)


def text(name: str) -> str:
    return (ROOT / name).read_text(encoding="utf-8")


def run(*cmd: str) -> str:
    try:
        done = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired) as e:
        return f"({cmd[0]} didn't answer: {type(e).__name__})"
    return (done.stdout or done.stderr).strip()


def item(roadmap: str, wanted: str) -> str:
    """The section or the feature bullet of one id."""
    found = re.search(rf"^### {re.escape(wanted)} .*?(?=^#|^---)", roadmap, re.M | re.S) or re.search(
        rf"^- \*\*{re.escape(wanted)}\b.*?(?=^- |^#|^---|^$)", roadmap, re.M | re.S)
    return found[0].strip() if found else f"{wanted}: not in ROADMAP.md"


def show(roadmap: str, wanted: str) -> None:
    for name, title, ids in PACKAGE.findall(roadmap):
        if name == wanted:
            print(f"## {name}: {title}\n")
            for each in ids.split(", "):
                print(item(roadmap, each) + "\n")
            return
    print(item(roadmap, wanted))


def check() -> int:
    problems = []
    size = len(text("AGENTS.md").encode())
    if size > MAX_AGENTS_BYTES:
        problems.append(f"AGENTS.md is {size:,} bytes (limit {MAX_AGENTS_BYTES:,}): move detail to docs/development.md")
    lines = len(text("PROGRESS.md").splitlines())
    if lines > MAX_PROGRESS_LINES:
        problems.append(f"PROGRESS.md is {lines} lines (limit {MAX_PROGRESS_LINES}): drop old sessions")
    for doc in ("AGENTS.md", "PROGRESS.md", "docs/owner.md", "docs/development.md", "README.md"):
        for path in set(re.findall(r"`((?:docs|tool|skills|packages|apps|hub|e2e)/[\w./-]*)`", text(doc))):
            if not (ROOT / path).exists():
                problems.append(f"{doc} names {path}, which doesn't exist")
    roadmap = text("ROADMAP.md")
    for name, _, ids in PACKAGE.findall(roadmap):
        problems += [f"ROADMAP.md: {name} lists {i}, which has no section" for i in ids.split(", ") if "not in ROADMAP" in item(roadmap, i)]
    print("\n".join(problems) or "context docs: ok")
    return 1 if problems else 0


def main() -> int:
    args = sys.argv[1:]
    if args == ["--check"]:
        return check()
    roadmap = text("ROADMAP.md")
    if len(args) == 2 and args[0] == "--item":
        show(roadmap, args[1])
        return 0
    if args:
        print(__doc__)
        return 0 if args[0] in ("-h", "--help") else 2
    print(text("PROGRESS.md").split("## In progress", 1)[1].join(["## In progress", ""]).strip())
    print("\n## Repo\n")
    print(run("git", "status", "--short", "--branch"))
    print("CI:", run("gh", "run", "list", "--workflow", "build.yml", "--branch", "main", "-L", "1",
                     "--json", "status,conclusion,displayTitle,databaseId",
                     "-q", r'.[] | "\(.status) \(.conclusion) \(.databaseId) \(.displayTitle)"'))
    inbox = ROOT / "THOUGHTS.md"
    if inbox.exists() and inbox.read_text(encoding="utf-8").strip():
        print("THOUGHTS.md has new lines from the owner: sort them first")
    first = PACKAGE.search(roadmap)
    print("\n# Next up\n")
    if first:
        show(roadmap, first[1])
    else:
        print("No package is queued: ask the owner.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
