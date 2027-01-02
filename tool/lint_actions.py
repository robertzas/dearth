#!/usr/bin/env python3
"""Lint GitHub composite action metadata with actionlint.

actionlint only accepts workflow files, so this wraps each composite action's
`runs.steps` in a minimal workflow (with workflow_dispatch inputs for every
action input so `${{ inputs.* }}` expressions resolve) and runs actionlint on
it. That checks the action's expressions, step syntax and embedded run scripts
(through actionlint's ShellCheck integration) without a new dependency.

    tool/lint_actions.py .github/actions/*/action.yml
"""
from __future__ import annotations

import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

INPUT_KEY = re.compile(r"^  ([A-Za-z0-9_-]+):\s*$")


def synthetic_workflow(path: pathlib.Path) -> tuple[str | None, str | None]:
    lines = path.read_text(encoding="utf-8").splitlines()
    inputs: list[str] = []
    in_inputs = False
    for line in lines:
        if line == "inputs:":
            in_inputs = True
            continue
        if in_inputs:
            if line and not line.startswith(" "):
                in_inputs = False
            else:
                match = INPUT_KEY.match(line)
                if match:
                    inputs.append(match.group(1))
    steps_index = next((i for i, line in enumerate(lines) if line == "  steps:"), None)
    if steps_index is None:
        return None, "missing runs.steps"
    body: list[str] = []
    for line in lines[steps_index + 1 :]:
        if line.strip() and not line.startswith("    "):
            break
        body.append("  " + line if line else line)
    if not any(line.strip().startswith("- ") for line in body):
        return None, "empty runs.steps"
    out = ["name: lint-composite-action", "on:"]
    if inputs:
        out += ["  workflow_dispatch:", "    inputs:"]
        for name in inputs:
            out += [
                f"      {name}:",
                "        description: action input",
                "        required: false",
                "        type: string",
            ]
    else:
        out += ["  workflow_dispatch:"]
    out += ["jobs:", "  lint:", "    runs-on: ubuntu-latest", "    steps:", *body]
    return "\n".join(out) + "\n", None


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(f"usage: {pathlib.Path(argv[0]).name} ACTION.yml...", file=sys.stderr)
        return 2
    actionlint = shutil.which("actionlint") or "actionlint"
    files = [pathlib.Path(arg) for arg in argv[1:]]
    failed = False
    with tempfile.TemporaryDirectory(prefix="dearth-lint-actions-") as tmp:
        wrapped: list[tuple[pathlib.Path, pathlib.Path]] = []
        for path in files:
            workflow, error = synthetic_workflow(path)
            if error:
                print(f"{path}: {error}", file=sys.stderr)
                failed = True
                continue
            synthetic = pathlib.Path(tmp) / f"{path.parent.name}.yml"
            synthetic.write_text(workflow, encoding="utf-8")
            wrapped.append((path, synthetic))
        if wrapped:
            result = subprocess.run(
                [actionlint, *[str(synthetic) for _, synthetic in wrapped]],
                text=True,
            )
            if result.returncode != 0:
                for path, synthetic in wrapped:
                    print(f"  {synthetic} is derived from {path}", file=sys.stderr)
                failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
