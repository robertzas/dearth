#!/usr/bin/env python3
"""CI-20: unambiguous AGENTS.md golden-rule checks.

Checks things that are easy to verify mechanically and cheap to keep clean:
  * rule 12: no `package:flutter/material.dart` imports in app/package libs;
  * rule 6: no `DateTime.now()` outside the reviewed wall-clock files
    (AppClock/HouseholdTime in features and shared UI);
  * rule 2: no direct synced-table writes in app code (use DataWriter/Mutator);
  * rule 8: no banned T1 drawing/layout widgets (including raw Ticker,
    shrinkWrap and large Opacity/AnimatedOpacity) in app or dearth_ui lib.
Allowlists are explicit, scoped and checked for staleness so exceptions are
reviewed. Comments and string literals are stripped (including nested Dart
block comments) before matching so text can't produce false positives.

    python3 tool/check_invariants.py
    python3 tool/check_invariants.py --self-test
"""
from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

# Reviewed wall-clock readers (the app's real wall clock lives in these).
CLOCK_ALLOWED = {
    "apps/dearth_app/lib/core/env.dart": "AppClock wraps the real clock",
    "apps/dearth_app/lib/core/sync/sync_client.dart": "sync liveness/reconnect timestamps",
    "apps/dearth_app/lib/core/providers.dart": "mutator outbox stamping",
    "apps/dearth_app/lib/core/pictures/picture_store.dart": "picture cache age",
    "apps/dearth_app/lib/core/solo/solo_backup.dart": "backup filename/timestamp default",
    "apps/dearth_app/lib/app/display_state.dart": "idle clock sampling",
    "apps/dearth_app/lib/app/app.dart": "uptime telemetry",
    "packages/dearth_ui/lib/src/widgets/overlays.dart": "PIN pad lockout countdown deadline",
}

# Files with deliberate direct DB maintenance outside DataWriter/Mutator.
WRITE_ALLOWED = {
    "apps/dearth_app/lib/core/sync/sync_client.dart": "sync engine applies snapshots/ops/cursors transactionally",
    "apps/dearth_app/lib/core/session.dart": "local kv/session reset and wipe",
    "apps/dearth_app/lib/core/providers.dart": "outbox insert maintenance",
    "apps/dearth_app/lib/app/grown_up.dart": "atomic local grown-up policy kv writes (kv_entries, not synced)",
}

# Audited small-leaf Opacity exceptions; each token is the exact constructor
# form allowed in that file (the rest is still checked).
OPACITY_ALLOWED = {
    "apps/dearth_app/lib/features/meals/recipe_sheet.dart": {"Opacity("},
    "apps/dearth_app/lib/features/meals/recipe_card.dart": {"Opacity("},
    "apps/dearth_app/lib/features/toybox/toybox_screen.dart": {"Opacity("},
    "apps/dearth_app/lib/features/toybox/games/biglittle.dart": {"AnimatedOpacity("},
    "packages/dearth_ui/lib/src/widgets/controls.dart": {"Opacity("},
}

# The DElevation tokens are the one audited place that computes a blurred
# shadow's radius; feature code must gate any blur behind t.elevation.blur.
BLUR_ALLOWED = {
    "packages/dearth_ui/lib/src/tokens/metrics.dart": {
        "blurRadius: blur ? 8 * scale : 0",
        "blurRadius: blur ? 24 * scale : 0",
    },
}

MATERIAL = re.compile(r"^[ \t]*(?:import|export)\s+['\"]package:flutter/material\.dart['\"]", re.M)
DATETIME_NOW = re.compile(r"\bDateTime\s*\.\s*now\s*\(")
OPACITY = re.compile(r"(?<![A-Za-z0-9_])(AnimatedOpacity|Opacity)\s*\(")
BLUR = re.compile(r"\bblurRadius\s*:")
BLUR_LITERAL = re.compile(r"^\s*([+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?)\b")
BLUR_GATE = re.compile(r"^\s*t\.elevation\.blur(?![A-Za-z0-9_])")

# Rule 8: no dynamic blur/shader/intrinsic/shrink-wrap/raw Ticker patterns.
BANNED_DRAWING = [
    (re.compile(r"\b(?:BackdropFilter|ShaderMask|ImageFilter\s*\.\s*blur|SnapshotWidget|InkSparkle)\b"), "banned T1 drawing pattern"),
    (re.compile(r"\bImage\s*\.\s*network\s*\("), "Image.network: pictures go through hubPicturesProvider"),
    (re.compile(r"\b(?:IntrinsicHeight|IntrinsicWidth)\b"), "intrinsic layout pass"),
    (re.compile(r"\bshrinkWrap\s*:\s*true\b"), "shrink-wrapped scrollable"),
    (re.compile(r"(?<![A-Za-z0-9_])Ticker\s*\("), "raw Ticker; use AmbientTicker"),
]

