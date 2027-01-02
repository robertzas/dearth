#!/usr/bin/env python3
"""CI-20: unambiguous AGENTS.md golden-rule checks.

Checks things that are easy to verify mechanically and cheap to keep clean:
  * rule 12: no `package:flutter/material.dart` imports in app/package libs;
  * rule 6: no `DateTime.now()` outside the reviewed wall-clock files
    (AppClock/HouseholdTime in features and shared UI);
  * rule 2: no direct synced-table writes in app code (use DataWriter/Mutator);
  * rule 8: no banned T1 drawing/layout widgets (including raw Ticker,
    shrinkWrap, MaskFilter.blur, eager per-item animation widgets, rounded
    ClipRRect over scrolling content and Opacity/AnimatedOpacity, plus
    Timer.periodic unless its duration is proven >=1 s) in app or
    dearth_ui lib.
Allowlists are explicit, scoped and checked for staleness so exceptions are
reviewed. Comments and string literals are stripped (including nested Dart
block comments) before matching so text can't produce false positives.

    python3 tool/check_invariants.py
    python3 tool/check_invariants.py --self-test
"""
from __future__ import annotations

import json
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
}

# Audited small-leaf Opacity exceptions: each token maps to the exact number
# of audited calls allowed in that file. A second call of the same token in
# that file is still checked; raising a count needs a fresh audit.
OPACITY_ALLOWED = {
    "apps/dearth_app/lib/features/meals/recipe_sheet.dart": {"Opacity(": 1},
    "apps/dearth_app/lib/features/meals/recipe_card.dart": {"Opacity(": 1},
    "apps/dearth_app/lib/features/toybox/toybox_screen.dart": {"Opacity(": 1},
    "packages/dearth_ui/lib/src/widgets/controls.dart": {"Opacity(": 1},
}

# The DElevation tokens are the one audited place that computes a blurred
# shadow's radius; feature code must gate any blur behind t.elevation.blur.
BLUR_ALLOWED = {
    "packages/dearth_ui/lib/src/tokens/metrics.dart": {
        "blur ? 8 * scale : 0",
        "blur ? 24 * scale : 0",
    },
}

# Audited sub-second Timer.periodic uses (active transitions/gameplay beats).
TIMER_ALLOWED = {
    "apps/dearth_app/lib/features/calendar/views/time_grid.dart": {"Timer.periodic(const Duration(milliseconds: 16)"},
    "apps/dearth_app/lib/app/frame.dart": {"Timer.periodic(_step"},
    "apps/dearth_app/lib/features/toybox/games/sequencer.dart": {"Timer.periodic(const Duration(milliseconds: kSeqStepMs)"},
    "apps/dearth_app/lib/features/toybox/games/freeze.dart": {"Timer.periodic(Duration(milliseconds: turn.tune.stepMs)"},
}


def _load_eager_allowed() -> dict[str, set[str]]:
    path = ROOT / "tool" / "eager_guard_allow.json"
    if not path.is_file():
        return {}
    raw = json.loads(path.read_text(encoding="utf-8"))
    return {k: set(v) for k, v in raw.items()}


# Audited eager animation widgets (Toybox gameplay + transient entrance
# banners), shared with performance_rules_test.dart.
EAGER_ALLOWED = _load_eager_allowed()


def allow_key(rel: str) -> str:
    return rel[len("apps/dearth_app/") :] if rel.startswith("apps/dearth_app/") else rel


def allow_path(key: str) -> pathlib.Path:
    return ROOT / "apps/dearth_app" / key if key.startswith("lib/") else ROOT / key


