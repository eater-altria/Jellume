import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/continuation.dart';
import 'package:jellume/core/files/file_database.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/metadata_models.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/sync/backup_coordinator.dart';
import 'package:jellume/sync/cloud_backup.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The Node and file fixtures must be reachable on loopback (5277, 5268, 5445).
const _host = String.fromEnvironment('FILE_TEST_HOST');
const _media = 'http://$_host:5277';
const _dav = 'http://$_host:5268';
const _film = '影片 中文/Film.2024.mp4';
const _seconds = {'webdav': 12, 'smb': 29};

class _Snapshot extends BackupStore {
  _Snapshot(this.payload);
  final String payload;
  @override
  Future<String> read() async => payload;
  @override
  Future<void> write(String encrypted) async => fail('Unexpected upload');
}

Future<List<Json>> _events() async {
  final response = await http.get(Uri.parse('$_media/fixture/events'));
  expect(response.statusCode, 200);
  return (jsonDecode(utf8.decode(response.bodyBytes)) as List).cast<Json>();
}

Future<void> _withState(
  String path,
  Future<void> Function(AppState, FileDatabase, RequestScope) check,
) async {
  final db = FileDatabase(path: path);
  final scope = RequestScope();
  final app = AppState(
    await SharedPreferences.getInstance(),
    filesFactory: (owner) => FileMediaService(
      secure: owner.secure,
      servers: () => owner.servers,
      strings: () => AppStrings.source,
      artworkAccount: (server) => owner.api(server).artworkAccount,
      database: db,
    ),
  );
  try {
    await app.load();
    expect(app.settingsWriteError, isNull);
    await check(app, db, scope);
  } finally {
    scope.cancel();
    app.dispose();
    await db.close();
  }
}

Future<Server> _switch(AppState app, String protocol) async {
  final server = app.servers.singleWhere((s) => s.protocol == protocol);
  await app.select(server);
  expect(app.active, same(server));
  expect(app.preferences.getString('activeServer'), server.id);
  return server;
}

Future<RemoteFile> _readFilm(
  AppState app,
  Server server,
  RequestScope scope,
) async {
  final provider = app.files.provider(server);
  final file = await provider.stat(_film, scope);
  expect(file.size, greaterThan(1024));
  expect(ascii.decode(await provider.readRange(file, 4, 4, scope)), 'ftyp');
  return file;
}