# Rule 2: direct database writes/raw SQL/batch/transaction on a DB handle.
_DB = r"(?:[A-Za-z_][A-Za-z0-9_]*(?:[Dd][Bb])|db|database)"
DIRECT_WRITES = [
    (re.compile(rf"\b{_DB}\s*\.\s*(?:update|delete|insert|insertAll|insertOne|insertOnConflictUpdate|replace|write|batch|transaction|customStatement|customInsert|customUpdate)\s*\("), "direct synced-table write; use DataWriter/Mutator"),
    (re.compile(r"\.\s*into\s*\("), "direct database insert/update (.into); use DataWriter/Mutator"),
    (re.compile(r"\.\s*(?:customStatement|customInsert|customUpdate)\s*\("), "raw SQL write; use DataWriter/Mutator"),
]


def strip_dart_noise(source: str, *, strip_strings: bool = True) -> str:
    """Blank Dart comments (and optionally strings), preserving newlines/length."""
    out: list[str] = []
    i = 0
    n = len(source)
    while i < n:
        c = source[i]
        if c == "/" and i + 1 < n and source[i + 1] == "/":
            while i < n and source[i] != "\n":
                out.append(" ")
                i += 1
            continue
        if c == "/" and i + 1 < n and source[i + 1] == "*":
            depth = 1
            out.extend("  ")
            i += 2
            while i < n and depth > 0:
                if source[i] == "/" and i + 1 < n and source[i + 1] == "*":
                    depth += 1
                    out.extend("  ")
                    i += 2
                elif source[i] == "*" and i + 1 < n and source[i + 1] == "/":
                    depth -= 1
                    out.extend("  ")
                    i += 2
                elif source[i] == "\n":
                    out.append("\n")
                    i += 1
                else:
                    out.append(" ")
                    i += 1
            continue
        if c in ("'", '"'):
            quote = c
            triple = source.startswith(c * 3, i)
            raw = i > 0 and source[i - 1] in "rR" and (i < 2 or not (source[i - 2].isalnum() or source[i - 2] == "_"))
            delim = c * 3 if triple else c
            if strip_strings:
                out.extend(" " * len(delim))
            else:
                out.extend(delim)
            i += len(delim)
            while i < n:
                if triple:
                    if source.startswith(delim, i):
                        if strip_strings:
                            out.extend("   ")
                        else:
                            out.extend(delim)
                        i += 3
                        break
                elif source[i] == quote:
                    out.append(" " if strip_strings else quote)
                    i += 1
                    break
                if not raw and source[i] == "\\" and i + 1 < n:
                    if strip_strings:
                        out.append(" ")
                        i += 1
                        out.append("\n" if source[i] == "\n" else " ")
                    else:
                        out.append(source[i])
                        i += 1
                        out.append(source[i])
                    i += 1
                    continue
                out.append((" " if strip_strings else source[i]) if source[i] != "\n" else "\n")
                i += 1
            continue
        out.append(c)
        i += 1
    return "".join(out)


def files(glob: str) -> list[pathlib.Path]:
    return sorted(p for p in ROOT.glob(glob) if p.is_file() and "/.dart_tool/" not in p.as_posix())


def line_of(code: str, offset: int) -> int:
    return code.count("\n", 0, offset) + 1


