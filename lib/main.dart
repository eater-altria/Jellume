import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/artwork_cache.dart';
import 'core/distribution.dart';
import 'core/subscription/config.dart';
import 'core/subscription/controller.dart';
import 'core/subscription/revenuecat_gateway.dart';
import 'core/state.dart';
import 'l10n/strings.dart';
import 'ui/components.dart';
import 'ui/distribution_gate.dart';
import 'ui/subscription_scope.dart';
import 'ui/home.dart';
import 'ui/search_history.dart';
import 'ui/servers.dart';
import 'ui/settings.dart';
import 'ui/theme.dart';
import 'ui/tab_bar_glass.dart';
import 'ui/page_visibility.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await Glass.initialize();
  final app = AppState(await SharedPreferences.getInstance());
  await app.load();
  runApp(JellumeApp(app: app));
}

class JellumeApp extends StatefulWidget {
  final AppState app;
  final DistributionPolicy? distribution;
  final SubscriptionController? subscription;
  const JellumeApp({
    super.key,
    required this.app,
    this.distribution,
    this.subscription,
  });
  @override
  State<JellumeApp> createState() => _JellumeAppState();
}

class _JellumeAppState extends State<JellumeApp> with WidgetsBindingObserver {
  final observer = BrowseRouteObserver();
  late int _accentColor;
  late ThemeData _theme, _darkTheme;
  late ThemeMode _themeMode;
  late String _language;
  SubscriptionController? _subscription;
  bool _ownsSubscription = false;
  DistributionPolicy get policy =>
      widget.distribution ?? DistributionPolicy.current;
  AppState get app => widget.app;

  void _configureSubscription() {
    if (_ownsSubscription) _subscription?.dispose();
    _subscription = null;
    _ownsSubscription = false;
    if (!policy.requiresSubscription) return;
    final supplied = widget.subscription;
    if (supplied != null && supplied.policy.channel == policy.channel) {
      _subscription = supplied;
    } else {
      const config = SubscriptionConfig();
      _subscription = SubscriptionController(
        policy: policy,
        config: config,
        gateway: RevenueCatGateway(policy, config),
      );
      _ownsSubscription = true;
    }
    unawaited(_subscription!.start());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _configureSubscription();
    _accentColor = app.value('accentColor').toInt();
    _theme = createAppTheme(Color(_accentColor), Brightness.light);
    _darkTheme = createAppTheme(Color(_accentColor), Brightness.dark);
    _themeMode = appThemeMode(app.text('themeMode'));
    _language = app.text('language');
    app.addListener(_updateTheme);
  }

