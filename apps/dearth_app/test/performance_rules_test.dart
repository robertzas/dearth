import 'dart:convert';
import 'dart:io';

import 'package:dearth_app/features/toybox/games/game_widgets.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// PERF-6: static guards for the T1 rendering rules (SPEC §12), plus the
/// lazy-controller regression checks from PERF-2.
///
/// Allowlist shape: path -> rule label -> substrings that must appear on the
/// offending line (or in the file for the file-level gradient rule). Each
/// entry is audited and checked for staleness by the test suite; an allowlist
/// entry only suppresses its named rule, never the whole file. Opacity
/// exceptions are counted per file in [_opacityAllow].
const Map<String, Map<String, List<String>>> _baseAllow = {
  // Calendar auto-scroll is active gameplay, not an idle UI timer.
  'lib/features/calendar/views/time_grid.dart': {
    'unproven Timer.periodic': ['Timer.periodic(const Duration(milliseconds: 16)'],
  },
  // Active transitions: a 250 ms brightness ramp, the Sequencer's beat and
  // the Freeze Dance tune's musical step.
  'lib/app/frame.dart': {
    'unproven Timer.periodic': ['Timer.periodic(_step'],
  },
  'lib/features/toybox/games/sequencer.dart': {
    'unproven Timer.periodic': ['Timer.periodic(const Duration(milliseconds: kSeqStepMs)'],
  },
  'lib/features/toybox/games/freeze.dart': {
    'unproven Timer.periodic': ['Timer.periodic(Duration(milliseconds: turn.tune.stepMs)'],
  },
  // Gradients inside animated game painters, where each frame draws bubbles/
  // particles anyway; their shaders are cached (PERF-3/PERF-11).
  'lib/features/toybox/games/bubbles.dart': {
    'gradient CustomPaint': ['RadialGradient'],
  },
  'lib/features/toybox/games/wordpop.dart': {
    'gradient CustomPaint': ['RadialGradient'],
  },
  // Small shared chart widgets (a 10 px range bar with a cached shader and a
  // sparkline area fill), audited as small UI charts rather than a full-screen
  // settled scene (PERF-3/PERF-11).
  'packages/dearth_ui/lib/src/charts/charts.dart': {
    'gradient CustomPaint': ['LinearGradient'],
  },
  // The elevation tokens themselves: the single tier-gated shadow definitions
  // (t.elevation.blur gates callers elsewhere; these define its two levels).
  // Blur allowlist tokens match the exact RHS expression, never the line.
  'packages/dearth_ui/lib/src/tokens/metrics.dart': {
    'blurRadius:': ['blur ? 8 * scale : 0', 'blur ? 24 * scale : 0'],
  },
  // PERF-2 audited exceptions for eager implicit animations: transient
  // banners/doorbells (shown only while their animation runs), the shared
  // Hop/Wiggle (built only after a count grows), and Toybox games outside
  // the PERF-2 migration set listed here until each is converted.
  'lib/app/reminders.dart': {
    'eager implicit animation': ['TweenAnimationBuilder'],
  },
  'lib/features/doorbell/doorbell.dart': {
    'eager implicit animation': ['TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/game_widgets.dart': {
    'eager implicit animation': ['TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/balance.dart': {
    'eager implicit animation': ['AnimatedContainer', 'TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/busstop.dart': {
    'eager implicit animation': ['AnimatedPositioned', 'TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/castle.dart': {
    'eager implicit animation': ['TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/caterpillar.dart': {
    'eager implicit animation': ['AnimatedPositioned', 'AnimatedScale', 'TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/compare.dart': {
    'eager implicit animation': ['AnimatedPositioned', 'TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/cookies.dart': {
    'eager implicit animation': ['TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/creature.dart': {
    'eager implicit animation': ['AnimatedContainer'],
  },
  'lib/features/toybox/games/dice.dart': {
    'eager implicit animation': ['AnimatedPositioned'],
  },
  'lib/features/toybox/games/differences.dart': {
    'eager implicit animation': ['TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/dots.dart': {
    'eager implicit animation': ['AnimatedScale', 'TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/drums.dart': {
    'eager implicit animation': ['TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/farm.dart': {
    'eager implicit animation': ['TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/fishing.dart': {
    'eager implicit animation': ['TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/freeze.dart': {
    'eager implicit animation': ['TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/hundred.dart': {
    'eager implicit animation': ['AnimatedPositioned'],
  },
  'lib/features/toybox/games/ispy.dart': {
    'eager implicit animation': ['AnimatedContainer'],
  },
  'lib/features/toybox/games/lettermonster.dart': {
    'eager implicit animation': ['AnimatedContainer', 'AnimatedPositioned', 'AnimatedScale'],
  },
  'lib/features/toybox/games/mazes.dart': {
    'eager implicit animation': ['AnimatedPositioned', 'AnimatedScale'],
  },
  'lib/features/toybox/games/mixer.dart': {
    'eager implicit animation': ['AnimatedScale', 'TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/monster.dart': {
    'eager implicit animation': ['AnimatedContainer', 'AnimatedPositioned', 'AnimatedScale', 'TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/music.dart': {
    'eager implicit animation': ['TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/peekaboo.dart': {
    'eager implicit animation': ['AnimatedPositioned'],
  },
  'lib/features/toybox/games/rocket.dart': {
    'eager implicit animation': ['AnimatedPositioned'],
  },
  'lib/features/toybox/games/sequencer.dart': {
    'eager implicit animation': ['AnimatedContainer'],
  },
  'lib/features/toybox/games/shadows.dart': {
    'eager implicit animation': ['AnimatedContainer', 'AnimatedPositioned', 'AnimatedScale', 'AnimatedRotation'],
  },
  'lib/features/toybox/games/share.dart': {
    'eager implicit animation': ['AnimatedPositioned', 'TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/sight.dart': {
    'eager implicit animation': ['AnimatedContainer', 'AnimatedPositioned'],
  },
  'lib/features/toybox/games/snacksnap.dart': {
    'eager implicit animation': ['TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/stories.dart': {
    'eager implicit animation': ['AnimatedPositioned', 'AnimatedScale'],
  },
  'lib/features/toybox/games/storytime.dart': {
    'eager implicit animation': ['TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/tally.dart': {
    'eager implicit animation': ['AnimatedPositioned', 'TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/tower.dart': {
    'eager implicit animation': ['AnimatedPositioned', 'TweenAnimationBuilder'],
  },
  'lib/features/toybox/games/train.dart': {
    'eager implicit animation': ['AnimatedContainer', 'AnimatedPositioned'],
  },
};

/// Audited eager animation uses (Toybox gameplay and the two transient
/// entrance banners), kept in a shared table so the Python guard agrees.
final Map<String, Map<String, List<String>>> _allow = {
  ..._baseAllow,
  for (final e in _sharedEagerAllow().entries) e.key: {...?_baseAllow[e.key], 'eager animation widget': e.value},
};

/// Audited small leaf Opacity calls (disabled controls, hidden labels, tiny
/// chips): path -> rule label -> exact number of audited calls allowed in
/// that file. A second call in the same file is still checked; raising a
/// count needs a fresh audit.
const Map<String, Map<String, int>> _opacityAllow = {
  'lib/features/meals/recipe_sheet.dart': {'Opacity(': 1},
  'lib/features/meals/recipe_card.dart': {'Opacity(': 1},
  'lib/features/toybox/toybox_screen.dart': {'Opacity(': 1},
  'packages/dearth_ui/lib/src/widgets/controls.dart': {'Opacity(': 1},
};

final List<(String, RegExp, String)> _rules = [
  (r'\bBackdropFilter\b', RegExp(r'\bBackdropFilter\b'), 'no runtime backdrop blur'),
  (r'\bShaderMask\b', RegExp(r'\bShaderMask\b'), 'no shader mask over subtrees'),
  (r'ImageFilter\.blur', RegExp(r'ImageFilter\s*\.\s*blur'), 'no runtime blur filter'),
  (r'Image\.network', RegExp(r'(?<![A-Za-z0-9_])Image\s*\.\s*network\s*\('), 'picture blobs go through hubPicturesProvider'),
  (r'SnapshotWidget', RegExp(r'\bSnapshotWidget\b'), 'no SnapshotWidget'),
  (r'InkSparkle', RegExp(r'\bInkSparkle\b'), 'no ink sparkle on weak GPUs'),
  (r'IntrinsicHeight', RegExp(r'\bIntrinsicHeight\b'), 'no intrinsic layout passes'),
  (r'IntrinsicWidth', RegExp(r'\bIntrinsicWidth\b'), 'no intrinsic layout passes'),
  (r'shrinkWrap', RegExp(r'shrinkWrap\s*:\s*true'), 'no shrink-wrapped scrollables'),
  (r'Ticker(', RegExp(r'(?<![A-Za-z0-9_])Ticker\s*\('), 'use AmbientTicker, not a raw Ticker'),
  (r'unproven Timer.periodic', RegExp(r'(?<![A-Za-z0-9_])Timer\s*\.\s*periodic\s*\('), 'Timer.periodic needs a proven ≥1s duration; allowlist active animations'),
  (r'MaskFilter.blur', RegExp(r'MaskFilter\s*\.\s*blur'), 'no MaskFilter.blur on T1'),
  (r'blurRadius:', RegExp(r'\bblurRadius\s*:'), 'blur only behind t.elevation.blur'),
  (r'Opacity(', RegExp(r'(?<![A-Za-z0-9_])Opacity\s*\('), 'no Opacity over large subtrees'),
  (r'AnimatedOpacity', RegExp(r'(?<![A-Za-z0-9_])AnimatedOpacity\s*\('), 'no AnimatedOpacity over large subtrees'),
  (
    r'eager implicit animation',
    RegExp(r'(?<![A-Za-z0-9_])(?:AnimatedContainer|AnimatedPositioned|AnimatedScale|AnimatedRotation|TweenAnimationBuilder)\s*(?:<[^;{}()]*>)?\s*\('),
    'no eager animation widget per item; use DPressable/DAnimatedBox/lazy wrappers',
  ),
  (r'ClipRRect over scrollable', RegExp(r'(?<![A-Za-z0-9_])ClipRRect\s*\('), 'no rounded clip over scrolling content'),
  (r'gradient CustomPaint', RegExp(r'$^'), 'settled scene gradients use DStillPaint'), // per-painter below
];

final RegExp _scrollableWidget = RegExp(r'(?<![A-Za-z0-9_])(?:SingleChildScrollView|ListView|GridView|CustomScrollView|NestedScrollView|PageView|ReorderableListView|Scrollable)\s*(?:\.[A-Za-z_][A-Za-z0-9_]*\s*)?\(');

/// Source inside the parentheses of the call whose `(` is at [open]. Comments
/// and strings are already scrubbed, so this only needs balanced brackets.
String _callArgs(String code, int open) {
  var depth = 0;
  for (var i = open; i < code.length; i++) {
    final c = code[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      depth--;
      if (depth == 0) return code.substring(open + 1, i);
    }
  }
  return code.substring(open + 1);
}

const String _gradientRule = 'gradient CustomPaint';
const String _clipRule = 'ClipRRect over scrollable';
const String _timerRule = 'unproven Timer.periodic';
final Set<String> _ruleLabels = {for (final (label, _, _) in _rules) label};

final RegExp _scrollableWidget = RegExp(r'(?<![A-Za-z0-9_])(?:SingleChildScrollView|ListView|GridView|CustomScrollView|NestedScrollView|PageView|ReorderableListView|Scrollable)\s*(?:\.[A-Za-z_][A-Za-z0-9_]*\s*)?\(');
final RegExp _customPaintRe = RegExp(r'(?<![A-Za-z0-9_])CustomPaint\s*\(');
final RegExp _stillPaintRe = RegExp(r'(?<![A-Za-z0-9_])DStillPaint\s*\(');
final RegExp _gradientUse = RegExp(r'\b(?:LinearGradient|RadialGradient|SweepGradient)\b|\bGradient\s*\.\s*(?:linear|radial|sweep)\b|\.\s*shader\s*=');
final RegExp _painterClassRe = RegExp(r'\bclass\s+([A-Za-z_]\w*)\s+extends\s+CustomPainter\b');
final RegExp _constDeclRe = RegExp(r'\bconst\s+(?:(?:Duration|int)\s+)?([A-Za-z_]\w*)\s*=\s*([^;]+);');

/// Source inside the parentheses of the call whose `(` is at [open]. Comments
/// and strings are already scrubbed, so this only needs balanced brackets.
String _callArgs(String code, int open) {
  var depth = 0;
  for (var i = open; i < code.length; i++) {
    final c = code[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      depth--;
      if (depth == 0) return code.substring(open + 1, i);
    }
  }
  return code.substring(open + 1);
}

/// Source between the braces whose `{` is at [open].
String _braceBody(String code, int open) {
  var depth = 0;
  for (var i = open; i < code.length; i++) {
    final c = code[i];
    if (c == '{') {
      depth++;
    } else if (c == '}') {
      depth--;
      if (depth == 0) return code.substring(open + 1, i);
    }
  }
  return code.substring(open + 1);
}

List<String> _splitTopLevel(String text, String separator) {
  final out = <String>[];
  var depth = 0, start = 0;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      depth--;
    } else if (depth == 0 && c == separator) {
      out.add(text.substring(start, i));
      start = i + 1;
    }
  }
  out.add(text.substring(start));
  return out;
}

String _firstArgument(String args) => _splitTopLevel(args, ',').first.trim();

String? _namedArgument(String args, String name) {
  for (final part in _splitTopLevel(args, ',')) {
    var depth = 0;
    for (var i = 0; i < part.length; i++) {
      final c = part[i];
      if (c == '(' || c == '[' || c == '{') {
        depth++;
      } else if (c == ')' || c == ']' || c == '}') {
        depth--;
      } else if (c == ':' && depth == 0) {
        if (part.substring(0, i).trim() == name) return part.substring(i + 1).trim();
        break;
      }
    }
  }
  return null;
}

Map<String, String> _constValues(String code) => {
      for (final m in _constDeclRe.allMatches(code)) m[1]!: m[2]!.trim(),
    };

int? _constInt(String expr, Map<String, String> consts, Set<String> seen) {
  final t = expr.trim();
  if (RegExp(r'^\d+$').hasMatch(t)) return int.tryParse(t);
  if (RegExp(r'^[A-Za-z_]\w*$').hasMatch(t) && consts.containsKey(t) && seen.add(t)) {
    final v = _constInt(consts[t]!, consts, seen);
    seen.remove(t);
    return v;
  }
  return null;
}

/// Duration in microseconds when the expression is a constant Duration
/// (resolving same-file `const` declarations), else null.
int? _durationMicros(String expr, Map<String, String> consts, [Set<String>? seen]) {
  final visited = seen ?? <String>{};
  var e = expr.trim();
  if (e.startsWith('const ')) e = e.substring(6).trim();
  if (RegExp(r'^[A-Za-z_]\w*$').hasMatch(e) && consts.containsKey(e)) {
    if (!visited.add(e)) return null;
    final v = _durationMicros(consts[e]!, consts, visited);
    visited.remove(e);
    return v;
  }
  if (e == 'Duration.zero') return 0;
  final m = RegExp(r'^Duration\s*\((.*)\)$', dotAll: true).firstMatch(e);
  if (m == null) return null;
  final body = m[1]!.trim();
  if (body.isEmpty) return 0;
  var total = 0;
  for (final part in _splitTopLevel(body, ',')) {
    final seg = part.trim();
    if (seg.isEmpty) continue;
    final colon = seg.indexOf(':');
    if (colon < 0) return null;
    final unit = seg.substring(0, colon).trim();
    final value = _constInt(seg.substring(colon + 1), consts, {});
    if (value == null) return null;
    final mult = switch (unit) {
      'days' => 86400000000,
      'hours' => 3600000000,
      'minutes' => 60000000,
      'seconds' => 1000000,
      'milliseconds' => 1000,
      'microseconds' => 1,
      _ => null,
    };
    if (mult == null) return null;
    total += value * mult;
  }
  return total;
}

Set<String> _topLevelGradientHelpers(String code) {
  final out = <String>{};
  final decl = RegExp(r'^[A-Za-z_][\w<>?, ]*\s+([A-Za-z_]\w*)\s*\(', multiLine: true);
  for (final m in decl.allMatches(code)) {
    var depth = 0, close = -1;
    for (var i = m.end - 1; i < code.length; i++) {
      final c = code[i];
      if (c == '(') {
        depth++;
      } else if (c == ')') {
        depth--;
        if (depth == 0) {
          close = i;
          break;
        }
      }
    }
    if (close < 0) continue;
    final rest = code.substring(close + 1);
    final bodyStart = RegExp(r'^\s*(?:async\s*)?(\{|=>)').firstMatch(rest);
    if (bodyStart == null) continue;
    final open = close + 1 + bodyStart.end - 1;
    String body;
    if (bodyStart[1] == '{') {
      body = _braceBody(code, open);
    } else {
      var d = 0, end = code.length;
      for (var i = open + 2; i < code.length; i++) {
        final c = code[i];
        if (c == '(' || c == '[' || c == '{') {
          d++;
        } else if (c == ')' || c == ']' || c == '}') {
          if (d == 0) {
            end = i;
            break;
          }
          d--;
        } else if (c == ';' && d == 0) {
          end = i;
          break;
        }
      }
      body = code.substring(open + 2, end);
    }
    if (_gradientUse.hasMatch(body)) out.add(m[1]!);
  }
  return out;
}

Set<String> _gradientPainters(String code) {
  final helpers = _topLevelGradientHelpers(code);
  final out = <String>{};
  for (final m in _painterClassRe.allMatches(code)) {
    final open = code.indexOf('{', m.end);
    if (open < 0) continue;
    final body = _braceBody(code, open);
    final callsHelper = helpers.any((h) => RegExp('(?<![A-Za-z0-9_])${RegExp.escape(h)}\\s*\\(').hasMatch(body));
    if (_gradientUse.hasMatch(body) || callsHelper) out.add(m[1]!);
  }
  return out;
}

/// Blanks Dart line/block comments (nested) and string literals while
/// preserving newlines and column offsets, so line numbers stay accurate.
/// Non-raw string interpolations (`${...}`) are lexed as code recursively:
/// they can contain real calls/expressions, not just literal text.
String scrubDart(String source) {
  final scrubber = _DartScrubber(source);
  scrubber.scrub();
  return scrubber.out.toString();
}

bool _isIdentCode(int code) =>
    (code >= 0x30 && code <= 0x39) || (code >= 0x41 && code <= 0x5a) || (code >= 0x61 && code <= 0x7a) || code == 0x5f || code == 0x24;

bool _isWsCode(int code) => code == 0x20 || code == 0x09 || code == 0x0a || code == 0x0d;

class _DartScrubber {
  _DartScrubber(this.source) : n = source.length;
  final String source;
  final int n;
  final StringBuffer out = StringBuffer();
  int i = 0;

  void scrub() => _code();

  void _code({bool stopAtBrace = false}) {
    var depth = 0;
    while (i < n) {
      final c = source[i];
      if (stopAtBrace && c == '}') {
        if (depth == 0) {
          out.write(' ');
          i++;
          return;
        }
        depth--;
        out.write(c);
        i++;
        continue;
      }
      if (stopAtBrace && c == '{') {
        depth++;
        out.write(c);
        i++;
        continue;
      }
      if (c == '/' && i + 1 < n && source[i + 1] == '/') {
        while (i < n && source[i] != '\n') {
          out.write(' ');
          i++;
        }
        continue;
      }
      if (c == '/' && i + 1 < n && source[i + 1] == '*') {
        var commentDepth = 1;
        out.write('  ');
        i += 2;
        while (i < n && commentDepth > 0) {
          if (source[i] == '/' && i + 1 < n && source[i + 1] == '*') {
            commentDepth++;
            out.write('  ');
            i += 2;
          } else if (source[i] == '*' && i + 1 < n && source[i + 1] == '/') {
            commentDepth--;
            out.write('  ');
            i += 2;
          } else {
            out.write(source[i] == '\n' ? '\n' : ' ');
            i++;
          }
        }
        continue;
      }
      if (c == "'" || c == '"') {
        _string();
        continue;
      }
      out.write(c);
      i++;
    }
  }

  void _string() {
    final quote = source[i];
    final triple = i + 2 < n && source[i + 1] == quote && source[i + 2] == quote;
    final raw = i > 0 && (source[i - 1] == 'r' || source[i - 1] == 'R') && (i < 2 || !_isIdentCode(source.codeUnitAt(i - 2)));
    final delim = triple ? quote * 3 : quote;
    out.write(' ' * delim.length);
    i += delim.length;
    while (i < n) {
      if (triple) {
        if (i + 2 < n && source[i] == quote && source[i + 1] == quote && source[i + 2] == quote) {
          out.write('   ');
          i += 3;
          return;
        }
      } else if (source[i] == quote) {
        out.write(' ');
        i++;
        return;
      }
      if (!raw && source[i] == '\\' && i + 1 < n) {
        out.write(' ');
        i++;
        out.write(source[i] == '\n' ? '\n' : ' ');
        i++;
        continue;
      }
      if (!raw && source[i] == r'$' && i + 1 < n && source[i + 1] == '{') {
        out.write('  ');
        i += 2;
        _code(stopAtBrace: true);
        continue;
      }
      out.write(source[i] == '\n' ? '\n' : ' ');
      i++;
    }
  }
}

int _lineOf(String text, int offset) => '\n'.allMatches(text.substring(0, offset)).length + 1;

String _compact(String text) => text.replaceAll(RegExp(r'\s+'), '');

/// The complete RHS expression after `blurRadius:`, not just its prefix.
String _blurExpression(String code, int start) {
  var depth = 0;
  var i = start;
  while (i < code.length) {
    final c = code[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      if (depth == 0) break;
      depth--;
    } else if (depth == 0 && (c == ',' || c == ';')) {
      break;
    }
    i++;
  }
  return code.substring(start, i).trim();
}

Iterable<String> _blurExpressions(String code) sync* {
  for (final m in RegExp(r'\bblurRadius\s*:').allMatches(code)) {
    yield _blurExpression(code, m.end);
  }
}

/// Spans of statements/blocks controlled by `if (t.elevation.blur)`.
List<(int, int)> _blurGateRanges(String code) {
  final ranges = <(int, int)>[];
  for (final match in RegExp(r'\bif\s*\(').allMatches(code)) {
    final open = match.end - 1;
    final close = _matchingDelimiter(code, open, '(', ')');
    if (close < 0) continue;
    if (_compact(code.substring(open + 1, close)) != 't.elevation.blur') continue;
    var start = close + 1;
    while (start < code.length && _isWsCode(code.codeUnitAt(start))) {
      start++;
    }
    if (start >= code.length) continue;
    if (code[start] == '{') {
      final end = _matchingDelimiter(code, start, '{', '}');
      if (end > start) ranges.add((start + 1, end));
      continue;
    }
    var depth = 0;
    var end = start;
    while (end < code.length) {
      final c = code[end];
      if (c == '(' || c == '[' || c == '{') {
        depth++;
      } else if (c == ')' || c == ']' || c == '}') {
        if (depth > 0) depth--;
      } else if (depth == 0 && c == ';') {
        break;
      } else if (depth == 0 && _keywordAt(code, end, 'else')) {
        break;
      }
      end++;
    }
    ranges.add((start, end));
  }
  return ranges;
}

int _matchingDelimiter(String code, int open, String opener, String closer) {
  var depth = 0;
  for (var i = open; i < code.length; i++) {
    final c = code[i];
    if (c == opener) {
      depth++;
    } else if (c == closer) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

bool _keywordAt(String code, int offset, String word) {
  if (!code.startsWith(word, offset)) return false;
  final before = offset == 0 || !_isIdentCode(code.codeUnitAt(offset - 1));
  final afterIndex = offset + word.length;
  final after = afterIndex >= code.length || !_isIdentCode(code.codeUnitAt(afterIndex));
  return before && after;
}

/// True only when the occurrence is controlled by `if (t.elevation.blur)`.
bool _blurGated(String code, int offset) {
  for (final (start, end) in _blurGateRanges(code)) {
    if (offset >= start && offset < end) return true;
  }
  return false;
}

/// A blurRadius RHS is allowed only when it is exactly `t.elevation.blur`,
/// exactly a zero literal (`0`, `0.0`, …), an audited exact expression in the
/// file's allowlist, or controlled by an explicit `if (t.elevation.blur)`.
/// Decimal non-zero literals, variables and compound expressions are banned.
bool _blurRadiusAllowed(String code, int offset, String rhs, List<String> tokens) {
  final compact = _compact(rhs);
  if (compact == 't.elevation.blur') return true;
  if (RegExp(r'^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$').hasMatch(compact)) {
    final value = double.tryParse(compact);
    if (value != null && value == 0) return true;
  }
  if (compact.isNotEmpty && tokens.any((t) => _compact(t) == compact)) return true;
  return _blurGated(code, offset);
}

List<String> scanSource(String path, String source) {
  final out = <String>[];
  final code = scrubDart(source);
  final allowed = _allow[path] ?? const <String, List<String>>{};
  final remainingOpacity = Map<String, int>.from(_opacityAllow[path] ?? const <String, int>{});
  final reported = <String>{};
  bool allowedToken(String snippet, String token) {
    if (snippet.contains(token)) return true;
    final compactSnippet = snippet.replaceAll(RegExp(r'\s+'), '');
    final compactToken = token.replaceAll(RegExp(r'\s+'), '');
    return compactToken.isNotEmpty && compactSnippet.contains(compactToken);
  }

  for (final (label, re, why) in _rules) {
    if (label == _gradientRule) continue; // per-painter check below
    for (final match in re.allMatches(code)) {
      final ln = _lineOf(code, match.start);
      final lineStart = code.lastIndexOf('\n', match.start) + 1;
      final after = code.indexOf('\n', match.end);
      final snippet = code.substring(lineStart, after < 0 ? code.length : after);
      if (label == r'blurRadius:') {
        final rhs = _blurExpression(code, match.end);
        if (_blurRadiusAllowed(code, match.start, rhs, allowed[label] ?? const <String>[])) continue;
      } else if (label == r'Opacity(' || label == 'AnimatedOpacity') {
        final left = remainingOpacity[label] ?? 0;
        if (left > 0) {
          remainingOpacity[label] = left - 1;
          continue;
        }
      } else if (label == _clipRule) {
        final args = _callArgs(code, match.end - 1);
        if (!_scrollableWidget.hasMatch(args)) continue;
      } else if (label == _timerRule) {
        final args = _callArgs(code, match.end - 1);
        final micros = _durationMicros(_firstArgument(args), _constValues(code));
        if (micros != null && micros >= 1000000) continue;
        final tokens = allowed[label];
        if (tokens != null && tokens.any((t) => allowedToken(snippet, t))) continue;
      } else {
        final tokens = allowed[label];
        if (tokens != null && tokens.any((t) => allowedToken(snippet, t))) continue;
      }
      if (reported.add('$ln:$label')) out.add('$path:$ln: $label banned ($why)');
    }
  }
  // Gradients must live in a CustomPainter that is placed in DStillPaint (or
  // be an explicitly audited animated painter/chart). The check is per
  // painter and covers SweepGradient and direct Paint shader assignment; a
  // DStillPaint elsewhere in the file does not excuse a live CustomPaint.
  final gradientMatch = _gradientUse.firstMatch(code);
  final gradientTokens = allowed[_gradientRule] ?? const <String>[];
  final gradientAllowed = gradientTokens.any((t) => t == _gradientRule || code.contains(t));
  if (gradientMatch != null && !gradientAllowed) {
    final painters = _gradientPainters(code);
    final livePainters = <String, String>{};
    for (final p in painters) {
      final assignments = RegExp(r'(?<![A-Za-z0-9_])(?:final|var|CustomPainter\??)\s+([A-Za-z_]\w*)\s*=\s*(?:const\s+)?' + RegExp.escape(p) + r'\s*\(').allMatches(code);
      for (final a in assignments) {
        livePainters[a[1]!] = p;
      }
    }
    for (final cp in _customPaintRe.allMatches(code)) {
      final args = _callArgs(code, cp.end - 1);
      final expr = _namedArgument(args, 'painter');
      if (expr == null) continue;
      for (final p in painters) {
        final direct = RegExp('(?<![A-Za-z0-9_])${RegExp.escape(p)}\\b').hasMatch(expr);
        final variable = livePainters.entries.any((e) => e.value == p && RegExp('(?<![A-Za-z0-9_])${RegExp.escape(e.key)}\\b').hasMatch(expr));
        if (direct || variable) {
          final ln = _lineOf(code, cp.start);
          out.add('$path:$ln: gradients drawn live in CustomPaint(painter: $p); use DStillPaint or allowlist it');
        }
      }
    }
    final hasStillPainter = _stillPaintRe.allMatches(code).any((m) {
      final expr = _namedArgument(_callArgs(code, m.end - 1), 'painter');
      return expr != null && expr.isNotEmpty;
    });
    if (painters.isEmpty) {
      out.add('$path:${_lineOf(code, gradientMatch.start)}: gradients drawn live in CustomPaint; use DStillPaint or allowlist it');
    } else if (!hasStillPainter) {
      out.add('$path:${_lineOf(code, gradientMatch.start)}: gradient painter ${painters.join(', ')} is not passed into DStillPaint; use DStillPaint or allowlist it');
    }
  }
  return out;
}

Directory _appLib() {
  for (final p in ['lib', 'apps/dearth_app/lib']) {
    final d = Directory(p);
    if (d.existsSync()) return d;
  }
  throw StateError('cannot find the app lib/ directory (run from apps/dearth_app or the repo root)');
}

Directory _uiLib() {
  for (final p in ['../../packages/dearth_ui/lib', 'packages/dearth_ui/lib']) {
    final d = Directory(p);
    if (d.existsSync()) return d;
  }
  throw StateError('cannot find packages/dearth_ui/lib (run from apps/dearth_app or the repo root)');
}

String _displayPath(File f, {required bool app}) {
  var p = f.path.replaceAll('\\', '/');
  if (p.startsWith('./')) p = p.substring(2);
  if (app) {
    const appPrefix = 'apps/dearth_app/';
    if (p.startsWith(appPrefix)) p = p.substring(appPrefix.length);
    return p;
  }
  if (p.startsWith('../../')) p = p.substring(6);
  return p;
}

File _resolveAllowPath(String key) {
  final candidates = <String>[key];
  if (key.startsWith('lib/')) candidates.add('apps/dearth_app/$key');
  if (key.startsWith('packages/')) candidates.add('../../$key');
  for (final candidate in candidates) {
    final f = File(candidate);
    if (f.existsSync()) return f;
  }
  throw StateError('allowlist names $key, which does not exist');
}

List<Map<String, dynamic>> _sharedBlurCases() {
  for (final p in ['../../tool/blur_guard_cases.json', 'tool/blur_guard_cases.json']) {
    final f = File(p);
    if (f.existsSync()) return (jsonDecode(f.readAsStringSync()) as List).cast<Map<String, dynamic>>();
  }
  throw StateError('cannot find tool/blur_guard_cases.json');
}

/// Audited eager animation widget allowlist shared with check_invariants.py.
Map<String, List<String>> _sharedEagerAllow() {
  for (final p in ['../../tool/eager_guard_allow.json', 'tool/eager_guard_allow.json']) {
    final f = File(p);
    if (f.existsSync()) {
      final raw = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      return {for (final e in raw.entries) e.key: (e.value as List).cast<String>()};
    }
  }
  throw StateError('cannot find tool/eager_guard_allow.json');
}

void main() {
  test('PERF-6: no banned T1 drawing/layout patterns in app and dearth_ui code', () {
    final violations = <String>[];
    for (final (root, app) in [(_appLib(), true), (_uiLib(), false)]) {
      for (final f in root.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        violations.addAll(scanSource(_displayPath(f, app: app), f.readAsStringSync()));
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  test('PERF-6: the scanner catches synthetic violations and ignores comments/strings', () {
    for (final banned in [
      'BackdropFilter(filter: blur)',
      'ShaderMask(shaderCallback: c)',
      'ImageFilter.blur(sigmaX: 1)',
      'Image.network(url)',
      'SnapshotWidget(child: x)',
      'InkSparkle(splashColor: c)',
      'IntrinsicHeight(child: x)',
      'IntrinsicWidth(child: x)',
      'ListView(shrinkWrap: true)',
      'Ticker(tick)',
      'Timer.periodic(const Duration(milliseconds: 250), (_) {})',
      'Timer.periodic(const Duration(microseconds: 500000), (_) {})',
      'Timer.periodic(step, (_) {})',
      'MaskFilter.blur(BlurStyle.normal, 3)',
      'boxShadow: [BoxShadow(blurRadius: 12)]',
      'boxShadow: [BoxShadow(blurRadius: 0.5)]',
      'boxShadow: [BoxShadow(blurRadius: 0.8)]',
      'boxShadow: [BoxShadow(blurRadius: radius)]',
      'boxShadow: [BoxShadow(blurRadius: kBlur)]',
      'Opacity(opacity: 0.5, child: x)',
      'AnimatedOpacity(opacity: o, duration: d, child: x)',
      'AnimatedContainer(duration: d, child: x)',
      'AnimatedPositioned(duration: d, left: 0, child: x)',
      'AnimatedScale(scale: 1, duration: d, child: x)',
      'AnimatedRotation(turns: 1, duration: d, child: x)',
      'TweenAnimationBuilder<double>(tween: Tween(end: 1), duration: d, builder: b)',
      'TweenAnimationBuilder<double>(tween: t, builder: b)',
      'ClipRRect(borderRadius: r, child: ListView(children: []))',
      'ClipRRect(borderRadius: r, child: SingleChildScrollView(child: x))',
      'ClipRRect(borderRadius: r, child: GridView.count(crossAxisCount: 2))',
      'Image\n  .network(url)',
      'ImageFilter\n  .blur(sigmaX: 1)',
      'Ticker\n  (tick)',
      'Timer\n  .periodic(const Duration(milliseconds: 250), (_) {})',
      'Opacity\n  (opacity: 0.5, child: x)',
      'AnimatedOpacity\n  (opacity: o, duration: d, child: x)',
      'ListView(shrinkWrap:\n  true)',
    ]) {
      expect(scanSource('lib/x.dart', banned), isNotEmpty, reason: banned);
    }
    expect(scanSource('lib/x.dart', 'Timer.periodic(const Duration(seconds: 1), (_) {})'), isEmpty);
    expect(scanSource('lib/x.dart', 'Timer.periodic(const Duration(milliseconds: 1000), (_) {})'), isEmpty);
    expect(scanSource('lib/x.dart', 'Timer.periodic(const Duration(microseconds: 1000000), (_) {})'), isEmpty);
    expect(scanSource('lib/x.dart', 'const beat = Duration(milliseconds: 1300);\nTimer.periodic(beat, (_) {})'), isEmpty);
    expect(scanSource('lib/x.dart', 'static const Duration beat = Duration(seconds: 2);\nTimer.periodic(beat, (_) {})'), isEmpty);
    expect(scanSource('lib/x.dart', 'static const _step = Duration(milliseconds: 250);\nTimer.periodic(_step, (_) {})'), isNotEmpty);
    expect(scanSource('lib/x.dart', 'const int kStep = 330;\nTimer.periodic(const Duration(milliseconds: kStep), (_) {})'), isNotEmpty);
    expect(scanSource('lib/x.dart', 'ClipRRect(borderRadius: r, child: Text("x"))'), isEmpty);
    expect(scanSource('lib/x.dart', 'ClipRRect(borderRadius: r, child: ClipRRect(child: Text("x")))'), isEmpty);
    expect(
      scanSource('lib/x.dart', 'final a = 1;\nOpacity\n  (opacity: 0.5, child: x);'),
      contains('lib/x.dart:2: Opacity( banned (no Opacity over large subtrees)'),
    );
    expect(scanSource('packages/dearth_ui/lib/src/widgets/x.dart', 'Opacity(opacity: 0.5, child: x)'), isNotEmpty);
    expect(scanSource('packages/dearth_ui/lib/src/widgets/x.dart', 'Ticker(tick)'), isNotEmpty);
    expect(scanSource('packages/dearth_ui/lib/src/widgets/x.dart', 'shrinkWrap: true'), isNotEmpty);
    expect(scanSource('lib/x.dart', '// Opacity(opacity: 0)\n/* BackdropFilter(filter: f) */'), isEmpty);
    expect(scanSource('lib/x.dart', '/* outer /* nested */ Image.network(url) */'), isEmpty);
    expect(scanSource('lib/x.dart', "final a = 'Image.network(url)';\nfinal b = r\"Opacity(\";"), isEmpty);
    expect(scanSource('lib/x.dart', "final s = '''\nBackdropFilter(filter: f)\n''';"), isEmpty);
    expect(scanSource('lib/x.dart', "final s = '\${Opacity(opacity: 0.5, child: x)}';"), isNotEmpty);
    expect(scanSource('lib/x.dart', "final s = r'\${Opacity(opacity: 0.5, child: x)}';"), isEmpty);
    expect(scanSource('lib/x.dart', "final s = '\${'\${Opacity(opacity: 0.5, child: x)}'}';"), isNotEmpty);
    expect(scanSource('lib/x.dart', 'const CustomPaint(painter: P(), child: Text("x"))'), isEmpty);
    expect(scanSource('lib/x.dart', 'AmbientTicker(this, tick);'), isEmpty);
    expect(scanSource('lib/x.dart', 'DAnimatedPositioned(duration: d, left: 0, child: x)'), isEmpty);
    expect(scanSource('lib/x.dart', 'DAnimatedScale(scale: 1, duration: d, child: x)'), isEmpty);
    expect(scanSource('lib/x.dart', 'DTweenBuilder(tween: Tween(end: 1), duration: d, builder: b)'), isEmpty);
    expect(scanSource('lib/x.dart', 'ClipRRect(borderRadius: r, child: Text("x"))'), isEmpty);
    expect(scanSource('lib/x.dart', 'ClipRRect(borderRadius: r, child: ClipRRect(child: Text("x")))'), isEmpty);
    expect(scanSource('lib/x.dart', 'ClipRRect(\n  borderRadius: r,\n  child: GridView.count(crossAxisCount: 2),\n)'), isNotEmpty);
    // blurRadius: zero literals and the tier gate are allowed; decimals and
    // variables are not; the token file's exact expressions are allowlisted.
    expect(scanSource('lib/x.dart', 'boxShadow: [BoxShadow(blurRadius: 0)]'), isEmpty);
    expect(scanSource('lib/x.dart', 'boxShadow: [BoxShadow(blurRadius: 0.0)]'), isEmpty);
    expect(scanSource('lib/x.dart', 'if (t.elevation.blur) Shadow(blurRadius: 12) else Shadow()'), isEmpty);
    expect(scanSource('lib/x.dart', 'boxShadow: [BoxShadow(blurRadius: t.elevation.blur)]'), isEmpty);
    expect(scanSource('packages/dearth_ui/lib/src/tokens/metrics.dart', 'BoxShadow(blurRadius: blur ? 8 * scale : 0)'), isEmpty);
    expect(scanSource('packages/dearth_ui/lib/src/tokens/metrics.dart', 'BoxShadow(blurRadius: 0.5)'), isNotEmpty);
  });

  test('PERF-6: blur guard cases match the shared Python/Dart table', () {
    for (final c in _sharedBlurCases()) {
      final path = (c['path'] as String).replaceFirst(RegExp(r'^apps/dearth_app/'), '');
      final got = scanSource(path, c['source'] as String);
      expect(got.isNotEmpty, c['fail'] as bool, reason: '${c['name']}: $got');
    }
  });

  test('PERF-6: allowlisted exceptions are scoped, real and current', () {
    expect(scanSource('lib/features/toybox/games/bubbles.dart', 'RadialGradient(colors: c)'), isEmpty, reason: 'allowlisted animated art');
    expect(scanSource('lib/features/toybox/games/bubbles.dart', 'BackdropFilter(filter: f)'), isNotEmpty, reason: 'allowlist is per rule');
    expect(scanSource('lib/features/meals/recipe_sheet.dart', 'Opacity(opacity: 0.4, child: x)'), isEmpty);
    expect(scanSource('lib/features/doorbell/doorbell.dart', 'TweenAnimationBuilder<double>(tween: t, builder: b)'), isEmpty, reason: 'audited transient entrance');
    expect(scanSource('lib/features/doorbell/doorbell.dart', 'AnimatedContainer(duration: d, child: x)'), isNotEmpty, reason: 'eager allowlist is per widget');
    expect(scanSource('lib/features/meals/recipe_sheet.dart', 'Opacity\n  (opacity: 0.4, child: x)'), isEmpty);
    expect(
      scanSource('lib/features/meals/recipe_sheet.dart', 'Opacity(opacity: 0.4, child: x)\nOpacity(opacity: 0.4, child: y)'),
      isNotEmpty,
      reason: 'allowlist counts audited calls, not the whole file',
    );
    expect(scanSource('lib/features/meals/recipe_sheet.dart', 'AnimatedOpacity(opacity: o, duration: d, child: x)'), isNotEmpty);
    expect(scanSource('lib/features/toybox/games/biglittle.dart', 'AnimatedOpacity(opacity: o, duration: d, child: x)'), isNotEmpty);
    expect(scanSource('lib/features/toybox/games/biglittle.dart', 'Opacity(opacity: o, child: x)'), isNotEmpty);
    expect(scanSource('lib/features/toybox/games/paint.dart', 'AnimatedContainer(duration: d, child: x)'), isNotEmpty);
    expect(scanSource('lib/app/reminders.dart', 'TweenAnimationBuilder<double>(tween: t, duration: d, builder: b)'), isEmpty);
    expect(scanSource('lib/app/reminders.dart', 'AnimatedContainer(duration: d, child: x)'), isNotEmpty);
    expect(scanSource('packages/dearth_ui/lib/src/charts/charts.dart', 'LinearGradient(colors: c); CustomPaint(painter: p);'), isEmpty);
    expect(scanSource('packages/dearth_ui/lib/src/widgets/controls.dart', 'Opacity(opacity: 0.45, child: x)'), isEmpty);
    expect(
      scanSource('packages/dearth_ui/lib/src/widgets/controls.dart', 'Opacity(opacity: 0.45, child: x); Opacity(opacity: 0.45, child: y)'),
      isNotEmpty,
      reason: 'second Opacity in controls.dart',
    );
    // An unrelated allowlist entry does not bypass the file-level gradient rule.
    expect(
      scanSource('lib/features/calendar/views/time_grid.dart', 'LinearGradient(colors: c); CustomPaint(painter: p);'),
      contains(contains('lib/features/calendar/views/time_grid.dart:1: gradients drawn live in CustomPaint')),
    );
    // DStillPaint must be a real painter call, not just a mention or comment.
    const stillGradient = 'class P extends CustomPainter { void paint(Canvas c, Size s) { Paint()..shader = LinearGradient(colors: cs).createShader(s); } }\nfinal p = DStillPaint(painter: P());';
    expect(scanSource('lib/x.dart', stillGradient), isEmpty);
    expect(
      scanSource('lib/x.dart', '/* DStillPaint(painter: P()) */ class P extends CustomPainter { void paint(Canvas c, Size s) { LinearGradient(colors: cs); } }'),
      isNotEmpty,
    );
    // Per-painter: a live CustomPaint of a gradient painter is caught even
    // when another painter in the same file uses DStillPaint.
    const liveGradient = 'class P extends CustomPainter { void paint(Canvas c, Size s) { LinearGradient(colors: cs); } }\nclass Q extends CustomPainter { void paint(Canvas c, Size s) {} }\nfinal a = DStillPaint(painter: Q());\nfinal b = CustomPaint(painter: P());';
    expect(scanSource('lib/x.dart', liveGradient), isNotEmpty);
    const liveVariable = 'class P extends CustomPainter { void paint(Canvas c, Size s) { SweepGradient(colors: cs); } }\nfinal p = P();\nfinal b = CustomPaint(painter: p);';
    expect(scanSource('lib/x.dart', liveVariable), isNotEmpty);
    const staticSweep = 'class P extends CustomPainter { void paint(Canvas c, Size s) { SweepGradient(colors: cs); } }\nfinal p = DStillPaint(painter: P());';
    expect(scanSource('lib/x.dart', staticSweep), isEmpty);
    const staticShader = 'class P extends CustomPainter { void paint(Canvas c, Size s) { final sh = Gradient.sweep(colors: cs); c.drawRect(s, Paint()..shader = sh); } }\nfinal p = DStillPaint(painter: P());';
    expect(scanSource('lib/x.dart', staticShader), isEmpty);
    const liveShader = 'class P extends CustomPainter { void paint(Canvas c, Size s) { final sh = Gradient.radial(colors: cs); c.drawRect(s, Paint()..shader = sh); } }\nfinal b = CustomPaint(painter: P());';
    expect(scanSource('lib/x.dart', liveShader), isNotEmpty);
    const mixed = 'class P extends CustomPainter { void paint(Canvas c, Size s) { LinearGradient(colors: cs); } }\nclass Q extends CustomPainter { void paint(Canvas c, Size s) {} }\nfinal a = DStillPaint(painter: P());\nfinal b = CustomPaint(painter: Q());';
    expect(scanSource('lib/x.dart', mixed), isEmpty);
    // A gradient outside any DStillPaint painter is caught even if the file
    // has a DStillPaint call.
    expect(
      scanSource('lib/x.dart', 'final p = DStillPaint(painter: painter); final g = LinearGradient(colors: c); final b = CustomPaint(painter: painter);'),
      isNotEmpty,
    );
    expect(
      scanSource('lib/x.dart', '/* DStillPaint(painter: painter) */ final g = LinearGradient(colors: c); CustomPaint(painter: painter);'),
      isNotEmpty,
    );

    for (final entry in _allow.entries) {
      final file = _resolveAllowPath(entry.key);
      final code = scrubDart(file.readAsStringSync());
      final compactCode = code.replaceAll(RegExp(r'\s+'), '');
      for (final ruleEntry in entry.value.entries) {
        expect(_ruleLabels, contains(ruleEntry.key), reason: '${entry.key} allowlists unknown rule ${ruleEntry.key}');
        expect(ruleEntry.value, isNotEmpty, reason: '${entry.key} ${ruleEntry.key}');
        for (final token in ruleEntry.value) {
          if (ruleEntry.key == r'blurRadius:') {
            final expressions = _blurExpressions(code).map(_compact).toSet();
            expect(expressions, contains(_compact(token)), reason: 'stale allowlist expression "$token" in ${entry.key}');
          } else {
            final compactToken = token.replaceAll(RegExp(r'\s+'), '');
            expect(code.contains(token) || (compactToken.isNotEmpty && compactCode.contains(compactToken)), isTrue,
                reason: 'stale allowlist token "$token" in ${entry.key}');
          }
        }
      }
    }
    for (final entry in _opacityAllow.entries) {
      final file = _resolveAllowPath(entry.key);
      final code = scrubDart(file.readAsStringSync());
      for (final ruleEntry in entry.value.entries) {
        expect(_ruleLabels, contains(ruleEntry.key), reason: '${entry.key} allowlists unknown rule ${ruleEntry.key}');
        expect(ruleEntry.value, greaterThan(0), reason: '${entry.key} ${ruleEntry.key}');
        final re = _rules.firstWhere((r) => r.$1 == ruleEntry.key).$2;
        expect(re.allMatches(code).length, ruleEntry.value, reason: 'stale allowlist count for ${ruleEntry.key} in ${entry.key}');
      }
    }
  });

  test('PERF-1/PERF-4: settled scenes pass their painters into DStillPaint and story shadows use tokens', () {
    final settled = {
      'lib/features/toybox/games/differences.dart': ['_Backdrop'],
      'lib/features/toybox/games/paint.dart': ['_PaperPainter', '_SheetPainter'],
      'lib/features/toybox/games/storytime.dart': ['StoryScenePainter'],
      'lib/features/kids/sticker_book.dart': ['ScenePainter'],
    };
    for (final e in settled.entries) {
      final source = File(e.key).readAsStringSync();
      for (final painter in e.value) {
        expect(
          RegExp('(?<![A-Za-z0-9_])DStillPaint\\s*\\([^;{}]*\\bpainter\\s*:\\s*(?:const\\s+)?${RegExp.escape(painter)}\\b').hasMatch(source),
          isTrue,
          reason: '${e.key} must pass $painter into DStillPaint',
        );
        expect(
          RegExp('(?<![A-Za-z0-9_])CustomPaint\\s*\\([^;{}]*\\bpainter\\s*:\\s*(?:const\\s+)?${RegExp.escape(painter)}\\b').hasMatch(source),
          isFalse,
          reason: '${e.key} must not draw $painter live in CustomPaint',
        );
      }
    }
    final story = File('lib/features/toybox/games/storytime.dart').readAsStringSync();
    expect(story, isNot(contains('blurRadius:')), reason: 'Story Time shadows follow the tier');
  });

  testWidgets('PERF-2: Hop, Wiggle and PictureTile mount no implicit animation controllers at rest', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildThemeData(DTheme(colors: DColors.light, scale: 1, displayClass: DisplayClass.wallL, policy: TierPolicy.of(PerfTier.t1))),
      home: Scaffold(
        body: Center(
          child: PictureTile(
            id: 'tile',
            label: 'Picture',
            size: 120,
            onTap: () {},
            child: const SizedBox(width: 40, height: 40),
          ),
        ),
      ),
    ));
    expect(find.byWidgetPredicate((w) => w is TweenAnimationBuilder), findsNothing);
    expect(find.byType(AnimatedContainer), findsNothing, reason: 'PictureTile uses lazy DAnimatedBox');

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Center(
          child: Hop(count: 1, child: Wiggle(count: 1, child: SizedBox(width: 50, height: 50))),
        ),
      ),
    ));
    expect(find.byWidgetPredicate((w) => w is TweenAnimationBuilder), findsNWidgets(2));
    await tester.pumpAndSettle();
  });
}
