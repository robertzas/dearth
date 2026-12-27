import 'dart:io';

import 'package:dearth_app/features/toybox/games/game_widgets.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// PERF-6: static guards for the T1 rendering rules (SPEC §12), plus the
/// lazy-controller regression checks from PERF-2.
const Map<String, List<String>> _allow = {
  // Rhythmic game beats and calendar auto-scroll are gameplay, not idle UI.
  'lib/features/calendar/views/time_grid.dart': ['Timer.periodic(const Duration(milliseconds: 16)'],
  'lib/features/toybox/games/sequencer.dart': ['kSeqStepMs'],
  // Gradients inside animated game painters, where each frame draws bubbles/
  // particles anyway; their shaders are cached (PERF-3/PERF-11).
  'lib/features/toybox/games/bubbles.dart': ['LinearGradient', 'RadialGradient'],
  'lib/features/toybox/games/wordpop.dart': ['RadialGradient'],
  // Small leaf Opacity only (disabled controls, hidden labels, tiny chips).
  'lib/features/meals/recipe_sheet.dart': ['Opacity('],
  'lib/features/meals/recipe_card.dart': ['Opacity('],
  'lib/features/toybox/toybox_screen.dart': ['Opacity('],
  'lib/features/toybox/games/biglittle.dart': ['AnimatedOpacity'],
};

final List<(String, RegExp, String)> _rules = [
  (r'\bBackdropFilter\b', RegExp(r'\bBackdropFilter\b'), 'no runtime backdrop blur'),
  (r'\bShaderMask\b', RegExp(r'\bShaderMask\b'), 'no shader mask over subtrees'),
  (r'ImageFilter\.blur', RegExp(r'ImageFilter\.blur'), 'no runtime blur filter'),
  (r'Image\.network', RegExp(r'\bImage\.network\b'), 'picture blobs go through hubPicturesProvider'),
  (r'SnapshotWidget', RegExp(r'\bSnapshotWidget\b'), 'no SnapshotWidget'),
  (r'InkSparkle', RegExp(r'\bInkSparkle\b'), 'no ink sparkle on weak GPUs'),
  (r'IntrinsicHeight', RegExp(r'\bIntrinsicHeight\b'), 'no intrinsic layout passes'),
  (r'IntrinsicWidth', RegExp(r'\bIntrinsicWidth\b'), 'no intrinsic layout passes'),
  (r'shrinkWrap', RegExp(r'shrinkWrap\s*:\s*true'), 'no shrink-wrapped scrollables'),
  (r'Ticker(', RegExp(r'(?<![A-Za-z0-9_])Ticker\s*\('), 'use AmbientTicker, not a raw Ticker'),
  (r'sub-second Timer.periodic', RegExp(r'Timer\.periodic\(\s*(?:const\s+)?Duration\(\s*milliseconds:\s*(\d{1,3})\b'), 'no sub-second timers'),
  (r'blurRadius:', RegExp(r'blurRadius\s*:\s*[1-9]'), 'blur only behind t.elevation.blur'),
  (r'gradient CustomPaint', RegExp(r'CustomPaint\('), 'settled scene gradients use DStillPaint'),
];

List<String> scanSource(String path, String source) {
  final out = <String>[];
  final lines = source.split('\n');
  final allow = _allow[path] ?? const <String>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final trimmed = line.trim();
    if (trimmed.startsWith('//')) continue;
    for (final (label, re, why) in _rules) {
      if (label == 'gradient CustomPaint') continue; // file-level check below
      if (!re.hasMatch(line)) continue;
      if (label == r'blurRadius:' && line.contains('t.elevation.blur')) continue;
      if (allow.any(line.contains)) continue;
      out.add('$path:${i + 1}: $label banned ($why)');
    }
  }
  // A file with runtime gradients and CustomPaint must cache its scene or be
  // an animated game painter documented in the allowlist.
  if ((source.contains('LinearGradient') || source.contains('RadialGradient')) && source.contains('CustomPaint(') && !source.contains('DStillPaint') && allow.isEmpty) {
    out.add('$path: gradients drawn live in CustomPaint; use DStillPaint or allowlist it');
  }
  return out;
}

void main() {
  test('PERF-6: no banned T1 drawing/layout patterns in app code', () {
    final violations = <String>[];
    final root = Directory('lib');
    for (final f in root.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final path = f.path.replaceAll('\\', '/');
      violations.addAll(scanSource(path, f.readAsStringSync()));
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  test('PERF-6: the scanner catches synthetic violations', () {
    expect(scanSource('lib/x.dart', 'BackdropFilter(filter: blur)'), isNotEmpty);
    expect(scanSource('lib/x.dart', 'Image.network(url)'), isNotEmpty);
    expect(scanSource('lib/x.dart', 'Timer.periodic(const Duration(milliseconds: 250), (_) {})'), isNotEmpty);
    expect(scanSource('lib/x.dart', 'boxShadow: [BoxShadow(blurRadius: 12)]'), isNotEmpty);
    expect(scanSource('lib/x.dart', 'const CustomPaint(painter: P(), child: Text("x"))'), isEmpty);
    expect(scanSource('lib/features/toybox/games/bubbles.dart', 'RadialGradient('), isEmpty, reason: 'allowlisted animated art');
  });

  test('PERF-1/PERF-4: settled scenes paint through DStillPaint and story shadows use tokens', () {
    for (final path in [
      'lib/features/toybox/games/differences.dart',
      'lib/features/toybox/games/paint.dart',
      'lib/features/toybox/games/storytime.dart',
      'lib/features/kids/sticker_book.dart',
    ]) {
      final source = File(path).readAsStringSync();
      expect(source, contains('DStillPaint'), reason: path);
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
            tried: false,
            wiggles: 0,
            hops: 0,
            onTap: () {},
            child: const SizedBox(width: 40, height: 40),
          ),
        ),
      ),
    ));
    expect(find.byWidgetPredicate((w) => w is TweenAnimationBuilder), findsNothing);
    expect(find.byType(AnimatedContainer), findsNothing, reason: 'PictureTile uses lazy DAnimatedBox');

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: Hop(count: 1, child: Wiggle(count: 1, child: const SizedBox(width: 50, height: 50))),
        ),
      ),
    ));
    expect(find.byWidgetPredicate((w) => w is TweenAnimationBuilder), findsNWidgets(2));
    await tester.pumpAndSettle();
  });
}