MATERIAL = re.compile(r"^[ \t]*(?:import|export)\s+['\"]package:flutter/material\.dart['\"]", re.M)
DATETIME_NOW = re.compile(r"\bDateTime\s*\.\s*now\b")
OPACITY = re.compile(r"(?<![A-Za-z0-9_])(AnimatedOpacity|Opacity)\s*\(")
BLUR = re.compile(r"\bblurRadius\s*:")
BLUR_NUMBER = re.compile(r"^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$")
IF_GATE = re.compile(r"\bif\s*\(")
BLUR_TOKEN = "t.elevation.blur"
CLIP_RRECT = re.compile(r"(?<![A-Za-z0-9_])ClipRRect\s*\(")
SCROLLABLE_WIDGET = re.compile(
    r"(?<![A-Za-z0-9_])(?:SingleChildScrollView|ListView|GridView|CustomScrollView|NestedScrollView|PageView|ReorderableListView|Scrollable)\s*(?:\.[A-Za-z_][A-Za-z0-9_]*\s*)?\("
)
EAGER = re.compile(
    r"(?<![A-Za-z0-9_])(?:AnimatedContainer|AnimatedPositioned|AnimatedScale|AnimatedRotation|TweenAnimationBuilder)\s*(?:<[^;{}()]*>)?\s*\("
)
TIMER_PERIODIC = re.compile(r"(?<![A-Za-z0-9_])Timer\s*\.\s*periodic\s*\(")
CONST_DECL = re.compile(r"\bconst\s+(?:(?:Duration|int)\s+)?([A-Za-z_]\w*)\s*=\s*([^;]+);")

# Rule 8: no dynamic blur/shader/intrinsic/shrink-wrap/raw Ticker patterns.
BANNED_DRAWING = [
    (re.compile(r"\b(?:BackdropFilter|ShaderMask|ImageFilter\s*\.\s*blur|SnapshotWidget|InkSparkle)\b"), "banned T1 drawing pattern"),
    (re.compile(r"\bImage\s*\.\s*network\s*\("), "Image.network: pictures go through hubPicturesProvider"),
    (re.compile(r"\b(?:IntrinsicHeight|IntrinsicWidth)\b"), "intrinsic layout pass"),
    (re.compile(r"\bshrinkWrap\s*:\s*true\b"), "shrink-wrapped scrollable"),
    (re.compile(r"(?<![A-Za-z0-9_])Ticker\s*\("), "raw Ticker; use AmbientTicker"),
    (re.compile(r"\bMaskFilter\s*\.\s*blur\b"), "MaskFilter.blur is a runtime blur on T1"),
]

# Rule 2: direct database writes/raw SQL/batch/transaction on a DB handle.
_DB = r"(?:[A-Za-z_][A-Za-z0-9_]*(?:[Dd][Bb]|[Dd]atabase)|db|database)"
DIRECT_WRITES = [
    (re.compile(rf"\b{_DB}\s*\.\s*(?:update|delete|insert|insertAll|insertOne|insertOnConflictUpdate|replace|write|batch|transaction|customStatement|customInsert|customUpdate)\s*\("), "direct synced-table write; use DataWriter/Mutator"),
    (re.compile(r"\.\s*into\s*\("), "direct database insert/update (.into); use DataWriter/Mutator"),
    (re.compile(r"\.\s*(?:customStatement|customInsert|customUpdate)\s*\("), "raw SQL write; use DataWriter/Mutator"),
]


