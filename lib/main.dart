import 'dart:async';

import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/apple_tv.dart';
import 'core/connect/connect.dart';
import 'core/connect/service.dart';
import 'core/artwork_cache.dart';
import 'core/distribution.dart';
import 'core/error_reports.dart';
import 'core/models.dart';
import 'core/state.dart';
import 'l10n/strings.dart';
import 'player/hardware_decoding.dart';
import 'player/player_cache.dart';
import 'player/progress_recovery.dart';
import 'player/tv_disk_cache.dart';
import 'ui/components.dart';
import 'ui/connect/media.dart';
import 'ui/connect/navigation.dart';
import 'ui/connect/pending_queue.dart';
import 'ui/connect/scope.dart' show ConnectScope;
import 'ui/connect/television.dart';
import 'ui/remote_configuration.dart';
import 'ui/detail.dart';
import 'ui/distribution_gate.dart';
import 'ui/duo_route_geometry.dart';
import 'ui/files/scrape_pages.dart';
import 'ui/mobile_shell.dart';
import 'ui/page_visibility.dart';
import 'ui/theme.dart';
import 'ui/tv_mode.dart';

export 'ui/mobile_shell.dart' show MobileShell;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    const source =
        'https://github.com/ales-drnz/libsmb2-scripts/tree/e12634dae4a5079aefd6579c36e9ba0603aafb07';
    for (final (library, name) in const [
      ('libsmb2', 'dart_smb2.NOTICE'),
      ('libsmb2', 'COPYING'),
      ('libsmb2', 'LICENCE-LGPL-2.1.txt'),
      ('OpenSSL', 'LICENSE-OpenSSL.txt'),
    ]) {
      final content = await rootBundle.loadString('assets/third_party/$name');
      yield LicenseEntryWithLineBreaks([library], '$source\n\n$content');
    }
  });
  final androidTv = await TvMode.detectAndroidTv();
  if (androidTv || isAppleTv) {
    // A TV remote has focus before its first key event.
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
  }
  final reports = await ErrorReports.start(
    isAppleTv
        ? 'tvOS'
        : androidTv
        ? 'Android TV'
        : defaultTargetPlatform.name,
  );
  if (!isAppleTv) {
    MediaKit.ensureInitialized();
    unawaited(PlayerCacheStorage.instance.cleanupStale());
  } else {
    unawaited(TvDiskCache.storage.cleanupStale());
  }
  if (!androidTv) await Glass.initialize();
  final app = AppState(
    await SharedPreferences.getInstance(),
    reports: reports,
    supportsNetworkProxy: androidTv || isAppleTv,
    supportsDirectMediaCodec: await detectDirectMediaCodecSupport(
      androidTv: androidTv,
    ),
  );
  await app.load();
  await app.badges.restore();
  runApp(JellumeApp(app: app, television: androidTv, appleTv: isAppleTv));
}

class JellumeApp extends StatefulWidget {
  final AppState app;
  final DistributionPolicy? distribution;
  final bool television, appleTv;
  const JellumeApp({
    super.key,
    required this.app,
    this.distribution,
    this.television = false,
    this.appleTv = false,
  });
  @override
  State<JellumeApp> createState() => _JellumeAppState();
}

class _JellumeAppState extends State<JellumeApp> with WidgetsBindingObserver {
  final observer = BrowseRouteObserver();
  final _shell = GlobalKey<MobileShellState>();
  late ConnectService _connect;
  late VoidCallback _unbindConfiguration;
  late ConnectNavigation _navigation;
  late ConnectMediaBridge _media;
  ConnectPendingQueue? _pendingQueue;
  final _scrapeObserver = scrapeRouteObserver;
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  final _tvTraversal = ReadingOrderTraversalPolicy(
    requestFocusCallback: tvRequestFocus,
  );
  PersistenceError? _lastError;
  ({int accent, ThemeMode mode, String language})? _appearance;
  late ThemeData _theme, _darkTheme;

