import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show Diagnosticable;
import 'package:flutter/widgets.dart' show NavigatorState;
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/connect/connect.dart';
import 'package:jellume/core/connect/media.dart';
import 'package:jellume/core/connect/media_resolver.dart';
import 'package:jellume/core/connect/queue_membership.dart';
import 'package:jellume/core/connect/service.dart';
import 'package:jellume/core/connect/state.dart';
import 'package:jellume/core/files/file_catalog.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/connect_state.dart';
import 'package:jellume/player/queue.dart';
import 'package:jellume/ui/connect/media.dart';
import 'package:jellume/ui/connect/pending_queue.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/connect_fixture.dart';
import 'support/connect_wire.dart';

Server _server({
  String id = 'tv',
  String protocol = 'jellyfin',
  String stable = 'upstream',
  String account = 'viewer',
  FileConnection? file,
}) => Server(
  id: id,
  name: 'Fixture',
  address: file?.address ?? 'https://$id.invalid/library',
  protocol: file?.protocol.name ?? protocol,
  userId: account,
  userName: '',
  token: 'fixture-token-$id',
  deviceId: 'device-$id',
  remoteServerId: file != null ? '' : stable,
  fileSource: file,
);

MediaItem _movie(String id, {List<String>? paths, int? episode}) => MediaItem({
  'Id': id,
  'Name': 'Same title',
  'Type': episode == null ? 'Movie' : 'Episode',
  if (episode != null) ...{'ParentIndexNumber': 1, 'IndexNumber': episode},
  if (paths != null) 'FileDirect': episode == null,
  'MediaSources': [
    if (paths == null) ...[
      {'Id': 'cut-a'},
      {'Id': 'cut-b'},
    ] else
      for (final (i, path) in paths.indexed) {'Id': 'file-$i', 'Path': path},
  ],
});

class _Api extends MediaApi {
  _Api(super.server);
  int identities = 0;
  Completer<String>? identityLookup;
  late RequestScope identityScope;
  @override
  Future<Object?> get(
    String path, {
    Json params = const {},
    RequestScope? scope,
  }) async {
    expect(path, '/System/Info/Public');
    identities++;
    identityScope = scope!;
    return {'Id': await identityLookup?.future ?? 'upstream'};
  }

  @override
  Future<MediaItem> item(String id, RequestScope scope) async => _movie(id);
}

class _CountingQueue extends PlaybackQueue {
  _CountingQueue(super.api, super.initial, super.supplied);

  int currentReads = 0;
  @override
  MediaItem get currentEntry {
    currentReads++;
    return super.currentEntry;
  }
}

class _App extends AppState {
  _App(super.preferences, this.source) : super(secure: ConnectVault()) {
    servers = [source.server];
    activeId = source.server.id;
  }
  final _Api source;
  @override
  MediaApi api(Server server) => source;

  @override
  void dispose() {
    source.close();
    super.dispose();
  }
}

// Enqueuing an unambiguous source requires a mounted route owner but must
// never actually open a dialog or a player.
class _Mounted extends Fake with Diagnosticable implements NavigatorState {
  @override
  bool get mounted => true;
}

Future<ConnectService> _tv(_Api source) async {
  SharedPreferences.setMockInitialValues({});
  final app = _App(await SharedPreferences.getInstance(), source);
  addTearDown(app.dispose);
  final tv = ConnectService(
    app,
    television: true,
    loopback: true,
    platform: FixturePlatform(),
    approve: (_) async => ConnectDecision.once,
    interfaces: () async => [InternetAddress.loopbackIPv4],
  );
  addTearDown(tv.dispose);
  await tv.start();
  return tv;
}

Future<WireController> _wire(ConnectService tv, {bool browser = false}) async {
  await tv.host.showPairing();
  final link = tv.host.link!;
  final peer = await WireController.connect(link);
  addTearDown(peer.close);
  await peer.open(link, type: browser ? 'browser' : 'android');
  return peer;
}

