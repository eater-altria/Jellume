import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/file_catalog.dart';
import 'package:jellume/core/files/file_database.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/metadata_models.dart';
import 'package:jellume/core/files/scrape_models.dart';
import 'package:jellume/core/files/scrape_store.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

RemoteFile _file(int index, {int size = 100}) =>
    RemoteFile(path: '$index.mkv', isDirectory: false, size: size);

ScrapeOutcome _episode(
  int index,
  List<int> episodes, {
  String title = '剧',
  int season = 1,
}) => (
  file: _file(index),
  result: ResultKind.success,
  error: null,
  match: MediaMatch(
    work: {
      'ProviderIds': {'Tmdb': '42'},
      'Type': 'Series',
      'Name': title,
      'Genres': [title],
      'People': [
        for (var i = 0; i < 30; i++) {'Id': 'person:$i'},
      ],
    },
    season: {'Type': 'Season', 'Name': '$title-$season', 'IndexNumber': season},
    episodes: [
      for (final ep in episodes)
        {
          'Type': 'Episode',
          'Name': 'E$ep',
          'ParentIndexNumber': season,
          'IndexNumber': ep,
        },
    ],
  ),
);

void main() {
  sqfliteFfiInit();
  late FileDatabase database;
  late Database db;
  late FileCatalog catalog;
  late ScrapeStore store;
  late RequestScope scope;
  setUp(() async {
    scope = RequestScope();
    database = FileDatabase(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    db = await database.open();
    catalog = FileCatalog(database.open);
    store = ScrapeStore(database, catalog);
  });
  tearDown(() async {
    scope.cancel();
    await database.close();
  });

  Future<ScrapeTask> scan(int count) async {
    final job = await store.enqueue(
      'a',
      '',
      const ScrapeOptions(mode: ScrapeMode.all),
    );
    final t = await store.start(job.id);
    await store.beginDirectory(t, '', scope);
    await store.scanBatch(t, [
      for (int i = 1; i <= count; i++) _file(i),
    ], scope);
    await store.finishDirectory(t, '', count, scope);
    return store.finishScan(t, scope);
  }

  test(
    'one series and season write per commit keeps every source and episode',
    () async {
      final direct = await catalog.registerVideo('a', _file(1));
      await catalog.patchUserData('a', direct, {'PlaybackPositionTicks': 123});
      final task = await scan(5);
      await db.execute('CREATE TABLE writes(kind TEXT)');
      await db.execute(
        '''CREATE TRIGGER count_metadata AFTER UPDATE OF metadata ON fc_item
      BEGIN INSERT INTO writes VALUES(NEW.kind); END''',
      );
      await db.execute(
        """CREATE TRIGGER count_people AFTER INSERT ON fc_facet
      WHEN NEW.category='People' BEGIN INSERT INTO writes VALUES('Person'); END""",
      );
      final updated = await store.commit(task, [
        _episode(1, [1, 2]),
        _episode(2, [2]),
        _episode(3, [3]),
      ], scope);
      expect(updated.success, 3);
      final writes = await db.rawQuery(
        'SELECT kind,count(*) n FROM writes GROUP BY kind',
      );
      expect(
        {for (final r in writes) r['kind']: r['n']},
        {'Series': 1, 'Season': 1, 'Person': 30, 'Episode': 4},
      );
      final links = await db.rawQuery(
        'SELECT source,count(*) n FROM fc_link GROUP BY source ORDER BY n',
      );
      expect(links.map((e) => e['n']), [3, 3, 4]);
      final episodes = await catalog.query('a', {
        'IncludeItemTypes': 'Episode',
        'SortBy': 'IndexNumber',
      });
      expect(episodes.items.first.positionTicks, 123);
      expect(episodes.items[1].sources.length, 2);
      final id = episodes.items.first.seriesId;
      await catalog.patchUserData('a', id, {'IsFavorite': true});
      await store.commit(updated, [
        _episode(4, [4], title: 'Show'),
        _episode(5, [5], title: '新版'),
      ], scope);
      final series = await catalog.item('a', id);
      expect(series.favorite, true);
      expect(series.name, '新版');
      expect((await catalog.filters('a', 'tvshows', 'Series'))['Genres'], [
        '新版',
      ]);
      expect(
        (await catalog.query('a', {
          'FileSeasons': true,
          'ParentId': id,
        })).items.single.name,
        '新版-1',
      );
    },
  );

  test('stale revision, changed file, missing and locked rows do not refresh parents', () async {
    final task = await scan(5);
    await catalog.match(
      db,
      'a',
      _file(2),
      _episode(2, [2]).match!,
      manual: true,
    );
    await catalog.match(
      db,
      'a',
      _file(3),
      _episode(3, [3]).match!,
      manual: true,
      locked: true,
    );
    await catalog.registerVideo('a', _file(4, size: 101));
    await db.update(
      'fc_file',
      {'available': 0},
      where: 'server=? AND path=?',
      whereArgs: ['a', _file(5).path],
    );
    final updated = await store.commit(task, [
      _episode(1, [1], title: 'Current'),
      for (int i = 2; i <= 5; i++) _episode(i, [i], title: 'Stale'),
    ], scope);
    expect(updated.success, 1);
    expect(updated.skipped, 4);
    expect(await catalog.isLocked('a', _file(3).path), true);
    expect(
      (await catalog.query('a', {
        'IncludeItemTypes': 'Series',
      })).items.single.name,
      'Current',
    );
    expect(
      (await db.query('fc_file', orderBy: 'path')).map((e) => e['revision']),
      [1, 1, 1, 0, 0],
    );
  });

  test(
    'direct completion merges into favorites without replacing other versions',
    () async {
      final task = await scan(5);
      final prior = await store.commit(task, [
        for (var i = 1; i <= 4; i++) _episode(i, [i]),
      ], scope);
      final ids = [
        for (var i = 1; i <= 4; i++)
          (await catalog.itemForPath('a', _file(i).path))!,
      ];
      await catalog.patchUserData('a', ids[0], {'IsFavorite': false});
      await catalog.patchUserData('a', ids[1], {'IsFavorite': true});
      final progress = {
        'IsFavorite': true,
        'Played': false,
        'PlaybackPositionTicks': 800,
        'LastPlayedDate': '2026-05-01T12:00:00Z',
        'RunTimeTicks': 1200,
      };
      await catalog.patchUserData('a', ids[2], progress);
      await catalog.patchUserData('a', ids[3], {'Played': false});
      final source = await catalog.registerVideo('a', _file(5));
      await catalog.patchUserData(
        'a',
        source,
        {
          'IsFavorite': true,
          'Played': true,
          'LastPlayedDate': '2026-04-01T12:00:00Z',
          'RunTimeTicks': 5000,
        },
        sourceId: source,
        playbackId: 'merged',
      );
      final done = await store.commit(prior, [
        _episode(5, [1, 2, 3, 4, 5]),
      ], scope);
      expect(done.success, 5);
      final first = await catalog.item('a', ids[0]);
      expect(first.played, true);
      expect(first.favorite, false);
      expect(first.ticks, 5000);
      final second = await catalog.item('a', ids[1]);
      expect(second.sources, hasLength(2));
      expect(second.favorite, true);
      expect(second.played, true);
      expect(second.userData['PlayCount'], 1);
      expect(second.userData['LastPlayedDate'], '2026-04-01T12:00:00Z');
      expect(second.userData.containsKey('RunTimeTicks'), false);
      expect((await catalog.item('a', ids[2])).userData, progress);
      expect((await catalog.item('a', ids[3])).userData, {'Played': false});
      final episodes = await catalog.query('a', {
        'IncludeItemTypes': 'Episode',
        'SortBy': 'IndexNumber',
      });
      expect(episodes.items.last.favorite, false);
      expect(episodes.items.last.played, true);
    },
  );

  test(
    'direct versions coalescing in one batch keep the latest checkpoint',
    () async {
      final task = await scan(3);
      final prior = await store.commit(task, [
        _episode(1, [1]),
      ], scope);
      final id = (await catalog.itemForPath('a', _file(1).path))!;
      await catalog.patchUserData('a', id, {'IsFavorite': true});
      for (final index in [2, 3]) {
        final source = await catalog.registerVideo('a', _file(index));
        await catalog.patchUserData('a', source, {
          'PlaybackPositionTicks': index * 100,
          'LastPlayedDate': '2026-04-0${index}T12:00:00Z',
        });
      }
      await store.commit(prior, [
        _episode(3, [1]),
        _episode(2, [1]),
      ], scope);
      final result = await catalog.item('a', id);
      expect(result.favorite, true);
      expect(result.positionTicks, 300);
      expect(result.sources, hasLength(3));
    },
  );

  test(
    'later checkpoint failure rolls back every link, parent and revision',
    () async {
      final task = await scan(2);
      await db.execute(
        """CREATE TRIGGER fail_second BEFORE UPDATE OF result ON scrape_video
      WHEN NEW.path='2.mkv' BEGIN SELECT RAISE(ABORT,'checkpoint'); END""",
      );
      final outcomes = [
        _episode(1, [1]),
        _episode(2, [2], season: 2),
      ];
      await expectLater(
        store.commit(task, outcomes, scope),
        throwsA(isA<DatabaseException>()),
      );
      expect((await store.task(task.id)).processed, 0);
      expect(await db.query('fc_item'), isEmpty);
      expect(await db.query('fc_link'), isEmpty);
      expect(await db.query('fc_file', where: 'revision<>0'), isEmpty);
      await db.execute('DROP TRIGGER fail_second');
      expect((await store.commit(task, outcomes, scope)).success, 2);
      expect(
        (await catalog.query('a', {'IncludeItemTypes': 'Season'})).total,
        2,
      );
    },
  );
}
