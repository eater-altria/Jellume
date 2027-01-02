import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/file_catalog.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/metadata_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

RemoteFile video(String path, [int size = 9000000000]) =>
    RemoteFile(path: path, isDirectory: false, size: size);

MediaMatch movie(int id, {String name = '100%_! Film'}) => MediaMatch(
  work: {
    'Type': 'Movie',
    'Name': name,
    'OriginalTitle': 'Original',
    'ProviderIds': {'Tmdb': '$id'},
    'ProductionYear': 2024,
    'Genres': ['Drama'],
    'Tags': ['Tag'],
    'People': [
      {'Id': 'person:1', 'Name': 'A'},
    ],
  },
);

MediaMatch show(int sn, List<int> episodes) => MediaMatch(
  work: {
    'Type': 'Series',
    'Name': 'Show',
    'ProviderIds': {'Tmdb': '1'},
    'ImageTags': {'Primary': 'poster'},
  },
  season: {'Type': 'Season', 'Name': 'Season $sn', 'IndexNumber': sn},
  episodes: [
    for (final ep in episodes)
      {
        'Name': 'Episode $ep',
        'Type': 'Episode',
        'ParentIndexNumber': sn,
        'IndexNumber': ep,
      },
  ],
);

void main() {
  sqfliteFfiInit();
  late Database db;
  late FileCatalog catalog;
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        singleInstance: false,
        onCreate: (db, _) => FileCatalog.create(db),
      ),
    );
    catalog = FileCatalog(() async => db);
  });
  tearDown(() async => db.close());

  Future<List<bool>> scan(
    List<RemoteFile> files, {
    String server = 'a',
    String id = '1',
    ScrapeMode mode = ScrapeMode.incremental,
  }) => db.transaction((tx) => catalog.observe(tx, server, id, files, mode));

  test(
    'batched observations, rollback, changed fingerprint and manual lock',
    () async {
      final videos = List.generate(405, (i) => video('目录/$i.mp4'));
      final first = videos.first;
      expect((await scan(videos)).every((v) => v), true);
      expect(await catalog.itemForPath('a', first.path), null);
      final id = await catalog.match(db, 'a', first, movie(5));
      expect(await scan([first]), [false]);
      final changed = video(first.path, 10);
      expect(await scan([changed], mode: ScrapeMode.unmatched), [false]);
      expect(await scan([changed]), [true]);
      expect(await catalog.match(db, 'a', first, movie(7)), null);
      expect(await catalog.itemForPath('a', changed.path), id);
      await catalog.match(
        db,
        'a',
        changed,
        movie(6),
        manual: true,
        locked: true,
      );
      expect(await scan([changed], mode: ScrapeMode.all), [false]);
      expect(await catalog.match(db, 'a', changed, movie(7)), null);
      expect(await catalog.isLocked('a', changed.path), true);
      final before = await catalog.itemForPath('a', changed.path);
      await catalog.unlock(db, 'a', changed.path);
      expect(await catalog.isLocked('a', changed.path), false);
      expect(await catalog.itemForPath('a', changed.path), before);
      try {
        await db.transaction<void>((tx) async {
          await catalog.unmatch(tx, 'a', changed.path);
          throw StateError('rollback');
        });
      } on StateError catch (e) {
        expect(e.message, 'rollback');
      }
      expect(await catalog.itemForPath('a', changed.path), before);
      await catalog.unmatch(db, 'a', changed.path);
      expect(await catalog.itemForPath('a', changed.path), null);
      expect(
        (await catalog.query('a', {'IncludeItemTypes': 'Movie'})).total,
        0,
      );
      expect(await scan([changed]), [true]);
    },
  );

  test(
    'multi-version visibility, case-sensitive roots and server isolation',
    () async {
      final files = [
        'A%_/电影/a.mp4',
        'A%_/电影/sub/b.mp4',
        'a%_/电影/c.mp4',
        'A%_/电影2/d.mp4',
      ].map((p) => video(p)).toList();
      await scan(files);
      for (final f in files) {
        await catalog.match(db, 'a', f, movie(1));
      }
      final id = (await catalog.itemForPath('a', files.first.path))!;
      final item = await catalog.item('a', id);
      expect(item.sources.length, 4);
      expect(item.sources.first['Size'], 9000000000);
      expect(await catalog.folderCounts('a', 'A%_'), {
        'A%_/电影': 2,
        'A%_/电影2': 1,
      });
      expect(await catalog.folderCounts('a', 'A%_/电影', includeParent: true), {
        'A%_/电影': 2,
        'A%_/电影/sub': 1,
      });
      final source = item.sources.first['Id'] as String;
      expect((await catalog.fileForSource('a', source)).path, files.first.path);
      await scan([files.first], server: 'b');
      final other = await catalog.match(db, 'b', files.first, movie(1));
      expect(other == id, false);
      await expectLater(
        catalog.fileForSource('b', source),
        throwsA(isA<FileFailure>()),
      );
      await expectLater(catalog.item('b', id), throwsA(isA<FileFailure>()));
      await catalog.finishScan(db, 'a', '2', 'A%_/电影', recursive: false);
      expect((await catalog.item('a', id)).sources.length, 3);
      await expectLater(
        catalog.fileForSource('a', source),
        throwsA(isA<FileFailure>()),
      );
      await catalog.finishScan(db, 'a', '2', 'A%_/电影', recursive: true);
      expect((await catalog.item('a', id)).sources.length, 2);
      expect(await scan([files.first]), [false]);
      expect((await catalog.item('a', id)).sources.length, 3);
      await catalog.removeServer(db, 'a');
      expect((await catalog.query('a', {})).total, 0);
      expect((await catalog.query('b', {})).total, 1);
    },
  );

  test(
    'direct item history and user state survive registration and scraping',
    () async {
      final f = video('Film.mp4');
      final id = await catalog.registerVideo('a', f);
      await Future.wait([
        catalog.patchUserData('a', id, {'IsFavorite': true}),
        catalog.patchUserData('a', id, {'PlaybackPositionTicks': 100}),
      ]);
      expect((await catalog.query('a', {})).total, 0);
      expect((await catalog.query('a', {'FileHistory': true})).total, 1);
      expect(
        (await catalog.query('a', {'FileResume': true})).items.single.favorite,
        true,
      );
      await scan([f]);
      expect(await catalog.registerVideo('a', f), id);
      await catalog.finishScan(db, 'a', '1', '', recursive: true);
      final matched = (await catalog.match(db, 'a', f, movie(1)))!;
      expect(await catalog.registerVideo('a', f), matched);
      expect((await catalog.item('a', matched)).positionTicks, 100);
      await catalog.patchUserData('a', matched, {
        'Played': true,
        'PlaybackPositionTicks': 0,
      });
      await catalog.match(db, 'a', f, movie(1, name: 'new title'));
      expect((await catalog.query('a', {'FileResume': true})).total, 0);
      expect(
        (await catalog.query('a', {'FileHistory': true})).items.single.name,
        'new title',
      );
      expect((await catalog.query('a', {'Filters': 'IsFavorite'})).total, 1);
    },
  );

  test('series, seasons, episodes, next up and multi-episode files', () async {
    final a = video('S01E01E02.mkv'), b = video('S02E01.mkv');
    await scan([a, b]);
    final first = (await catalog.match(db, 'a', a, show(1, [1, 2])))!;
    final last = await catalog.match(db, 'a', b, show(2, [1]));
    final series = (await catalog.query('a', {
      'ParentId': 'tvshows',
      'IncludeItemTypes': 'Series',
    })).items.single;
    final seasons = await catalog.query('a', {
      'ParentId': series.id,
      'FileSeasons': true,
      'SortBy': 'IndexNumber',
    });
    expect(seasons.total, 2);
    final episodes = await catalog.query('a', {
      'ParentId': seasons.items.first.id,
      'IncludeItemTypes': 'Episode',
      'SortBy': 'ParentIndexNumber,IndexNumber',
    });
    expect(episodes.total, 2);
    expect(episodes.items.first.id, first);
    expect(episodes.items.last.seriesId, series.id);
    expect(
      episodes.items.last.sources.single['Id'],
      episodes.items.first.sources.single['Id'],
    );
    expect((await catalog.query('a', {'FileNextUp': true})).total, 0);
    await catalog.patchUserData('a', first, {'Played': true});
    expect(
      (await catalog.query('a', {'FileNextUp': true})).items.single.id,
      episodes.items.last.id,
    );
    await catalog.patchUserData('a', episodes.items.last.id, {'Played': true});
    expect(
      (await catalog.query('a', {'FileNextUp': true})).items.single.id,
      last,
    );
  });

  test(
    'SQL literal search, facets, pagination, ordering and bound IDs',
    () async {
      final a = video('A.mkv'), b = video('B.mkv');
      await scan([a, b]);
      final id = await catalog.match(db, 'a', a, movie(1));
      await catalog.match(db, 'a', b, movie(2, name: 'Z'));
      expect(await catalog.filters('a', 'movies', 'Movie'), {
        'Genres': ['Drama'],
        'Tags': ['Tag'],
        'Years': ['2024'],
      });
      final page = await catalog.query('a', {
        'SearchTerm': '%_!',
        'Tags': 'Tag',
        'Genres': 'Drama|Comedy',
        'Years': '2024',
        'PersonIds': 'person:1',
      });
      expect(page.items.single.id, id);
      expect((await catalog.query('a', {'Ids': "x' OR 1=1 --"})).total, 0);
      final second = await catalog.query('a', {
        'Limit': 1,
        'StartIndex': 1,
        'SortBy': 'IsFolder,SortName',
        'SortOrder': 'Descending,Descending',
      });
      expect(second.items.single.id, id);
      expect(second.total, 2);
      expect(second.hasMore, false);
    },
  );

  test('match revisions change only on accepted edits', () async {
    final f = video('Film.mkv');
    await scan([f]);
    Future<int> revision() async =>
        (await db.query('fc_file')).single['revision'] as int;
    expect(await revision(), 0);
    await catalog.match(db, 'a', f, movie(1), manual: true, locked: true);
    await catalog.match(db, 'a', f, movie(2));
    await scan([f]);
    expect(await revision(), 1);
    await catalog.unlock(db, 'a', f.path);
    expect(await revision(), 2);
    await catalog.match(db, 'a', f, movie(2));
    expect(await revision(), 3);
    await catalog.unmatch(db, 'a', f.path);
    expect(await revision(), 4);
  });

  test('old direct checkpoint follows first match but never replaces newer playback', () async {
    final f = video('A.mp4');
    final direct = await catalog.registerVideo('a', f);
    Future<void> save(String item, String playback, int position) =>
        catalog.patchUserData(
          'a',
          item,
          {'PlaybackPositionTicks': position},
          sourceId: direct,
          playbackId: playback,
        );
    await save(direct, 'first', 100);
    final matched = (await catalog.match(db, 'a', f, movie(1)))!;
    await save(direct, 'first', 200);
    expect((await catalog.item('a', matched)).positionTicks, 200);
    await save(matched, 'second', 300);
    await save(direct, 'first', 400);
    expect((await catalog.item('a', matched)).positionTicks, 300);
    await scan([video(f.path, 999)]);
    await save(matched, 'second', 500);
    expect((await catalog.item('a', matched)).positionTicks, 300);
  });

  test('merged file completion propagates only for selected version and deduplicates', () async {
    final both = video('S01E01E02.mkv'),
        single = video('E01.mp4'),
        last = video('E03.mkv');
    await scan([both, single, last]);
    final first = (await catalog.match(db, 'a', both, show(1, [1, 2])))!;
    await catalog.match(db, 'a', single, show(1, [1]));
    final third = await catalog.match(db, 'a', last, show(1, [3]));
    final entries = (await catalog.query('a', {
      'IncludeItemTypes': 'Episode',
      'SortBy': 'IndexNumber',
    })).items;
    final second = entries[1].id;
    String source(RemoteFile f) =>
        entries.first.sources.singleWhere((s) => s['Path'] == f.path)['Id']
            as String;
    expect(entries[1].sources.single['Id'], source(both));
    Future<void> complete(RemoteFile f, String id) => catalog.patchUserData(
      'a',
      first,
      {'Played': true},
      sourceId: source(f),
      playbackId: id,
    );
    Future<String> next() async =>
        (await catalog.query('a', {'FileNextUp': true})).items.single.id;
    await complete(single, 'solo');
    expect(await next(), second);
    await catalog.patchUserData('a', second, {'IsFavorite': true});
    await complete(both, 'combined');
    await complete(both, 'combined');
    expect(await next(), third);
    expect((await catalog.item('a', first)).userData['PlayCount'], 2);
    final other = await catalog.item('a', second);
    expect(other.favorite, true);
    expect(other.userData['PlayCount'], 1);
    await catalog.patchUserData('a', second, {'Played': false});
    expect(await next(), second);
    expect((await catalog.item('a', first)).played, true);
  });

  test(
    'next up ignores detached episodes but retains other available versions',
    () async {
      final a = video('a.mkv'), b = video('b.mkv'), c = video('c.mkv');
      await scan([a, b, c]);
      final id = (await catalog.match(db, 'a', a, show(1, [1])))!;
      await catalog.match(db, 'a', b, show(1, [1]));
      await catalog.match(db, 'a', c, show(1, [2]));
      await catalog.patchUserData('a', id, {'Played': true});
      await catalog.unmatch(db, 'a', a.path);
      expect((await catalog.query('a', {'FileNextUp': true})).total, 1);
      await catalog.match(db, 'a', b, movie(3), manual: true);
      expect((await catalog.query('a', {'FileNextUp': true})).total, 0);
    },
  );

  test('measured runtime survives first identification and refresh, play count sorts', () async {
    final a = video('a.mkv'), b = video('b.mkv');
    final direct = await catalog.registerVideo('a', a);
    await catalog.patchUserData('a', direct, {'RunTimeTicks': 120});
    await scan([a, b]);
    final short = movie(1, name: 'Z')..work['RunTimeTicks'] = 90;
    final long = movie(2, name: 'A')..work['RunTimeTicks'] = 100;
    final id = (await catalog.match(db, 'a', a, short))!;
    await catalog.match(db, 'a', b, long);
    Future<String> longest() async =>
        (await catalog.query('a', {'SortBy': 'Runtime'})).items.last.id;
    expect(await longest(), id);
    await catalog.match(db, 'a', a, short);
    expect(await longest(), id);
    expect((await catalog.item('a', id)).ticks, 120);
    for (final playback in ['a', 'a', 'b', 'a']) {
      await catalog.patchUserData(
        'a',
        id,
        {'Played': true},
        sourceId: direct,
        playbackId: playback,
      );
    }
    final sorted = await catalog.query('a', {
      'SortBy': 'PlayCount',
      'SortOrder': 'Descending',
    });
    expect(sorted.items.first.id, id);
    expect(sorted.items.first.userData['PlayCount'], 2);
  });

  test(
    'direct file completed before matching covers identified episodes',
    () async {
      final file = video('S01E01E02.mp4');
      final direct = await catalog.registerVideo('a', file);
      await catalog.patchUserData(
        'a',
        direct,
        {'Played': true},
        sourceId: direct,
        playbackId: 'before',
      );
      await catalog.match(db, 'a', file, show(1, [1, 2]));
      final episodes = await catalog.query('a', {
        'IncludeItemTypes': 'Episode',
      });
      expect(episodes.items.map((e) => e.userData['PlayCount']).toList(), [
        1,
        1,
      ]);
      expect((await catalog.query('a', {'FileNextUp': true})).total, 0);
    },
  );

  test(
    'legacy upgrade backfills direct fingerprint and measured duration',
    () async {
      final old = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      try {
        await old.execute(
          'CREATE TABLE fc_file(fingerprint TEXT,matched TEXT)',
        );
        await old.execute('CREATE TABLE fc_item(userdata TEXT)');
        await old.insert('fc_file', {'fingerprint': 'v1'});
        await old.insert('fc_item', {'userdata': '{"RunTimeTicks":120}'});
        await old.transaction((tx) => FileCatalog.upgradePlayback(tx));
        final file = (await old.query('fc_file')).single;
        expect(file['revision'], 0);
        expect(file['direct_fingerprint'], 'v1');
        expect((await old.query('fc_item')).single['measured'], 120);
      } finally {
        await old.close();
      }
    },
  );

  test(
    'on-disk reopen preserves bindings and source removal clears all tables',
    () async {
      final temp = await Directory.systemTemp.createTemp('jellume-catalog-');
      Future<Database> open() => databaseFactoryFfi.openDatabase(
        '${temp.path}/catalog.db',
        options: OpenDatabaseOptions(
          singleInstance: false,
          version: 1,
          onCreate: (db, _) => FileCatalog.create(db),
        ),
      );
      Database? handle;
      try {
        var disk = handle = await open();
        final local = FileCatalog(() async => disk);
        final file = video('folder/Film.mp4');
        final source = await local.registerVideo('a', file);
        await local.observe(disk, 'a', 'scan', [file], ScrapeMode.all);
        final id = (await local.match(
          disk,
          'a',
          file,
          movie(42),
          manual: true,
          locked: true,
        ))!;
        await local.patchUserData('a', id, {'IsFavorite': true});
        await local.patchUserData(
          'a',
          source,
          {'Played': true},
          sourceId: source,
          playbackId: 'session',
        );
        await disk.close();
        disk = handle = await open();
        expect(await local.isLocked('a', file.path), true);
        expect((await local.item('a', id)).favorite, true);
        await local.patchUserData(
          'a',
          source,
          {'Played': true},
          sourceId: source,
          playbackId: 'session',
        );
        expect((await local.item('a', id)).userData['PlayCount'], 1);
        await disk.transaction((tx) => local.removeServer(tx, 'a'));
        for (final table in [
          'fc_file',
          'fc_item',
          'fc_link',
          'fc_facet',
          'fc_playback',
        ]) {
          expect(await disk.query(table), []);
        }
      } finally {
        await handle?.close();
        await temp.delete(recursive: true);
      }
    },
  );
}
