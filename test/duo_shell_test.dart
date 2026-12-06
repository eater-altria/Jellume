import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/search_history.dart';
import 'package:jellume/ui/servers.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tab_bar_glass.dart';
import 'package:jellume/ui/theme.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/widgets/surfaces/vertical_bar_regions.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

const _fold = DisplayFeature(
  bounds: Rect.fromLTRB(475.5, 0, 475.5, 669),
  type: DisplayFeatureType.hinge,
  state: DisplayFeatureState.postureHalfOpened,
);

void main() {
  final regions = VerticalBarRegions.instance;
  final glassBar = find.byType(liquid.GlassTabBar);
  final bottomBar = find.byType(TabBarGlass);
  final rail = find.byType(NavigationRail);
  Finder tabIcon(IconData icon) =>
      find.descendant(of: glassBar, matching: find.byIcon(icon));
  final searchIcon = tabIcon(CupertinoIcons.search);

  setUp(() {
    regions.debugReset();
    addTearDown(regions.debugReset);
    final shadersReady = Glass.shadersReady;
    Glass.shadersReady = false;
    addTearDown(() => Glass.shadersReady = shadersReady);
  });
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  testWidgets('Duo tabs follow the strip and keep the search page on folding', (
    tester,
  ) async {
    const outer = Size(466, 678);
    const inner = Size(951, 669);
    const outerCutout = DisplayFeature(
      bounds: Rect.fromLTRB(382, 0, 466, 170),
      type: DisplayFeatureType.cutout,
      state: DisplayFeatureState.unknown,
    );
    const innerCutout = DisplayFeature(
      bounds: Rect.fromLTRB(867, 0, 951, 120),
      type: DisplayFeatureType.cutout,
      state: DisplayFeatureState.unknown,
    );
    regions.edge.value = liquid.GlassVerticalBarEdge.trailing;
    regions.value = const [outerCutout];
    _configureView(tester, size: outer, right: 84, bottom: 34);
    SharedPreferences.setMockInitialValues({});
    final api = FixtureApi()
      ..onQuery = (params, _) async {
        final items = List.generate(36, (i) => media('Match $i'));
        return MediaPage(items, items.length);
      };
    final app = FixtureApp(await SharedPreferences.getInstance(), api);
    addTearDown(app.dispose);
    await _pumpShell(tester, app);
    final context = tester.element(find.byType(MobileShell));
    expect(liquid.GlassNavigationShell.maybeOf(context)?.isActive, isTrue);

    void expectRightStrip(Size size, double reservedTop) {
      expect(bottomBar, findsNothing);
      expect(rail, findsNothing);
      expect(glassBar, findsOneWidget);
      final bar = tester.widget<liquid.GlassTabBar>(glassBar);
      expect(bar.quality, liquid.GlassQuality.minimal);
      final firstTab = tester.getRect(tabIcon(CupertinoIcons.house).first);
      final lastTab = tester.getRect(tabIcon(CupertinoIcons.gear).first);
      expect(firstTab.left, greaterThan(size.width - 84));
      expect(firstTab.right, lessThan(size.width));
      expect(firstTab.top, greaterThan(reservedTop));
      expect(lastTab.bottom, lessThan(size.height - 24));
      final content = tester.getRect(find.byType(IndexedStack).first);
      expect(content.left, 0);
      expect(content.right, size.width - 84);
    }

    expectRightStrip(outer, 170);
    await tester.tap(searchIcon.first);
    await tester.pumpAndSettle();
    final search = find.byWidgetPredicate(
      (widget) => widget is SearchHistoryPage && !widget.history,
    );
    final editable = find.descendant(
      of: search,
      matching: find.byType(EditableText),
    );
    final state = tester.state(search);
    expect(tester.widget<SearchHistoryPage>(search).bottomInset, 34);
    await tester.enterText(editable, 'Match');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final results = find.descendant(
      of: search,
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(results.last).position;
    position.jumpTo(180);
    await tester.pumpAndSettle();

    tester.view.viewInsets = const FakeViewPadding(bottom: 360);
    tester.view.padding = const FakeViewPadding(right: 84);
    await tester.pumpAndSettle();
    expect(glassBar, findsNothing);
    expect(bottomBar, findsNothing);
    expect(tester.state(search), same(state));
    final compactSettings = find.widgetWithIcon(
      IconButton,
      CupertinoIcons.gear,
    );
    final compactScroll = find.ancestor(
      of: compactSettings,
      matching: find.byType(SingleChildScrollView),
    );
    await tester.drag(compactScroll, const Offset(0, -180));
    await tester.pumpAndSettle();
    final settingsRect = tester.getRect(compactSettings);
    expect(settingsRect.left, greaterThan(outer.width - 84));
    expect(settingsRect.bottom, lessThanOrEqualTo(outer.height - 360 - 24));
    await tester.tap(compactSettings);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    await tester.tap(find.widgetWithIcon(IconButton, CupertinoIcons.search));
    await tester.pumpAndSettle();
    expect(tester.state(search), same(state));
    tester.view.resetViewInsets();
    tester.view.padding = const FakeViewPadding(right: 84, bottom: 34);

    for (final (size, features, reservedTop) in [
      (inner, const [innerCutout], 120.0),
      (inner, const [innerCutout, _fold], 120.0),
      (outer, const [outerCutout], 170.0),
    ]) {
      tester.view.physicalSize = size;
      regions.value = features;
      await tester.pumpAndSettle();
      expectRightStrip(size, reservedTop);
      expect(tester.state(search), same(state));
      expect(tester.widget<SearchHistoryPage>(search).active, isTrue);
      expect(tester.widget<EditableText>(editable).controller.text, 'Match');
      expect(
        tester.state<ScrollableState>(results.last).position,
        same(position),
      );
      expect(position.pixels, 180);
      expect(tester.takeException(), isNull);
    }
  }, variant: ios);

  testWidgets('Duo uses the physical left strip when UIKit places it there', (
    tester,
  ) async {
    const size = Size(951, 669);
    _configureView(tester, size: size, bottom: 34);
    await _pumpShell(tester, await _disconnectedApp());
    expect(rail, findsOneWidget);
    regions.edge.value = liquid.GlassVerticalBarEdge.leading;
    await tester.pumpAndSettle();
    expect(glassBar, findsOneWidget);
    expect(rail, findsNothing);
    expect(bottomBar, findsNothing);
    expect(tester.getRect(searchIcon.first).right, lessThan(84));
    expect(tester.getRect(find.byType(IndexedStack).first).left, 84);
  }, variant: ios);

  testWidgets('Duo outer landscape opens the collapsed tab capsule', (
    tester,
  ) async {
    regions.edge.value = liquid.GlassVerticalBarEdge.trailing;
    regions.value = const [
      DisplayFeature(
        bounds: Rect.fromLTRB(594, 384, 678, 466),
        type: DisplayFeatureType.cutout,
        state: DisplayFeatureState.unknown,
      ),
    ];
    _configureView(tester, size: const Size(678, 466), right: 84, bottom: 21);
    await _pumpShell(tester, await _disconnectedApp());

    expect(searchIcon, findsNothing);
    final selected = tabIcon(CupertinoIcons.square_stack_3d_up);
    expect(tester.getRect(selected).bottom, lessThan(384));
    await tester.tap(selected);
    await tester.pumpAndSettle();
    expect(searchIcon, findsWidgets);
    expect(tester.getRect(searchIcon.first).left, greaterThan(594));
    await tester.tap(searchIcon.first);
    await tester.pumpAndSettle();
    expect(find.byType(SearchHistoryPage), findsOneWidget);
    expect(glassBar, findsOneWidget);

    tester.view.viewInsets = const FakeViewPadding(bottom: 340);
    tester.view.padding = const FakeViewPadding(right: 84);
    await tester.pumpAndSettle();
    expect(glassBar, findsNothing);
    final compactServers = find.widgetWithIcon(
      IconButton,
      CupertinoIcons.square_stack_3d_up,
    );
    expect(tester.getRect(compactServers).bottom, lessThan(466 - 340));
    await tester.tap(compactServers);
    await tester.pumpAndSettle();
    expect(find.byType(ServersPage), findsOneWidget);
  }, variant: ios);

  testWidgets('Duo keeps its width-based navigation if the shell is inactive', (
    tester,
  ) async {
    regions.edge.value = liquid.GlassVerticalBarEdge.trailing;
    liquid.GlassNavigationShellState.debugPinningSupported = false;
    addTearDown(
      () => liquid.GlassNavigationShellState.debugPinningSupported = null,
    );
    _configureView(tester, size: const Size(466, 678), right: 84, bottom: 34);
    await _pumpShell(tester, await _disconnectedApp());
    final context = tester.element(find.byType(MobileShell));
    expect(liquid.GlassNavigationShell.maybeOf(context)?.isActive, isFalse);
    expect(bottomBar, findsOneWidget);
    expect(glassBar, findsNothing);
    tester.view.physicalSize = const Size(951, 669);
    await tester.pumpAndSettle();
    expect(bottomBar, findsNothing);
    expect(rail, findsOneWidget);
  }, variant: ios);

  for (final (description, platform, size, left, right, nativeEdge, tv) in [
    ('iPhone', TargetPlatform.iOS, const Size(390, 844), 0.0, 0.0, null, false),
    (
      'asymmetrically inset iOS',
      TargetPlatform.iOS,
      const Size(466, 678),
      0.0,
      84.0,
      null,
      false,
    ),
    ('iPad', TargetPlatform.iOS, const Size(1024, 768), 0.0, 0.0, null, false),
    (
      'Android phone',
      TargetPlatform.android,
      const Size(390, 844),
      0.0,
      0.0,
      null,
      false,
    ),
    (
      'Android foldable',
      TargetPlatform.android,
      const Size(951, 669),
      0.0,
      84.0,
      liquid.GlassVerticalBarEdge.trailing,
      false,
    ),
    (
      'Android TV',
      TargetPlatform.android,
      const Size(951, 669),
      0.0,
      84.0,
      liquid.GlassVerticalBarEdge.trailing,
      true,
    ),
    (
      'Apple TV',
      TargetPlatform.iOS,
      const Size(951, 669),
      0.0,
      84.0,
      liquid.GlassVerticalBarEdge.trailing,
      true,
    ),
  ]) {
    testWidgets('$description keeps its existing navigation', (tester) async {
      regions.edge.value = nativeEdge;
      _configureView(tester, size: size, left: left, right: right);
      if (description == 'Android foldable') {
        tester.view.displayFeatures = [_fold];
      }
      await _pumpShell(tester, await _disconnectedApp(), television: tv);

      expect(glassBar, findsNothing);
      expect(
        bottomBar,
        size.width < 700 && !tv ? findsOneWidget : findsNothing,
      );
      expect(rail, size.width >= 700 && !tv ? findsOneWidget : findsNothing);
      if (tv) {
        expect(find.widgetWithText(TextButton, '服务器'), findsOneWidget);
      } else if (size.width >= 700) {
        expect(tester.getRect(rail).left, left + 12);
      } else {
        expect(tester.getRect(bottomBar).left, left + 14);
        expect(tester.getRect(bottomBar).right, size.width - right - 14);
      }
    }, variant: TargetPlatformVariant.only(platform));
  }
}

void _configureView(
  WidgetTester tester, {
  required Size size,
  double left = 0,
  double right = 0,
  double bottom = 0,
}) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.padding = tester.view.viewPadding = FakeViewPadding(
    left: left,
    right: right,
    bottom: bottom,
  );
  addTearDown(tester.view.reset);
}

Future<AppState> _disconnectedApp() async {
  SharedPreferences.setMockInitialValues({});
  final app = AppState(await SharedPreferences.getInstance());
  addTearDown(app.dispose);
  return app;
}

Future<void> _pumpShell(
  WidgetTester tester,
  AppState app, {
  bool television = false,
}) async {
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: television,
        appleTv: television && defaultTargetPlatform == TargetPlatform.iOS,
        child: MaterialApp(
          locale: appLocale('zh-Hans'),
          supportedLocales: appSupportedLocales,
          localizationsDelegates: const [
            AppStrings.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          theme: createAppTheme(const Color(0xff6070a0), Brightness.light),
          // ignore: deprecated_member_use
          builder: (_, child) => MaterialUiCompatibilityBridge(
            child: liquid.GlassNavigationShell(child: child!),
          ),
          home: const MobileShell(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
