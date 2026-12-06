import 'dart:async';

import 'package:flutter/rendering.dart' show RenderParagraph;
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
  testWidgets(
    'history lays out two portrait covers with captions and badges underneath',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 720);
      await tester.binding.setSurfaceSize(const Size(320, 720));
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final items = List.generate(
        20,
        (i) => MediaItem({
          'Id': 'item-$i',
          'Name': 'Title $i',
          'Type': i.isEven ? 'Movie' : 'Episode',
          'MediaStreams': [
            {
              'Type': 'Video',
              'VideoRangeType': i.isEven ? 'DOVI' : 'HDR10Plus',
            },
          ],
          'UserData': {'Played': true, 'IsFavorite': true},
        }),
      );
      final api = FixtureApi()
        ..onQuery = (_, _) async => MediaPage(items, items.length);
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const MaterialApp(
            home: Scaffold(
              body: SearchHistoryPage(
                server: fixtureServer,
                history: true,
                bottomInset: 96,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final covers = <Rect>[];
      for (var i = 0; i < 2; i++) {
        final card = find.byWidgetPredicate(
          (w) => w is MediaCard && w.item.id == items[i].id,
        );
        final cover = tester.getRect(
          find.descendant(of: card, matching: find.byType(AspectRatio)).first,
        );
        final title = tester.getRect(
          find.descendant(of: card, matching: find.text('Title $i')).first,
        );
        final badge = tester.getRect(
          find.descendant(
            of: card,
            matching: find.text(i == 0 ? 'Dolby Vision' : 'HDR10+'),
          ),
        );
        final watched = tester.getRect(
          find.descendant(
            of: card,
            matching: find.byWidgetPredicate(
              (w) => w is Icon && w.semanticLabel == '已观看',
            ),
          ),
        );
        covers.add(cover);
        expect(cover.width / cover.height, closeTo(2 / 3, .01));
        expect(title.left, closeTo(cover.left, .1));
        expect(title.top, greaterThan(cover.bottom));
        expect(badge.top, greaterThanOrEqualTo(title.bottom));
        expect(watched.top, greaterThanOrEqualTo(title.bottom));
        expect(badge.right, lessThanOrEqualTo(tester.getRect(card).right));
        expect(badge.overlaps(watched), isFalse);
      }
      expect(covers.first.top, covers.last.top);
      expect(covers.last.left, greaterThan(covers.first.right));
      final list = find.byType(CustomScrollView);
      expect(tester.getBottomLeft(list).dy, 720 - 96);
      final gesture = await tester.startGesture(
        tester.getBottomLeft(list) + const Offset(80, -24),
      );
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(0, -60));
        await tester.pump(const Duration(milliseconds: 40));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('观看记录').hitTestable(), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('series watch progress wraps below the premiere year', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    final series = MediaItem(
      {'Id': 'series', 'Name': '合成剧集', 'Type': 'Series', 'ProductionYear': 2021},
      latestWatchedEpisode: (season: 12, episode: 1234),
    );
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 108,
                child: DefaultTextStyle(
                  style: const TextStyle(),
                  softWrap: false,
                  maxLines: 1,
                  child: MediaCard(
                    server: fixtureServer,
                    item: series,
                    onTap: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final year = find.text('2021');
    final progress = find.text('观看到第12季第1234集');
    expect(
      tester.getTopLeft(progress).dy,
      greaterThan(tester.getBottomLeft(year).dy),
    );
    expect(
      tester.getSize(progress).height,
      greaterThan(tester.getSize(year).height),
    );
    expect(
      tester.renderObject<RenderParagraph>(progress).didExceedMaxLines,
      isFalse,
    );
  });

  testWidgets(
    'search fetches portrait titles before episodes and albums and preserves proportions at 320px',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 800);
      // Keep the native keyboard inset in the same logical coordinates as the simulated phone.
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      tester.view.padding = const FakeViewPadding(top: 20);
      await tester.binding.setSurfaceSize(const Size(320, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      // Server catalog intentionally mixes an Episode between portrait titles.
      final catalog = [
        MediaItem({'Id': 'Movie', 'Name': 'Movie', 'Type': 'Movie'}),
        MediaItem({'Id': 'Episode', 'Name': 'Episode', 'Type': 'Episode'}),
        MediaItem({'Id': 'Series', 'Name': 'Series', 'Type': 'Series'}),
        MediaItem({
          'Id': 'MusicAlbum',
          'Name': 'MusicAlbum',
          'Type': 'MusicAlbum',
        }),
      ];
      final api = FixtureApi()
        ..onQuery = (params, _) async {
          final allowed = '${params['IncludeItemTypes']}'.split(',').toSet();
          final offset = params['StartIndex'] as int? ?? 0;
          final limit = params['Limit'] as int? ?? 36;
          final matched = catalog
              .where((item) => allowed.contains(item.type))
              .toList();
          return MediaPage(
            matched.skip(offset).take(limit).toList(),
            matched.length,
          );
        };
      final app = await pumpSearch(tester, api);
      addTearDown(app.dispose);
      await tester.enterText(find.byType(TextField), 'all');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      tester.view.viewInsets = const FakeViewPadding();
      await tester.pumpAndSettle();
      expect(
        api.calls.map((c) => c.params['IncludeItemTypes']).toList(),
        ['Movie,Series,BoxSet', 'Episode,MusicAlbum'],
      );
      expect(api.calls[0].params['Limit'], 36);
      expect(api.calls[1].params['Limit'], 34);
      Rect art(String id) => tester.getRect(
        find
            .descendant(
              of: find.byWidgetPredicate(
                (w) => w is MediaCard && w.item.id == id,
              ),
              matching: find.byType(AspectRatio),
            )
            .first,
      );
      final ordered = ['Movie', 'Series', 'Episode', 'MusicAlbum'];
      final frames = ordered.map(art).toList();
      expect(frames[0].top, frames[1].top);
      expect(frames[2].top, greaterThan(frames[1].bottom));
      expect(frames[3].top, greaterThan(frames[2].bottom));
      for (final (i, ratio) in [2 / 3, 2 / 3, 16 / 9, 1.0].indexed) {
        expect(frames[i].width / frames[i].height, closeTo(ratio, .01));
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'paginated search exhausts portrait phase before querying episodes on later pages',
    (tester) async {
      final portrait = List.generate(
        40,
        (i) => MediaItem({
          'Id': 'series-$i',
          'Name': 'Series $i',
          'Type': i.isEven ? 'Series' : 'Movie',
        }),
      );
      final episodes = List.generate(
        4,
        (i) => MediaItem({
          'Id': 'ep-$i',
          'Name': 'Episode $i',
          'Type': 'Episode',
        }),
      );
      final api = FixtureApi()
        ..onQuery = (params, _) async {
          final types = '${params['IncludeItemTypes']}';
          final offset = params['StartIndex'] as int? ?? 0;
          final limit = params['Limit'] as int? ?? 36;
          final source = types.contains('Episode') ? episodes : portrait;
          return MediaPage(
            source.skip(offset).take(limit).toList(),
            source.length,
          );
        };
      final app = await pumpSearch(tester, api);
      addTearDown(app.dispose);
      await tester.enterText(find.byType(TextField), 'three');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      // Page 1 only requests portrait types because 36 results fill the page.
      expect(api.calls, hasLength(1));
      expect(api.calls.single.params['IncludeItemTypes'], 'Movie,Series,BoxSet');
      expect(api.calls.single.params['StartIndex'], 0);
      expect(api.calls.single.params['Limit'], 36);
      expect(find.text('Episode 0'), findsNothing);

      // Scroll to the bottom to trigger page 2: remaining 4 portrait items + 4 episodes.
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
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();

      expect(api.calls, hasLength(3));
      expect(api.calls[1].params['IncludeItemTypes'], 'Movie,Series,BoxSet');
      expect(api.calls[1].params['StartIndex'], 36);
      expect(api.calls[1].params['Limit'], 36);
      expect(api.calls[2].params['IncludeItemTypes'], 'Episode,MusicAlbum');
      expect(api.calls[2].params['StartIndex'], 0);
      expect(api.calls[2].params['Limit'], 32);

      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      final lastPortrait = find.byWidgetPredicate(
        (w) => w is MediaCard && w.item.id == 'series-39',
      );
      final firstEpisode = find.byWidgetPredicate(
        (w) => w is MediaCard && w.item.id == 'ep-0',
      );
      expect(lastPortrait, findsOneWidget);
      expect(firstEpisode, findsOneWidget);
      expect(
        tester.getTopLeft(firstEpisode).dy,
        greaterThan(tester.getBottomLeft(lastPortrait).dy),
      );
      expect(tester.takeException(), isNull);
    },
  );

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
      expect(api.calls, hasLength(2));
      expect(find.text('seed result'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(api.calls, hasLength(4));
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
      expect(api.calls, hasLength(4));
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
    expect(api.calls, hasLength(3));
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
