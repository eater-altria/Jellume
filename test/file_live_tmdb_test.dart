import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/artwork_cache.dart';
import 'package:jellume/core/client_identity.dart';
import 'package:jellume/core/files/file_database.dart';
import 'package:jellume/core/files/file_library_api.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/scrape_models.dart';
import 'package:jellume/core/files/scrape_notifications.dart';
import 'package:jellume/core/files/tmdb_client.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Opt-in. Only send the fixed public titles from the synthetic fixture.
// Native notification behavior is covered by file_lifecycle_app instead.
class _Events extends Fake implements ScrapeNotifications {
  final completed = <ScrapeTask>[];
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> begin(ScrapeTask t, AppStrings strings) async => false;
  @override
  Future<void> progress(ScrapeTask t, AppStrings strings) async {}
  @override
  Future<void> clear(String id) async {}
  @override
  Future<void> finish(ScrapeTask t, AppStrings strings) async =>
      completed.add(t);
  @override
  void dispose() {}
}

void main() {
  const host = String.fromEnvironment('FILE_TEST_HOST');
  const enabled = bool.fromEnvironment('FILE_LIVE_TMDB') && host == '127.0.0.1';
  test(
    'real TMDB lookup, index, artwork and incremental scan on DAV and SMB',
    () async {
      final token =
          Platform.environment['TMDB_READ_ACCESS_TOKEN']?.trim() ?? '';
      if (token.isEmpty) {
        fail('Set TMDB_READ_ACCESS_TOKEN in the test environment.');
      }
      sqfliteFfiInit();
      final dir = await Directory.systemTemp.createTemp('jellume-live-');
      addTearDown(() => dir.delete(recursive: true));
      final scope = RequestScope();
      addTearDown(scope.cancel);
      final library = FileDatabase(
        path: '${dir.path}/live.db',
        factory: databaseFactoryFfi,
      );
      final images = ArtworkCache(
        directory: () async => Directory('${dir.path}/art'),
      );
      FlutterSecureStorage.setMockInitialValues({});
      const secure = FlutterSecureStorage();
      final events = _Events();
      final servers = [
        for (final c in [
          FileConnection.webDav(
            address: 'http://$host:5268/dav/',
            username: 'fixture',
            password: 'fixture-pass',
          ),
          FileConnection.smb(
            host: host,
            port: 5445,
            share: 'Media',
            username: 'fixture',
            password: 'fixture-pass',
          ),
        ])
          Server(
            id: c.protocol.name,
            protocol: c.protocol.name,
            name: 'Synthetic',
            address: c.address,
            fileSource: c,
            userId: 'local',
            userName: '',
            token: '',
            deviceId: 'fixture',
          ),
      ];
      final client = TmdbClient(token: token);
      addTearDown(client.close);
      await client.testConnection(scope);
      final service = FileMediaService(
        secure: secure,
        servers: () => servers,
        strings: () => AppStrings.source,
        artworkAccount: (s) => 'file:${s.id}',
        artwork: images,
        database: library,
        notifications: events,
        bundledToken: token,
      );
      addTearDown(() async {
        service.dispose();
        await service.settled;
        await library.close();
      });
      await service.ready();
      expect(service.hasToken, isTrue);
      expect(service.hasPersonalToken, isFalse);
      for (final s in servers) {
        final provider = service.provider(s);
        await provider.testConnection(scope);
        final files = await provider.listDirectory('tmdb', scope);
        expect(
          files.map((f) => f.path),
          unorderedEquals([
            'tmdb/Interstellar.2014.mp4',
            'tmdb/星际穿越 (2014) [tmdbid-157336].mp4',
            'tmdb/Breaking.Bad.S01E01.mp4',
            'tmdb/Breaking.Bad.S01E02.mp4',
          ]),
        );
        final task = await service.enqueue(s, 'tmdb', const ScrapeOptions());
        await service.settled;
        final result = service.task(task.id)!;
        expect(result.status, ScrapeStatus.completed, reason: result.error);
        expect(
          [result.success, result.failed, result.pending, result.total],
          [4, 0, 0, 4],
        );
        final api = FileLibraryApi(
          s,
          identity: const ClientIdentity(),
          catalog: service.catalog,
          provider: provider,
        );
        addTearDown(api.close);
        final movie = (await api.query({
          'ParentId': 'movies',
        }, scope)).items.single;
        expect(object(movie.data['ProviderIds'])['Tmdb'], '157336');
        expect(object(movie.data['ProviderIds'])['Imdb'], 'tt0816692');
        expect(movie.data['OriginalTitle'], 'Interstellar');
        expect(movie.sources, hasLength(2));
        expect(movie.data['Overview'], isNotEmpty);
        expect(movie.data['People'], isNotEmpty);
        final poster = string(object(movie.data['ImageTags'])['Primary']);
        expect(Uri.parse(poster).host, 'image.tmdb.org');
        final bytes = await images.load(
          poster,
          await images.keyFor(poster, 'file:${s.id}'),
          scope: scope,
        );
        expect(bytes.length, greaterThan(1024));
        final show = (await api.query({
          'ParentId': 'tvshows',
        }, scope)).items.single;
        expect(object(show.data['ProviderIds'])['Tmdb'], '1396');
        final season = (await api.seasons(show.id, scope)).items.single;
        final episodes = (await api.episodes(
          show.id,
          season.id,
          0,
          scope,
        )).items;
        expect(episodes.map((e) => e.data['IndexNumber']), [1, 2]);
        for (final ep in episodes) {
          final path = ep.sources.single['Path'] as String;
          final f = await provider.resolvePlaybackSource(path, scope);
          expect(
            ascii.decode(await provider.readRange(f, 4, 4, scope)),
            'ftyp',
          );
        }
        final repeat = await service.enqueue(
          s,
          'tmdb',
          const ScrapeOptions(mode: ScrapeMode.incremental),
        );
        await service.settled;
        expect(service.task(repeat.id)!.skipped, 4);
      }
      expect(events.completed, hasLength(4));
      expect((await secure.readAll()).isEmpty, isTrue);
    },
    skip: !enabled,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
