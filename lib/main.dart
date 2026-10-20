import 'dart:ui' as ui;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'core/state.dart';
import 'ui/components.dart';
import 'ui/home.dart';
import 'ui/search_history.dart';
import 'ui/servers.dart';
import 'ui/settings.dart';
import 'ui/page_visibility.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  try {
    Glass.program = await ui.FragmentProgram.fromAsset(
      'shaders/liquid_glass.frag',
    );
  } catch (_) {}
  final app = AppState(await SharedPreferences.getInstance());
  await app.load();
  runApp(JellumeApp(app: app));
}

class JellumeApp extends StatefulWidget {
  final AppState app;
  const JellumeApp({super.key, required this.app});
  @override
  State<JellumeApp> createState() => _JellumeAppState();
}

class _JellumeAppState extends State<JellumeApp> {
  final observer = BrowseRouteObserver();
  late int _accentColor;
  late ThemeData _theme;
  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    _accentColor = app.value('accentColor').toInt();
    _theme = _createTheme(Color(_accentColor));
    app.addListener(_updateTheme);
  }

  @override
  void didUpdateWidget(JellumeApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.app, app)) return;
    oldWidget.app.removeListener(_updateTheme);
    app.addListener(_updateTheme);
    _refreshTheme();
  }

  bool _refreshTheme() {
    final color = app.value('accentColor').toInt();
    if (color == _accentColor) return false;
    _accentColor = color;
    _theme = _createTheme(Color(color));
    return true;
  }

  void _updateTheme() {
    // AppScope still forwards every state notification to its dependents.
    // Recreate the application and its theme only when the color changes.
    if (_refreshTheme()) setState(() {});
  }

  @override
  void dispose() {
    app.removeListener(_updateTheme);
    super.dispose();
  }

  ThemeData _createTheme(Color color) => ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    // The default Android fade redraws both glass-heavy routes throughout the
    // transition. This framework transition can animate snapshots instead and
    // still supports Android's interactive predictive back gesture.
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {
        ...const PageTransitionsTheme().builders,
        TargetPlatform.android:
            const PredictiveBackFullscreenPageTransitionsBuilder(),
      },
    ),
    colorScheme: ColorScheme.fromSeed(
      seedColor: color,
      primary: color,
      surface: const Color(0xffedf2f8),
    ),
    scaffoldBackgroundColor: const Color(0xffedf2f8),
    fontFamily: 'PingFang SC',
    textTheme: ThemeData.light().textTheme.apply(
      bodyColor: const Color(0xff202b3d),
      displayColor: const Color(0xff202b3d),
    ),
    splashFactory: NoSplash.splashFactory,
    dividerColor: const Color(0x1165738a),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white.withValues(alpha: .52),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(18),
        borderSide: BorderSide.none,
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: Colors.white.withValues(alpha: .45),
      side: BorderSide.none,
      shape: const StadiumBorder(),
    ),
  );

  @override
  Widget build(BuildContext context) => AppScope(
    state: app,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      navigatorObservers: [observer],
      builder: (context, child) =>
          NavigationActivity(observer: observer, child: child!),
      title: 'Jellume',
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: _theme,
      home: const MobileShell(),
    ),
  );
}

class MobileShell extends StatefulWidget {
  const MobileShell({super.key});
  @override
  State<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends State<MobileShell> {
  int tab = 0;
  bool initialized = false;
  final Set<int> loaded = {};
  static const labels = ['首页', '服务器', '搜索', '记录', '设置'];
  static const icons = [
    CupertinoIcons.house,
    CupertinoIcons.square_stack_3d_up,
    CupertinoIcons.search,
    CupertinoIcons.clock,
    CupertinoIcons.gear,
  ];
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!initialized) {
      initialized = true;
      final app = AppScope.of(context);
      tab = app.active == null
          ? 1
          : app.value('defaultModule').round().clamp(0, 4);
    }
    loaded.add(tab);
  }

  void select(int value) => setState(() {
    tab = value;
    loaded.add(value);
  });
  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final server = app.active;
    final pages = [
      HomePage(
        key: ValueKey('home/${server?.id}/${server?.token.hashCode}'),
        server: server,
        active: tab == 0,
        search: () => select(2),
      ),
      ServersPage(open: (_) => select(0)),
      SearchHistoryPage(
        key: ValueKey('search/${server?.id}/${server?.token.hashCode}'),
        server: server,
        active: tab == 2,
      ),
      SearchHistoryPage(
        key: ValueKey('history/${server?.id}/${server?.token.hashCode}'),
        server: server,
        history: true,
        active: tab == 3,
      ),
      const SettingsPage(),
    ];
    final wide = MediaQuery.sizeOf(context).width >= 700;
    return Scaffold(
      body: Ambient(
        child: SafeArea(
          bottom: false,
          child: Row(
            children: [
              if (wide)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 0, 20),
                  child: Glass(
                    prominent: true,
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    child: NavigationRail(
                      backgroundColor: Colors.transparent,
                      selectedIndex: tab,
                      labelType: NavigationRailLabelType.all,
                      onDestinationSelected: select,
                      destinations: List.generate(
                        5,
                        (i) => NavigationRailDestination(
                          icon: Icon(icons[i]),
                          label: Text(labels[i]),
                        ),
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: Stack(
                  children: [
                    IndexedStack(
                      index: tab,
                      children: List.generate(
                        5,
                        (i) => loaded.contains(i)
                            ? TickerMode(enabled: tab == i, child: pages[i])
                            : const SizedBox.shrink(),
                      ),
                    ),
                    if (!wide)
                      Positioned(
                        left: 16,
                        right: 16,
                        bottom: MediaQuery.paddingOf(context).bottom + 8,
                        child: Glass(
                          prominent: true,
                          radius: 34,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 7,
                          ),
                          child: Row(
                            children: List.generate(
                              5,
                              (i) => Expanded(
                                child: Semantics(
                                  selected: tab == i,
                                  button: true,
                                  label: labels[i],
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => select(i),
                                    child: AnimatedContainer(
                                      duration:
                                          MediaQuery.disableAnimationsOf(
                                            context,
                                          )
                                          ? Duration.zero
                                          : const Duration(milliseconds: 220),
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: tab == i
                                            ? Theme.of(context)
                                                  .colorScheme
                                                  .primary
                                                  .withValues(alpha: .1)
                                            : Colors.transparent,
                                        borderRadius: BorderRadius.circular(26),
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            icons[i],
                                            size: 22,
                                            color: tab == i
                                                ? Theme.of(
                                                    context,
                                                  ).colorScheme.primary
                                                : const Color(0xff65738a),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            labels[i],
                                            style: TextStyle(
                                              fontSize: 10,
                                              color: tab == i
                                                  ? Theme.of(
                                                      context,
                                                    ).colorScheme.primary
                                                  : const Color(0xff65738a),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
