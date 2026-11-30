import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/components.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

void main() {
  testWidgets(
    'narrow library keeps selected filters reachable after scrolling',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 720);
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      SharedPreferences.setMockInitialValues({});
      final api = FixtureApi()
        ..onQuery = (_, _) async =>
            MediaPage(List.generate(60, (i) => media('Movie $i')), 60);
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: BrowsePage(
              server: fixtureServer,
              title: 'Library',
              container: library,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('筛选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('科幻'));
      await tester.tap(find.text('应用筛选'));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -280));
      await tester.pumpAndSettle();
      expect(find.text('Library').hitTestable(), findsNothing);
      expect(find.text('科幻').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('清除筛选'));
      await tester.pumpAndSettle();
      expect(api.calls.last.params.containsKey('Genres'), isFalse);
      expect(find.text('筛选').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testCollapsingHeader(latest: false);
  testCollapsingHeader(latest: true);
}

void testCollapsingHeader({required bool latest}) {
  final title = latest ? '最新电影' : '电影';
  testWidgets('$title header fades and buttons stay pinned', (tester) async {
    tester.view.padding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.resetPadding);
    SharedPreferences.setMockInitialValues({});
    final api = FixtureApi()
      ..onQuery = (_, _) async =>
          MediaPage(List.generate(100, (i) => media('Movie $i')), 100);
    final app = FixtureApp(await SharedPreferences.getInstance(), api);
    addTearDown(app.dispose);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => BrowsePage(
                    server: fixtureServer,
                    title: title,
                    container: latest ? null : library,
                    libraryRoot: !latest,
                    isLatest: latest,
                    fetch: latest ? (_, scope) => api.query({}, scope) : null,
                  ),
                ),
              ),
              child: const Text('Open library'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open library'));
    await tester.pumpAndSettle();

    final grid = find.byType(CustomScrollView);
    final back = find.byType(GlassBackButton);
    final position = tester.getTopLeft(back);
    final refresh = find.byTooltip('刷新');
    final refreshPosition = tester.getTopLeft(refresh);
    final top = tester.getTopLeft(grid).dy;
    expect(tester.getSize(refresh), tester.getSize(back));
    expect(find.byType(GlassNavigationButton), findsNWidgets(latest ? 2 : 3));
    final fade = tester
        .widget<SizeTransition>(
          find
              .ancestor(
                of: find.byType(GlassHeaderTitle),
                matching: find.byType(SizeTransition),
              )
              .first,
        )
        .sizeFactor;
    final chips = find.text('筛选').hitTestable();
    expect(fade.value, 1);
    expect(chips, latest ? findsNothing : findsOneWidget);

    final drag = await tester.startGesture(tester.getCenter(grid));
    await drag.moveBy(const Offset(0, -24));
    await drag.moveBy(const Offset(0, -150));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(fade.value, inExclusiveRange(0.0, 1.0));
    await drag.moveBy(const Offset(0, -200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(fade.value, 0);
    expect(chips, findsNothing);
    expect(tester.getTopLeft(back), position);
    expect(tester.getTopLeft(grid).dy, lessThan(top));
    if (latest) expect(tester.getTopLeft(grid).dy, 0);

    expect(tester.getRect(grid).contains(tester.getCenter(back)), isTrue);
    expect(tester.getRect(grid).contains(tester.getCenter(refresh)), isTrue);
    expect(tester.getTopLeft(refresh), refreshPosition);
    await drag.up();
    await tester.pumpAndSettle();

    // Start between the two floating buttons, inside the former header row.
    final gap = Offset(tester.getCenter(grid).dx, tester.getCenter(back).dy);
    final offset = tester.widget<CustomScrollView>(grid).controller!.offset;
    final reverse = await tester.startGesture(gap);
    await reverse.moveBy(const Offset(0, 24));
    await reverse.moveBy(const Offset(0, 60));
    expect(
      tester.widget<CustomScrollView>(grid).controller!.offset,
      lessThan(offset),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(fade.value, inExclusiveRange(0.0, 1.0));
    await tester.pump(const Duration(milliseconds: 200));
    expect(chips, latest ? findsNothing : findsOneWidget);
    expect(
      tester.widget<CustomScrollView>(grid).controller!.offset,
      greaterThan(0),
    );
    expect(tester.getTopLeft(back), position);
    await reverse.up();

    await tester.drag(grid, const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(fade.value, 0);
    final queries = api.calls.where((c) => c.kind == 'query').length;
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(api.calls.where((c) => c.kind == 'query').length, queries + 1);
    expect(fade.value, 0);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.text('Open library'), findsOneWidget);
  });
}
