// Test-only launcher for a dedicated simulator. It intentionally persists the
// synthetic account and checkpoints across process restarts. See README.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/files/file_database.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/scrape_models.dart';
import 'package:jellume/core/files/tmdb_client.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _namespace = 'jellume.files.test.v1';
const _host = String.fromEnvironment('FILE_TEST_HOST');
const _token = 'fixture-token';
const _enabled = bool.fromEnvironment('FILE_ISOLATED_DEVICE');

Future<http.Response> _lookup(http.Request request) async {
  final uri = request.url;
  if (uri.host != 'api.themoviedb.org' ||
      request.headers['Authorization'] != 'Bearer $_token') {
    throw StateError('Unexpected fixture request');
  }
  if (uri.path == '/3/configuration') {
    return http.Response(
      jsonEncode({
        'images': {
          'secure_base_url': 'https://image.tmdb.org/t/p/',
          'poster_sizes': ['w500'],
        },
      }),
      200,
    );
  }
  if (!RegExp(r'^/3/movie/3[0-3]\d\d$').hasMatch(uri.path)) {
    return http.Response('{}', 404);
  }
  final id = int.parse(uri.pathSegments.last);
  // Leave enough time to background the app, inspect a notification and
  // kill it without relying on the performance of the host or internet.
  await Future<void>.delayed(const Duration(milliseconds: 550));
  return http.Response(
    jsonEncode({
      'id': id,
      'title': 'Film $id',
      'release_date': '2024-01-01',
      'overview': 'Fixture movie',
      'runtime': 1,
    }),
    200,
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!_enabled ||
      _host != '127.0.0.1' ||
      !(Platform.isAndroid || Platform.isIOS || isAppleTv)) {
    throw StateError('Dedicated test simulator and loopback fixture required');
  }
  final tv = await TvMode.detectAndroidTv();
  if (tv || isAppleTv) {
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
  }
  if (!isAppleTv) MediaKit.ensureInitialized();
  if (!tv) await Glass.initialize();
  SharedPreferences.setPrefix('$_namespace.');
  final prefs = await SharedPreferences.getInstance();
  const secure = FlutterSecureStorage(
    aOptions: AndroidOptions(storageNamespace: _namespace),
    iOptions: IOSOptions(accountName: _namespace),
  );
  final db = FileDatabase();
  // Never let the queue's startup cleanup touch an unrelated library.
  if (prefs.getBool('fixture') != true) {
    if (await db.exists()) throw StateError('Use a fresh simulator');
    if (!await prefs.setBool('fixture', true)) throw StateError('No storage');
  }
  final app = AppState(
    prefs,
    secure: secure,
    filesFactory: (owner) => FileMediaService(
      secure: owner.secure,
      servers: () => owner.servers,
      strings: () => const AppStrings(Locale('en')),
      artworkAccount: (s) => owner.api(s).artworkAccount,
      database: db,
      metadataFactory: (token) =>
          TmdbClient(token: token, client: MockClient(_lookup)),
    ),
  );
  await app.load();
  if (app.settingsWriteError != null || app.servers.length > 1) {
    throw StateError('Fixture state unavailable');
  }
  app.settings = {
    ...AppState.defaults,
    'language': 'en',
    'showPreviewImage': false,
  };
  final files = app.files;
  files.setForeground(false);
  final connection = FileConnection.smb(
    host: _host,
    port: 5445,
    username: 'fixture',
    password: 'fixture-pass',
    share: 'Media',
  );
  final scope = RequestScope();
  final restored = app.servers.isNotEmpty;
  final server = restored
      ? app.servers.single
      : await app.saveFileServer(
          name: 'Fixture',
          connection: connection,
          scope: scope,
          confirmHttp: (_) async => false,
        );
  if (server.fileSource?.sameLocation(connection) != true ||
      server.fileSource?.password != connection.password) {
    throw StateError('Fixture account mismatch');
  }
  await files.ready();
  if (restored && files.tasks.isNotEmpty && !files.hasToken) {
    throw StateError('Test token was not restored from secure storage');
  }
  if (!files.hasToken) await files.saveToken(_token, scope);
  scope.cancel();
  var last = '';
  void report() {
    if (files.tasks.isEmpty) return;
    final t = files.tasks.first;
    final marker = '${t.status.name} ${t.processed ~/ 10}';
    if (last == marker) return;
    last = marker;
    if (t.processed > t.total ||
        t.failed != 0 ||
        t.directoryErrors != 0 ||
        t.pending != 0 ||
        (t.terminal &&
            t.status != ScrapeStatus.cancelled &&
            (t.success != 400 || t.status != ScrapeStatus.completed))) {
      throw StateError('Invalid lifecycle run');
    }
    debugPrint(
      'FILE_LIFECYCLE ${t.status.name} ${t.processed} ${t.total} ${t.success} ${t.failed}',
    );
  }

  files.addListener(report);
  if (files.tasks.isEmpty) {
    await files.enqueue(
      server,
      'load',
      const ScrapeOptions(
        kind: MediaKind.movie,
        posters: false,
        backdrops: false,
      ),
    );
  }
  debugPrint('FILE_LIFECYCLE account ${restored ? 'restored' : 'created'}');
  report();
  runApp(JellumeApp(app: app, television: tv, appleTv: isAppleTv));
}
