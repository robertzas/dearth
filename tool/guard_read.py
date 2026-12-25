#!/usr/bin/env python3
"""Claude Code hook (.claude/settings.json): refuses to read a long text file whole.

A 2,000-line file costs about 30,000 tokens and stays in every later request. Reads
with an offset or a limit, short files, pictures and PDFs pass. Anything unexpected
passes too: the hook must never stand in the way of the work.
"""
import json
import pathlib
import sys

MAX_LINES = 600

try:
    args = json.load(sys.stdin)["tool_input"]
    path = pathlib.Path(args["file_path"])
    ranged = args.get("offset") is not None or args.get("limit") is not None
    data = b"" if ranged or path.suffix.lower() == ".pdf" else path.read_bytes()
except (ValueError, KeyError, TypeError, OSError):
    raise SystemExit(0)

lines = 0 if b"\0" in data[:4096] else data.count(b"\n")
if lines > MAX_LINES:
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": f"{path.name} has {lines:,} lines: find the part with codedict or grep -n, then read it with offset and limit.",
    }}))
