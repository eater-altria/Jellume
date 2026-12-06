import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/components.dart';
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/widgets/surfaces/vertical_bar_regions.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

const _channel = MethodChannel('liquid_glass_widgets/reserved_regions');
const _cutout = [867.0, 0.0, 951.0, 120.0, 0.0];
const _verticalHinge = [475.5, 0.0, 475.5, 669.0, 1.0];
const _horizontalHinge = [0.0, 334.5, 951.0, 334.5, 1.0];
const _route = Key('route-under-test');

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('Duo updates an open sheet and keeps its trigger side', (
    tester,
  ) async {
    _view(tester, const Size(951, 669), right: 84);
    final native = _native(tester);
    await _mount(tester, TargetPlatform.iOS);
    await _push(tester, const _SheetTriggers());
    final routeElement = tester.element(find.byKey(_route));
    expect(MediaQuery.displayFeaturesOf(routeElement), isEmpty);

    await native('didChangeVerticalBarEdge', 'trailing');
    await native('didChange', [_cutout, _verticalHinge]);
    expect(tester.element(find.byKey(_route)), same(routeElement));
    final features = MediaQuery.displayFeaturesOf(routeElement);
    expect(features.map((feature) => feature.type), [
      DisplayFeatureType.cutout,
      DisplayFeatureType.hinge,
    ]);
    expect(MediaQuery.viewPaddingOf(routeElement).right, 84);

    await native('didChange', [_cutout]);
    await _openSheet(tester, 'Right');
    expect(_sheetRect(tester).left, lessThan(475.5));
    await native('didChange', [_cutout, _verticalHinge]);
    expect(_sheetRect(tester).left, greaterThanOrEqualTo(475.5));
    expect(_sheetRect(tester).right, lessThanOrEqualTo(867));

    await native('didChange', [_cutout]);
    expect(_sheetRect(tester).left, lessThan(475.5));
    await native('didChange', [_cutout, _verticalHinge]);
    expect(_sheetRect(tester).left, greaterThanOrEqualTo(475.5));

    await _pop(tester);
    await _openSheet(tester, 'Left');
    expect(_sheetRect(tester).right, lessThanOrEqualTo(475.5));

    await _pop(tester);
    tester.view.physicalSize = const Size(466, 678);
    await tester.pumpAndSettle();
    expect(MediaQuery.displayFeaturesOf(routeElement), isEmpty);
    await native('didChange', [
      [382.0, 0.0, 466.0, 170.0, 0.0],
    ]);
    expect(
      MediaQuery.displayFeaturesOf(routeElement).single.type,
      DisplayFeatureType.cutout,
    );

    tester.view.physicalSize = const Size(951, 669);
    await native('didChange', [_horizontalHinge]);
    await _openSheet(tester, 'Right');
    expect(_sheetRect(tester).top, greaterThanOrEqualTo(334.5));
    await _pop(tester);
    await _openSheet(tester, 'Left');
    expect(_sheetRect(tester).bottom, lessThanOrEqualTo(334.5));
  });

  testWidgets('Duo library sort opens on the side of the visible tool', (
    tester,
  ) async {
    _view(tester, const Size(951, 669), right: 84);
    _native(tester, regions: [_cutout, _verticalHinge], edge: 'trailing');
    final api = FixtureApi()..onQuery = (_, _) async => MediaPage([], 0);
    final app = FixtureApp(await SharedPreferences.getInstance(), api);
    await _mount(tester, TargetPlatform.iOS, app: app);
    await _push(
      tester,
      Directionality(
        textDirection: TextDirection.rtl,
        child: BrowsePage(
          server: fixtureServer,
          title: 'Library',
          container: library,
        ),
      ),
    );
    final sort = find.byTooltip('排序方式');
    expect(tester.getCenter(sort).dx, greaterThan(475.5));
    await tester.tap(sort);
    await tester.pumpAndSettle();
    expect(_sheetRect(tester).left, greaterThanOrEqualTo(475.5));
    final done = find.text('完成');
    await tester.ensureVisible(done);
    await tester.pumpAndSettle();
    await tester.tap(done);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
  });

  for (final (name, size, right) in [
    ('iPhone', const Size(844, 390), 62.0),
    ('iPad', const Size(1024, 1366), 0.0),
  ]) {
    testWidgets('$name preserves the Flutter geometry', (tester) async {
      _view(tester, size, right: right);
      _native(
        tester,
        regions: [
          [360.0, 0.0, 560.0, 32.0, 0.0],
        ],
      );
      await _mount(tester, TargetPlatform.iOS);
      await _push(tester, const _SheetTriggers());
      expect(
        MediaQuery.displayFeaturesOf(tester.element(find.byKey(_route))),
        isEmpty,
      );
      await _openSheet(tester, 'Right');
      expect(
        _sheetRect(tester).center.dx,
        closeTo((size.width - right) / 2, 1),
      );
    });
  }

  testWidgets('Android fold still uses the default sheet anchor', (
    tester,
  ) async {
    _view(tester, const Size(951, 669));
    const feature = DisplayFeature(
      bounds: Rect.fromLTRB(475.5, 0, 475.5, 669),
      type: DisplayFeatureType.hinge,
      state: DisplayFeatureState.postureHalfOpened,
    );
    tester.view.displayFeatures = [feature];
    await _mount(tester, TargetPlatform.android);
    await _push(tester, const _SheetTriggers());
    expect(MediaQuery.displayFeaturesOf(tester.element(find.byKey(_route))), [
      feature,
    ]);
    await _openSheet(tester, 'Right');
    expect(_sheetRect(tester).right, lessThanOrEqualTo(475.5));
  });

  testWidgets('Apple TV ignores iOS reserved regions', (tester) async {
    _view(tester, const Size(951, 669), right: 84);
    _native(tester, regions: [_cutout, _verticalHinge], edge: 'trailing');
    await _mount(tester, TargetPlatform.iOS, appleTv: true);
    await _push(tester, const _SheetTriggers());
    expect(
      MediaQuery.displayFeaturesOf(tester.element(find.byKey(_route))),
      isEmpty,
    );
    await _openSheet(tester, 'Right');
    expect(_sheetRect(tester).center.dx, closeTo(433.5, 1));
  });
}

