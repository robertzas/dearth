import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/painting.dart';

/// Visual themes (SPEC §11.6).
enum DThemeMode { light, evening, night }

/// Color tokens for one theme (SPEC §11.3, "Warm Daylight").
@immutable
class DColors {
  const DColors({
    required this.mode,
    required this.surface,
    required this.surfaceRaised,
    required this.surfaceSunken,
    required this.inkPrimary,
    required this.inkSecondary,
    required this.inkTertiary,
    required this.outline,
    required this.accent,
    required this.onAccent,
    required this.accentTint,
    required this.success,
    required this.warning,
    required this.danger,
    this.onSuccess = const Color(0xFFFFFFFF),
    this.onWarning = const Color(0xFFFFFFFF),
    this.onDanger = const Color(0xFFFFFFFF),
    required this.shadow,
    required this.scrim,
    required this.vizRain,
    required this.vizSun,
    required this.vizWarm,
    required this.vizCool,
    required this.vizUv,
  });

  final DThemeMode mode;
  final Color surface;
  final Color surfaceRaised;
  final Color surfaceSunken;
  final Color inkPrimary;
  final Color inkSecondary;
  final Color inkTertiary;
  final Color outline;
  final Color accent;
  final Color onAccent;

  /// Selected/active backgrounds (chips, nav items).
  final Color accentTint;
  final Color success;
  final Color warning;
  final Color danger;

  /// Legible ink on solid success/warning/danger fills (SPEC §11.9).
  final Color onSuccess;
  final Color onWarning;
  final Color onDanger;
  final Color shadow;
  final Color scrim;

  /// Data-visualization colors (weather charts, progress).
  final Color vizRain;
  final Color vizSun;
  final Color vizWarm;
  final Color vizCool;
  final Color vizUv;

  bool get isDark => mode != DThemeMode.light;

  Color tintOf(Color c, [double amount = 0.14]) => Color.alphaBlend(c.withValues(alpha: isDark ? amount * 1.6 : amount), surfaceRaised);

  static const light = DColors(
    mode: DThemeMode.light,
    surface: Color(0xFFF7F4EE),
    surfaceRaised: Color(0xFFFFFFFF),
    surfaceSunken: Color(0xFFEFEAE1),
    inkPrimary: Color(0xFF1E1C24),
    inkSecondary: Color(0xFF5E5A66),
    inkTertiary: Color(0xFF6B6672),
    outline: Color(0xFFE2DCD1),
    // Darkened from #5B5BD6 so accent text on accentTint (tonal buttons)
    // reaches WCAG AA 4.5:1 (was 4.44:1) (UX-13/M6).
    accent: Color(0xFF5555CC),
    onAccent: Color(0xFFFFFFFF),
    accentTint: Color(0xFFE9E8FA),
    success: Color(0xFF1F7A4D),
    warning: Color(0xFF8A5A00),
    danger: Color(0xFFB3261E),
    shadow: Color(0x261E1C24),
    scrim: Color(0x991E1C24),
    vizRain: Color(0xFF3D8FE0),
    vizSun: Color(0xFFF2B33D),
    vizWarm: Color(0xFFF2795D),
    vizCool: Color(0xFF3D9BE9),
    vizUv: Color(0xFF9B6CF0),
  );

  static const evening = DColors(
    mode: DThemeMode.evening,
    surface: Color(0xFF14161C),
    surfaceRaised: Color(0xFF1D2029),
    surfaceSunken: Color(0xFF0F1116),
    inkPrimary: Color(0xFFF2F0EC),
    inkSecondary: Color(0xFFA9A6B2),
    inkTertiary: Color(0xFF8B8897),
    outline: Color(0xFF2C3040),
    accent: Color(0xFF8E8CF5),
    onAccent: Color(0xFF14161C),
    accentTint: Color(0xFF2A2B48),
    success: Color(0xFF4CC38A),
    warning: Color(0xFFF5B85A),
    danger: Color(0xFFF07470),
    onSuccess: Color(0xFF000000),
    onWarning: Color(0xFF000000),
    onDanger: Color(0xFF000000),
    shadow: Color(0x66000000),
    scrim: Color(0xB3000000),
    vizRain: Color(0xFF5FA8F0),
    vizSun: Color(0xFFF5C25A),
    vizWarm: Color(0xFFF59478),
    vizCool: Color(0xFF6BB3F2),
    vizUv: Color(0xFFB28EF5),
  );

  /// Near-black with dim amber ink for dark rooms (night clock, kid room).
  static const night = DColors(
    mode: DThemeMode.night,
    surface: Color(0xFF000000),
    surfaceRaised: Color(0xFF0B0B0B),
    surfaceSunken: Color(0xFF000000),
    inkPrimary: Color(0xFFB8753A),
    inkSecondary: Color(0xFF6E4A2A),
    inkTertiary: Color(0xFF4A321D),
    outline: Color(0xFF1A1209),
    accent: Color(0xFF8A5A2E),
    onAccent: Color(0xFFFFFFFF),
    accentTint: Color(0xFF1A1007),
    success: Color(0xFF3C6B4C),
    warning: Color(0xFF8A6A2E),
    danger: Color(0xFF8A3A36),
    shadow: Color(0x00000000),
    scrim: Color(0xCC000000),
    vizRain: Color(0xFF4A5A70),
    vizSun: Color(0xFF8A6A2E),
    vizWarm: Color(0xFF8A4A30),
    vizCool: Color(0xFF3A5A70),
    vizUv: Color(0xFF5A4A70),
  );