  @override
  void didUpdateWidget(JellumeApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.distribution != widget.distribution ||
        oldWidget.subscription != widget.subscription) {
      _configureSubscription();
    }
    if (identical(oldWidget.app, app)) return;
    oldWidget.app.removeListener(_updateTheme);
    app.addListener(_updateTheme);
    _refreshTheme();
  }

  bool _refreshTheme() {
    final color = app.value('accentColor').toInt();
    final mode = appThemeMode(app.text('themeMode'));
    final language = app.text('language');
    final changed =
        color != _accentColor || mode != _themeMode || language != _language;
    _language = language;
    if (color != _accentColor) {
      _accentColor = color;
      _theme = createAppTheme(Color(color), Brightness.light);
      _darkTheme = createAppTheme(Color(color), Brightness.dark);
    }
    _themeMode = mode;
    return changed;
  }

  void _updateTheme() {
    // AppScope still forwards every state notification to its dependents.
    // Rebuild MaterialApp only when the accent, appearance or language changes;
    // changing appearance alone keeps both cached themes.
    if (_refreshTheme()) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _subscription?.setForeground(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed) {
      final subscription = _subscription;
      if (subscription != null) unawaited(subscription.refresh());
    }
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      unawaited(ArtworkCache.instance.flush().catchError((Object _) {}));
    }
  }

  @override
  void dispose() {
    if (_ownsSubscription) _subscription?.dispose();
    app.removeListener(_updateTheme);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final material = MaterialApp(
      debugShowCheckedModeBanner: false,
      navigatorObservers: [observer],
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: isDark(context)
            ? SystemUiOverlayStyle.light.copyWith(
                systemNavigationBarColor: Colors.transparent,
              )
            : SystemUiOverlayStyle.dark.copyWith(
                systemNavigationBarColor: Colors.transparent,
              ),
        // The glass and video plugins still read the SDK's theme and locale.
        // ignore: deprecated_member_use
        child: MaterialUiCompatibilityBridge(
          child: DistributionGate(
            policy: policy,
            controller: _subscription,
            child: (_) => NavigationActivity(observer: observer, child: child!),
          ),
        ),
      ),
      title: 'Jellume',
      locale: appLocale(_language),
      supportedLocales: appSupportedLocales,
      localeListResolutionCallback: resolveAppLocale,
      localizationsDelegates: const [
        AppStrings.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      theme: _theme,
      darkTheme: _darkTheme,
      themeMode: _themeMode,
      home: const MobileShell(),
    );
    final subscription = _subscription;
    return AppScope(
      state: app,
      child: liquid.LiquidGlassWidgets.wrap(
        brightnessResolver: Theme.maybeBrightnessOf,
        child: subscription == null
            ? material
            : SubscriptionScope(controller: subscription, child: material),
      ),
    );
  }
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
      final app = AppScope.select(context, (s) => s.active)!;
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

  Widget _bottomBar(BuildContext context, {required bool liveLens}) {
    final dark = isDark(context);
    final scheme = Theme.of(context).colorScheme;
    final primary = glassControlForeground(scheme);
    final lensTint = Color.lerp(Colors.white, scheme.surfaceTint, .45)!;
    final secondary = dark ? const Color(0xffdedede) : const Color(0xff505050);
    final textScaler = MediaQuery.textScalerOf(context);
    if (liveLens) {
      return liquid.GlassTabBar.bottom(
        tabs: List.generate(
          labels.length,
          (i) => liquid.GlassTab(
            icon: Icon(icons[i]),
            label: context.tr(labels[i]),
          ),
        ),
        selectedIndex: tab,
        onTabSelected: select,
        horizontalPadding: 0,
        verticalPadding: 0,
        barHeight: TabBarGlass.height(textScaler),
        barBorderRadius: 100,
        iconSize: 25,
        labelFontSize: 12,
        iconLabelSpacing: 3,
        selectedLabelStyle: const TextStyle(fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w600),
        selectedIconColor: primary,
        selectedLabelColor: primary,
        unselectedIconColor: secondary,
        unselectedLabelColor: secondary,
        settings: Glass.navigationSettings(dark: dark).copyWith(
          glassColor: dark ? const Color(0x66262626) : const Color(0x55ffffff),
          saturation: 1,
          frostOpacity: .27,
          thickness: 34,
          rimLight: 1.55,
          refractiveIndex: 1.34,
        ),
        interactionGlowColor: lensTint.withValues(alpha: .25),
        indicatorColor: lensTint.withValues(alpha: dark ? .14 : .31),
        indicatorSettings: liquid.LiquidGlassSettings.ios27Indicator.copyWith(
          refractiveIndex: 1.32,
          thickness: 34,
          rimLight: 1.65,
          lightIntensity: .48,
          fresnelStrength: .55,
          glassColor: lensTint.withValues(alpha: dark ? .10 : .20),
          saturation: 1,
        ),
        quality: Glass.navigationQuality,
      );
    }

    return SizedBox(
      height: TabBarGlass.height(textScaler),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: List.generate(labels.length, (i) {
              final selected = tab == i;
              final label = context.tr(labels[i]);
              final color = selected ? primary : secondary;
              return Expanded(
                child: Semantics(
                  selected: selected,
                  button: true,
                  label: label,
                  child: DecoratedBox(
                    decoration: selected
                        ? selectionLens(context, lensTint)
                        : const BoxDecoration(),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(26),
                      onTap: () => select(i),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(icons[i], size: 24, color: color),
                            const SizedBox(height: 4),
                            ExcludeSemantics(
                              child: Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: color,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(context, (s) => s.active)!;
    final server = app.active;
    final wide = MediaQuery.sizeOf(context).width >= 700;
    final tabBarBottom =
        MediaQuery.paddingOf(context).bottom + TabBarGlass.bottomGap;
    final bottomInset = wide
        ? MediaQuery.paddingOf(context).bottom
        : tabBarBottom +
              TabBarGlass.height(MediaQuery.textScalerOf(context)) +
              2;
    final pages = [
      HomePage(
        bottomInset: bottomInset,
        key: ValueKey('home/${server?.id}/${server?.token.hashCode}'),
        server: server,
        active: tab == 0,
        search: () => select(2),
      ),
      ServersPage(bottomInset: bottomInset, open: (_) => select(0)),
      SearchHistoryPage(
        bottomInset: bottomInset,
        key: ValueKey('search/${server?.id}/${server?.token.hashCode}'),
        server: server,
        active: tab == 2,
      ),
      SearchHistoryPage(
        bottomInset: bottomInset,
        key: ValueKey('history/${server?.id}/${server?.token.hashCode}'),
        server: server,
        history: true,
        active: tab == 3,
      ),
      SettingsPage(bottomInset: bottomInset),
    ];
    final liveLens =
        Glass.shadersReady &&
        !MediaQuery.highContrastOf(context) &&
        !MediaQuery.disableAnimationsOf(context);
    return Scaffold(
      body: Ambient(
        contentBackground: tab == 0,
        settingsBackground: tab == 4,
        child: SafeArea(
          bottom: false,
          child: Row(
            children: [
              if (wide)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 0, 20),
                  child: Glass(
                    effect: GlassEffect.scrollOverlay,
                    prominent: true,
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    child: NavigationRail(
                      scrollable: true,
                      backgroundColor: Colors.transparent,
                      selectedIndex: tab,
                      labelType: NavigationRailLabelType.all,
                      onDestinationSelected: select,
                      destinations: List.generate(
                        5,
                        (i) => NavigationRailDestination(
                          icon: Icon(icons[i]),
                          label: Text(context.tr(labels[i])),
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
                        left: 14,
                        right: 14,
                        bottom: tabBarBottom,
                        child: TabBarGlass(
                          index: tab,
                          count: labels.length,
                          liveLens: liveLens,
                          child: _bottomBar(context, liveLens: liveLens),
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