Future<Json> _lookup(
  ConnectBus tv,
  PlaybackQueue queue,
  List<String> keys, {
  String? source,
  RequestScope? scope,
}) => connectQueueMatch(
  tv,
  queue,
  ConnectCommand(
    'device',
    'queue.match',
    {'keys': keys, 'revision': queue.revision},
    scope ?? RequestScope(),
    connectPermissions,
  ),
  currentSource: source,
);

const _file = RemoteFile(path: 'TV映射.mkv', isDirectory: false, size: 10);

class _Provider extends Fake implements FileSystemProvider {
  @override
  Future<List<RemoteFile>> listDirectory(
    String path,
    RequestScope scope,
  ) async => [_file];
  @override
  Future<RemoteFile> stat(String path, RequestScope scope) async => _file;
}

class _Catalog extends Fake implements FileCatalog {
  @override
  Future<LinkedVideos?> linkedVideos(String serverId, String path) async => (
    file: _file,
    items: [
      _movie('tv-local', paths: [_file.path]),
    ],
  );
}

class _Files extends Fake implements FileMediaService {
  @override
  final FileCatalog catalog = _Catalog();
  @override
  FileSystemProvider provider(Server server) => _Provider();
}

class _FilesApp extends Fake implements AppState {
  _FilesApp(this.active);
  @override
  final Server active;
  @override
  List<Server> get servers => [active];
  @override
  final FileMediaService files = _Files();
}