  DistributionPolicy get policy =>
      widget.distribution ?? DistributionPolicy.current;
  AppState get app => widget.app;
  bool get _lightweight => widget.television;
  bool get _television => _lightweight || widget.appleTv;

  void _reportWriteFailure() {
    final error = app.settingsWriteError;
    if (error == null || identical(error, _lastError)) return;
    _lastError = error;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(error, _lastError)) return;
      final messenger = _messenger.currentState;
      if (messenger == null) return;
      messenger.showSnackBar(
        SnackBar(content: Text(messenger.context.tr(error.message))),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _attachApp();
  }

  @override
  void didUpdateWidget(JellumeApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.app, app)) return;
    _detachApp(oldWidget.app);
    _attachApp();
  }

  void _attachApp() {
    _refreshTheme();
    _connect = ConnectService(
      app,
      television: _television,
      appleTv: widget.appleTv,
      approve: (request) async {
        final navigator = observer.navigator;
        if (!mounted ||
            navigator == null ||
            !navigator.mounted ||
            request.scope.cancelled) {
          return ConnectDecision.deny;
        }
        final release = _connect.blockRemote();
        try {
          return await approveConnect(navigator.context, request);
        } finally {
          release();
        }
      },
    );
    _navigation = ConnectNavigation(_connect);
    _pendingQueue = _television
        ? ConnectPendingQueue(_connect, () => observer.navigator)
        : null;
    _media = ConnectMediaBridge(_connect, () => observer.navigator);
    _unbindConfiguration = bindConnectConfiguration(
      _connect,
      () => observer.navigator,
    );
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final active =
        lifecycle != AppLifecycleState.paused &&
        lifecycle != AppLifecycleState.hidden &&
        lifecycle != AppLifecycleState.detached;
    _connect.setForeground(active);
    unawaited(_connect.start());
    app.files.setForeground(active);
    app.files.attach();
    ProgressRecovery(app).attach();
    app.reports?.setForeground(true);
    app.trakt.setForeground(true);
    app.addListener(_onAppChanged);
    _reportWriteFailure();
  }

  void _detachApp(AppState previous) {
    _navigation.dispose();
    _media.dispose();
    _pendingQueue?.dispose();
    _unbindConfiguration();
    _connect.dispose();
    ProgressRecovery(previous).detach();
    previous.reports?.setForeground(false);
    previous.trakt.setForeground(false);
    previous.removeListener(_onAppChanged);
  }

  bool _refreshTheme() {
    final next = (
      accent: app.value('accentColor').toInt(),
      mode: appThemeMode(app.text('themeMode')),
      language: app.text('language'),
    );
    if (next == _appearance) return false;
    if (next.accent != _appearance?.accent) {
      final color = Color(next.accent);
      _theme = createAppTheme(color, Brightness.light);
      _darkTheme = createAppTheme(color, Brightness.dark);
    }
    _appearance = next;
    return true;
  }

  void _onAppChanged() {
    _reportWriteFailure();
    // AppScope still forwards every state notification to its dependents.
    if (_refreshTheme()) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (state != AppLifecycleState.inactive) _connect.setForeground(foreground);
    if (foreground ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      app.files.setForeground(
        foreground,
        detached: state == AppLifecycleState.detached,
      );
    }
    ProgressRecovery(app).setForeground(foreground);
    app.reports?.setForeground(foreground);
    app.trakt.setForeground(foreground);
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      unawaited(ArtworkCache.instance.flush().catchError((Object _) {}));
    }
  }

  @override
  void dispose() {
    _detachApp(app);
    observer.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Widget _wrapRoutes(BuildContext context, Widget child) {
    if (!_television) return DuoRouteGeometry(child: child);
    final routes = MediaQuery.withClampedTextScaling(
      minScaleFactor: _lightweight ? 1.12 : 1.42,
      child: FocusTraversalGroup(policy: _tvTraversal, child: child),
    );
    if (!_lightweight) return routes;
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true),
      child: routes,
    );
  }

  @override
  Widget build(BuildContext context) {
    final appearance = _appearance!;
    ThemeData adapt(ThemeData theme) => _television
        ? tvTheme(theme, focus: true, lightweightRendering: _lightweight)
        : theme;

    final material = MaterialApp(
      scaffoldMessengerKey: _messenger,
      debugShowCheckedModeBanner: false,
      navigatorObservers: [observer, _scrapeObserver, _navigation],
      scrollBehavior: _television ? const TvScrollBehavior() : null,
      themeAnimationStyle: _lightweight ? AnimationStyle.noAnimation : null,
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value:
            (isDark(context)
                    ? SystemUiOverlayStyle.light
                    : SystemUiOverlayStyle.dark)
                .copyWith(systemNavigationBarColor: Colors.transparent),
        // The glass and video plugins still read the SDK's theme and locale.
        // ignore: deprecated_member_use
        child: MaterialUiCompatibilityBridge(
          child: DistributionGate(
            policy: policy,
            child: (_) => NavigationActivity(
              observer: observer,
              child: _wrapRoutes(
                context,
                ScrapeOverlay(
                  navigator: () => observer.navigator,
                  child: child!,
                ),
              ),
            ),
          ),
        ),
      ),
      title: 'Jellume',
      locale: appLocale(appearance.language),
      supportedLocales: appSupportedLocales,
      localeListResolutionCallback: resolveAppLocale,
      localizationsDelegates: const [
        AppStrings.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      theme: adapt(_theme),
      darkTheme: adapt(_darkTheme),
      themeMode: appearance.mode,
      home: MobileShell(key: _shell, distribution: policy),
      onGenerateRoute: widget.appleTv ? _topShelfRoute : null,
    );
    return AppScope(
      state: app,
      child: TvMode(
        enabled: _television,
        televisionDevice: _television,
        lightweightRendering: _lightweight,
        // Keep the system preference separate from Android TV's static glass.
        reduceMotion: MediaQuery.maybeDisableAnimationsOf(context),
        appleTv: widget.appleTv,
        child: ConnectScope(
          bus: _connect,
          browseLibrary: _browseLibrary,
          child: _lightweight
              ? material
              : liquid.LiquidGlassWidgets.wrap(
                  brightnessResolver: Theme.maybeBrightnessOf,
                  child: material,
                ),
        ),
      ),
    );
  }

  void _browseLibrary() {
    final navigator = observer.navigator;
    if (navigator == null || !navigator.mounted) return;
    if (_connect.player != null) {
      // Only dismiss the controller and its pickers. Forcing a pop through
      // PlayerPage would bypass its media report and fullscreen cleanup.
      navigator.popUntil(
        (route) =>
            route.isFirst ||
            !const {
              '/connect',
              '/connect/picker',
            }.contains(route.settings.name),
      );
      return;
    }
    _shell.currentState?.showLibrary();
    navigator.popUntil(
      (route) =>
          route.isFirst || route.popDisposition == RoutePopDisposition.doNotPop,
    );
  }

  @override
  Future<bool> didPushRouteInformation(RouteInformation information) async {
    if (!widget.appleTv || information.uri.scheme != 'jellume-tv') return false;
    final route = _topShelfRoute(
      RouteSettings(name: information.uri.toString()),
    );
    final navigator = observer.navigator;
    if (route != null && navigator != null) unawaited(navigator.push(route));
    return true;
  }

  Route<void>? _topShelfRoute(RouteSettings settings) {
    final uri = Uri.tryParse(settings.name ?? '');
    if (uri?.scheme != 'jellume-tv' || uri?.host != 'shelf') return null;
    final server = app.active;
    final id = uri!.queryParameters['id'];
    if (server == null ||
        id == null ||
        id.isEmpty ||
        app.api(server).artworkAccount != uri.queryParameters['account']) {
      return null;
    }
    return MaterialPageRoute<void>(
      settings: settings,
      builder: (_) => DetailPage(
        server: server,
        initial: MediaItem({'Id': id, 'Name': uri.queryParameters['title']}),
      ),
    );
  }
}
