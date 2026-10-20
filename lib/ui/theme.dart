import 'package:flutter/material.dart';

ThemeMode appThemeMode(String value) => switch (value) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  _ => ThemeMode.system,
};

bool isDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

Color secondaryText(BuildContext context) =>
    isDark(context) ? const Color(0xffb7c4d8) : const Color(0xff65738a);

List<Color> ambientColors(BuildContext context) => isDark(context)
    ? const [Color(0xff101827), Color(0xff12232c), Color(0xff241a30)]
    : const [Color(0xffe9edf9), Color(0xffedf5f8), Color(0xfff5edf9)];

BoxDecoration glassDecoration(
  BuildContext context, {
  double radius = 28,
  bool dark = false,
  bool prominent = false,
}) {
  final night = isDark(context);
  final reduced = MediaQuery.highContrastOf(context);
  return BoxDecoration(
    color: reduced
        ? (dark || night ? const Color(0xff202b3d) : Colors.white)
        : null,
    gradient: reduced
        ? null
        : LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: dark
                ? [
                    Colors.black.withValues(alpha: .36),
                    Colors.black.withValues(alpha: .22),
                  ]
                : night
                ? [
                    const Color(0xff28364b).withValues(alpha: .92),
                    const Color(0xff1a2537).withValues(alpha: .88),
                  ]
                : [
                    Colors.white.withValues(alpha: .7),
                    Colors.white.withValues(alpha: prominent ? .32 : .52),
                  ],
          ),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: Colors.white.withValues(
        alpha: dark
            ? .22
            : night
            ? .14
            : .8,
      ),
      width: .8,
    ),
  );
}

ThemeData createAppTheme(Color accent, Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final surface = dark ? const Color(0xff101827) : const Color(0xffedf2f8);
  final foreground = dark ? const Color(0xffe7edf7) : const Color(0xff202b3d);
  // Keep custom accents legible on dark glass, including the darker presets.
  final hsl = HSLColor.fromColor(accent);
  final primary = dark && hsl.lightness < .68
      ? hsl.withLightness(.68).toColor()
      : accent;
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    // Snapshot glass-heavy routes during Android transitions while keeping
    // interactive predictive back support.
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {
        ...const PageTransitionsTheme().builders,
        TargetPlatform.android:
            const PredictiveBackFullscreenPageTransitionsBuilder(),
      },
    ),
    colorScheme: ColorScheme.fromSeed(
      seedColor: accent,
      brightness: brightness,
      primary: primary,
      surface: surface,
      onSurface: foreground,
    ),
    scaffoldBackgroundColor: surface,
    fontFamily: 'PingFang SC',
    textTheme: (dark ? ThemeData.dark() : ThemeData.light()).textTheme.apply(
      bodyColor: foreground,
      displayColor: foreground,
    ),
    splashFactory: NoSplash.splashFactory,
    dividerColor: dark ? const Color(0x338eabc8) : const Color(0x1165738a),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark
          ? Colors.black.withValues(alpha: .22)
          : Colors.white.withValues(alpha: .52),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(18),
        borderSide: BorderSide.none,
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: dark
          ? Colors.white.withValues(alpha: .08)
          : Colors.white.withValues(alpha: .45),
      side: BorderSide.none,
      shape: const StadiumBorder(),
    ),
  );
}
