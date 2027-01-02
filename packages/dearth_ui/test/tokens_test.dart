import 'dart:math' as math;

import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

double contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  group('SPEC §6.2 display classes', () {
    test('the four reference viewports classify as specified', () {
      expect(resolveDisplayClass(const Size(1777, 1000)), DisplayClass.wallL);
      expect(resolveDisplayClass(const Size(1000, 1777)), DisplayClass.wallP);
      expect(resolveDisplayClass(const Size(1280, 800)), DisplayClass.wallL);
      expect(resolveDisplayClass(const Size(1180, 820)), DisplayClass.tablet);
      expect(resolveDisplayClass(const Size(390, 844)), DisplayClass.phone);
    });

    test('§11.2 the 27" kitchen frame at room distance has uiScale ≈ 1', () {
      final s = computeUiScale(logicalSize: const Size(1777, 1000), devicePixelRatio: 1.08, displayClass: DisplayClass.wallL, diagonalInches: 27);
      expect(s, closeTo(1.0, 0.03));
    });

    test('§11.2 viewing distance and the user slider scale text', () {
      double scale(ViewingDistance d, [double user = 1]) =>
          computeUiScale(logicalSize: const Size(1777, 1000), devicePixelRatio: 1.08, displayClass: DisplayClass.wallL, distance: d, userScale: user);
      expect(scale(ViewingDistance.far), greaterThan(scale(ViewingDistance.room)));
      expect(scale(ViewingDistance.near), lessThan(scale(ViewingDistance.room)));
      expect(scale(ViewingDistance.room, 1.2), closeTo(1.2, 0.001));
    });

    test('§6.2 tier detection', () {
      expect(detectTier(totalRamMb: 2048), PerfTier.t1);
      expect(detectTier(lowRamDevice: true), PerfTier.t1);
      expect(detectTier(totalRamMb: 4096), PerfTier.t2);
      expect(detectTier(isDesktop: true), PerfTier.t3);
      expect(detectTier(totalRamMb: 2048, override: 't3'), PerfTier.t3);
      expect(TierPolicy.of(PerfTier.t1).blurAllowed, isFalse);
      expect(TierPolicy.of(PerfTier.t1).ambientFps, 30);
    });

    test('§12.3 T1 shadows are flat offsets (no blur pass)', () {
      const shadow = Color(0xFF000000);
      final blurred = const DElevation(shadow, 1.5).e1.first;
      final flat = const DElevation(shadow, 1.5, blur: false).e1.first;
      expect(blurred.blurRadius, 8 * 1.5);
      expect(flat.blurRadius, 0);
      expect(flat.offset, blurred.offset);
      expect(const DElevation(shadow, 1.5, blur: false).e2.first.blurRadius, 0);
    });
  });

  group('SPEC §11.9 contrast (WCAG 2.2 AA)', () {
    // Every mode and every accessibility palette transform: high contrast
    // and color-blind-safe both recompute ink on the semantic fills.
    for (final mode in DThemeMode.values) {
      for (final highContrast in const [false, true]) {
        for (final colorBlind in const [false, true]) {
          final c = DColors.of(mode, highContrast: highContrast, colorBlind: colorBlind);
          final label = '${mode.name}${highContrast ? ' high-contrast' : ''}${colorBlind ? ' color-blind' : ''}';

          test('$label: ink on success/warning/danger fills meets AA', () {
            expect(contrast(c.onSuccess, c.success), greaterThanOrEqualTo(4.5), reason: 'onSuccess');
            expect(contrast(c.onWarning, c.warning), greaterThanOrEqualTo(4.5), reason: 'warning pair');
            expect(contrast(c.onDanger, c.danger), greaterThanOrEqualTo(4.5), reason: 'onDanger');
          });

          test('$label: accent buttons are legible', () {
            expect(contrast(c.onAccent, c.accent), greaterThanOrEqualTo(4.5));
          });

          test('$label: every button tone meets AA on its real background', () {
            final pairs = <String, (Color, Color)>{
              'primary': (c.onAccent, c.accent),
              'tonal': (c.isDark ? c.inkPrimary : c.accent, c.accentTint),
              'neutral': (c.inkPrimary, c.surfaceSunken),
              'outline on surface': (c.inkPrimary, c.surface),
              'outline on raised': (c.inkPrimary, c.surfaceRaised),
              'ghost on surface': (c.mode == DThemeMode.night ? c.inkPrimary : c.accent, c.surface),
              'ghost on raised': (c.mode == DThemeMode.night ? c.inkPrimary : c.accent, c.surfaceRaised),
              'ghost icon on surface': (c.mode == DThemeMode.night ? c.inkPrimary : c.inkSecondary, c.surface),
              'ghost icon on raised': (c.mode == DThemeMode.night ? c.inkPrimary : c.inkSecondary, c.surfaceRaised),
              'danger': (c.onDanger, c.danger),
            };
            for (final e in pairs.entries) {
              expect(contrast(e.value.$1, e.value.$2), greaterThanOrEqualTo(4.5), reason: e.key);
            }
          });

          test('$label: body ink is legible on every surface', () {
            for (final bg in [c.surface, c.surfaceRaised, c.surfaceSunken]) {
              expect(contrast(c.inkPrimary, bg), greaterThanOrEqualTo(4.5), reason: 'primary on $bg');
              // Night's base palette is dim by design (SPEC §11.9); its
              // high-contrast palette and its semantic on-colors meet AA.
              if (mode != DThemeMode.night || highContrast) {
                expect(contrast(c.inkSecondary, bg), greaterThanOrEqualTo(4.5), reason: 'secondary on $bg');
                expect(contrast(c.inkTertiary, bg), greaterThanOrEqualTo(4.5), reason: 'tertiary on $bg');
              }
            }
          });

          test('$label: status fills stand out on cards and surface', () {
            for (final bg in [c.surface, c.surfaceRaised]) {
              if (mode != DThemeMode.night || highContrast) {
                expect(contrast(c.success, bg), greaterThanOrEqualTo(4.5), reason: 'success on $bg');
                expect(contrast(c.warning, bg), greaterThanOrEqualTo(3), reason: 'warning on $bg');
                expect(contrast(c.danger, bg), greaterThanOrEqualTo(4.5), reason: 'danger on $bg');
              }
            }
          });
        }
      }

      for (final highContrast in const [false, true]) {
        for (final colorBlind in const [false, true]) {
          test('${mode.name}${highContrast ? ' high-contrast' : ''}${colorBlind ? ' color-blind' : ''}: person ink on person tints meets AA', () {
            final c = DColors.of(mode, highContrast: highContrast, colorBlind: colorBlind);
            for (var i = 0; i < kProfileColors.length; i++) {
              final p = PersonColors.of(i, c);
              expect(contrast(p.ink, p.tint), greaterThanOrEqualTo(4.5), reason: 'color $i');
            }
          });
        }
      }
    }

    test('night keeps its dim amber clock ink readable', () {
      expect(contrast(DColors.night.inkPrimary, DColors.night.surface), greaterThanOrEqualTo(4.5));
    });

    test('color-blind-safe night palette derives dark ink on its light fills (UX-4)', () {
      final cb = DColors.of(DThemeMode.night, colorBlind: true);
      expect(cb.success, isNot(DColors.night.success));
      expect(contrast(cb.onSuccess, cb.success), greaterThanOrEqualTo(4.5));
      expect(contrast(cb.onWarning, cb.warning), greaterThanOrEqualTo(4.5));
      expect(contrast(cb.onDanger, cb.danger), greaterThanOrEqualTo(4.5));
    });

    test('inkOnColor picks whichever of black/white has at least 4.5:1 (UX-5)', () {
      for (final bg in const [Color(0xFF4FB3F6), Color(0xFFF5B800), Color(0xFF5CC46B), Color(0xFFF06BA8), Color(0xFF5058A8)]) {
        expect(contrast(inkOnColor(bg), bg), greaterThanOrEqualTo(4.5));
      }
    });

    test('high contrast and color-blind-safe palettes raise contrast (FR-SET-04)', () {
      final hc = DColors.light.higherContrast();
      expect(contrast(hc.inkTertiary, hc.surface), greaterThanOrEqualTo(7));
      final cb = DColors.light.colorBlindSafe();
      expect(cb.success, isNot(DColors.light.success));
      expect(cb.danger, isNot(DColors.light.danger));
      // Night high contrast is not a no-op: ink and status fills meet AA.
      final nightHc = DColors.night.higherContrast();
      expect(contrast(nightHc.inkTertiary, nightHc.surface), greaterThanOrEqualTo(4.5));
      expect(contrast(nightHc.danger, nightHc.surface), greaterThanOrEqualTo(4.5));
      expect(contrast(nightHc.onDanger, nightHc.danger), greaterThanOrEqualTo(4.5));
      // Both transforms compose (high contrast + color-blind).
      final both = DColors.of(DThemeMode.night, highContrast: true, colorBlind: true);
      expect(contrast(both.inkSecondary, both.surface), greaterThanOrEqualTo(4.5));
      expect(contrast(both.onWarning, both.warning), greaterThanOrEqualTo(4.5));
      expect(contrast(both.onDanger, both.danger), greaterThanOrEqualTo(4.5));
    });
  });

  group('§11.9 component ink tokens', () {
    test('buildThemeData ColorScheme.onError follows the palette onDanger ink', () {
      for (final mode in DThemeMode.values) {
        for (final highContrast in const [false, true]) {
          for (final colorBlind in const [false, true]) {
            final c = DColors.of(mode, highContrast: highContrast, colorBlind: colorBlind);
            final dt = DTheme(colors: c, scale: 1, displayClass: DisplayClass.wallL, policy: TierPolicy.of(PerfTier.t2));
            final scheme = buildThemeData(dt).colorScheme;
            expect(scheme.error, c.danger);
            expect(scheme.onError, c.onDanger, reason: '${mode.name} highContrast=$highContrast colorBlind=$colorBlind');
            expect(contrast(scheme.onError, scheme.error), greaterThanOrEqualTo(4.5));
          }
        }
      }
    });
  });

  group('FR-SET-04 independent text scale', () {
    test('textScale multiplies type without changing layout scale', () {
      final base = DTheme(colors: DColors.light, scale: 1, displayClass: DisplayClass.wallL, policy: TierPolicy.of(PerfTier.t1));
      final larger = base.copyWith(textScale: 1.3);
      expect(larger.text.body.fontSize! / base.text.body.fontSize!, closeTo(1.3, 0.05));
      expect(larger.scale, 1);
      final scaled = base.copyWith(scale: 0.8, textScale: 1.3);
      expect(scaled.text.body.fontSize!, closeTo(base.text.body.fontSize! * 0.8 * 1.3, 1.0));
    });
  });
}