class _SheetTriggers extends StatelessWidget {
  const _SheetTriggers();

  @override
  Widget build(BuildContext context) => Scaffold(
    key: _route,
    body: SafeArea(
      child: Stack(
        children: [
          for (final (name, alignment) in [
            ('Left', Alignment.topLeft),
            ('Right', Alignment.bottomRight),
          ])
            Align(
              alignment: alignment,
              child: Builder(
                builder: (trigger) => TextButton(
                  onPressed: () => sheet(
                    context,
                    const SizedBox(width: 650, height: 80),
                    trigger: trigger,
                  ),
                  child: Text(name),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

void _view(WidgetTester tester, Size size, {double right = 0}) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.padding = FakeViewPadding(right: right);
  tester.view.viewPadding = FakeViewPadding(right: right);
  addTearDown(tester.view.reset);
}

Future<void> Function(String, Object) _native(
  WidgetTester tester, {
  List<List<double>> regions = const [],
  String? edge,
}) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    _channel,
    (call) async => call.method == 'observe' ? regions : edge,
  );
  addTearDown(() {
    VerticalBarRegions.instance.debugReset();
    messenger.setMockMethodCallHandler(_channel, null);
  });
  return (method, value) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      _channel.name,
      _channel.codec.encodeMethodCall(MethodCall(method, value)),
      (_) {},
    );
    await tester.pumpAndSettle();
  };
}

Future<void> _mount(
  WidgetTester tester,
  TargetPlatform platform, {
  AppState? app,
  bool appleTv = false,
}) async {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  final state = app ?? AppState(await SharedPreferences.getInstance());
  addTearDown(state.dispose);
  await tester.pumpWidget(JellumeApp(app: state, appleTv: appleTv));
  await tester.pumpAndSettle();
}

NavigatorState _navigator(WidgetTester tester) =>
    tester.state<NavigatorState>(find.byType(Navigator));

Future<void> _push(WidgetTester tester, Widget page) async {
  _navigator(tester).push(MaterialPageRoute<void>(builder: (_) => page));
  await tester.pumpAndSettle();
}

Future<void> _pop(WidgetTester tester) async {
  _navigator(tester).pop();
  await tester.pumpAndSettle();
}

Future<void> _openSheet(WidgetTester tester, String name) async {
  await tester.tap(find.text(name));
  await tester.pumpAndSettle();
}

Rect _sheetRect(WidgetTester tester) =>
    tester.getRect(find.byType(BottomSheet));