  static DColors of(DThemeMode mode, {bool highContrast = false, bool colorBlind = false}) {
    var c = switch (mode) {
      DThemeMode.light => light,
      DThemeMode.evening => evening,
      DThemeMode.night => night,
    };
    if (highContrast) c = c.higherContrast();
    if (colorBlind) c = c.colorBlindSafe();
    return c;
  }

  DColors copyWith({
    Color? surface,
    Color? surfaceRaised,
    Color? surfaceSunken,
    Color? inkPrimary,
    Color? inkSecondary,
    Color? inkTertiary,
    Color? outline,
    Color? accent,
    Color? onAccent,
    Color? accentTint,
    Color? success,
    Color? warning,
    Color? danger,
    Color? onSuccess,
    Color? onWarning,
    Color? onDanger,
    Color? vizRain,
    Color? vizSun,
    Color? vizWarm,
    Color? vizCool,
    Color? vizUv,
  }) =>
      DColors(
        mode: mode,
        surface: surface ?? this.surface,
        surfaceRaised: surfaceRaised ?? this.surfaceRaised,
        surfaceSunken: surfaceSunken ?? this.surfaceSunken,
        inkPrimary: inkPrimary ?? this.inkPrimary,
        inkSecondary: inkSecondary ?? this.inkSecondary,
        inkTertiary: inkTertiary ?? this.inkTertiary,
        outline: outline ?? this.outline,
        accent: accent ?? this.accent,
        onAccent: onAccent ?? this.onAccent,
        accentTint: accentTint ?? this.accentTint,
        success: success ?? this.success,
        warning: warning ?? this.warning,
        danger: danger ?? this.danger,
        onSuccess: onSuccess ?? this.onSuccess,
        onWarning: onWarning ?? this.onWarning,
        onDanger: onDanger ?? this.onDanger,
        shadow: shadow,
        scrim: scrim,
        vizRain: vizRain ?? this.vizRain,
        vizSun: vizSun ?? this.vizSun,
        vizWarm: vizWarm ?? this.vizWarm,
        vizCool: vizCool ?? this.vizCool,
        vizUv: vizUv ?? this.vizUv,
      );

  /// WCAG-AA high contrast tokens (FR-SET-04).
  DColors higherContrast() => switch (mode) {
        DThemeMode.light => copyWith(
            surface: const Color(0xFFFFFFFF),
            surfaceRaised: const Color(0xFFFFFFFF),
            surfaceSunken: const Color(0xFFF0F0F0),
            inkPrimary: const Color(0xFF000000),
            inkSecondary: const Color(0xFF262626),
            inkTertiary: const Color(0xFF454545),
            outline: const Color(0xFF5A5A5A),
            accent: const Color(0xFF2F2F9E),
            accentTint: const Color(0xFFE2E2FA),
            success: const Color(0xFF0F5C34),
            warning: const Color(0xFF6B4600),
            danger: const Color(0xFF8F1414),
          )._withInkOnFills(),
        DThemeMode.evening => copyWith(
            surface: const Color(0xFF000000),
            surfaceRaised: const Color(0xFF101010),
            surfaceSunken: const Color(0xFF000000),
            inkPrimary: const Color(0xFFFFFFFF),
            inkSecondary: const Color(0xFFE0DEE8),
            inkTertiary: const Color(0xFFB8B5C2),
            outline: const Color(0xFF6C7080),
            accent: const Color(0xFFB4B2FF),
            accentTint: const Color(0xFF25264A),
            success: const Color(0xFF6FE0A8),
            warning: const Color(0xFFFFD27A),
            danger: const Color(0xFFFF9A96),
          )._withInkOnFills(),
        // Night is dim by design (SPEC §11.9), but high-contrast mode is an
        // accessibility request: warm amber ink and bright status fills meet
        // AA on the black surface instead of staying a no-op.
        DThemeMode.night => copyWith(
            inkPrimary: const Color(0xFFF2C48D),
            inkSecondary: const Color(0xFFD8A66C),
            inkTertiary: const Color(0xFFBE8A52),
            outline: const Color(0xFF7A5A32),
            accent: const Color(0xFFE8B36A),
            onAccent: const Color(0xFF000000),
            accentTint: const Color(0xFF2A1A0B),
            success: const Color(0xFF6FD69A),
            warning: const Color(0xFFF2C56B),
            danger: const Color(0xFFFF8A82),
          )._withInkOnFills(),
      };

