import 'dart:math' as math;
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

const _inside = Size(951, 669);
const _hinge = DisplayFeature(
  bounds: Rect.fromLTRB(475.5, 0, 475.5, 669),
  type: DisplayFeatureType.hinge,
  state: DisplayFeatureState.postureHalfOpened,
);
const _cutout = DisplayFeature(
  bounds: Rect.fromLTRB(867, 0, 951, 120),
  type: DisplayFeatureType.cutout,
  state: DisplayFeatureState.unknown,
);

void main() {
  testWidgets('half-open Duo uses five columns and keeps one paged scroll', (
    tester,
  ) async {
    _setView(tester, _inside);
    tester.view.padding = const FakeViewPadding(right: 84, bottom: 34);
    tester.view.displayFeatures = [_cutout];
    final api = await _openLibrary(tester);
    final flat = _firstRow(tester, 5);
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    expect(flat[2].left, lessThan(_hinge.bounds.left));
    expect(flat[2].right, greaterThan(_hinge.bounds.right));

    tester.view.displayFeatures = [_cutout, _hinge];
    await tester.pumpAndSettle();
    final folded = _firstRow(tester, 5);
    _expectSplit(folded, leftColumns: 3);
    expect(folded.first.left, greaterThanOrEqualTo(18));
    expect(folded.last.right, lessThanOrEqualTo(867 - 18));

    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(api.calls.map((call) => call.params['StartIndex']), [0, 36]);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(_poster(52).hitTestable(), findsOneWidget);

    scroll.jumpTo(340);
    await tester.pumpAndSettle();
    tester.view.displayFeatures = [_cutout];
    await tester.pumpAndSettle();
    expect(scroll.offset, 340);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(_firstRow(tester, 5), flat);

    tester.view.physicalSize = const Size(466, 678);
    tester.view.displayFeatures = [];
    await tester.pumpAndSettle();
    _firstRow(tester, 2);
    expect(api.calls.map((call) => call.params['StartIndex']), [0, 36]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
    'Duo fold follows the grid when its viewport moves at fixed width',
    (tester) async {
      _setView(tester, _inside);
      tester.view.displayFeatures = [_hinge];
      final leftInset = ValueNotifier(0.0);
      addTearDown(leftInset.dispose);
      await _openLibrary(
        tester,
        wrap: (child) => ValueListenableBuilder(
          valueListenable: leftInset,
          child: child,
          builder: (_, left, child) => Padding(
            padding: EdgeInsets.only(left: left, right: 84 - left),
            child: child,
          ),
        ),
      );

      _expectSplit(_firstRow(tester, 5), leftColumns: 3);
      final viewport = find.byType(CustomScrollView);
      final originalWidth = tester.getSize(viewport).width;
      leftInset.value = 84;
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(viewport).dx, 84);
      expect(tester.getSize(viewport).width, originalWidth);
      _expectSplit(_firstRow(tester, 5), leftColumns: 2);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final (label, platform, size, columns, appleTv, tv, feature) in [
    (
      'ordinary iPhone',
      TargetPlatform.iOS,
      const Size(390, 844),
      2,
      false,
      false,
      const DisplayFeature(
        bounds: Rect.fromLTRB(140, 0, 250, 59),
        type: DisplayFeatureType.cutout,
        state: DisplayFeatureState.unknown,
      ),
    ),
    (
      'iPad',
      TargetPlatform.iOS,
      const Size(1024, 768),
      6,
      false,
      false,
      const DisplayFeature(
        bounds: Rect.fromLTRB(490, 360, 530, 408),
        type: DisplayFeatureType.unknown,
        state: DisplayFeatureState.unknown,
      ),
    ),
    (
      'Duo tabletop',
      TargetPlatform.iOS,
      _inside,
      6,
      false,
      false,
      const DisplayFeature(
        bounds: Rect.fromLTRB(0, 334.5, 951, 334.5),
        type: DisplayFeatureType.hinge,
        state: DisplayFeatureState.postureHalfOpened,
      ),
    ),
    (
      'Android foldable',
      TargetPlatform.android,
      _inside,
      6,
      false,
      false,
      _hinge,
    ),
    ('Android TV', TargetPlatform.android, _inside, 4, false, true, _hinge),
    (
      'Apple TV',
      TargetPlatform.iOS,
      const Size(1280, 720),
      5,
      true,
      true,
      const DisplayFeature(
        bounds: Rect.fromLTRB(640, 0, 640, 720),
        type: DisplayFeatureType.hinge,
        state: DisplayFeatureState.postureHalfOpened,
      ),
    ),
  ]) {
    testWidgets('$label keeps its existing grid', (tester) async {
      _setView(tester, size);
      await _openLibrary(tester, appleTv: appleTv, tv: tv);
      final original = _firstRow(tester, columns);
      tester.view.displayFeatures = [feature];
      await tester.pumpAndSettle();
      expect(_firstRow(tester, columns), original);
    }, variant: TargetPlatformVariant.only(platform));
  }
}

void _setView(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

Future<FixtureApi> _openLibrary(
  WidgetTester tester, {
  bool appleTv = false,
  bool tv = false,
  Widget Function(Widget)? wrap,
}) async {
  SharedPreferences.setMockInitialValues({});
  final api = FixtureApi()
    ..onQuery = (params, _) async {
      const total = 53;
      final start = params['StartIndex'] as int;
      final count = math.min(params['Limit'] as int, total - start);
      return MediaPage(
        List.generate(count, (i) => media('Movie ${start + i}')),
        total,
      );
    };
  final app = FixtureApp(await SharedPreferences.getInstance(), api);
  addTearDown(app.dispose);
  final page = BrowsePage(
    server: fixtureServer,
    title: 'Library',
    container: library,
    libraryRoot: true,
  );
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: tv,
        appleTv: appleTv,
        child: MaterialApp(home: wrap?.call(page) ?? page),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return api;
}

Finder _poster(int index) => find.byWidgetPredicate(
  (widget) => widget is MediaCard && widget.item.id == 'Movie $index',
);

List<Rect> _firstRow(WidgetTester tester, int columns) {
  final cards = List.generate(columns, (i) => tester.getRect(_poster(i)));
  for (final card in cards) {
    expect(card.top, closeTo(cards.first.top, .001));
  }
  expect(tester.getRect(_poster(columns)).top, greaterThan(cards.first.top));
  return cards;
}

void _expectSplit(List<Rect> cards, {required int leftColumns}) {
  for (final card in cards.take(leftColumns)) {
    expect(card.right, lessThanOrEqualTo(_hinge.bounds.left - 7));
  }
  for (final card in cards.skip(leftColumns)) {
    expect(card.left, greaterThanOrEqualTo(_hinge.bounds.right + 7));
  }
}
