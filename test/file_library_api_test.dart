import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/client_identity.dart';
import 'package:jellume/core/continuation.dart';
import 'package:jellume/core/files/file_catalog.dart';
import 'package:jellume/core/files/file_library_api.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/metadata_models.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/pagination.dart';
import 'package:jellume/ui/components.dart' show canFavoriteMedia;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Offline extends Fake implements FileSystemProvider {}

final _server = Server(
  fileSource: FileConnection.smb(
    host: 'fixture.invalid',
    share: 'Media',
    guest: true,
  ),
  id: 'source',
  name: 'Fixture',
  address: 'smb://fixture.invalid:445',
  protocol: 'smb',
  userId: 'fixture',
  userName: 'fixture',
  token: '',
  deviceId: 'test',
);

FileLibraryApi _api(FileCatalog catalog) => FileLibraryApi(
  _server,
  identity: const ClientIdentity(),
  provider: _Offline(),
  catalog: catalog,
);

const _poster = 'https://image.tmdb.org/t/p/w500/Example.jpg';
const _backdrop = 'https://image.tmdb.org/t/p/w1280/Background.jpg';

void main() {
  test('file facade rejects server requests and untrusted artwork', () async {
    final api = _api(FileCatalog(() => throw StateError('no database')));
    addTearDown(api.close);
    final scope = RequestScope();
    expect(api.headers, isEmpty);
    expect(api.authFields, isEmpty);
    expect(api.resourceHeaders(api.base), isEmpty);
    expect(api.resourceHeaders(Uri.parse(_poster)), isEmpty);
    expect(await api.allowsVideoTranscoding(scope), isFalse);
    final generic = MediaApi(_server);
    addTearDown(generic.close);
    expect(generic.headers, isEmpty);
    await expectLater(generic.get('/Items'), throwsA(isA<FileFailure>()));
    expect(() => api.url('/Items'), throwsUnsupportedError);
    expect(() => api.resolveMedia('/Videos/id/stream'), throwsFormatException);
    await expectLater(
      api.subtitleBytes(api.base, scope),
      throwsUnsupportedError,
    );
    await expectLater(api.get('/Items'), throwsUnsupportedError);
    await expectLater(api.post('/Sessions/Playing'), throwsUnsupportedError);
    for (final bad in [
      'http://image.tmdb.org/t/p/w500/Example.jpg',
      'https://image.tmdb.org.invalid/t/p/w500/Example.jpg',
      'https://user@image.tmdb.org/t/p/w500/Example.jpg',
      '$_poster?key=value',
      '$_poster#fragment',
      '../poster.jpg',
    ]) {
      final item = MediaItem({
        'ImageTags': {'Primary': bad},
      });
      expect(api.image('person', 'Primary', tag: bad), isEmpty);
      expect(api.artwork(item), isNull);
      expect(await api.posterBytes(item, scope), isNull);
    }
    expect(api.image('person', 'Primary', tag: _poster), _poster);
    final item = MediaItem({
      'Type': 'Episode',
      'SeriesPrimaryImageTag': _poster,
      'ParentBackdropImageTags': [_backdrop],
    });
    expect(api.artwork(item), _poster);
    expect(api.artwork(item, 'Thumb'), _backdrop);
  });

  test('cancelled and late catalog reads cannot update a newer page', () async {
    final pending = Completer<Database>();
    var calls = 0;
    final api = _api(
      FileCatalog(() {
        calls++;
        return pending.future;
      }),
    );
    addTearDown(api.close);
    final scope = RequestScope();
    final read = api.item('missing', scope);
    scope.cancel();
    pending.completeError(StateError('old source removed'));
    await expectLater(read, throwsA(isA<Cancelled>()));
    await expectLater(api.query({}, scope), throwsA(isA<Cancelled>()));
    await expectLater(
      api.favorite('id', true, scope),
      throwsA(isA<Cancelled>()),
    );
    expect(calls, 1);
  });

  group('file catalog integration', () {
    late Database db;
    late FileCatalog catalog;
    late FileLibraryApi api;
    late RequestScope scope;
    setUp(() async {
      sqfliteFfiInit();
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      addTearDown(db.close);
      await FileCatalog.create(db);
      catalog = FileCatalog(() async => db);
      api = _api(catalog);
      addTearDown(api.close);
      scope = RequestScope();
      addTearDown(scope.cancel);
    });

    test(
      'direct files have history without a catalog favorite action',
      () async {
        const file = RemoteFile(
          path: 'Unknown.mkv',
          isDirectory: false,
          size: 24,
        );
        final id = await catalog.registerVideo(_server.id, file);
        await api.played(id, true, scope);
        final recent = (await api.watchHistory(0, 36, scope)).items.single;
        expect(recent.id, id);
        expect(canFavoriteMedia(_server, recent), isFalse);
        expect((await api.query({'ParentId': 'movies'}, scope)).items, isEmpty);
      },
    );

    Future<String> add(String path, MediaMatch match) async {
      final file = RemoteFile(path: path, isDirectory: false, size: 1024);
      await catalog.observe(db, _server.id, 'scan', [file], ScrapeMode.all);
      return (await catalog.match(db, _server.id, file, match))!;
    }

    test(
      'library, search, versions, favorite and playback state share IDs',
      () async {
        const movie = MediaMatch(
          work: {
            'Type': 'Movie',
            'Name': '影片 中文',
            'Genres': ['Drama'],
            'ImageTags': {'Primary': _poster},
            'ProviderIds': {'Tmdb': '1'},
          },
        );
        final id = await add('影片 中文/Film.2024.mp4', movie);
        expect(await add('Film.2024.4k.mkv', movie), id);
        final views = await api.views(scope);
        expect(views.items.map(libraryTypes), ['Movie', 'Series']);
        final page = await api.query({
          'ParentId': views.items.first.id,
          'SearchTerm': '中文',
          'IncludeItemTypes': 'Movie,Series,BoxSet',
          'Limit': 36,
        }, scope);
        expect(page.items.single.id, id);
        expect(
          (await api.filters('movies', 'Movie', scope))['Genres'],
          contains('Drama'),
        );
        final detail = await api.item(id, scope);
        expect(canFavoriteMedia(_server, detail), isTrue);
        expect(api.artwork(detail), _poster);
        expect(detail.sources, hasLength(2));
        final ids = detail.sources.map((s) => s['Id'] as String).toSet();
        expect(ids, hasLength(2));
        for (final source in detail.sources) {
          final file = await catalog.fileForSource(_server.id, source['Id']);
          expect(file.path, source['Path']);
        }
        await api.favorite(id, true, scope);
        await catalog.patchUserData(
          _server.id,
          id,
          playbackHistoryPatch(
            position: const Duration(seconds: 20),
            duration: const Duration(minutes: 10),
            completed: false,
            watchedAt: DateTime.utc(2026),
          ),
        );
        final favorites = await api.query({'Filters': 'IsFavorite'}, scope);
        expect(favorites.items.single.id, id);
        expect(
          (await api.resume(0, scope)).items.single.positionTicks,
          200000000,
        );
        expect((await api.watchHistory(0, 36, scope)).items.single.id, id);
        await api.played(id, true, scope);
        expect((await api.resume(0, scope)).items, isEmpty);
        expect((await api.item(id, scope)).played, isTrue);
        await api.played(id, false, scope);
        expect((await api.watchHistory(0, 36, scope)).items, isEmpty);
        expect((await api.item(id, scope)).favorite, isTrue);
        await api.favorite(id, false, scope);
        expect(
          (await api.query({'Filters': 'IsFavorite'}, scope)).items,
          isEmpty,
        );
      },
    );

    test('episode shelf and playback index advance independently', () async {
      final first = await add(
        'volume.mkv',
        MediaMatch(
          work: const {
            'Type': 'Series',
            'Name': 'Volume',
            'ProviderIds': {'Tmdb': '10'},
          },
          episodes: [
            for (var n = 101; n > 0; n--)
              {
                'Type': 'Episode',
                'Name': 'Part $n',
                'ParentIndexNumber': 1,
                'IndexNumber': n,
              },
          ],
        ),
      );
      final episode = await api.item(first, scope);
      final shelf = await api.episodes(
        episode.seriesId,
        episode.seasonId,
        24,
        scope,
      );
      expect(shelf.items, hasLength(MediaApi.episodePageSize));
      expect(shelf.items.first.episodeNumber, 25);
      final all = await seriesEpisodes(api, episode.seriesId, scope);
      expect(all, hasLength(101));
      expect(all.last.id, first);
    });

    test(
      'season pages, next up and grouped history use episode order',
      () async {
        for (final (season, episode) in [(2, 1), (1, 10), (1, 2)]) {
          await add(
            'S${season}E$episode.mp4',
            MediaMatch(
              work: const {
                'Type': 'Series',
                'Name': 'Example',
                'ProviderIds': {'Tmdb': '1'},
                'ImageTags': {'Primary': _poster},
              },
              episodes: [
                {
                  'Type': 'Episode',
                  'Name': 'Part $episode',
                  'ParentIndexNumber': season,
                  'IndexNumber': episode,
                },
              ],
            ),
          );
        }
        final shows = await api.query({
          'ParentId': 'tvshows',
          'IncludeItemTypes': 'Series',
        }, scope);
        final id = shows.items.single.id;
        final seasons = await api.seasons(id, scope);
        expect(seasons.items.map((i) => i.data['IndexNumber']), [1, 2]);
        final season = await api.episodes(id, seasons.items.first.id, 0, scope);
        expect(season.items.map((i) => i.episodeNumber), [2, 10]);
        final all = await seriesEpisodes(api, id, scope);
        expect(all.map((i) => i.episodeNumber), [2, 10, 1]);
        await api.played(all.first.id, true, scope);
        expect((await api.nextUp(0, scope)).items.single.id, all[1].id);
        await api.played(all[1].id, true, scope);
        expect((await api.nextUp(0, scope)).items.single.id, all.last.id);
        final pager = MediaPager(
          (offset, work) => api.watchHistory(offset, 1, work),
          batchSize: 1,
        );
        addTearDown(pager.dispose);
        await pager.load();
        await pager.load();
        expect(pager.offset, 2);
        expect(pager.items.single.id, id);
        expect(api.artwork(pager.items.single), _poster);
        expect(
          (await api.watchHistory(0, 36, scope, seriesId: id)).items,
          hasLength(2),
        );
      },
    );
  });
}
