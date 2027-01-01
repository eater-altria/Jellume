import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/remote/editor.dart';
import 'package:jellume/core/remote/preferences.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/sync/backup_coordinator.dart';
import 'package:jellume/sync/cloud_backup.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

const _secret = 'private-test-value';
final _dav = FileConnection.webDav(
  address: 'https://files.invalid/root/dav/',
  root: '影片 中文',
  username: 'viewer',
  password: _secret,
);
final _smb = FileConnection.smb(
  host: 'smb://nas.invalid:5445/电影/2024',
  username: 'viewer',
  password: _secret,
  domain: 'studio',
);

Server _server(FileConnection c) => Server(
  id: 'reserved',
  name: 'private-test-name',
  address: c.address,
  protocol: c.protocol.name,
  userId: 'local-only',
  userName: c.username,
  token: '',
  deviceId: 'local-auth',
  fileSource: c,
);

class _Backup extends BackupStore {
  String? body;
  @override
  Future<String?> read() async => body;
  @override
  Future<void> write(String encrypted) async {
    body = encrypted;
  }
}

class _Connections extends Fake implements FileMediaService {
  Future<List<RemoteFile>> Function()? read;
  int connections = 0, closed = 0;
  @override
  FileSystemProvider createProvider(FileConnection connection) {
    connections++;
    return _Probe(connection, this);
  }

  @override
  Future<void> reconcile(List<Server> previous) async {}
  @override
  void dispose() {}
}

class _Probe extends FileSystemProvider {
  _Probe(super.connection, this.owner);
  final _Connections owner;
  @override
  Future<void> connect(RequestScope scope) async => scope.check();
  @override
  Future<List<RemoteFile>> listDirectory(
    String path,
    RequestScope scope,
  ) async {
    expect(path, '');
    return await owner.read?.call() ?? [];
  }

