import 'package:material_ui/material_ui.dart';

ThemeMode appThemeMode(String value) => switch (value) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  _ => ThemeMode.system,
};

bool isDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

Color secondaryText(BuildContext context) =>
    isDark(context) ? const Color(0xffc0d0dd) : const Color(0xff4a5e71);

List<Color> ambientColors(BuildContext context) => isDark(context)
    ? const [Color(0xff13253b), Color(0xff101a2b), Color(0xff27324b)]
    : const [Color(0xffd3e6ee), Color(0xffedf1fa), Color(0xffcadaec)];

BoxDecoration glassDecoration(
  BuildContext context, {
  double radius = 28,
  bool dark = false,
  bool prominent = false,
}) {
  final night = dark || isDark(context);
  final contrast = MediaQuery.highContrastOf(context);
  return BoxDecoration(
    color: contrast ? (night ? const Color(0xff182336) : Colors.white) : null,
    gradient: contrast
        ? null
        : LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: night
                ? const [Color(0xf02d4053), Color(0xe81b293d)]
                : [
                    Colors.white.withValues(alpha: .85),
                    const Color(0x9ce7eff9),
                  ],
          ),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: Colors.white.withValues(alpha: night ? .22 : .86),
      width: prominent ? 1.2 : .8,
    ),
  );
}

BoxDecoration selectionLens(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  final night = isDark(context);
  return BoxDecoration(
    borderRadius: BorderRadius.circular(32),
    gradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Color.alphaBlend(scheme.primary.withValues(alpha: .11), scheme.surface),
        Color.alphaBlend(scheme.primary.withValues(alpha: .23), scheme.surface),
      ],
    ),
    border: Border.all(color: Colors.white.withValues(alpha: night ? .32 : .9)),
    boxShadow: const [
      BoxShadow(color: Color(0x16314460), blurRadius: 5, offset: Offset(0, 2)),
    ],
  );
}

ThemeData createAppTheme(Color accent, Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final surface = dark ? const Color(0xff142034) : const Color(0xffe7eff5);
  final foreground = dark ? const Color(0xffe7edf7) : const Color(0xff202b3d);
  // Keep custom accents legible on dark glass, including the darker presets.
  final hsl = HSLColor.fromColor(accent);
  final primary = dark && hsl.lightness < .68
      ? hsl.withLightness(.68).toColor()
      : accent;
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    // Snapshot the glass pages only once navigation starts.
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {
        ...const PageTransitionsTheme().builders,
        TargetPlatform.android: const ZoomPageTransitionsBuilder(),
      },
    ),
    colorScheme: ColorScheme.fromSeed(
      seedColor: accent,
      brightness: brightness,
      primary: primary,
      onPrimary: primary.computeLuminance() > .179
          ? Colors.black
          : Colors.white,
      surface: surface,
      onSurface: foreground,
    ),
    scaffoldBackgroundColor: surface,
    textTheme: (dark ? ThemeData.dark() : ThemeData.light()).textTheme.apply(
      bodyColor: foreground,
      displayColor: foreground,
    ),
    splashFactory: NoSplash.splashFactory,
    dividerColor: dark ? const Color(0x338eabc8) : const Color(0x1165738a),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
    ),
    listTileTheme: ListTileThemeData(
      iconColor: primary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    navigationRailTheme: NavigationRailThemeData(
      indicatorColor: primary.withValues(alpha: .18),
      selectedIconTheme: IconThemeData(color: primary),
      selectedLabelTextStyle: TextStyle(
        color: primary,
        fontWeight: FontWeight.w600,
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Color.alphaBlend(primary.withValues(alpha: .24), surface)
              : surface.withValues(alpha: .65),
        ),
        side: WidgetStatePropertyAll(
          BorderSide(color: dark ? Colors.white24 : Colors.white),
        ),
      ),
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 5,
      activeTrackColor: primary,
      inactiveTrackColor: primary.withValues(alpha: .16),
      thumbColor: dark ? const Color(0xffd6e8f4) : Colors.white,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: const Color(0xf0253548),
      contentTextStyle: const TextStyle(color: Colors.white),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style:
          FilledButton.styleFrom(
            shape: const StadiumBorder(),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
          ).copyWith(
            backgroundBuilder: (context, states, child) => DecoratedBox(
              decoration: const ShapeDecoration(
                shape: StadiumBorder(
                  side: BorderSide(color: Color(0x65ffffff)),
                ),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x24ffffff),
                    Colors.transparent,
                    Color(0x140e2336),
                  ],
                ),
              ),
              child: child,
            ),
          ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        backgroundColor: (dark ? Colors.white : Colors.white70).withValues(
          alpha: dark ? .09 : .48,
        ),
        side: BorderSide(color: primary.withValues(alpha: .35)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? const Color(0x68101b30) : const Color(0xb0ffffff),
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(20),
        borderSide: BorderSide(color: primary.withValues(alpha: .25)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(20),
        borderSide: BorderSide(
          color: dark ? Colors.white24 : const Color(0x4438536f),
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: dark ? const Color(0xdb25364a) : const Color(0xc9ffffff),
      selectedColor: Color.alphaBlend(primary.withValues(alpha: .2), surface),
      side: BorderSide(color: dark ? Colors.white24 : Colors.white),
      shape: const StadiumBorder(),
    ),
  );
}

Widget glassForeground(BuildContext context, bool dark, Widget child) {
  if (!dark || isDark(context)) return child;
  return Theme(data: ThemeData.dark(useMaterial3: true), child: child);
}
