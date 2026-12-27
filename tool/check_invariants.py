#!/usr/bin/env python3
"""CI-20: unambiguous AGENTS.md golden-rule checks.

Checks things that are easy to verify mechanically and cheap to keep clean:
  * rule 12: no `package:flutter/material.dart` imports in app/package libs;
  * rule 6: no `DateTime.now()` in feature UI code (use providers/AppClock);
  * rule 2: no direct synced-table writes in app features (use DataWriter/Mutator);
  * rule 8: no banned T1 drawing widgets in app lib.
Allowlists are explicit and live here so exceptions are reviewed.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

# Core clock/sync/telemetry files are allowed to read the real wall clock.
CLOCK_ALLOWED = {
    "apps/dearth_app/lib/core/env.dart",
    "apps/dearth_app/lib/core/sync/sync_client.dart",
    "apps/dearth_app/lib/core/providers.dart",
    "apps/dearth_app/lib/core/pictures/picture_store.dart",
    "apps/dearth_app/lib/app/display_state.dart",
    "apps/dearth_app/lib/app/app.dart",
}

BANNED_DRAWING = re.compile(r"\b(BackdropFilter|ShaderMask|ImageFilter\.blur|SnapshotWidget|InkSparkle)\b|Image\.network\(")
DIRECT_WRITE = re.compile(r"(\.into\(\s*db\.|db\.(update|delete)\s*\()")


def files(glob: str) -> list[pathlib.Path]:
    return [p for p in ROOT.glob(glob) if p.is_file() and "/.dart_tool/" not in p.as_posix()]


def main() -> int:
    problems: list[str] = []
    for path in files("apps/dearth_app/lib/**/*.dart") + files("packages/*/lib/**/*.dart"):
        rel = path.relative_to(ROOT).as_posix()
        text = path.read_text(encoding="utf-8")
        for i, line in enumerate(text.splitlines(), 1):
            stripped = line.strip()
            if stripped.startswith("//"):
                continue
            if "package:flutter/material.dart" in line:
                problems.append(f"{rel}:{i}: import material from package:material_ui/material_ui.dart (rule 12)")
            if rel.startswith("apps/dearth_app/lib/features/"):
                if "DateTime.now(" in line:
                    problems.append(f"{rel}:{i}: DateTime.now() in a feature; use AppClock/HouseholdTime (rule 6)")
                if DIRECT_WRITE.search(line):
                    problems.append(f"{rel}:{i}: direct synced-table write; use DataWriter/Mutator (rule 2)")
            if rel.startswith("apps/dearth_app/lib/") and BANNED_DRAWING.search(line):
                problems.append(f"{rel}:{i}: banned T1 drawing pattern (rule 8)")
    for rel in sorted(CLOCK_ALLOWED):
        if not (ROOT / rel).exists():
            problems.append(f"allowlist names {rel}, which does not exist")
    if problems:
        print("\n".join(problems), file=sys.stderr)
        return 1
    print("invariants: ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