  @override
  Future<RemoteFile> stat(String path, RequestScope scope) =>
      throw UnimplementedError();
  @override
  Stream<List<int>> openRead(
    RemoteFile file,
    RequestScope scope, {
    int start = 0,
    int? endExclusive,
  }) => throw UnimplementedError();
  @override
  Future<void> disconnect() async {
    owner.closed++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;
  const secure = FlutterSecureStorage();
  late AppState app;
  late _Connections probes;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    probes = _Connections();
    app = AppState(prefs, filesFactory: (_) => probes);
    addTearDown(app.dispose);
  });

  test('WebDAV path normalizes once and preserves repeated relative names', () {
    for (final (root, expected) in [
      ('dav', 'dav'),
      ('dav/dav/Films', 'dav/dav/Films'),
      ('/dav/Films/', 'Films'),
      ('剧集/第 一季 #1 + 100%', '剧集/第 一季 #1 + 100%'),
    ]) {
      final profile = FileConnection.webDav(
        address: 'https://nas.invalid:1443/dav',
        root: root,
      );
      expect(profile.root, expected);
      expect(profile.endpoint.toString(), 'https://nas.invalid:1443/dav/');
      final edited = FileConnection.webDav(
        address: profile.address,
        root: profile.root,
      );
      expect(edited.sameLocation(profile), isTrue);
      expect(
        FileConnection.fromSecureStorage(profile.toSecureStorage())
            .sameLocation(profile),
        isTrue,
      );
    }
    final encoded = FileConnection.webDav(
      address: 'https://nas.invalid/反代/%E5%BD%B1%E7%89%87%20A/%23%2B',
    );
    expect(encoded.endpoint.pathSegments, ['反代', '影片 A', '#+', '']);
    expect(
      FileConnection.webDav(address: 'https://nas.invalid')
          .endpoint
          .pathSegments,
      isEmpty,
    );
  });

  test('SMB host, URL, IPv6, share and initial folder are independent', () {
    expect(_smb.share, '电影');
    expect(_smb.port, 5445);
    expect(_smb.root, '2024');
    final repeated = FileConnection.smb(
      host: 'smb://nas.local/Media',
      root: 'Media',
    );
    expect(repeated.root, 'Media');
    expect(repeated.port, 445);
    final explicit = FileConnection.smb(
      host: '[fd00::1]:1445',
      share: '影视',
      root: '影片/4K',
    );
    expect(explicit.host, 'fd00::1');
    expect(explicit.port, 1445);
    expect(explicit.root, '影片/4K');
    final guest = FileConnection.smb(
      host: 'nas.local',
      share: 'Media',
      username: 'foo',
      password: _secret,
      guest: true,
    );
    expect(guest.password, isEmpty);
    expect(guest.username, isEmpty);
    expect(
      () => FileConnection.smb(host: 'smb://user:$_secret@nas.invalid/Movies'),
      throwsA(isA<FileFailure>()),
    );
    expect(
      () => FileConnection.smb(host: 'nas.invalid', port: 0),
      throwsA(isA<FileFailure>()),
    );
    expect(
      () => FileConnection.smb(host: 'smb://host/share', share: 'other'),
      throwsA(isA<FileFailure>()),
    );
  });

  for (final endpoint in [
    'http://nas.invalid/../unsafe',
    'https://example.invalid/%2e%2e/x',
    'https://nas.invalid:65536/dav',
    'https://u:$_secret@nas.invalid',
    'https://nas.invalid/dav?a=$_secret',
    'https://nas.invalid/x#y',
    'ftp://nas.invalid',
    'https://nas.invalid/%252e%252e',
    'https://nas.invalid/a%2fb',
    'https://nas.invalid/a%5Cb',
    'https://nas.invalid/%00',
    'https://nas.invalid/%zz',
    'https://nas.invalid:0/',
  ]) {
    test('rejects malformed endpoint #${endpoint.hashCode}', () {
      expect(
        () => FileConnection.webDav(address: endpoint),
        throwsA(
          isA<FileFailure>().having(
            (e) => e.toString(),
            'redacted',
            isNot(contains(_secret)),
          ),
        ),
      );
    });
  }

  test('canonical endpoint size is checked before persisting', () {
    final long = '影' * 950;
    expect(
      () => FileConnection.webDav(address: 'https://nas.invalid/$long/$long'),
      throwsA(isA<FileFailure>()),
    );
  });

  test('decoded paths cannot escape or inject a separator', () {
    for (final path in [
      '/absolute',
      '..',
      'foo/../x',
      '..\\x',
      'a//b',
      '%2e%2e',
      '%252e%252e',
      'x%252fy',
      'a/',
      '\u0000',
    ]) {
      expect(() => RemotePath.validate(path), throwsA(isA<FileFailure>()));
    }
    expect(RemotePath.contains('电影', '电影二/1.mkv'), isFalse);
    expect(RemotePath.contains('电影', '电影/2024/1.mkv'), isTrue);
    expect(RemotePath.join('电影', '100% + #?&.mkv'), '电影/100% + #?&.mkv');
  });

  test('mixed server snapshot survives secure reload and pairing/export excludes files', () async {
    final source = _server(_smb);
    await app.saveServers([source, fixtureServer]);
    await app.select(source);
    final restored = AppState(prefs);
    addTearDown(restored.dispose);
    await restored.load();
    expect(restored.servers.last.token, fixtureServer.token);
    expect(restored.active!.fileSource!.password, _secret);
    expect(restored.active!.token, isEmpty);
    expect(restored.active!.renamed('New').fileSource!.root, '2024');
    expect(restored.active!.capabilities, contains(SourceCapability.shares));
    expect(
      restored.active!.capabilities,
      isNot(contains(SourceCapability.serverEncoding)),
    );
    expect(restored.active!.toJson().toString(), isNot(contains(_secret)));
    expect(prefs.getKeys().map(prefs.get).join(), isNot(contains(_secret)));
    expect(MediaApi(source).headers, isEmpty);
    await expectLater(
      MediaApi(source).get('/Users/secret'),
      throwsA(isA<FileFailure>()),
    );
    final backup = _Backup();
    final coordinator = BackupCoordinator(app, backup);
    final preview = await coordinator.preview(
      true,
      'test-only-passphrase',
    ) as UploadPreview;
    expect(preview.servers, [fixtureServer]);
    await coordinator.upload(preview, 'test-only-passphrase', () {});
    final payload = await decryptSnapshot(backup.body!, 'test-only-passphrase');
    expect(payload.servers.single.id, fixtureServer.id);
    expect(payload.settings.toString(), isNot(contains(_secret)));
    final remote = RemoteEditor(
      app,
      TvPreferences(appleTv: false, directMediaCodec: false),
      (_, _) async => true,
    );
    final snapshot = await remote.snapshot(RequestScope());
    expect(objects(snapshot['servers']), hasLength(1));
    expect(snapshot['active'], isNull);
    for (final secret in [
      _secret,
      'nas.invalid',
      'private-test-name',
      'reserved',
    ]) {
      expect(jsonEncode(snapshot), isNot(contains(secret)));
    }
    await remote.save({
      'revision': snapshot['revision'],
      'active': null,
      'servers': [objects(snapshot['servers']).single['ref']],
      'settings': <String, dynamic>{},
    }, RequestScope());
    expect(app.active, source);
    await app.select(fixtureServer);
    final next = await remote.snapshot(RequestScope());
    await remote.save({
      'revision': next['revision'],
      'active': null,
      'servers': [],
      'settings': <String, dynamic>{},
    }, RequestScope());
    expect(app.servers, [source]);
    expect(app.active, source);
    expect(
      () => app.preserveFileSources([
        Server.fromJson({...fixtureServer.toJson(), 'id': source.id}),
      ]),
      throwsFormatException,
    );
  });

  test(
    'damaged file connection is kept untouched and never crashes startup',
    () async {
      final damaged = _server(_smb).toStorageJson();
      (damaged['fileSource'] as Map).remove('timeout');
      final snapshot = jsonEncode([fixtureServer.toStorageJson(), damaged]);
      await secure.write(key: 'servers', value: snapshot);
      await app.load();
      expect(app.settingsWriteError, isA<PersistenceError>());
      expect(app.settingsWriteError.toString(), isNot(contains(_secret)));
      await expectLater(app.saveServers([]), throwsStateError);
      expect(await secure.read(key: 'servers'), snapshot);
    },
  );

  test(
    'HTTP approval precedes the directory probe and survives reload locally',
    () async {
      final connection = FileConnection.webDav(
        address: 'http://home.invalid:8080/dav/',
        username: 'user',
        password: _secret,
      );
      await expectLater(
        app.testFileServer(
          connection,
          RequestScope(),
          confirmHttp: (_) async => false,
        ),
        throwsA(isA<Cancelled>()),
      );
      expect(probes.connections, 0);
      final saved = await app.saveFileServer(
        name: 'A',
        connection: connection,
        scope: RequestScope(),
        confirmHttp: (origin) async => origin == 'http://home.invalid:8080',
      );
      expect(probes.connections, 1);
      expect(probes.closed, 1);
      expect(app.active, saved);
      expect(saved.hasHttpException, isTrue);
      final restored = Server.fromStorage(saved.toStorageJson());
      expect(restored.hasHttpException, isTrue);
      expect(restored.fileSource!.password, _secret);
      expect(restored.revokeHttp().needsHttpConsent, isTrue);
      expect(restored.toJson()['httpApprovedFor'], isNull);
    },
  );

  test(
    'A to B to A selection makes a late successful probe ineligible to save',
    () async {
      final b = Server.fromJson({...fixtureServer.toJson(), 'id': 'second'});
      await app.saveServers([fixtureServer, b]);
      final pending = Completer<List<RemoteFile>>();
      probes.read = () => pending.future;
      final login = app.saveFileServer(
        name: 'Old',
        connection: _dav,
        scope: RequestScope(),
        confirmHttp: (_) async => true,
      );
      await app.select(b);
      await app.select(fixtureServer);
      pending.complete([]);
      await expectLater(login, throwsA(isA<Cancelled>()));
      expect(app.servers, [fixtureServer, b]);
      expect(probes.closed, 1);
    },
  );
}