Future<void> _checkPartitions(
  AppState app,
  RequestScope scope,
  Map<String, String> ids,
) async {
  for (final protocol in ['emby', 'webdav', 'jellyfin', 'smb']) {
    final server = await _switch(app, protocol);
    final api = app.api(server);
    final recent = (await api.watchHistory(0, 36, scope)).items.single;
    final resume = (await api.resume(0, scope)).items.single;
    if (!server.isFileSource) {
      expect(
        (await api.views(scope)).items.map((i) => i.id),
        contains('lib-movies'),
      );
      expect(recent.id, 'movie-1');
      expect(resume.id, 'movie-0');
      continue;
    }
    final id = ids[protocol]!;
    final ticks = _seconds[protocol]! * 10000000;
    final movie = (await api.query({'ParentId': 'movies'}, scope)).items.single;
    expect(movie.id, id);
    expect(movie.name, 'Film $protocol');
    expect(await app.files.catalog.itemForPath(server.id, _film), id);
    for (final item in [recent, resume]) {
      expect(item.id, id);
      expect(item.positionTicks, ticks);
    }
    final foreign = ids[protocol == 'smb' ? 'webdav' : 'smb']!;
    expect((await api.query({'Ids': foreign}, scope)).items, isEmpty);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'four live accounts retain isolated indexes and history across v1 restore and restart',
    (_) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final temp = await Directory.systemTemp.createTemp('jellume-mixed-');
      addTearDown(() => temp.delete(recursive: true));
      final path = '${temp.path}/mixed.sqlite';
      final ids = <String, String>{};
      final saved = <String, Server>{};
      await _withState(path, (app, db, scope) async {
        expect(app.servers, isEmpty);
        final before = (await _events()).length;
        for (final protocol in ['jellyfin', 'emby']) {
          final media = await app.connect(
            name: protocol,
            address: '$_media/proxy',
            protocol: protocol,
            username: 'fixture',
            password: 'fixture',
            confirmHttp: (origin) async => origin == _media,
            scope: scope,
          );
          expect(app.active, same(media));
          expect(media.token.isNotEmpty, isTrue);
          expect(
            media.address,
            protocol == 'emby' ? '$_media/proxy/emby' : '$_media/proxy',
          );
          final connection = protocol == 'jellyfin'
              ? FileConnection.webDav(
                  address: '$_dav/dav/',
                  username: 'fixture',
                  password: 'fixture-pass',
                )
              : FileConnection.smb(
                  host: _host,
                  port: 5445,
                  share: 'Media',
                  username: 'fixture',
                  password: 'fixture-pass',
                );
          final source = await app.saveFileServer(
            name: connection.protocol.name,
            connection: connection,
            scope: scope,
            confirmHttp: (origin) async => origin == _dav,
          );
          expect(app.active, same(source));
          expect(source.token, isEmpty);
        }
        final logins = (await _events())
            .skip(before)
            .where((e) => e['path'] == '/Users/AuthenticateByName');
        expect(logins.map((e) => e['rawPath']), [
          '/proxy/Users/AuthenticateByName',
          '/proxy/emby/Users/AuthenticateByName',
        ]);
        expect(logins.map((e) => e['auth']), everyElement(isTrue));
        expect(logins.map((e) => e['standardAuth']), [true, false]);
        expect(app.servers.map((s) => s.id).toSet(), hasLength(4));
        saved.addEntries(app.servers.map((s) => MapEntry(s.protocol, s)));

        // Both Node logins return the same user, token and item IDs.
        // Keep their local playback overlays separate without mutating the fixture.
        final jellyfin = await _switch(app, 'jellyfin');
        final first = (await app.api(jellyfin).resume(0, scope)).items.single;
        app.updateUserData(jellyfin, first, {
          'PlaybackPositionTicks': 170000000,
        });
        final emby = await _switch(app, 'emby');
        final second = (await app.api(emby).resume(0, scope)).items.single;
        expect(second.id, first.id);
        expect(app.itemPatch(emby, second), isNull);
        app.updateUserData(emby, second, {'PlaybackPositionTicks': 250000000});
        expect(app.localItem(emby, second).positionTicks, 250000000);
        await _switch(app, 'jellyfin');
        expect(app.localItem(jellyfin, first).positionTicks, 170000000);

        // Same path and TMDB ID on both transports, different local matches.
        final catalog = app.files.catalog;
        for (final entry in _seconds.entries) {
          final server = await _switch(app, entry.key);
          final api = app.api(server);
          expect(await catalog.itemForPath(server.id, _film), isNull);
          expect((await api.watchHistory(0, 36, scope)).items, isEmpty);
          expect(
            (await api.query({'ParentId': 'movies'}, scope)).items,
            isEmpty,
          );
          final file = await _readFilm(app, server, scope);
          final direct = await app.files.registerVideo(server, file, scope);
          final id = await catalog.match(
            await db.open(),
            server.id,
            file,
            MediaMatch(
              work: {
                'Type': 'Movie',
                'Name': 'Film ${entry.key}',
                'ProviderIds': {'Tmdb': '101'},
              },
            ),
            manual: true,
          );
          expect(id, isNotNull);
          ids[entry.key] = id!;
          await catalog.patchUserData(
            server.id,
            id,
            playbackHistoryPatch(
              position: Duration(seconds: entry.value),
              duration: const Duration(minutes: 1),
              completed: false,
              watchedAt: DateTime.utc(2026, 1, 1),
            ),
            sourceId: direct.sources.single['Id'] as String,
            playbackId: 'shared-fixture-session',
          );
        }
        expect(ids.values.toSet(), hasLength(2));
        await _checkPartitions(app, scope, ids);

        // Reorder and rename both media logins so a no-op restore cannot pass.
        const passphrase = 'fixture-mixed-snapshot';
        final store = _Snapshot(
          await encryptSnapshot([
            saved['emby']!.renamed('Imported Emby'),
            saved['jellyfin']!.renamed('Imported Jellyfin'),
          ], passphrase),
        );
        addTearDown(store.close);
        final backup = BackupCoordinator(app, store);
        final outgoing =
            await backup.preview(true, passphrase) as UploadPreview;
        expect(outgoing.servers.map((s) => s.protocol), ['jellyfin', 'emby']);
        final preview =
            await backup.preview(false, passphrase) as RestorePreview;
        expect(preview.plan.updated, 2);
        expect(preview.pendingHttp, isEmpty);
        expect(await backup.restore(preview, scope, () {}), isEmpty);
        expect(app.active, same(saved['smb']));
        expect(app.servers.map((s) => s.protocol), [
          'emby',
          'webdav',
          'jellyfin',
          'smb',
        ]);
        for (final server in app.servers.where((s) => s.isFileSource)) {
          expect(server, same(saved[server.protocol]));
        }
        await _checkPartitions(app, scope, ids);
      });

      await _withState(path, (app, db, scope) async {
        expect(app.active?.id, saved['smb']!.id);
        expect(app.mediaServers.map((s) => s.name), [
          'Imported Emby',
          'Imported Jellyfin',
        ]);
        expect(app.servers, hasLength(4));
        for (final server in app.servers) {
          final original = saved[server.protocol]!;
          expect(server.id, original.id);
          expect(server.deviceId, original.deviceId);
          if (server.isFileSource) {
            expect(
              server.fileSource!.sameLocation(original.fileSource!),
              isTrue,
            );
            expect(server.fileSource!.password.isNotEmpty, isTrue);
            await _readFilm(app, server, scope);
          } else {
            expect(server.token == original.token, isTrue);
          }
        }
        await _checkPartitions(app, scope, ids);
      });
    },
    skip: _host != '127.0.0.1',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
