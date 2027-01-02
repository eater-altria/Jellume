import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/connect/service.dart';
import 'package:jellume/core/files/file_database.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/smb_provider.dart';
import 'package:jellume/core/files/webdav_provider.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/player/hardware_decoding.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test/support/connect_fixture.dart'
    show ConnectVault, FixturePlatform;

const connectHighBitrateFile = 'bandwidth/Pattern.2026.mp4';

class _Vault extends ConnectVault {
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #delete) {
      values.remove(invocation.namedArguments[#key]);
      return Future<void>.value();
    }
    return super.noSuchMethod(invocation);
  }
}

// Count only streaming reads. Container probes use readRange directly.
class ConnectFileReads {
  int bytes = 0;
  String? path;
  FileSystemProvider provider(FileConnection c) => _Measured(
    c.protocol == FileProtocol.smb ? SmbProvider(c) : WebDavProvider(c),
    this,
  );
}

class _Measured extends FileSystemProvider {
  _Measured(this.inner, this.reads) : super(inner.connection);
  final FileSystemProvider inner;
  final ConnectFileReads reads;
  @override
  Future<void> connect(RequestScope scope) => inner.connect(scope);
  @override
  Future<void> testConnection(RequestScope scope) =>
      inner.testConnection(scope);
  @override
  Future<List<RemoteFile>> listDirectory(String path, RequestScope scope) =>
      inner.listDirectory(path, scope);
  @override
  Future<RemoteFile> stat(String path, RequestScope scope) =>
      inner.stat(path, scope);
  @override
  Future<RemoteFile> resolvePlaybackSource(String path, RequestScope scope) =>
      inner.resolvePlaybackSource(path, scope);
  @override
  Future<Uint8List> readRange(
    RemoteFile file,
    int start,
    int length,
    RequestScope scope,
  ) => inner.readRange(file, start, length, scope);
  @override
  Stream<List<int>> openRead(
    RemoteFile file,
    RequestScope scope, {
    int start = 0,
    int? endExclusive,
  }) => inner
      .openRead(file, scope, start: start, endExclusive: endExclusive)
      .map((chunk) {
        if (file.isVideo) {
          reads.path = file.path;
          reads.bytes += chunk.length;
        }
        return chunk;
      });
  @override
  Future<void> disconnect() => inner.disconnect();
  @override
  Future<void> retire() => inner.retire();
}

class ConnectFileDevice {
  final reads = ConnectFileReads();
  final work = RequestScope();
  late final AppState app;
  late final ConnectService bus;
  bool online = true;
  int approvals = 0;

  Future<void> start({required bool tv}) async {
    SharedPreferences.setMockInitialValues({});
    final directory = await Directory.systemTemp.createTemp('connect-files-');
    final db = FileDatabase(path: '${directory.path}/index.sqlite');
    addTearDown(() async {
      await db.close();
      await directory.delete(recursive: true);
    });
    app = AppState(
      await SharedPreferences.getInstance(),
      secure: _Vault(),
      supportsDirectMediaCodec:
          tv && await detectDirectMediaCodecSupport(androidTv: !isAppleTv),
      filesFactory: (owner) => FileMediaService(
        secure: owner.secure,
        servers: () => owner.servers,
        strings: () => AppStrings.source,
        artworkAccount: (server) => owner.api(server).artworkAccount,
        database: db,
        providerFactory: reads.provider,
        bundledToken: '',
      ),
    );
    addTearDown(() {
      work.cancel();
      app.dispose();
    });
    await app.load();
    expect(app.servers, isEmpty);
    app.settings.addAll({
      'language': 'zh-Hans',
      'rememberAudioTrack': false,
      'rememberSubtitle': false,
      'preferredSubtitleLanguage': 'off',
      'externalSubtitleRule': 'none',
      'danmakuEnabled': false,
      'showPreviewImage': false,
      defaultWifiBitrateSetting: 2000000,
      defaultCellularBitrateSetting: 2000000,
    });
    bus = ConnectService(
      app,
      television: tv,
      appleTv: tv && isAppleTv,
      platform: FixturePlatform(),
      loopback: true,
      interfaces: () async => online ? [InternetAddress.loopbackIPv4] : [],
      approve: (_) async {
        if (!tv || bus.host.address != '127.0.0.1') return ConnectDecision.deny;
        approvals++;
        return ConnectDecision.once;
      },
    );
    addTearDown(bus.dispose);
    await bus.start();
  }

  Future<Server> mount(bool smb, {String root = ''}) => app.saveFileServer(
    name: smb ? 'Fixture SMB' : 'Fixture DAV',
    connection: smb
        ? FileConnection.smb(
            host: '127.0.0.1',
            port: 5445,
            share: 'Media',
            root: root,
            username: 'fixture',
            password: 'fixture-pass',
          )
        : FileConnection.webDav(
            address: 'http://127.0.0.1:5268/dav/',
            username: 'fixture',
            password: 'fixture-pass',
          ),
    scope: work,
    confirmHttp: (origin) async => origin == 'http://127.0.0.1:5268',
  );

  Future<MediaItem> index(Server server, String path) async {
    final file = await app.files
        .provider(server)
        .resolvePlaybackSource(path, work);
    return app.files.registerVideo(server, file, work);
  }
}