def check_source(rel: str, source: str, *, check_allowlists: bool = True) -> list[str]:
    code = strip_dart_noise(source)
    comment_free = strip_dart_noise(source, strip_strings=False)
    problems: list[str] = []
    in_app = rel.startswith("apps/dearth_app/lib/")
    in_ui = rel.startswith("packages/dearth_ui/lib/")
    for match in MATERIAL.finditer(comment_free):
        ln = line_of(comment_free, match.start())
        problems.append(f"{rel}:{ln}: import material from package:material_ui/material_ui.dart (rule 12)")
    if (in_app or in_ui) and rel not in CLOCK_ALLOWED:
        seen: set[int] = set()
        for match in DATETIME_NOW.finditer(code):
            ln = line_of(code, match.start())
            if ln in seen:
                continue
            seen.add(ln)
            problems.append(f"{rel}:{ln}: DateTime.now() outside an allowlisted wall-clock file; use AppClock/HouseholdTime (rule 6)")
    if in_app or in_ui:
        for pattern, why in BANNED_DRAWING:
            seen_drawing: set[int] = set()
            for match in pattern.finditer(code):
                ln = line_of(code, match.start())
                if ln in seen_drawing:
                    continue
                seen_drawing.add(ln)
                problems.append(f"{rel}:{ln}: {why} (rule 8)")
        seen_blur: set[int] = set()
        for match in BLUR.finditer(code):
            ln = line_of(code, match.start())
            line_start = code.rfind("\n", 0, match.start()) + 1
            line_end = code.find("\n", match.end())
            snippet = code[line_start : len(code) if line_end < 0 else line_end]
            # A blur gated by the tier token on the same line is intended;
            # numeric zero literals are a no-op without a blur pass.
            if "t.elevation.blur" in snippet:
                continue
            rest = code[match.end() :]
            literal = BLUR_LITERAL.match(rest)
            if literal is not None:
                try:
                    if float(literal.group(1)) == 0.0:
                        continue
                except ValueError:
                    pass
            elif BLUR_GATE.match(rest):
                continue
            allowed = BLUR_ALLOWED.get(rel, set())
            compact_snippet = re.sub(r"\s+", "", snippet)
            if any(tok in snippet or re.sub(r"\s+", "", tok) in compact_snippet for tok in allowed):
                continue
            if ln in seen_blur:
                continue
            seen_blur.add(ln)
            problems.append(f"{rel}:{ln}: blurRadius banned unless gated by t.elevation.blur (rule 8)")
        seen_opacity: set[tuple[int, str]] = set()
        for match in OPACITY.finditer(code):
            token = match.group(1) + "("
            if token in OPACITY_ALLOWED.get(rel, set()):
                continue
            ln = line_of(code, match.start())
            key = (ln, token)
            if key in seen_opacity:
                continue
            seen_opacity.add(key)
            problems.append(f"{rel}:{ln}: {token[:-1]} banned on T1; use a token/leaf exception or allowlist it (rule 8)")
    if in_app and rel not in WRITE_ALLOWED:
        seen_writes: set[tuple[int, str]] = set()
        for pattern, why in DIRECT_WRITES:
            for match in pattern.finditer(code):
                ln = line_of(code, match.start())
                key = (ln, why)
                if key in seen_writes:
                    continue
                seen_writes.add(key)
                problems.append(f"{rel}:{ln}: {why} (rule 2)")
    if check_allowlists:
        for rel_path in sorted(CLOCK_ALLOWED):
            path = ROOT / rel_path
            if not path.is_file():
                problems.append(f"CLOCK_ALLOWED names {rel_path}, which does not exist")
            elif not DATETIME_NOW.search(strip_dart_noise(path.read_text(encoding="utf-8"))):
                problems.append(f"CLOCK_ALLOWED names {rel_path}, which no longer uses DateTime.now(); remove the stale entry")
        for rel_path in sorted(WRITE_ALLOWED):
            path = ROOT / rel_path
            if not path.is_file():
                problems.append(f"WRITE_ALLOWED names {rel_path}, which does not exist")
            else:
                body = strip_dart_noise(path.read_text(encoding="utf-8"))
                if not any(p.search(body) for p, _ in DIRECT_WRITES):
                    problems.append(f"WRITE_ALLOWED names {rel_path}, which no longer writes directly; remove the stale entry")
        for rel_path, tokens in sorted(OPACITY_ALLOWED.items()):
            path = ROOT / rel_path
            if not path.is_file():
                problems.append(f"OPACITY_ALLOWED names {rel_path}, which does not exist")
                continue
            body = strip_dart_noise(path.read_text(encoding="utf-8"))
            found = {m.group(1) + "(" for m in OPACITY.finditer(body)}
            for token in sorted(tokens):
                if token not in found:
                    problems.append(f"OPACITY_ALLOWED allows {token} in {rel_path}, which no longer uses it; remove the stale entry")
        for rel_path, tokens in sorted(BLUR_ALLOWED.items()):
            path = ROOT / rel_path
            if not path.is_file():
                problems.append(f"BLUR_ALLOWED names {rel_path}, which does not exist")
                continue
            body = strip_dart_noise(path.read_text(encoding="utf-8"))
            compact_body = re.sub(r"\s+", "", body)
            for token in sorted(tokens):
                if token not in body and re.sub(r"\s+", "", token) not in compact_body:
                    problems.append(f"BLUR_ALLOWED allows {token} in {rel_path}, which no longer uses it; remove the stale entry")
    return problems