def strip_dart_noise(source: str, *, strip_strings: bool = True) -> str:
    """Blank Dart comments (and optionally strings), preserving newlines/length.

    Non-raw string interpolations (`${...}`) contain Dart code, so their
    contents are lexed recursively instead of being blanked with the literal.
    """
    out: list[str] = []
    n = len(source)

    def blank(ch: str) -> None:
        out.append("\n" if ch == "\n" else " ")

    def ident_char(ch: str) -> bool:
        return ch.isalnum() or ch in "_$"

    def lex_string(start: int) -> int:
        quote = source[start]
        triple = source.startswith(quote * 3, start)
        raw = start > 0 and source[start - 1] in "rR" and (start < 2 or not ident_char(source[start - 2]))
        delim = quote * 3 if triple else quote
        i = start
        if not strip_strings:
            out.extend(delim)
            i += len(delim)
            while i < n:
                if triple:
                    if source.startswith(delim, i):
                        out.extend(delim)
                        return i + 3
                elif source[i] == quote:
                    out.append(quote)
                    return i + 1
                if not raw and source[i] == "\\" and i + 1 < n:
                    out.append(source[i])
                    out.append(source[i + 1])
                    i += 2
                    continue
                out.append(source[i])
                i += 1
            return i
        out.extend(" " * len(delim))
        i += len(delim)
        while i < n:
            if triple:
                if source.startswith(delim, i):
                    out.extend("   ")
                    return i + 3
            elif source[i] == quote:
                out.append(" ")
                return i + 1
            if not raw and source[i] == "\\" and i + 1 < n:
                blank(source[i])
                blank(source[i + 1])
                i += 2
                continue
            if not raw and source[i] == "$" and i + 1 < n and source[i + 1] == "{":
                out.append("  ")
                i = lex_code(i + 2, stop_at_brace=True)
                continue
            blank(source[i])
            i += 1
        return i

    def lex_code(start: int, *, stop_at_brace: bool = False) -> int:
        i = start
        depth = 0
        while i < n:
            c = source[i]
            if stop_at_brace and c == "}":
                if depth == 0:
                    blank(c)
                    return i + 1
                depth -= 1
                out.append(c)
                i += 1
                continue
            if stop_at_brace and c == "{":
                depth += 1
                out.append(c)
                i += 1
                continue
            if c == "/" and i + 1 < n and source[i + 1] == "/":
                while i < n and source[i] != "\n":
                    blank(source[i])
                    i += 1
                continue
            if c == "/" and i + 1 < n and source[i + 1] == "*":
                comment_depth = 1
                out.extend("  ")
                i += 2
                while i < n and comment_depth > 0:
                    if source[i] == "/" and i + 1 < n and source[i + 1] == "*":
                        comment_depth += 1
                        out.extend("  ")
                        i += 2
                    elif source[i] == "*" and i + 1 < n and source[i + 1] == "/":
                        comment_depth -= 1
                        out.extend("  ")
                        i += 2
                    else:
                        blank(source[i])
                        i += 1
                continue
            if c in ("'", '"'):
                i = lex_string(i)
                continue
            out.append(c)
            i += 1
        return i

    lex_code(0)
    return "".join(out)


def files(glob: str) -> list[pathlib.Path]:
    return sorted(p for p in ROOT.glob(glob) if p.is_file() and "/.dart_tool/" not in p.as_posix())


def line_of(code: str, offset: int) -> int:
    return code.count("\n", 0, offset) + 1


def compact_ws(text: str) -> str:
    return re.sub(r"\s+", "", text)


def call_args(code: str, open_idx: int) -> str:
    """Source inside the parentheses of the call whose `(` is at open_idx."""
    depth = 0
    for i in range(open_idx, len(code)):
        c = code[i]
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
            if depth == 0:
                return code[open_idx + 1 : i]
    return code[open_idx + 1 :]


def split_top_level(text: str, sep: str) -> list[str]:
    out: list[str] = []
    depth = 0
    start = 0
    for i, c in enumerate(text):
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        elif depth == 0 and c == sep:
            out.append(text[start:i])
            start = i + 1
    out.append(text[start:])
    return out


def first_arg(args: str) -> str:
    return split_top_level(args, ",")[0].strip()


def const_values(code: str) -> dict[str, str]:
    return {m.group(1): m.group(2).strip() for m in CONST_DECL.finditer(code)}


def const_int(expr: str, consts: dict[str, str], seen: set[str] | None = None) -> int | None:
    seen = seen if seen is not None else set()
    t = expr.strip()
    if re.fullmatch(r"\d+", t):
        return int(t)
    if re.fullmatch(r"[A-Za-z_]\w*", t) and t in consts and t not in seen:
        seen.add(t)
        value = const_int(consts[t], consts, seen)
        seen.remove(t)
        return value
    return None


