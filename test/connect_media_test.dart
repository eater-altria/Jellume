import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/connect/connect.dart';
import 'package:jellume/core/connect/media.dart';
import 'package:jellume/core/connect/media_resolver.dart';
import 'package:jellume/core/files/file_catalog.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';

Server _server({
  String id = 'phone',
  String user = 'alice',
  String remote = 'stable',
  FileConnection? file,
}) => Server(
  id: id,
  address: file?.address ?? 'https://$id.invalid/proxy',
  name: 'Sample',
  userId: user,
  userName: user,
  token: 'synthetic-token',
  deviceId: 'private-device',
  protocol: file?.protocol.name ?? 'jellyfin',
  fileSource: file,
  remoteServerId: remote,
);
FileConnection _file(String root) => FileConnection.webDav(
  address: 'https://host.invalid/dav',
  root: root,
  username: 'sample-user',
  password: 'synthetic-password',
);

MediaItem _item({String series = 'first', int episode = 2}) => MediaItem({
  'Id': 'video',
  'Name': 'Same name',
  'Type': 'Episode',
  'SeriesId': series,
  'ParentIndexNumber': 1,
  'IndexNumber': episode,
  'MediaSources': [
    {'Id': 'cut1', 'Path': 'private-path'},
    {'Id': 'cut2'},
  ],
});
MediaItem _video(String path) => MediaItem({
  'Id': 'local-only',
  'FileDirect': true,
  'Type': 'Movie',
  'MediaSources': [
    {'Id': 'local-source', 'Path': path, 'Size': 123},
  ],
});

class _Api extends Fake implements MediaApi {
  List<Json> versions = [];
  Json options = {};
  @override
  Future<Object?> post(
    String path, {
    Object? body,
    Json params = const {},
    RequestScope? scope,
  }) async {
    options = object(body);
    return {'MediaSources': versions};
  }

  Future<MediaItem> Function() load = () async => _item();
  @override
  Future<MediaItem> item(String id, RequestScope scope) => load();
}

class _App extends Fake implements AppState {
  _App(Server server) : servers = [server];
  @override
  final List<Server> servers;
  @override
  Server get active => servers.first;
  final fixture = _Api();
  @override
  MediaApi api(Server server) => fixture;
  @override
  final _Files files = _Files();
}

class _Catalog extends Fake implements FileCatalog {
  LinkedVideos? saved;
  @override
  Future<LinkedVideos?> linkedVideos(String serverId, String path) async =>
      saved;
}

class _Files extends Fake implements FileMediaService {
  @override
  final _Catalog catalog = _Catalog();
  final source = _Provider();
  @override
  FileSystemProvider provider(Server s) => source;
  @override
  Future<MediaItem> registerVideo(
    Server s,
    RemoteFile file,
    RequestScope scope,
  ) async {
    final item = _video(file.path);
    catalog.saved = (file: file, items: [item]);
    return item;
  }
}

class _Provider extends Fake implements FileSystemProvider {
  final visited = <String>[];
  var changed = false;
  @override
  Future<List<RemoteFile>> listDirectory(
    String path,
    RequestScope scope,
  ) async => path.isEmpty
      ? [const RemoteFile(path: '新目录', isDirectory: true)]
      : [
          const RemoteFile(
            path: '新目录/renamed.mkv',
            isDirectory: false,
            size: 123,
          ),
          const RemoteFile(
            path: '新目录/other.mkv',
            isDirectory: false,
            size: 321,
          ),
          const RemoteFile(path: '新目录/note.txt', isDirectory: false, size: 123),
        ];
  @override
  Future<RemoteFile> stat(String path, RequestScope scope) async {
    visited.add(path);
    return RemoteFile(
      path: path,
      isDirectory: false,
      size: changed ? 999 : 123,
    );
  }
}

Matcher _error(String code) =>
    throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', code));
Future<int> _never(String title, List<String> choices) =>
    fail('Unexpected picker');