def main(argv: list[str]) -> int:
    if argv == ["--self-test"]:
        return self_test()
    if argv:
        print(f"usage: {pathlib.Path(argv[0]).name} [--self-test]", file=sys.stderr)
        return 2
    problems: list[str] = []
    scanned = set(files("apps/dearth_app/lib/**/*.dart") + files("packages/*/lib/**/*.dart"))
    for path in sorted(scanned):
        rel = path.relative_to(ROOT).as_posix()
        problems.extend(check_source(rel, path.read_text(encoding="utf-8"), check_allowlists=False))
    # Validate allowlists once against the real tree.
    problems.extend(check_source("apps/dearth_app/lib/__allowlist_check__.dart", "", check_allowlists=True))
    if problems:
        print("\n".join(problems), file=sys.stderr)
        return 1
    print("invariants: ok")
    return 0


def self_test() -> int:
    cases: list[tuple[str, str, bool, str]] = [
        ("apps/dearth_app/lib/features/x.dart", "import 'package:flutter/material.dart';", True, "material import"),
        ("apps/dearth_app/lib/features/x.dart", "// package:flutter/material.dart\n/* package:flutter/material.dart */", False, "material in comment"),
        ("apps/dearth_app/lib/features/x.dart", "final s = 'package:flutter/material.dart';", False, "material in string"),
        ("apps/dearth_app/lib/features/x.dart", "final now = DateTime.now();", True, "clock in feature"),
        ("apps/dearth_app/lib/features/x.dart", "final now = DateTime\n  .now();", True, "multiline clock in feature"),
        ("apps/dearth_app/lib/features/x.dart", "// DateTime.now()\nfinal s = 'DateTime.now()';", False, "clock in comment/string"),
        ("apps/dearth_app/lib/core/env.dart", "final now = DateTime.now();", False, "clock allowlisted"),
        ("apps/dearth_app/lib/features/x.dart", "db.update(db.foo).write(x);", True, "db.update"),
        ("apps/dearth_app/lib/features/x.dart", "database\n  .delete(table)\n  .go();", True, "multiline database.delete"),
        ("apps/dearth_app/lib/features/x.dart", "dearthDb.transaction(() async {});", True, "dearthDb.transaction"),
        ("apps/dearth_app/lib/features/x.dart", "b.customStatement('DELETE FROM x');", True, "batch customStatement"),
        ("apps/dearth_app/lib/features/x.dart", "db\n  .into(db.foo)\n  .insert(row);", True, "multiline .into"),
        ("apps/dearth_app/lib/features/x.dart", "db.customSelect('SELECT 1').get();", False, "raw read"),
        ("apps/dearth_app/lib/features/x.dart", "// db.update(db.foo)\nfinal s = 'db.delete(x)';", False, "write in comment/string"),
        ("apps/dearth_app/lib/core/sync/sync_client.dart", "db.delete(db.outbox).go();", False, "write allowlisted"),
        ("packages/dearth_ui/lib/src/widgets/controls.dart", "Opacity(opacity: .5, child: x)", False, "opacity allowlisted"),
        ("apps/dearth_app/lib/features/meals/recipe_sheet.dart", "Opacity(opacity: .5, child: x)", False, "opacity allowlisted app"),
        ("apps/dearth_app/lib/features/meals/recipe_sheet.dart", "AnimatedOpacity(opacity: a, duration: d, child: x)", True, "animated opacity not allowlisted"),
        ("apps/dearth_app/lib/features/x.dart", "Opacity(opacity: .5, child: x)", True, "opacity banned"),
        ("apps/dearth_app/lib/features/x.dart", "Opacity\n  (opacity: .5, child: x)", True, "multiline opacity banned"),
        ("apps/dearth_app/lib/features/x.dart", "AnimatedOpacity(opacity: a, duration: d, child: x)", True, "animated opacity banned"),
        ("apps/dearth_app/lib/features/x.dart", "AnimatedOpacity\n  (opacity: a, duration: d, child: x)", True, "multiline animated opacity banned"),
        ("packages/dearth_ui/lib/src/widgets/controls.dart", "Opacity\n  (opacity: .5, child: x)", False, "multiline opacity allowlisted"),
        ("apps/dearth_app/lib/features/x.dart", "/* Opacity(opacity: 0) */", False, "opacity in block comment"),
        ("apps/dearth_app/lib/features/x.dart", "/* outer /* nested */ BackdropFilter(filter: f) */", False, "nested block comment"),
        ("apps/dearth_app/lib/features/x.dart", "final s = '''\nImage.network(url)\n''';", False, "multiline string"),
        ("packages/dearth_ui/lib/src/widgets/x.dart", "Opacity(opacity: .5, child: x)", True, "opacity banned in ui"),
        ("packages/dearth_ui/lib/src/widgets/x.dart", "Ticker(tick);", True, "raw ticker in ui"),
        ("apps/dearth_app/lib/features/x.dart", "AmbientTicker(this, tick);", False, "ambient ticker allowed"),
        ("apps/dearth_app/lib/features/x.dart", "Ticker(tick);", True, "raw ticker"),
        ("apps/dearth_app/lib/features/x.dart", "ListView(shrinkWrap: true)", True, "shrinkWrap"),
        ("apps/dearth_app/lib/features/x.dart", "ListView(shrinkWrap:\n  true)", True, "multiline shrinkWrap"),
        ("apps/dearth_app/lib/features/x.dart", "Image.network(url)", True, "Image.network"),
        ("apps/dearth_app/lib/features/x.dart", "Image\n  .network(url)", True, "multiline Image.network"),
        ("apps/dearth_app/lib/features/x.dart", "ImageFilter.blur(sigmaX: 1)", True, "ImageFilter.blur"),
        ("apps/dearth_app/lib/features/x.dart", "ImageFilter\n  .blur(sigmaX: 1)", True, "multiline ImageFilter.blur"),
        ("apps/dearth_app/lib/features/x.dart", "BoxShadow(blurRadius: 12)", True, "blurRadius nonzero"),
        ("apps/dearth_app/lib/features/x.dart", "BoxShadow(blurRadius: 0.5)", True, "blurRadius decimal"),
        ("apps/dearth_app/lib/features/x.dart", "BoxShadow(blurRadius: 0.8)", True, "blurRadius decimal 0.8"),
        ("apps/dearth_app/lib/features/x.dart", "BoxShadow(blurRadius: radius)", True, "blurRadius variable"),
        ("apps/dearth_app/lib/features/x.dart", "BoxShadow(blurRadius: kBlur)", True, "blurRadius constant"),
        ("apps/dearth_app/lib/features/x.dart", "BoxShadow(blurRadius: 0)", False, "blurRadius zero"),
        ("apps/dearth_app/lib/features/x.dart", "BoxShadow(blurRadius: 0.0)", False, "blurRadius zero double"),
        ("apps/dearth_app/lib/features/x.dart", "if (t.elevation.blur) Shadow(blurRadius: 12) else Shadow()", False, "blurRadius gated"),
        ("apps/dearth_app/lib/features/x.dart", "BoxShadow(blurRadius: t.elevation.blur)", False, "blurRadius token"),
        ("packages/dearth_ui/lib/src/tokens/metrics.dart", "BoxShadow(blurRadius: blur ? 8 * scale : 0)", False, "blurRadius token allowlist"),
        ("packages/dearth_ui/lib/src/tokens/metrics.dart", "BoxShadow(blurRadius: 0.5)", True, "blurRadius allowlist scoped"),
        ("apps/dearth_app/lib/features/x.dart", "IntrinsicHeight(child: x)", True, "IntrinsicHeight"),
        ("apps/dearth_app/lib/features/x.dart", "BackdropFilter(filter: f)", True, "BackdropFilter"),
        ("apps/dearth_app/lib/features/x.dart", "Ticker\n  (tick);", True, "multiline raw ticker"),
        ("apps/dearth_app/lib/features/x.dart", "final s = r'Opacity(opacity: 0)';", False, "raw string"),
    ]
    failures: list[str] = []
    for rel, source, should_fail, name in cases:
        got = bool(check_source(rel, source, check_allowlists=False))
        if got != should_fail:
            failures.append(f"{name}: expected {'violation' if should_fail else 'clean'}, got {check_source(rel, source, check_allowlists=False)}")
    if failures:
        print("invariants self-test failed:\n" + "\n".join(failures), file=sys.stderr)
        return 1
    for rel, source, prefix in [
        ("apps/dearth_app/lib/features/x.dart", "final a = 1;\nOpacity\n  (opacity: .5, child: x);", "apps/dearth_app/lib/features/x.dart:2:"),
        ("apps/dearth_app/lib/features/x.dart", "final a = 1;\nfinal now = DateTime\n  .now();", "apps/dearth_app/lib/features/x.dart:2:"),
    ]:
        got = check_source(rel, source, check_allowlists=False)
        if not any(p.startswith(prefix) for p in got):
            failures.append(f"multiline line number: expected a problem at line 2, got {got}")
    if failures:
        print("invariants self-test failed:\n" + "\n".join(failures), file=sys.stderr)
        return 1
    print(f"invariants self-test: ok ({len(cases)} cases)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
