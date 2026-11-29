import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/search_history.dart';
import 'support/fixture_api.dart';

Future<FixtureApp> pumpSearch(WidgetTester tester, FixtureApi api) async {
  SharedPreferences.setMockInitialValues({});
  final app = FixtureApp(await SharedPreferences.getInstance(), api);
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: const MaterialApp(
        home: Scaffold(body: SearchHistoryPage(server: fixtureServer)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return app;
}

void main() {
  testWidgets('scrolling the poster grid retains cards already on screen', (
    tester,
  ) async {
    final items = List.generate(36, (i) => media('Movie $i'));
    final api = FixtureApi()
      ..onQuery = (_, _) async => MediaPage(items, items.length);
    final app = await pumpSearch(tester, api);
    final input = find.byType(TextField);
    await tester.enterText(input, 'Movie');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    final card = find.widgetWithText(MediaCard, 'Movie 0');
    final first = tester.widget<MediaCard>(card);
    final position = tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    position.jumpTo(36);
    await tester.pump();
    expect(position.pixels, 36);
    expect(tester.widget<MediaCard>(card), same(first));
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
  });

  testWidgets(
    'typing keeps existing cards until debounce and clearing cancels pending work',
    (tester) async {
      final api = FixtureApi()
        ..onQuery = (params, _) async =>
            MediaPage([media('${params['SearchTerm']} result')], 1);
      final app = await pumpSearch(tester, api);
      final input = find.byType(TextField);
      expect(find.byTooltip('清空搜索'), findsNothing);

      await tester.enterText(input, 'seed');
      await tester.pump();
      expect(find.byTooltip('清空搜索'), findsOneWidget);
      expect(api.calls, isEmpty);
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      expect(find.text('seed result'), findsOneWidget);
      final originalCard = tester.widget<MediaCard>(find.byType(MediaCard));

      for (final term in ['n', 'ne', 'new']) {
        await tester.enterText(input, term);
        await tester.pump();
        expect(
          tester.widget<MediaCard>(find.byType(MediaCard)),
          same(originalCard),
        );
      }
      await tester.pump(const Duration(milliseconds: 449));
      expect(api.calls, hasLength(1));
      expect(find.text('seed result'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(api.calls, hasLength(2));
      expect(api.calls.last.params['SearchTerm'], 'new');
      expect(find.text('new result'), findsOneWidget);
      expect(find.text('seed result'), findsNothing);

      await tester.enterText(input, 'pending');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byTooltip('清空搜索'));
      await tester.pump();
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
      expect(find.byTooltip('清空搜索'), findsNothing);
      expect(find.byType(MediaCard), findsNothing);
      expect(find.text('找一部想看的'), findsOneWidget);
      final clearedTitle = tester.widget<PageTitle>(find.byType(PageTitle));
      await tester.pump(const Duration(milliseconds: 500));
      expect(api.calls, hasLength(2));
      expect(
        tester.widget<PageTitle>(find.byType(PageTitle)),
        same(clearedTitle),
      );
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    },
  );

  testWidgets('new input cancels the old request and rejects its late result', (
    tester,
  ) async {
    final oldResponse = Completer<MediaPage>();
    final api = FixtureApi()
      ..onQuery = (params, _) => params['SearchTerm'] == 'old'
          ? oldResponse.future
          : Future.value(MediaPage([media('current result')], 1));
    final app = await pumpSearch(tester, api);
    final input = find.byType(TextField);
    await tester.enterText(input, 'old');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(api.calls, hasLength(1));
    final oldScope = api.calls.single.scope;
    expect(oldScope.cancelled, isFalse);

    await tester.enterText(input, 'current');
    await tester.pump();
    expect(oldScope.cancelled, isTrue);
    await tester.pump(const Duration(milliseconds: 449));
    expect(api.calls, hasLength(1));
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    expect(api.calls, hasLength(2));
    expect(find.text('current result'), findsOneWidget);

    oldResponse.complete(MediaPage([media('stale result')], 1));
    await tester.pump();
    expect(find.text('stale result'), findsNothing);
    expect(find.text('current result'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
  });
}