void main() {
  final phone = _server();
  final tv = _server(id: 'tv');
  final ref = ConnectMediaReference.create(phone, _item(), 'cut2');
  test('stable server and account are independent of endpoint, local IDs and credentials', () {
    expect(ref.matches(tv), isTrue);
    expect(ref.matches(_server(user: 'bob')), isFalse);
    expect(ref.matches(_server(remote: 'other')), isFalse);
    final wire = jsonEncode(ref.data);
    for (final secret in [
      'phone',
      'alice',
      'invalid',
      'synthetic-token',
      'private-device',
      'private-path',
      'cut2',
    ]) {
      expect(wire, isNot(contains(secret)));
    }
    expect(
      () => ConnectMediaReference.create(_server(remote: ''), _item(), 'cut2'),
      _error('sourceMissing'),
    );
  });
  test(
    'a known cut is pinned and same-name episodes cannot substitute',
    () async {
      final app = _App(tv);
      final resolver = ConnectMediaResolver(app, _never, RequestScope());
      final result = await resolver.resolve(ref);
      expect(result.sourceId, 'cut2');
      for (final changed in [
        _item(series: 'second'),
        _item(episode: 3),
        _item()
          ..data['MediaSources'] = [
            {'Id': 'cut1'},
          ],
      ]) {
        app.fixture.load = () async => changed;
        await expectLater(resolver.resolve(ref), _error('notFound'));
      }
    },
  );
  test('multiple matches require local selection', () async {
    final app = _App(tv);
    final value = Map<String, dynamic>.of(ref.data)..remove('version');
    final resolver = ConnectMediaResolver(app, (title, choices) async {
      expect(choices, hasLength(2));
      return 1;
    }, RequestScope());
    expect(
      (await resolver.resolve(ConnectMediaReference.parse(value))).sourceId,
      'cut2',
    );
  });
  test(
    'wrong account, late response after account switch and cancellation',
    () async {
      final app = _App(_server(user: 'bob'));
      final scope = RequestScope();
      final resolver = ConnectMediaResolver(app, _never, scope);
      await expectLater(resolver.resolve(ref), _error('wrongAccount'));
      app.servers[0] = tv;
      final pending = Completer<MediaItem>();
      app.fixture.load = () => pending.future;
      final result = resolver.resolve(ref);
      await Future<void>.delayed(Duration.zero);
      app.servers[0] = _server(user: 'bob');
      pending.complete(_item());
      await expectLater(result, _error('stale'));
      scope.cancel();
      await expectLater(resolver.resolve(ref), throwsA(isA<Cancelled>()));
    },
  );
  const path = '电影 100%/Film.2026.mkv';
  final file = ConnectMediaReference.create(
    _server(file: _file('root')),
    _video(path),
    'local-source',
  );
  test('relative locator keeps exact Unicode and case without sharing a mount or login', () {
    expect(file.path, path);
    expect(
      file.sameFile(
        const RemoteFile(path: path, isDirectory: false, size: 123),
      ),
      isTrue,
    );
    expect(
      file.sameFile(
        RemoteFile(path: path.toLowerCase(), isDirectory: false, size: 123),
      ),
      isFalse,
    );
    for (final secret in [
      'local-source',
      'local-only',
      'root',
      'host.invalid',
      'sample-user',
      'synthetic-password',
    ]) {
      expect(jsonEncode(file.data), isNot(contains(secret)));
    }
    final smb = _server(
      file: FileConnection.smb(
        host: 'nas.invalid',
        share: 'media',
        guest: true,
      ),
    );
    expect(
      ConnectMediaReference.create(
        smb,
        _video(path),
        'local-source',
      ).matches(smb),
      isTrue,
    );
    expect(file.matches(smb), isFalse);
  });
  test('reject URLs, traversal, extra fields and non-video files', () {
    for (final p in [
      '../x.mp4',
      'a/./x.mp4',
      '/x.mp4',
      'a//x.mp4',
      'https://x.invalid/a.mp4',
      'smb:share/x.mp4',
      r'a\b.mkv',
      '%252e%252e/x.mp4',
      'a%2fb.mkv',
      'x.strm',
      'x.srt',
      'x.mp4\u0000.mkv',
    ]) {
      expect(
        () => ConnectMediaReference.parse({...file.data, 'path': p}),
        _error('invalid'),
        reason: p,
      );
    }
    for (final extra in [
      {'url': 'private'},
      {'token': 'secret'},
      {'item': '../other'},
      {'item': 'https://x.invalid'},
      {'version': null},
    ]) {
      expect(
        () => ConnectMediaReference.parse({...ref.data, ...extra}),
        _error('invalid'),
      );
    }
  });
  test(
    're-root and rename only via physical selection, re-stat before use',
    () async {
      final app = _App(_server(id: 'tv', file: _file('different')));
      var pick = 0;
      final resolver = ConnectMediaResolver(app, (title, choices) async {
        pick++;
        if (pick % 3 == 0) {
          expect(choices, ['..', '新目录/renamed.mkv']);
          return 1;
        }
        return 0;
      }, RequestScope());
      final result = await resolver.resolve(file);
      expect(pick, 3);
      expect(result.item.sources.single['Path'], '新目录/renamed.mkv');
      expect(app.files.source.visited, ['新目录/renamed.mkv']);
      app.files.source.changed = true;
      await expectLater(resolver.resolve(file), _error('stale'));
    },
  );

  test('missing detail sources trigger a non-playing version query, never a default cut', () async {
    final app = _App(tv);
    app.fixture.load = () async => _item()..data.remove('MediaSources');
    final resolver = ConnectMediaResolver(
      app,
      (title, choices) async => 1,
      RequestScope(),
    );
    final request = ConnectMediaReference.parse(
      {...ref.data}..remove('version'),
    );
    await expectLater(resolver.resolve(request), _error('notFound'));
    expect(app.fixture.options['IsPlayback'], false);
    expect(app.fixture.options['EnableTranscoding'], false);
    app.fixture.versions = [
      {'Id': 'one'},
      {'Id': 'two'},
    ];
    expect((await resolver.resolve(request)).sourceId, 'two');
    await expectLater(resolver.resolve(ref), _error('notFound'));
  });
}