def duration_micros(expr: str, consts: dict[str, str], seen: set[str] | None = None) -> int | None:
    """Microseconds for a constant Duration expression, resolving same-file consts."""
    seen = seen if seen is not None else set()
    e = expr.strip()
    if e.startswith("const "):
        e = e[6:].strip()
    if re.fullmatch(r"[A-Za-z_]\w*", e) and e in consts:
        if e in seen:
            return None
        seen.add(e)
        value = duration_micros(consts[e], consts, seen)
        seen.remove(e)
        return value
    if e == "Duration.zero":
        return 0
    m = re.fullmatch(r"Duration\s*\((.*)\)", e, re.S)
    if not m:
        return None
    body = m.group(1).strip()
    if not body:
        return 0
    total = 0
    for part in split_top_level(body, ","):
        seg = part.strip()
        if not seg:
            continue
        if ":" not in seg:
            return None
        unit, value_expr = seg.split(":", 1)
        value = const_int(value_expr, consts)
        if value is None:
            return None
        mult = {
            "days": 86400000000,
            "hours": 3600000000,
            "minutes": 60000000,
            "seconds": 1000000,
            "milliseconds": 1000,
            "microseconds": 1,
        }.get(unit.strip())
        if mult is None:
            return None
        total += value * mult
    return total


def blur_expression(code: str, start: int) -> str:
    """The complete RHS expression after `blurRadius:`, not just its prefix."""
    i = start
    depth = 0
    n = len(code)
    while i < n:
        c = code[i]
        if c in "([{":
            depth += 1
        elif c in ")]}":
            if depth == 0:
                break
            depth -= 1
        elif depth == 0 and c in ",;":
            break
        i += 1
    return code[start:i].strip()


def _is_ident_char(ch: str) -> bool:
    return ch.isalnum() or ch in "_$"


def _matching_delimiter(code: str, start: int, opener: str, closer: str) -> int:
    depth = 0
    for i in range(start, len(code)):
        c = code[i]
        if c == opener:
            depth += 1
        elif c == closer:
            depth -= 1
            if depth == 0:
                return i
    return -1


def _keyword_at(code: str, offset: int, word: str) -> bool:
    if not code.startswith(word, offset):
        return False
    before = offset == 0 or not _is_ident_char(code[offset - 1])
    after = offset + len(word) >= len(code) or not _is_ident_char(code[offset + len(word)])
    return before and after


def _blur_gate_ranges(code: str) -> list[tuple[int, int]]:
    """Spans of statements/blocks controlled by `if (t.elevation.blur)`."""
    ranges: list[tuple[int, int]] = []
    for match in IF_GATE.finditer(code):
        open_paren = match.end() - 1
        close_paren = _matching_delimiter(code, open_paren, "(", ")")
        if close_paren < 0:
            continue
        if compact_ws(code[open_paren + 1 : close_paren]) != BLUR_TOKEN:
            continue
        start = close_paren + 1
        while start < len(code) and code[start].isspace():
            start += 1
        if start >= len(code):
            continue
        if code[start] == "{":
            end = _matching_delimiter(code, start, "{", "}")
            if end > start:
                ranges.append((start + 1, end))
            continue
        depth = 0
        end = start
        while end < len(code):
            c = code[end]
            if c in "([{":
                depth += 1
            elif c in ")]}":
                if depth > 0:
                    depth -= 1
            elif depth == 0 and c == ";":
                break
            elif depth == 0 and _keyword_at(code, end, "else"):
                break
            end += 1
        ranges.append((start, end))
    return ranges


def blur_gated(code: str, offset: int) -> bool:
    """True only when the occurrence is controlled by `if (t.elevation.blur)`."""
    return any(start <= offset < end for start, end in _blur_gate_ranges(code))