  /// Color-blind-safe semantic palette (FR-SET-04, Okabe–Ito).
  DColors colorBlindSafe() => copyWith(
        success: mode == DThemeMode.light ? const Color(0xFF0072B2) : const Color(0xFF56B4E9),
        danger: mode == DThemeMode.light ? const Color(0xFFB34700) : const Color(0xFFE69F00),
        warning: mode == DThemeMode.light ? const Color(0xFF8A5A00) : const Color(0xFFF0E442),
        vizRain: const Color(0xFF0072B2),
        vizWarm: const Color(0xFFD55E00),
        vizCool: const Color(0xFF56B4E9),
        vizSun: const Color(0xFFE69F00),
        vizUv: const Color(0xFFCC79A7),
      )._withInkOnFills();

  /// Recomputes the ink on semantic fills after any palette transform: the
  /// Okabe–Ito and high-contrast colors can be light on dark themes, where
  /// the base theme's white ink would fail contrast (UX-4/UX-5).
  DColors _withInkOnFills() => copyWith(
        onSuccess: inkOnColor(success),
        onWarning: inkOnColor(warning),
        onDanger: inkOnColor(danger),
      );
}

/// Best legible ink (pure black or white) on a solid color, chosen by actual
/// WCAG contrast rather than a luminance guess (UX-4/UX-5).
Color inkOnColor(Color background) {
  final l = background.computeLuminance();
  final onBlack = (l + 0.05) / 0.05;
  final onWhite = 1.05 / (l + 0.05);
  return onBlack >= onWhite ? const Color(0xFF000000) : const Color(0xFFFFFFFF);
}

double _contrastOn(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

/// Ink for text on a colored [tint]: starts from [seed]'s hue shifted by
/// [shift] (negative darkens, positive lightens) and keeps stepping toward
/// black or white until WCAG AA 4.5:1 against [tint] is met (UX-13/M6).
Color inkOnTint(Color seed, Color tint, {required bool dark, double shift = 0}) {
  final hsl = HSLColor.fromColor(seed);
  var lightness = dark ? (hsl.lightness + shift).clamp(0.0, 0.85) : (hsl.lightness + shift).clamp(0.15, 1.0);
  var ink = hsl.withLightness(lightness).toColor();
  while (_contrastOn(ink, tint) < 4.5 && (dark ? lightness < 1.0 : lightness > 0.0)) {
    lightness = (lightness + (dark ? 0.02 : -0.02)).clamp(0.0, 1.0);
    ink = hsl.withLightness(lightness).toColor();
  }
  return ink;
}

/// The 12 profile colors (matches dearth_core `kProfilePalette`).
const List<Color> kProfileColors = [
  Color(0xFFF2795D), // Coral
  Color(0xFFF2B33D), // Amber
  Color(0xFF8CC152), // Lime
  Color(0xFF3CC59A), // Mint
  Color(0xFF26A9A0), // Teal
  Color(0xFF3D9BE9), // Sky
  Color(0xFF5B6CF2), // Indigo
  Color(0xFF9B6CF0), // Violet
  Color(0xFFEE6BA8), // Pink
  Color(0xFFE5484D), // Red
  Color(0xFFA8785A), // Brown
  Color(0xFF6B7A8F), // Slate
];

/// Derived colors for a person (SPEC §11.3: solid, tint, on-solid).
@immutable
class PersonColors {
  const PersonColors(this.solid, this.tint, this.onSolid, this.ink);

  factory PersonColors.of(int index, DColors theme) {
    final solid = kProfileColors[index % kProfileColors.length];
    if (theme.mode == DThemeMode.night) {
      // Night keeps hue but drops brightness so nothing glows in a dark room.
      final dim = HSLColor.fromColor(solid).withLightness(0.22).withSaturation(0.45).toColor();
      final tint = Color.alphaBlend(dim.withValues(alpha: 0.35), theme.surfaceRaised);
      final ink = inkOnTint(theme.inkPrimary, tint, dark: true);
      return PersonColors(dim, tint, theme.inkPrimary, ink);
    }
    final tint = Color.alphaBlend(solid.withValues(alpha: theme.isDark ? 0.22 : 0.14), theme.surfaceRaised);
    final onSolid = inkOnColor(solid);
    // Text on a tint: darken in light mode, lighten in dark mode, stepping
    // until AA 4.5:1 is met (UX-13/M6).
    final ink = inkOnTint(solid, tint, dark: theme.isDark, shift: theme.isDark ? 0.18 : -0.22);
    return PersonColors(solid, tint, onSolid, ink);
  }

  final Color solid;
  final Color tint;
  final Color onSolid;
  final Color ink;
}

/// Sticky-note colors (index stored on notes.color).
const List<Color> kNoteColors = [
  Color(0xFFFFF4B8),
  Color(0xFFFFD9C7),
  Color(0xFFD7F2D0),
  Color(0xFFD3E7FF),
  Color(0xFFEADCFF),
  Color(0xFFFFDDEA),
];

/// Ink for text on a sticky note (notes stay light in every theme).
const Color kNoteInk = Color(0xFF2A2630);
