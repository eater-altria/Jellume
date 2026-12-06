import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/home_controller.dart';
import 'package:jellume/core/models.dart';

import 'support/fixture_api.dart';

MediaItem collection(String id) => MediaItem({
  'Id': id,
  'Name': id,
  'Type': 'CollectionFolder',
  'CollectionType': 'movies',
});

void main() {
  test(
    'hero snapshot is immutable, ordered and shared across selections',
    () async {
      final api = FixtureApi();
      api.onViews = (_) async =>
          MediaPage([collection('first'), collection('second')], 2);
      final first = media('duplicate');
      api.onQuery = (params, _) async => params['ParentId'] == 'first'
          ? MediaPage([collection('folder'), first, media('a')], 3)
          : MediaPage([media('duplicate'), media('b')], 2);
      final home = HomeController(api);
      addTearDown(home.dispose);

      await home.refresh();
      final snapshot = home.heroes;
      expect(snapshot.map((item) => item.id), ['duplicate', 'a', 'b']);
      expect(snapshot.first, same(first));
      expect(home.heroes, same(snapshot));
      expect(() => snapshot.clear(), throwsUnsupportedError);
      expect(home.rows['first']!.items, hasLength(3));

      home.selectHero(snapshot.last);
      expect(home.hero, same(snapshot.last));
      expect(home.heroes, same(snapshot));
      expect(home.hero, same(snapshot.last));
    },
  );

  test(
    'carousel shows the first ten unique media items across libraries',
    () async {
      final api = FixtureApi();
      api.onViews = (_) async =>
          MediaPage([collection('first'), collection('second')], 2);
      final first = [
        collection('folder'),
        for (var i = 0; i < 6; i++) media('$i'),
      ];
      final second = [media('5'), for (var i = 6; i < 15; i++) media('$i')];
      api.onQuery = (params, _) async => params['ParentId'] == 'first'
          ? MediaPage(first, first.length)
          : MediaPage(second, second.length);
      final home = HomeController(api);
      addTearDown(home.dispose);

      await home.refresh();
      expect(
        home.heroes.map((item) => item.id),
        List.generate(10, (i) => '$i'),
      );
      expect(home.rows['second']!.items, second);

      home.selectHero(home.heroes.last);
      home.rows['second']!.removeWhere((item) => item.id == '9');
      expect(home.heroes.last.id, '10');
      expect(home.hero, same(home.heroes.first));
    },
  );

  test(
    'pagination invalidates only after success and retains failed retry data',
    () async {
      final api = FixtureApi();
      api.onQuery = (_, _) async => MediaPage([media('a')], 3);
      final home = HomeController(api);
      addTearDown(home.dispose);
      await home.refresh();
      final pager = home.rows[library.id]!;
      final first = home.heroes;
      home.selectHero(first.single);

      final pending = Completer<MediaPage>();
      api.onQuery = (params, _) {
        expect(params['StartIndex'], 1);
        return pending.future;
      };
      final failed = pager.load();
      expect(home.heroes, same(first));
      pending.completeError(StateError('temporary fixture failure'));
      await failed;
      expect(pager.error, isA<StateError>());
      expect(home.heroes, same(first));
      expect(home.hero, same(first.single));

      api.onQuery = (params, _) async {
        expect(params['StartIndex'], 1);
        return MediaPage([media('b'), media('c')], 3);
      };
      await pager.load();
      final next = home.heroes;
      expect(next, isNot(same(first)));
      expect(next.map((item) => item.id), ['a', 'b', 'c']);
      expect(first.map((item) => item.id), ['a']);
      expect(home.hero, same(first.single));
      expect(pager.error, isNull);

      home.selectHero(next[1]);
      pager.removeWhere((item) => item.id == 'b');
      expect(home.heroes.map((item) => item.id), ['a', 'c']);
      expect(home.hero!.id, 'a');
      expect(next.map((item) => item.id), ['a', 'b', 'c']);
    },
  );

  test(
    'library refresh reorders and removes heroes with selection fallback',
    () async {
      final api = FixtureApi();
      var libraries = [collection('first'), collection('second')];
      api.onViews = (_) async => MediaPage(libraries, libraries.length);
      var revision = 0;
      api.onQuery = (params, _) async => MediaPage([
        MediaItem({
          'Id': '${params['ParentId']}-movie',
          'Name': 'Revision $revision',
          'Type': 'Movie',
        }),
      ], 1);
      final home = HomeController(api);
      addTearDown(home.dispose);
      await home.refresh();
      final original = home.heroes;
      home.selectHero(original.last);
      final secondPager = home.rows['second'];

      libraries = libraries.reversed.toList();
      revision++;
      await home.refresh();
      expect(home.heroes.map((item) => item.id), [
        'second-movie',
        'first-movie',
      ]);
      expect(home.hero!.id, 'second-movie');
      expect(home.hero!.name, 'Revision 1');
      expect(home.hero, isNot(same(original.last)));
      expect(home.rows['second'], same(secondPager));
      expect(original.map((item) => item.id), ['first-movie', 'second-movie']);

      libraries = [collection('first')];
      await home.refresh();
      expect(secondPager!.disposed, isTrue);
      expect(home.heroes.map((item) => item.id), ['first-movie']);
      expect(home.hero!.id, 'first-movie');

      libraries = [collection('third'), collection('first')];
      await home.refresh();
      expect(home.heroes.map((item) => item.id), [
        'third-movie',
        'first-movie',
      ]);
      expect(home.hero!.id, 'third-movie');

      libraries = [];
      await home.refresh();
      expect(home.heroes, isEmpty);
      expect(home.hero, isNull);
    },
  );

  test(
    'late cancelled page cannot replace the snapshot before resumed data',
    () async {
      final api = FixtureApi();
      api.onQuery = (_, _) async => MediaPage([media('a')], 2);
      final home = HomeController(api);
      addTearDown(home.dispose);
      await home.refresh();
      final snapshot = home.heroes;
      final pager = home.rows[library.id]!;
      final stale = Completer<MediaPage>();
      api.onQuery = (_, _) => stale.future;
      final pending = pager.load();
      home.setActive(false);
      stale.complete(MediaPage([media('stale')], 2));
      await pending;
      expect(home.heroes, same(snapshot));
      expect(home.heroes.single.id, 'a');

      api.onQuery = (_, _) async => MediaPage([media('b')], 2);
      home.setActive(true);
      await drain();
      expect(home.heroes.map((item) => item.id), ['a', 'b']);
      expect(snapshot.single.id, 'a');
    },
  );
}