void main() {
  connectTestBinding();

  test('library keys follow upstream identity, account and item, not a specific cut', () {
    final movie = _movie('movie-7');
    for (final protocol in ['jellyfin', 'emby']) {
      final tv = _server(protocol: protocol);
      final phone = _server(protocol: protocol, id: 'phone');
      final key = connectQueueKeys(tv, movie, sourceId: 'cut-a').single;
      expect(key, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(connectQueueKeys(phone, movie, sourceId: 'cut-b').single, key);
      final legacy = _server(protocol: protocol, stable: '');
      expect(connectQueueKeys(legacy, movie), isEmpty);
      expect(
        connectQueueKeys(legacy, movie, stableId: tv.remoteServerId).single,
        key,
      );
      expect(connectQueueKeys(tv, movie, stableId: 'wrong-upstream'), isEmpty);
      expect(connectQueueKeys(phone, _movie('movie-8')).single, isNot(key));
      expect(
        connectQueueKeys(
          _server(protocol: protocol, account: 'other'),
          movie,
        ).single,
        isNot(key),
      );
      expect(
        connectQueueKeys(
          _server(protocol: protocol, stable: 'other'),
          movie,
        ).single,
        isNot(key),
      );
      expect(
        connectQueueKeys(_server(protocol: protocol, account: ''), movie),
        isEmpty,
      );
      expect(connectQueueKeys(tv, _movie('https://other.invalid')), isEmpty);
    }
    expect(
      connectQueueKeys(_server(), movie).single,
      isNot(connectQueueKeys(_server(protocol: 'emby'), movie).single),
    );
  });

  test('file keys distinguish cuts, encoded paths, users, roots and episodes sharing one file', () {
    for (final smb in [false, true]) {
      Server server(
        String id, {
        String root = 'base',
        String user = 'viewer',
      }) => _server(
        id: id,
        file: smb
            ? FileConnection.smb(
                host: 'nas.invalid',
                share: 'movies',
                root: root,
                username: user,
              )
            : FileConnection.webDav(
                address: 'https://nas.invalid/',
                root: root,
                username: user,
              ),
      );
      final tv = server('tv');
      final phone = server('phone');
      const path = '第一季/合 辑.mkv';
      final listing = _movie(
        'mobile-id',
        paths: [path, '第一季/合%20辑.mkv', path],
        episode: 1,
      );
      final keys = connectQueueKeys(phone, listing).toList();
      expect(keys, hasLength(2));
      expect(
        connectQueueKeys(phone, listing, sourceId: 'file-1').single,
        keys.last,
      );
      expect(connectQueueKeys(phone, listing, sourceId: 'missing'), isEmpty);
      expect(
        connectQueueKeys(
          tv,
          _movie('another-id', paths: [path], episode: 1),
        ).single,
        keys.first,
      );
      expect(
        connectQueueKeys(
          tv,
          _movie('another-id', paths: [path], episode: 2),
        ).single,
        isNot(keys.first),
      );
      expect(
        connectQueueKeys(tv, _movie('another-id', paths: [path])).single,
        isNot(keys.first),
      );
      expect(
        connectQueueKeys(server('tv', root: 'other'), listing).first,
        isNot(keys.first),
      );
      expect(
        connectQueueKeys(server('tv', user: 'other'), listing).first,
        isNot(keys.first),
      );
      expect(
        connectQueueKeys(
          tv,
          _movie('bad', paths: ['../bad.mkv', 'https://nas.invalid/video.mkv']),
        ),
        isEmpty,
      );
    }
  });

  test('two encrypted controllers enqueue, match and remove by stable IDs with a stale peer and browser', () async {
    final api = _Api(_server());
    final tv = await _tv(api);
    final route = _Mounted();
    addTearDown(ConnectPendingQueue(tv, () => route).dispose);
    addTearDown(ConnectMediaBridge(tv, () => route).dispose);
    final phone = _server(id: 'phone');
    final client = (await connectFixture()).client;
    await tv.host.showPairing();
    await client.pair(tv.host.link.toString());
    final other = await _wire(tv);
    tv.host.hidePairing();
    Json queue() => object(client.state['queue']);
    Future<void> append(String id, {String cut = 'cut-a'}) async {
      final revision = queue()['revision'] ?? 0;
      await client.send('media.enqueue', {
        'next': false,
        'revision': revision,
        'reference': ConnectMediaReference.create(phone, _movie(id), cut).data,
      });
      await until(() => queue()['revision'] != revision);
    }

    await append('movie-a');
    expect(queue()['match'], true);
    await append('movie-b');
    await expectLater(append('movie-a', cut: 'cut-b'), failsWith('conflict'));
    final rows = objects(queue()['items']);
    expect(rows, hasLength(2));
    expect(queue()['currentId'], isNull);
    final revision = queue()['revision'];
    final keys = [
      for (final id in ['movie-b', 'unknown', 'movie-a'])
        connectQueueKeys(phone, _movie(id)).single,
      for (var i = 3; i < connectQueueBatch; i++)
        connectQueueKeys(phone, _movie('unused-$i')).single,
    ];
    final request = {'revision': revision, 'keys': keys};
    final expected = {
      'revision': revision,
      'entries': [
        {'key': keys.first, 'id': rows[1]['id']},
        {'key': keys[2], 'id': rows[0]['id']},
      ],
    };
    expect(await client.send('queue.match', request), expected);
    expect((await other.request('queue.match', request))['payload'], expected);
    expect(queue()['revision'], revision);
    expect(api.identities, 0);
    for (final secret in [
      'movie-a',
      'movie-b',
      'fixture-token',
      'viewer',
      'upstream',
      '.invalid',
      keys.first,
    ]) {
      expect(jsonEncode(queue()), isNot(contains(secret)));
    }
    final browser = await _wire(tv, browser: true);
    final visible = browser.events.first['queue'];
    expect(visible['items'], rows);
    expect(visible.containsKey('match'), false);
    expect(
      (await browser.request('queue.match', request))['errorCode'],
      'forbidden',
    );
    for (final invalid in [
      {
        ...request,
        'keys': [...keys, 'a' * 64],
      },
      {
        ...request,
        'keys': [keys.first, keys.first],
      },
      {
        ...request,
        'keys': ['A' * 64],
      },
      {
        ...request,
        'keys': ['secret'],
      },
      {...request, 'keys': []},
      {...request, 'offset': 0},
    ]) {
      expect(
        (await other.request('queue.match', invalid))['errorCode'],
        'invalid',
      );
    }
    final remove = {'id': rows[1]['id'], 'revision': revision};
    await client.send('queue.remove', remove);
    await until(() => queue()['revision'] != revision);
    expect(
      (await other.request('queue.match', request))['errorCode'],
      'conflict',
    );
    expect(
      (await other.request('queue.remove', remove))['errorCode'],
      'conflict',
    );
    final remaining = await client.send('queue.match', {
      ...request,
      'revision': queue()['revision'],
    });
    expect(remaining['entries'], [
      {'key': keys[2], 'id': rows.first['id']},
    ]);
    await tv.host.grant(
      other.deviceId!,
      {...connectPermissions}..remove(ConnectPermission.queueManagement),
    );
    final reduced = (await other.receive('snapshot'))['payload'];
    expect(reduced['queue'].containsKey('match'), false);
    expect(
      (await other.request('queue.match', request))['errorCode'],
      'forbidden',
    );
    await client.send('queue.remove', {
      'revision': queue()['revision'],
      'id': rows.first['id'],
    });
    await until(() => !client.state.containsKey('queue'));
    expect(tv.state['queue'], isNull);
  });

  test('a queue snapshot advertises matching only to native controllers with all three grants', () {
    for (final p in [
      ConnectPermission.queueManagement,
      ConnectPermission.mediaLaunch,
      ConnectPermission.playbackInfo,
    ]) {
      final grants = {...connectPermissions}..remove(p);
      expect(connectAllows(grants, 'queue.match'), false);
      final state = projectConnectState(
        {
          'queue': {'match': true},
        },
        'device',
        grants,
        technical: false,
        blocked: false,
      );
      expect(object(state['queue']).containsKey('match'), false);
    }
    final forged = connectSection('queue', {
      'match': 'private-path',
      'keys': ['bad'],
    });
    expect(forged?.containsKey('match'), false);
    expect(forged?.containsKey('keys'), false);
  });

  test('the live player index includes the current row and offscreen rows, rejects ambiguity and changes mid-build', () async {
    final api = _Api(_server());
    final tv = await _tv(api);
    final items = List.generate(185, (i) => _movie('film-$i'));
    final queue = PlaybackQueue(api, items.first, [...items, items[7]]);
    addTearDown(queue.dispose);
    final keys = [
      for (final i in [0, 7, 184])
        connectQueueKeys(api.server, items[i]).single,
    ];
    final pending = _lookup(tv, queue, keys);
    queue.edit('queue.mode', {'mode': 'repeatAll', 'revision': queue.revision});
    await expectLater(pending, failsWith('conflict'));
    final state = connectQueueState(queue);
    expect(state['match'], true);
    expect(state['items'], hasLength(PlaybackQueue.pageSize));
    final tail = queue.entryId(items.last);
    final result = await _lookup(tv, queue, keys);
    expect(result['ambiguous'], [keys[1]]);
    expect(result['entries'], [
      {'key': keys.first, 'id': state['currentId']},
      {'key': keys.last, 'id': tail},
    ]);
    queue.edit('queue.remove', {'id': tail, 'revision': queue.revision});
    expect((await _lookup(tv, queue, keys))['entries'], [
      {'key': keys.first, 'id': state['currentId']},
    ]);
    expect(
      () => queue.edit('queue.remove', {
        'id': state['currentId'],
        'revision': queue.revision,
      }),
      failsWith('invalid'),
    );
    final scope = RequestScope()..cancel();
    await expectLater(
      _lookup(tv, queue, keys, scope: scope),
      throwsA(isA<Cancelled>()),
    );
  });

  test('clearing a full queue with the last item playing resolves the current row a constant number of times', () {
    final api = _Api(_server());
    addTearDown(api.close);
    final items = List.generate(
      PlaybackQueue.capacity,
      (i) => _movie('movie-$i'),
    );
    final queue = _CountingQueue(api, items.last, items);
    addTearDown(queue.dispose);
    final previous = queue.revision;
    final keep = queue.entryId(items.last);
    final drop = queue.entryId(items.first);
    queue.rememberSource(items.last, 'cut-b');
    queue.edit('queue.clear', {'revision': previous});
    // Count lookups instead of asserting an elapsed time on the CI host.
    expect(queue.currentReads, lessThanOrEqualTo(3));
    expect(queue.revision, greaterThan(previous));
    expect(queue.items.single, same(items.last));
    expect(queue.resolve(keep), same(items.last));
    expect(queue.sourceFor(items.last), 'cut-b');
    expect(() => queue.resolve(drop), failsWith('stale'));
  });

  test('file cuts A, A and B return only requested ambiguous keys and unique removal handles over the wire', () async {
    final file = FileConnection.webDav(address: 'https://tv.invalid/root/');
    final server = _server(file: file);
    final phone = _server(id: 'phone', file: file);
    final tv = await _tv(_Api(server));
    addTearDown(ConnectPendingQueue(tv, () => null).dispose);
    const paths = ['A.mkv', 'A.mkv', 'B.mkv', 'C.mkv', 'C.mkv'];
    Json queue() => object(tv.state['queue']);
    for (final (i, path) in paths.indexed) {
      await enqueuePending(
        tv,
        (
          server: server,
          item: _movie('tv-$i', paths: [path]),
          sourceId: 'file-0',
        ),
        next: false,
        revision: queue()['revision'] ?? 0,
      );
    }
    final peer = await _wire(tv);
    final rows = objects(queue()['items']);
    final keys = connectQueueKeys(
      phone,
      _movie('mobile', paths: ['A.mkv', 'B.mkv']),
    ).toList();
    Future<Json> match(List<String> requested) async {
      final result = await peer.request('queue.match', {
        'keys': requested,
        'revision': queue()['revision'],
      });
      expect(result['errorCode'], isNull);
      return object(result['payload']);
    }

    final a = {'key': keys.first, 'id': rows.first['id']};
    final b = {'key': keys.last, 'id': rows[2]['id']};
    expect(await match(keys), {
      'revision': queue()['revision'],
      'entries': [b],
      'ambiguous': [keys.first],
    });
    expect(await match([keys.last]), {
      'revision': queue()['revision'],
      'entries': [b],
    });
    final removed = await peer.request('queue.remove', {
      'id': rows[1]['id'],
      'revision': queue()['revision'],
    });
    expect(removed['errorCode'], isNull);
    expect(await match(keys), {
      'revision': queue()['revision'],
      'entries': [a, b],
    });
  });

  test('two controllers share one legacy lookup and cancelling the first leaves the second live', () async {
    final api = _Api(_server(stable: ''));
    final tv = await _tv(api);
    final item = _movie('film');
    final queue = PlaybackQueue(api, item, []);
    addTearDown(queue.dispose);
    final key = connectQueueKeys(_server(id: 'phone'), item).single;
    api.identityLookup = Completer<String>();
    final first = RequestScope(), second = RequestScope();
    final cancelled = expectLater(
      _lookup(tv, queue, [key], scope: first),
      throwsA(isA<Cancelled>()),
    );
    final active = _lookup(tv, queue, [key], scope: second);
    expect(api.identities, 1);
    first.cancel();
    await cancelled;
    expect(api.identityScope.cancelled, isFalse);
    expect(second.cancelled, isFalse);
    api.identityLookup!.complete('upstream');
    final expected = [
      {'key': key, 'id': queue.entryId(item)},
    ];
    expect((await active)['entries'], expected);
    expect(api.identityScope.cancelled, isTrue);
    expect((await _lookup(tv, queue, [key]))['entries'], expected);
    expect(api.identities, 1);
    second.cancel();
  });

  test('the final cancellation aborts the legacy lookup and its late result cannot poison retries', () async {
    final api = _Api(_server(stable: ''));
    final tv = await _tv(api);
    final item = _movie('film');
    final queue = PlaybackQueue(api, item, []);
    addTearDown(queue.dispose);
    final key = connectQueueKeys(_server(id: 'phone'), item).single;
    final late = api.identityLookup = Completer<String>();
    final scope = RequestScope();
    final cancelled = expectLater(
      _lookup(tv, queue, [key], scope: scope),
      throwsA(isA<Cancelled>()),
    );
    scope.cancel();
    await cancelled;
    expect(api.identityScope.cancelled, isTrue);
    final failed = api.identityLookup = Completer<String>();
    final observers = [
      for (var i = 0; i < 2; i++)
        expectLater(_lookup(tv, queue, [key]), throwsA(isA<ApiException>())),
    ];
    expect(api.identities, 2);
    late.complete('unrelated');
    failed.completeError(const ApiException(503));
    await Future.wait(observers);
    expect(api.identityScope.cancelled, isTrue);
    api.identityLookup = null;
    expect((await _lookup(tv, queue, [key]))['entries'], [
      {'key': key, 'id': queue.entryId(item)},
    ]);
    expect(api.identities, 3);
  });

  test('disposing a queue releases all identity waiters even if the API ignores cancellation', () async {
    final api = _Api(_server(stable: ''));
    final tv = await _tv(api);
    final item = _movie('film');
    final queue = PlaybackQueue(api, item, []);
    final key = connectQueueKeys(_server(id: 'phone'), item).single;
    api.identityLookup = Completer<String>();
    final observers = [
      for (var i = 0; i < 2; i++)
        expectLater(_lookup(tv, queue, [key]), failsWith('stale')),
    ];
    expect(api.identities, 1);
    queue.dispose();
    await Future.wait(observers);
    expect(api.identityScope.cancelled, isTrue);
    api.identityLookup!.complete('upstream');
    await expectLater(_lookup(tv, queue, [key]), failsWith('stale'));
  });

  test('legacy server lookup caches only successful identity, rejects late results after an account switch', () async {
    final api = _Api(_server(stable: ''));
    final tv = await _tv(api);
    final item = _movie('film');
    final queue = PlaybackQueue(api, item, []);
    addTearDown(queue.dispose);
    final key = connectQueueKeys(_server(id: 'phone'), item).single;
    api.identityLookup = Completer<String>();
    final pending = _lookup(tv, queue, [key]);
    tv.app.servers = [_server(account: 'other', stable: '')];
    api.identityLookup!.complete('upstream');
    await expectLater(pending, failsWith('stale'));
    tv.app.servers = [api.server];
    for (var i = 0; i < 2; i++) {
      expect((await _lookup(tv, queue, [key]))['entries'], [
        {'key': key, 'id': queue.entryId(item)},
      ]);
    }
    expect(api.identities, 2);
  });

  test('manual file mapping preserves only the original digest for the chosen row across player refresh', () async {
    final phone = _server(
      id: 'phone',
      file: FileConnection.webDav(address: 'https://phone.invalid/root/'),
    );
    final local = _server(
      file: FileConnection.webDav(address: 'https://tv.invalid/other/'),
    );
    final app = _FilesApp(local);
    final decisions = <String>[];
    final resolver = ConnectMediaResolver(app, (label, options) async {
      decisions.add(label);
      expect(options, hasLength(1));
      return 0;
    }, RequestScope());
    const path = '目录/手机原件.mkv';
    final item = _movie('phone-local', paths: [path]);
    final original = ConnectMediaReference.create(phone, item, 'file-0');
    final resolved = await resolver.resolve(original);
    expect(decisions, hasLength(2));
    final api = _Api(local);
    final tv = await _tv(api);
    final queue = PlaybackQueue(api, resolved.item, []);
    addTearDown(queue.dispose);
    final sourceKey = connectQueueKeys(phone, item).single;
    final localKey = connectQueueKeys(local, resolved.item).single;
    expect(sourceKey, isNot(localKey));
    final keys = [sourceKey, localKey];
    Future<void> checkRow() async {
      final result = await _lookup(tv, queue, keys, source: 'file-0');
      expect(result['entries'], [
        for (final key in keys)
          {'key': key, 'id': queue.entryId(queue.currentEntry)},
      ]);
      final encoded = jsonEncode([connectQueueState(queue), result]);
      for (final raw in [
        path,
        _file.path,
        'phone-local',
        'tv-local',
        '.invalid',
        'viewer',
      ]) {
        expect(encoded, isNot(contains(raw)));
      }
      expect(jsonEncode(queue.currentEntry.data), isNot(contains(sourceKey)));
    }

    await checkRow();
    queue.replace(
      MediaItem({...resolved.item.data}),
      'file-0',
      original: resolved.item,
    );
    await checkRow();
    expect(
      connectQueueRowKeys(
        _server(file: FileConnection.webDav(address: 'https://other.invalid/')),
        resolved.item,
      ),
      isNot(contains(sourceKey)),
    );
    queue.replace(_movie('other', paths: ['another.mkv']), 'file-0');
    expect((await _lookup(tv, queue, keys))['entries'], isEmpty);
  });
}