def blur_allowed(code: str, offset: int, rhs: str, allowed: set[str]) -> bool:
    """Allow only exact `t.elevation.blur`, exact zero literals, audited exact
    expressions in BLUR_ALLOWED, or an explicit `if (t.elevation.blur)` gate."""
    compact = compact_ws(rhs)
    if compact == BLUR_TOKEN:
        return True
    if BLUR_NUMBER.match(compact):
        try:
            if float(compact) == 0.0:
                return True
        except ValueError:
            pass
    if compact and compact in allowed:
        return True
    return blur_gated(code, offset)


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
        seen_drawing_all: set[int] = set()
        for pattern, why in BANNED_DRAWING:
            seen_drawing: set[int] = set()
            for match in pattern.finditer(code):
                ln = line_of(code, match.start())
                if ln in seen_drawing:
                    continue
                seen_drawing.add(ln)
                if ln in seen_drawing_all:
                    continue
                seen_drawing_all.add(ln)
                problems.append(f"{rel}:{ln}: {why} (rule 8)")
        seen_clip: set[int] = set()
        for match in CLIP_RRECT.finditer(code):
            if not SCROLLABLE_WIDGET.search(call_args(code, match.end() - 1)):
                continue
            ln = line_of(code, match.start())
            if ln in seen_clip:
                continue
            seen_clip.add(ln)
            problems.append(f"{rel}:{ln}: rounded ClipRRect over scrolling content; paint a rounded background and use Clip.hardEdge (rule 8)")
        eager_tokens = EAGER_ALLOWED.get(allow_key(rel), set())
        seen_eager: set[int] = set()
        for match in EAGER.finditer(code):
            line_start = code.rfind("\n", 0, match.start()) + 1
            line_end = code.find("\n", match.end())
            snippet = code[line_start : len(code) if line_end < 0 else line_end]
            if any(tok in snippet for tok in eager_tokens):
                continue
            ln = line_of(code, match.start())
            if ln in seen_eager:
                continue
            seen_eager.add(ln)
            problems.append(f"{rel}:{ln}: eager animation widget per item; use DPressable/DAnimatedBox or allowlist it (rule 8)")
        seen_timer: set[int] = set()
        allowed_timers = TIMER_ALLOWED.get(rel, set())
        consts = const_values(code)
        for match in TIMER_PERIODIC.finditer(code):
            micros = duration_micros(first_arg(call_args(code, match.end() - 1)), consts)
            if micros is not None and micros >= 1_000_000:
                continue
            line_start = code.rfind("\n", 0, match.start()) + 1
            line_end = code.find("\n", match.end())
            snippet = code[line_start : len(code) if line_end < 0 else line_end]
            if any(tok in snippet for tok in allowed_timers):
                continue
            ln = line_of(code, match.start())
            if ln in seen_timer:
                continue
            seen_timer.add(ln)
            problems.append(f"{rel}:{ln}: Timer.periodic needs a proven >=1s duration; allowlist active animations (rule 8)")
        seen_blur: set[int] = set()
        allowed_blur = {compact_ws(tok) for tok in BLUR_ALLOWED.get(rel, set())}
        for match in BLUR.finditer(code):
            ln = line_of(code, match.start())
            rhs = blur_expression(code, match.end())
            if blur_allowed(code, match.start(), rhs, allowed_blur):
                continue
            if ln in seen_blur:
                continue
            seen_blur.add(ln)
            problems.append(f"{rel}:{ln}: blurRadius banned unless gated by t.elevation.blur (rule 8)")
        seen_opacity: set[tuple[int, str]] = set()
        remaining_opacity = dict(OPACITY_ALLOWED.get(rel, {}))
        for match in OPACITY.finditer(code):
            token = match.group(1) + "("
            if remaining_opacity.get(token, 0) > 0:
                remaining_opacity[token] -= 1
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
            found: dict[str, int] = {}
            for m in OPACITY.finditer(body):
                token = m.group(1) + "("
                found[token] = found.get(token, 0) + 1
            for token, allowed_count in sorted(tokens.items()):
                if not isinstance(allowed_count, int) or allowed_count < 1:
                    problems.append(f"OPACITY_ALLOWED allows {allowed_count} {token} in {rel_path}; expected a positive count")
                elif found.get(token, 0) == 0:
                    problems.append(f"OPACITY_ALLOWED allows {token} in {rel_path}, which no longer uses it; remove the stale entry")
                elif found[token] != allowed_count:
                    problems.append(f"OPACITY_ALLOWED allows {allowed_count} {token} call(s) in {rel_path} but found {found[token]}; update the audited count")
        for rel_path, tokens in sorted(BLUR_ALLOWED.items()):
            path = ROOT / rel_path
            if not path.is_file():
                problems.append(f"BLUR_ALLOWED names {rel_path}, which does not exist")
                continue
            body = strip_dart_noise(path.read_text(encoding="utf-8"))
            expressions = {compact_ws(blur_expression(body, m.end())) for m in BLUR.finditer(body)}
            for token in sorted(tokens):
                if compact_ws(token) not in expressions:
                    problems.append(f"BLUR_ALLOWED allows {token} in {rel_path}, which no longer uses it; remove the stale entry")
        for rel_path, tokens in sorted(TIMER_ALLOWED.items()):
            path = ROOT / rel_path
            if not path.is_file():
                problems.append(f"TIMER_ALLOWED names {rel_path}, which does not exist")
                continue
            body = strip_dart_noise(path.read_text(encoding="utf-8"))
            for token in sorted(tokens):
                if token not in body:
                    problems.append(f"TIMER_ALLOWED allows {token} in {rel_path}, which no longer uses it; remove the stale entry")
        for key, tokens in sorted(EAGER_ALLOWED.items()):
            path = allow_path(key)
            if not path.is_file():
                problems.append(f"eager_guard_allow names {key}, which does not exist")
                continue
            body = strip_dart_noise(path.read_text(encoding="utf-8"))
            for token in sorted(tokens):
                if token not in body:
                    problems.append(f"eager_guard_allow allows {token} in {key}, which no longer uses it; remove the stale entry")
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
        ("apps/dearth_app/lib/features/x.dart", "final s = '${DateTime.now()}';", True, "clock in interpolation"),
        ("apps/dearth_app/lib/features/x.dart", "final s = r'${DateTime.now()}';", False, "clock in raw interpolation text"),
        ("apps/dearth_app/lib/features/x.dart", "final f = DateTime.now; final x = f();", True, "clock tear-off"),
        ("apps/dearth_app/lib/features/x.dart", "final now = DateTime\n  .now();", True, "multiline clock in feature"),
        ("apps/dearth_app/lib/features/x.dart", "// DateTime.now()\nfinal s = 'DateTime.now()';", False, "clock in comment/string"),
        ("apps/dearth_app/lib/core/env.dart", "final now = DateTime.now();", False, "clock allowlisted"),
        ("apps/dearth_app/lib/features/x.dart", "db.update(db.foo).write(x);", True, "db.update"),
        ("apps/dearth_app/lib/features/x.dart", "final s = '${db.update(db.foo).go()}';", True, "db.update in interpolation"),
        ("apps/dearth_app/lib/features/x.dart", "final s = '${Opacity(opacity: .5, child: child)}';", True, "opacity in interpolation"),
        ("apps/dearth_app/lib/features/x.dart", "database\n  .delete(table)\n  .go();", True, "multiline database.delete"),
        ("apps/dearth_app/lib/features/x.dart", "dearthDb.transaction(() async {});", True, "dearthDb.transaction"),
        ("apps/dearth_app/lib/features/x.dart", "myDatabase.update(db.foo).go();", True, "myDatabase.update"),
        ("apps/dearth_app/lib/features/x.dart", "const w = AnimatedRotation(turns: 0, duration: d, child: x);", True, "eager AnimatedRotation"),
        ("apps/dearth_app/lib/features/x.dart", "b.customStatement('DELETE FROM x');", True, "batch customStatement"),
        ("apps/dearth_app/lib/features/x.dart", "db\n  .into(db.foo)\n  .insert(row);", True, "multiline .into"),
        ("apps/dearth_app/lib/features/x.dart", "db.customSelect('SELECT 1').get();", False, "raw read"),
        ("apps/dearth_app/lib/features/x.dart", "// db.update(db.foo)\nfinal s = 'db.delete(x)';", False, "write in comment/string"),
        ("apps/dearth_app/lib/core/sync/sync_client.dart", "db.delete(db.outbox).go();", False, "write allowlisted"),
        ("apps/dearth_app/lib/app/grown_up.dart", "db.update(db.profiles).go();", True, "grown_up direct write rejected"),
        ("apps/dearth_app/lib/app/grown_up.dart", "db.customStatement('UPDATE profiles SET x = 1');", True, "grown_up raw sql rejected"),
        ("packages/dearth_ui/lib/src/widgets/controls.dart", "Opacity(opacity: .5, child: x)", False, "opacity allowlisted"),
        ("apps/dearth_app/lib/features/meals/recipe_sheet.dart", "Opacity(opacity: .5, child: x)", False, "opacity allowlisted app"),
        ("apps/dearth_app/lib/features/meals/recipe_sheet.dart", "Opacity(opacity: .5, child: x)\nOpacity(opacity: .5, child: y)", True, "second opacity in allowlisted file rejected"),
        ("packages/dearth_ui/lib/src/widgets/controls.dart", "Opacity(opacity: .5, child: x)\nOpacity(opacity: .5, child: y)", True, "second controls opacity rejected"),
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
        ("apps/dearth_app/lib/features/x.dart", "ClipRRect(borderRadius: r, child: ListView(children: []))", True, "ClipRRect over ListView"),
        ("apps/dearth_app/lib/features/x.dart", "ClipRRect(borderRadius: r, child: SingleChildScrollView(child: x))", True, "ClipRRect over SingleChildScrollView"),
        ("apps/dearth_app/lib/features/x.dart", "ClipRRect(\n  borderRadius: r,\n  child: GridView.count(crossAxisCount: 2),\n)", True, "multiline ClipRRect over GridView"),
        ("apps/dearth_app/lib/features/x.dart", "ClipRRect(borderRadius: r, child: Text('x'))", False, "ClipRRect leaf"),
        ("apps/dearth_app/lib/features/x.dart", "ClipRRect(borderRadius: r, child: ClipRRect(child: Text('x')))", False, "nested ClipRRect leaf"),
        ("apps/dearth_app/lib/features/x.dart", "ClipRRect(borderRadius: r, child: Text('ListView('))", False, "scrollable in string"),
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
        ("apps/dearth_app/lib/features/x.dart", "MaskFilter.blur(BlurStyle.normal, 3)", True, "MaskFilter.blur"),
        ("apps/dearth_app/lib/features/x.dart", "TweenAnimationBuilder<double>(tween: t, builder: b)", True, "eager TweenAnimationBuilder"),
        ("apps/dearth_app/lib/features/x.dart", "AnimatedContainer(duration: d, child: x)", True, "eager AnimatedContainer"),
        ("apps/dearth_app/lib/features/x.dart", "AnimatedPositioned(duration: d, left: 0, child: x)", True, "eager AnimatedPositioned"),
        ("apps/dearth_app/lib/features/x.dart", "AnimatedScale(scale: 1, duration: d, child: x)", True, "eager AnimatedScale"),
        ("apps/dearth_app/lib/features/doorbell/doorbell.dart", "TweenAnimationBuilder<double>(tween: t, builder: b)", False, "eager allowlisted"),
        ("apps/dearth_app/lib/features/doorbell/doorbell.dart", "AnimatedContainer(duration: d, child: x)", True, "eager allowlist scoped"),
        ("apps/dearth_app/lib/features/x.dart", "ClipRRect(borderRadius: r, child: ListView(children: []))", True, "ClipRRect over ListView"),
        ("apps/dearth_app/lib/features/x.dart", "ClipRRect(borderRadius: r, child: SingleChildScrollView(child: x))", True, "ClipRRect over SingleChildScrollView"),
        ("apps/dearth_app/lib/features/x.dart", "ClipRRect(\n  borderRadius: r,\n  child: GridView.count(crossAxisCount: 2),\n)", True, "multiline ClipRRect over GridView"),
        ("apps/dearth_app/lib/features/x.dart", "ClipRRect(borderRadius: r, child: Text('x'))", False, "ClipRRect leaf"),
        ("apps/dearth_app/lib/features/x.dart", "Timer.periodic(const Duration(milliseconds: 250), (_) {})", True, "sub-second Timer.periodic"),
        ("apps/dearth_app/lib/features/x.dart", "Timer.periodic(const Duration(microseconds: 500000), (_) {})", True, "microsecond Timer.periodic"),
        ("apps/dearth_app/lib/features/x.dart", "Timer.periodic(const Duration(seconds: 1), (_) {})", False, "one-second Timer.periodic"),
        ("apps/dearth_app/lib/features/x.dart", "Timer.periodic(const Duration(milliseconds: 1000), (_) {})", False, "1000ms Timer.periodic"),
        ("apps/dearth_app/lib/features/x.dart", "Timer.periodic(const Duration(microseconds: 1000000), (_) {})", False, "one-second microseconds Timer.periodic"),
        ("apps/dearth_app/lib/features/x.dart", "static const _step = Duration(milliseconds: 250);\nTimer.periodic(_step, (_) {})", True, "const sub-second Timer.periodic"),
        ("apps/dearth_app/lib/features/x.dart", "static const Duration beat = Duration(milliseconds: 1300);\nTimer.periodic(beat, (_) {})", False, "const one-second Timer.periodic"),
        ("apps/dearth_app/lib/features/x.dart", "Timer.periodic(step, (_) {})", True, "unresolved Timer.periodic"),
        ("apps/dearth_app/lib/features/x.dart", "Timer\n  .periodic(const Duration(milliseconds: 250), (_) {})", True, "multiline Timer.periodic"),
        ("apps/dearth_app/lib/features/calendar/views/time_grid.dart", "Timer.periodic(const Duration(milliseconds: 16), (_) {})", False, "timer allowlisted"),
        ("apps/dearth_app/lib/features/calendar/views/time_grid.dart", "Timer.periodic(const Duration(seconds: 0), (_) {})", True, "timer allowlist scoped"),
    ]
    failures: list[str] = []
    for rel, source, should_fail, name in cases:
        got = bool(check_source(rel, source, check_allowlists=False))
        if got != should_fail:
            failures.append(f"{name}: expected {'violation' if should_fail else 'clean'}, got {check_source(rel, source, check_allowlists=False)}")
    cases_path = ROOT / "tool" / "blur_guard_cases.json"
    try:
        blur_cases = json.loads(cases_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        failures.append(f"blur guard cases: {exc}")
        blur_cases = []
    for case in blur_cases:
        got = check_source(case["path"], case["source"], check_allowlists=False)
        if bool(got) != bool(case["fail"]):
            failures.append(
                f"blur {case['name']}: expected {'violation' if case['fail'] else 'clean'}, got {got}"
            )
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
    print(f"invariants self-test: ok ({len(cases) + len(blur_cases)} cases)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
