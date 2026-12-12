import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/pagination.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/page_visibility.dart';
import 'package:jellume/ui/search_history.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

void main() {
  testWidgets('completed page shows refresh error and retries from zero', (
    tester,
  ) async {
    final offsets = <int>[];
    final pager = MediaPager((offset, _) async {
      offsets.add(offset);
      if (offsets.length == 2) throw StateError('offline');
      return MediaPage([media('item-${offsets.length}')], 1);
    });
    addTearDown(pager.dispose);
    await pager.load();
    await pager.load(refresh: true);
    expect(pager.items.single.id, 'item-1');
    expect(pager.canPrefetch, isFalse);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PagerFooter(pager: pager)),
      ),
    );
    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();
    expect(offsets, [0, 0, 0]);
    expect(pager.items.single.id, 'item-3');
    expect(pager.complete, isTrue);
  });

  test('duplicate wire pages advance and unbounded repeats stop', () async {
    final offsets = <int>[];
    final pager = MediaPager((offset, _) async {
      offsets.add(offset);
      if (offsets.length == 3) throw StateError('offline');
      return MediaPage([media(offset < 2 ? 'a' : 'b')], null);
    }, batchSize: 1);
    addTearDown(pager.dispose);
    await pager.load();
    await pager.load();
    expect(pager.complete, isFalse);
    await pager.load();
    expect(pager.error, isA<StateError>());
    await pager.load();
    expect(pager.items.map((i) => i.id), ['a', 'b']);
    for (var i = 0; i < 10; i++) {
      await pager.load();
    }
    expect(offsets, [0, 1, 2, 2, 3, 4, 5]);
    expect(pager.complete, isTrue);
  });

  test('a known total permits long runs of grouped series', () async {
    final pager = MediaPager(
      (offset, _) async =>
          MediaPage([media(offset < 5 ? 'series' : 'movie')], 6),
      batchSize: 1,
    );
    addTearDown(pager.dispose);
    for (var i = 0; i < 6; i++) {
      await pager.load();
    }
    expect(pager.items.map((item) => item.id), ['series', 'movie']);
    expect(pager.complete, isTrue);
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'history cancels an outdated refresh and ignores other accounts',
    (tester) async {
      final api = FixtureApi();
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      final other = Server.fromJson({...fixtureServer.toJson(), 'id': 'other'});
      app.servers.add(other);
      final slow = Completer<MediaPage>();
      api.onQuery = (_, _) async {
        if (api.calls.length == 2) return slow.future;
        return MediaPage([media('page-${api.calls.length}')], 1);
      };
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const MaterialApp(
            home: Scaffold(
              body: SearchHistoryPage(server: fixtureServer, history: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      app.updateUserData(other, media('a'), {'Played': true});
      await tester.pumpAndSettle();
      expect(api.calls, hasLength(1));
      app.updateUserData(fixtureServer, media('a'), {'Played': true});
      await tester.pump();
      app.updateUserData(fixtureServer, media('b'), {'Played': true});
      await tester.pumpAndSettle();
      expect(api.calls[1].scope.cancelled, isTrue);
      slow.complete(MediaPage([media('late')], 1));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('page-3')), findsOneWidget);
      expect(find.byKey(const ValueKey('late')), findsNothing);
    },
  );

  testWidgets(
    'selectors on one element track both fields and drop obsolete closures',
    (tester) async {
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      addTearDown(app.dispose);
      var builds = 0;
      var first = true;
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: Builder(
            builder: (context) {
              builds++;
              if (first) AppScope.select(context, (s) => s.favoriteRevision);
              AppScope.select(context, (s) => s.historyRevision(fixtureServer));
              return const SizedBox();
            },
          ),
        ),
      );
      first = false;
      app.updateUserData(fixtureServer, media('a'), {'IsFavorite': true});
      await tester.pump();
      expect(builds, 2);
      app.updateUserData(fixtureServer, media('a'), {'IsFavorite': false});
      await tester.pump();
      expect(builds, 2);
      app.updateUserData(fixtureServer, media('b'), {'Played': true});
      await tester.pump();
      expect(builds, 3);
    },
  );

  testWidgets(
    'hidden history refreshes once after stop report and tab return',
    (tester) async {
      final api = FixtureApi();
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      final observer = BrowseRouteObserver();
      addTearDown(observer.dispose);
      final active = ValueNotifier(true);
      addTearDown(active.dispose);
      var name = 'before';
      api.onQuery = (params, _) async => MediaPage([media(name)], 1);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: NavigationActivity(
            observer: observer,
            child: MaterialApp(
              navigatorObservers: [observer],
              home: Scaffold(
                body: ValueListenableBuilder(
                  valueListenable: active,
                  builder: (_, enabled, _) => SearchHistoryPage(
                    server: fixtureServer,
                    history: true,
                    active: enabled,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const SizedBox()),
        ),
      );
      await tester.pumpAndSettle();
      app.updateUserData(fixtureServer, media('new'), {
        'PlaybackPositionTicks': 100,
      });
      await tester.pumpAndSettle();
      expect(api.calls, hasLength(1));
      name = 'returned';
      navigator.pop();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('returned')), findsOneWidget);
      active.value = false;
      await tester.pump();
      app.updateUserData(fixtureServer, media('next'), {'Played': true});
      await tester.pump();
      app.updateUserData(fixtureServer, media('next'), {
        'PlaybackPositionTicks': 200,
      });
      await tester.pump();
      expect(api.calls, hasLength(2));
      name = 'tab';
      active.value = true;
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tab')), findsOneWidget);
      app.updateUserData(fixtureServer, media('next'), {'IsFavorite': true});
      await tester.pumpAndSettle();
      expect(api.calls, hasLength(3));
    },
  );
}
