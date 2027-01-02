import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/connect/media.dart';
import 'package:jellume/core/connect/queue_membership.dart';
import 'package:jellume/core/files/file_catalog.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/connect/queue_picker.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _server = Server(
  id: 'phone',
  name: 'Cinema',
  address: 'https://fixture.invalid',
  userId: 'viewer',
  userName: 'viewer',
  deviceId: 'phone',
  token: 'private',
  protocol: 'jellyfin',
  remoteServerId: 'stable',
);
final _nas = Server(
  id: 'nas',
  name: 'Library',
  address: 'https://nas.invalid/',
  userId: 'local',
  userName: '',
  deviceId: 'phone',
  token: '',
  protocol: 'webdav',
  fileSource: FileConnection.webDav(address: 'https://nas.invalid/'),
);
final _movie = MediaItem({
  'Id': 'movie',
  'Type': 'Movie',
  'Name': 'Feature',
  'MediaSources': [
    {'Id': 'a', 'Path': 'Feature.mkv'},
  ],
});
final _series = MediaItem({'Id': 'show', 'Type': 'Series', 'Name': 'Show'});
final _more = List.generate(
  24,
  (index) => MediaItem({
    'Id': 'film_$index',
    'Type': 'Movie',
    'Name': 'Movie $index',
    'MediaSources': [
      {'Id': 'source_$index'},
    ],
  }),
);
final _episode = MediaItem({
  'Id': 'episode',
  'Type': 'Episode',
  'Name': 'Chapter',
  'SeriesId': 'show',
  'SeriesName': 'Show',
  'ParentIndexNumber': 2,
  'IndexNumber': 3,
  'MediaSources': [
    {'Id': 'first', 'Name': 'HD'},
    {'Id': 'second', 'Name': 'UHD'},
  ],
});

class _Library extends MediaApi {
  _Library(super.server);
  Completer<MediaItem>? detail;
  Completer<MediaPage>? stale;
  final terms = <String>[];
  @override
  Future<MediaPage> query(Json params, RequestScope scope) async {
    final term = string(params['SearchTerm']);
    terms.add(term);
    if (term == 'old') return stale!.future;
    if (term == 'batch') return MediaPage([_movie, _more.first], 2);
    if (term == 'many') return MediaPage(_more, _more.length);
    return term.isEmpty
        ? MediaPage([_movie, _series], 2)
        : MediaPage([_episode], 1);
  }

  @override
  Future<MediaPage> episodes(
    String id,
    String? season,
    int offset,
    RequestScope scope,
  ) async => MediaPage([_episode], 1);
  MediaItem byId(String id) =>
      [_movie, _episode, ..._more].singleWhere((item) => item.id == id);
  @override
  Future<MediaItem> item(String id, RequestScope scope) async =>
      detail?.future ?? Future.value(byId(id));
}

class _Catalog extends Fake implements FileCatalog {
  @override
  Future<RemoteFile> fileForSource(String serverId, String sourceId) async =>
      const RemoteFile(path: 'Feature.mkv', size: 50, isDirectory: false);
}

class _Files extends Fake implements FileMediaService {
  @override
  final FileCatalog catalog = _Catalog();
}

class _App extends AppState {
  _App(super.preferences, this.library) {
    servers = [library.server];
    settings = {...AppState.defaults, 'showPreviewImage': false};
  }
  final _Library library;
  @override
  final FileMediaService files = _Files();
  @override
  MediaApi api(Server server) => library;
  void clear() {
    servers = [];
    notifyListeners();
  }
}

class _Client extends ChangeNotifier with Fake implements ConnectController {
  _Client(this.api);
  final _Library api;
  @override
  bool connected = true;
  @override
  ConnectDevice? device = const ConnectDevice(
    id: 'tv',
    type: 'tv',
    name: 'Living Room',
  );
  @override
  Set<ConnectPermission> permissions = connectPermissions;
  @override
  Json state = {};
  final commands = <(String, Json)>[];
  final matches = <Json>[];
  final matchHolds = <int, Completer<Json>>{};
  final matchScopes = <int, RequestScope>{};
  Map<String, MediaItem> rows = {};
  ConnectFailure? reject;
  int nextRow = 0;
  Completer<Json>? hold;
  RequestScope? active;

  void publish(
    int revision,
    Map<String, MediaItem> contents, {
    String? currentId,
  }) {
    rows = contents;
    state = {
      if (contents.isNotEmpty)
        'queue': {
          'revision': revision,
          'match': true,
          'currentId': ?currentId,
          'offset': 0,
          'total': contents.length,
          'items': [
            for (final row in contents.entries)
              {'id': row.key, 'title': row.value.name},
          ],
        },
    };
    notifyListeners();
  }

  @override
  Future<Json> sendScoped(String action, Json payload, RequestScope scope) {
    if (action == 'queue.match') {
      matchScopes[payload['revision'] as int] = scope;
    } else {
      active = scope;
    }
    return send(action, payload);
  }

  @override
  Future<Json> send(String action, [Json payload = const {}]) async {
    final queue = object(state['queue']);
    final revision = (queue['revision'] as int?) ?? 0;
    if (action == 'queue.match') {
      matches.add(payload);
      final keys = connectQueueRequestKeys(payload);
      if (payload['revision'] != revision) {
        throw const ConnectFailure('conflict');
      }
      if (matchHolds[revision] case final delayed?) return delayed.future;
      return {
        'revision': revision,
        'entries': [
          for (final row in rows.entries)
            for (final key in connectQueueKeys(api.server, row.value))
              if (keys.contains(key)) {'key': key, 'id': row.key},
        ],
      };
    }
    commands.add((action, payload));
    if (hold != null) return hold!.future;
    if (reject case final error?) {
      reject = null;
      throw error;
    }
    if (payload['revision'] != revision) throw const ConnectFailure('conflict');
    final updated = {...rows};
    if (action == 'media.enqueue') {
      final ref = ConnectMediaReference.parse(payload['reference']);
      updated['tv-${++nextRow}'] = ref.file ? _movie : api.byId(ref.itemId);
    } else if (action == 'queue.remove') {
      if (payload['id'] == queue['currentId'] ||
          updated.remove(payload['id']) == null) {
        throw const ConnectFailure('conflict');
      }
    } else {
      throw const ConnectFailure('unsupported');
    }
    publish(revision + 1, updated, currentId: queue['currentId'] as String?);
    return {'revision': updated.isEmpty ? 0 : revision + 1};
  }

  void switchTv() {
    device = const ConnectDevice(id: 'new', type: 'tv', name: 'Bedroom');
    notifyListeners();
  }
}

class _Bus extends Fake implements ConnectBus {
  _Bus(_App app) : app = app, client = _Client(app.library);
  @override
  ConnectPlayer? get player => null;
  @override
  final AppState app;
  @override
  bool get television => false;
  @override
  final _Client client;
}

class _Sheets extends NavigatorObserver {
  final routes = <ModalBottomSheetRoute<dynamic>>[];
  VoidCallback? beforeBuild;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is! ModalBottomSheetRoute<dynamic>) return;
    routes.add(route);
    final action = beforeBuild;
    beforeBuild = null;
    if (action == null) return;
    // Leave the navigator's push lock before delivering the TV event, but
    // do not pump the frame that builds the modal's first set of controls.
    scheduleMicrotask(() {
      expect(route.isActive, isTrue);
      expect(route.subtreeContext, isNull);
      action();
    });
  }
}

void main() {
  late _Bus bus;
  late _App app;
  late _Library api;
  late _Sheets sheets;
  late bool browsed;
  Future<void> open(
    WidgetTester tester, {
    bool file = false,
    bool empty = false,
    bool forbidden = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    api = _Library(file ? _nas : _server);
    app = _App(await SharedPreferences.getInstance(), api);
    if (empty) app.clear();
    bus = _Bus(app);
    sheets = _Sheets();
    if (forbidden) {
      bus.client.permissions = {
        ConnectPermission.mediaLaunch,
        ConnectPermission.queueManagement,
      };
    }
    browsed = false;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 760);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: ConnectScope(
          bus: bus,
          browseLibrary: () => browsed = true,
          child: MaterialApp(
            navigatorObservers: [sheets],
            theme: ThemeData.dark(),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => pickConnectQueueMedia(context),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  Finder toggle(MediaItem item) =>
      find.byKey(ValueKey('queue-picker-toggle-${item.id}'));

  void expectToggle(WidgetTester tester, MediaItem item, IconData icon) {
    final button = tester.widget<IconButton>(toggle(item));
    expect((button.icon as Icon).icon, icon);
    expect(
      button.onPressed,
      icon == Icons.equalizer_rounded ? isNull : isNotNull,
    );
    expect(button.tooltip, switch (icon) {
      Icons.remove_circle_outline => '从电视播放队列移除',
      Icons.equalizer_rounded => '正在播放',
      _ => '添加到电视播放队列',
    });
  }

  Future<void> settleQueue(WidgetTester tester) async {
    await tester.pump();
    // The second write and the following membership lookup use separate timers.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
  }

  Future<void> search(WidgetTester tester, String term) async {
    await tester.enterText(find.byType(TextField), term);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(api.terms, ['', term]);
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  testWidgets(
    'selects an episode and version and reads revision at send time',
    (tester) async {
      await open(tester);
      await tap(tester, 'Show');
      expect(find.text('第2季第3集'), findsOneWidget);
      expect(find.text('Show · 第2季第3集'), findsNothing);
      await tap(tester, 'Chapter');
      expect(bus.client.commands, isEmpty);
      await tap(tester, 'UHD #2');
      bus.client.publish(17, {'original': _movie});
      await tap(tester, '在电视下一部播放');
      await settleQueue(tester);
      final (action, payload) = bus.client.commands.single;
      expect(action, 'media.enqueue');
      expect(payload, {
        'reference': ConnectMediaReference.create(
          _server,
          _episode,
          'second',
        ).data,
        'revision': 17,
        'next': true,
      });
      expect(find.text('Chapter'), findsOneWidget);
      expect(find.text('Open'), findsNothing);
      expectToggle(tester, _episode, Icons.remove_circle_outline);
      await back(tester);
      expect(find.text('Chapter'), findsNothing);
      expect(find.text('Show'), findsOneWidget);
      expect(find.text('Feature'), findsOneWidget);
      expect(find.text('Open'), findsNothing);
      await back(tester);
      expect(find.text('Open'), findsOneWidget);
      expect(bus.client.commands, hasLength(1));
    },
  );

  testWidgets('mixed search results retain the episode series name', (
    tester,
  ) async {
    await open(tester);
    await search(tester, 'Chapter');
    expect(find.text('Show · 第2季第3集'), findsOneWidget);
    await back(tester);
  });

  testWidgets(
    'single version plus and minus edit directly, cards retain their sheets',
    (tester) async {
      await open(tester);
      expectToggle(tester, _movie, Icons.add_circle_outline);
      await tap(tester, 'Feature');
      expect(find.text('添加到电视播放队列'), findsOneWidget);
      expect(find.text('在电视下一部播放'), findsOneWidget);
      expect(bus.client.commands, isEmpty);
      await back(tester);

      await tester.tap(toggle(_movie));
      await settleQueue(tester);
      expect(find.text('在电视下一部播放'), findsNothing);
      expect(bus.client.commands.single.$1, 'media.enqueue');
      expect(bus.client.commands.single.$2, {
        'reference': ConnectMediaReference.create(_server, _movie, 'a').data,
        'next': false,
        'revision': 0,
      });
      expectToggle(tester, _movie, Icons.remove_circle_outline);
      expect(bus.client.matches.last, {
        'revision': 1,
        'keys': [connectQueueKeys(_server, _movie).single],
      });
      await tap(tester, 'Feature');
      expect(find.text('从电视播放队列移除'), findsOneWidget);
      expect(bus.client.commands, hasLength(1));
      await back(tester);
      await settleQueue(tester);
      await tester.tap(toggle(_movie));
      await settleQueue(tester);
      expect(find.text('从电视播放队列移除'), findsNothing);
      expect(bus.client.commands, hasLength(2));
      expect(bus.client.commands.last.$1, 'queue.remove');
      expect(bus.client.commands.last.$2, {'revision': 1, 'id': 'tv-1'});
      expect(bus.client.rows, isEmpty);
      expectToggle(tester, _movie, Icons.add_circle_outline);
      expect(find.text('Feature'), findsOneWidget);
      expect(api.terms, ['']);
    },
  );

  testWidgets('multi-version plus requires a version and explicit play order', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, 'Show');
    await tester.tap(toggle(_episode));
    await tester.pumpAndSettle();
    expect(find.text('选择播放版本'), findsOneWidget);
    expect(find.text('HD #1'), findsOneWidget);
    expect(find.text('UHD #2'), findsOneWidget);
    final action = find.widgetWithText(ListTile, '添加到电视播放队列');
    expect(tester.widget<ListTile>(action).enabled, isFalse);
    expect(bus.client.commands, isEmpty);
    await tap(tester, 'HD #1');
    expect(tester.widget<ListTile>(action).enabled, isTrue);
    await tap(tester, '添加到电视播放队列');
    await settleQueue(tester);
    expect(bus.client.commands.single.$1, 'media.enqueue');
    expect(bus.client.commands.single.$2, {
      'reference': ConnectMediaReference.create(
        _server,
        _episode,
        'first',
      ).data,
      'revision': 0,
      'next': false,
    });
    expectToggle(tester, _episode, Icons.remove_circle_outline);
    expect(find.text('Chapter'), findsOneWidget);
  });
  testWidgets(
    'rapid taps coalesce and later rows wait for the actual TV revision',
    (tester) async {
      await open(tester);
      await search(tester, 'batch');
      final next = _more.first;
      final pending = bus.client.hold = Completer<Json>();
      await tester.tap(toggle(_movie));
      await tester.tap(toggle(_movie));
      await tester.tap(toggle(next));
      await tester.pump();
      expect(bus.client.commands, hasLength(1));
      expect(bus.client.commands.single.$2['reference']['item'], _movie.id);
      expect(bus.client.commands.single.$2['revision'], 0);
      expect(tester.widget<IconButton>(toggle(_movie)).onPressed, isNull);
      expect(tester.widget<IconButton>(toggle(next)).onPressed, isNull);

      bus.client.hold = null;
      pending.complete({'revision': 41});
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(bus.client.commands, hasLength(1));
      expect(tester.widget<IconButton>(toggle(_movie)).onPressed, isNull);
      bus.client.publish(41, {'first-row': _movie});
      await settleQueue(tester);
      expect(bus.client.commands, hasLength(2));
      expect(bus.client.commands.last.$1, 'media.enqueue');
      expect(bus.client.commands.last.$2, {
        'reference': ConnectMediaReference.create(
          _server,
          next,
          'source_0',
        ).data,
        'revision': 41,
        'next': false,
      });
      expect(bus.client.rows.values, [_movie, next]);
      expectToggle(tester, _movie, Icons.remove_circle_outline);
      expectToggle(tester, next, Icons.remove_circle_outline);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'batch',
      );
      expect(api.terms, ['', 'batch']);
      expect(find.text('Open'), findsNothing);
    },
  );

  for (final remove in [false, true]) {
    final action = remove ? 'queue.remove' : 'media.enqueue';
    testWidgets('new search preserves two confirmed quick $action edits', (
      tester,
    ) async {
      await open(tester);
      await search(tester, 'batch');
      final client = bus.client;
      final other = _more.first;
      if (remove) {
        client.publish(40, {'row-a': _movie, 'row-b': other});
        await settleQueue(tester);
      }
      final icon = remove
          ? Icons.remove_circle_outline
          : Icons.add_circle_outline;
      expectToggle(tester, _movie, icon);
      expectToggle(tester, other, icon);
      final pending = client.hold = Completer<Json>();
      await tester.tap(toggle(_movie));
      await tester.tap(toggle(other));
      await tester.pump();
      final scope = client.active!;
      expect(client.commands.single.$1, action);
      expect(client.commands.single.$2['revision'], remove ? 40 : 0);
      expect(tester.widget<IconButton>(toggle(other)).onPressed, isNull);

      await tester.enterText(find.byType(TextField), 'after');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(scope.cancelled, isFalse);
      expect(client.commands, hasLength(1));
      expect(find.text('Chapter'), findsOneWidget);
      expect(find.text('Feature'), findsNothing);
      client.hold = null;
      client.publish(41, remove ? {'row-b': other} : {'row-a': _movie});
      pending.complete({'revision': 41});
      await settleQueue(tester);

      expect(client.commands.map((entry) => entry.$1), [action, action]);
      expect(client.commands.last.$2['revision'], 41);
      if (remove) {
        expect(client.commands.map((entry) => entry.$2['id']), [
          'row-a',
          'row-b',
        ]);
        expect(client.rows, isEmpty);
      } else {
        expect(client.commands.map((entry) => entry.$2['reference']['item']), [
          _movie.id,
          other.id,
        ]);
        expect(client.commands.map((entry) => entry.$2['next']), [
          false,
          false,
        ]);
        expect(client.rows.values, [_movie, other]);
      }
      expect(api.terms, ['', 'batch', 'after']);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'after',
      );
      expect(find.text('Chapter'), findsOneWidget);
      expect(find.text('Feature'), findsNothing);
      expect(toggle(other), findsNothing);
      expectToggle(tester, _episode, Icons.add_circle_outline);
      expect(sheets.routes, isEmpty);
    });
  }

  testWidgets('a pending row lookup does not disable unrelated additions', (
    tester,
  ) async {
    await open(tester);
    await search(tester, 'batch');
    final client = bus.client;
    final delayed = client.matchHolds[1] = Completer<Json>();
    final other = _more.first;
    await tester.tap(toggle(_movie));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(client.matches.single['revision'], 1);
    expect(tester.widget<IconButton>(toggle(_movie)).onPressed, isNull);
    expectToggle(tester, other, Icons.add_circle_outline);
    await tester.tap(toggle(other));
    await settleQueue(tester);
    expect(client.commands.map((c) => c.$1), [
      'media.enqueue',
      'media.enqueue',
    ]);
    expect(client.commands.map((c) => c.$2['revision']), [0, 1]);
    expect(client.commands.map((c) => c.$2['reference']['item']), [
      _movie.id,
      other.id,
    ]);
    expect(client.matchScopes[1]!.cancelled, isTrue);
    expect(client.matches.last['revision'], 2);
    delayed.complete({
      'revision': 1,
      'entries': [
        {'key': connectQueueKeys(_server, _movie).single, 'id': 'tv-1'},
      ],
    });
    await settleQueue(tester);
    expectToggle(tester, _movie, Icons.remove_circle_outline);
    expectToggle(tester, other, Icons.remove_circle_outline);
    expect(client.commands, hasLength(2));
  });

  testWidgets('another controller can add, start and clear the same row', (
    tester,
  ) async {
    await open(tester);
    final client = bus.client;
    expectToggle(tester, _movie, Icons.add_circle_outline);
    client.publish(15, {'living-room': _movie});
    await settleQueue(tester);
    expectToggle(tester, _movie, Icons.remove_circle_outline);
    // A playback change may keep the membership revision unchanged.
    client.publish(15, {'living-room': _movie}, currentId: 'living-room');
    await settleQueue(tester);
    expectToggle(tester, _movie, Icons.equalizer_rounded);
    await tester.tap(toggle(_movie), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(client.commands, isEmpty);
    expect(find.text('从电视播放队列移除'), findsNothing);
    client.publish(0, {});
    await settleQueue(tester);
    expectToggle(tester, _movie, Icons.add_circle_outline);
    expect(client.commands, isEmpty);
    expect(api.terms, ['']);
  });

  testWidgets('multiple matches never remove a guessed queue entry', (
    tester,
  ) async {
    await open(tester);
    final client = bus.client;
    final hold = client.matchHolds[44] = Completer<Json>();
    client.publish(44, {'qa': _movie, 'qb': _movie});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    hold.complete({
      'revision': 44,
      'entries': <Json>[],
      'ambiguous': [connectQueueKeys(_server, _movie).single],
    });
    await settleQueue(tester);
    final button = tester.widget<IconButton>(toggle(_movie));
    expect((button.icon as Icon).icon, Icons.playlist_add_check);
    expect(button.tooltip, '有多个匹配项，请在播放队列中选择要移除的项目。');
    await tester.tap(toggle(_movie));
    await tester.pumpAndSettle();
    expect(client.commands, isEmpty);
    expect(toggle(_movie), findsOneWidget);
    await back(tester);
  });

  testWidgets('late membership replies cannot replace a newer TV row', (
    tester,
  ) async {
    await open(tester);
    await search(tester, 'batch');
    final client = bus.client;
    final other = _more.first;
    final lateMatch = client.matchHolds[66] = Completer<Json>();
    client.publish(66, {'retired': _movie});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(client.matches.single['revision'], 66);
    expect(
      client.matches.single['keys'],
      unorderedEquals([
        connectQueueKeys(_server, _movie).single,
        connectQueueKeys(_server, other).single,
      ]),
    );
    expect(client.matchScopes[66]!.cancelled, isFalse);
    client.publish(67, {'fresh': other});
    await settleQueue(tester);
    expect(client.matchScopes[66]!.cancelled, isTrue);
    expect(client.matches.last['revision'], 67);
    expectToggle(tester, _movie, Icons.add_circle_outline);
    expectToggle(tester, other, Icons.remove_circle_outline);
    lateMatch.complete({
      'revision': 66,
      'entries': [
        {'key': connectQueueKeys(_server, _movie).single, 'id': 'retired'},
      ],
    });
    await settleQueue(tester);
    expectToggle(tester, _movie, Icons.add_circle_outline);
    expectToggle(tester, other, Icons.remove_circle_outline);
    await tester.tap(toggle(other));
    await settleQueue(tester);
    expect(client.commands.single.$1, 'queue.remove');
    expect(client.commands.single.$2, {'revision': 67, 'id': 'fresh'});
    expectToggle(tester, other, Icons.add_circle_outline);
  });

  testWidgets(
    'a conflicting edit refreshes marks and never replays a removal',
    (tester) async {
      await open(tester);
      final client = bus.client;
      client.publish(12, {'previous': _movie});
      await settleQueue(tester);
      final initialLookups = client.matches.length;
      client.reject = const ConnectFailure('conflict');
      await tester.tap(toggle(_movie));
      await settleQueue(tester);
      expect(client.commands.single.$1, 'queue.remove');
      expect(client.commands.single.$2, {'revision': 12, 'id': 'previous'});
      expect(client.matches.length, greaterThan(initialLookups));
      expect(client.matches.last['revision'], 12);
      expectToggle(tester, _movie, Icons.remove_circle_outline);
      client.publish(13, {'replacement': _movie});
      await settleQueue(tester);
      expect(client.commands, hasLength(1));
      expectToggle(tester, _movie, Icons.remove_circle_outline);
      await tester.tap(toggle(_movie));
      await settleQueue(tester);
      expect(client.commands, hasLength(2));
      expect(client.commands.last.$1, 'queue.remove');
      expect(client.commands.last.$2, {'revision': 13, 'id': 'replacement'});
      expectToggle(tester, _movie, Icons.add_circle_outline);
    },
  );

  testWidgets(
    'success without a revision change times out without optimistic insertion',
    (tester) async {
      await open(tester);
      final pending = bus.client.hold = Completer<Json>();
      await tester.tap(toggle(_movie));
      await tester.pump();
      pending.complete({'revision': 2});
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1900));
      expect(tester.widget<IconButton>(toggle(_movie)).onPressed, isNull);
      await tester.pump(const Duration(milliseconds: 150));
      await settleQueue(tester);
      expectToggle(tester, _movie, Icons.add_circle_outline);
      expect(bus.client.commands, hasLength(1));
      bus.client.publish(2, {'delayed': _movie});
      await settleQueue(tester);
      expectToggle(tester, _movie, Icons.remove_circle_outline);
      expect(bus.client.commands, hasLength(1));
    },
  );

  testWidgets('queue writes preserve scrolled search results and the query', (
    tester,
  ) async {
    await open(tester);
    await search(tester, 'many');
    final list = find.byType(CustomScrollView);
    final controller = tester.widget<CustomScrollView>(list).controller!;
    await tester.drag(list, const Offset(0, -640));
    await tester.pumpAndSettle();
    final offset = controller.offset;
    expect(offset, greaterThan(400));
    final film = _more.firstWhere(
      (row) => toggle(row).hitTestable().evaluate().isNotEmpty,
    );
    expect(film.id, isNot(_more.first.id));
    await tester.tap(toggle(film));
    await settleQueue(tester);
    expect(bus.client.commands.single.$1, 'media.enqueue');
    expect(bus.client.commands.single.$2['reference']['item'], film.id);
    expect(tester.widget<CustomScrollView>(list).controller, same(controller));
    expect(controller.offset, closeTo(offset, 0.5));
    expectToggle(tester, film, Icons.remove_circle_outline);
    await tester.tap(toggle(film));
    await settleQueue(tester);
    expect(bus.client.commands.last.$1, 'queue.remove');
    expect(controller.offset, closeTo(offset, 0.5));
    expectToggle(tester, film, Icons.add_circle_outline);
    controller.jumpTo(0);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'many',
    );
    expect(api.terms, ['', 'many']);
  });

  testWidgets('withdraw a slow queue addition and ignore its late success', (
    tester,
  ) async {
    await open(tester);
    final pending = bus.client.hold = Completer<Json>();
    await tap(tester, 'Show');
    await tap(tester, 'Chapter');
    await tap(tester, 'UHD #2');
    await tester.tap(find.text('在电视下一部播放'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pump();
    final cancel = find.byKey(const ValueKey('connect-wait-cancel'));
    expect(cancel.hitTestable(), findsOneWidget);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(bus.client.active!.cancelled, isTrue);
    pending.complete({});
    await tester.pumpAndSettle();
    expect(cancel, findsNothing);
    expect(find.text('Chapter'), findsOneWidget);
    expect(bus.client.commands, hasLength(1));
  });

  testWidgets('independent library adds a relative video to empty queue', (
    tester,
  ) async {
    await open(tester, file: true);
    await tap(tester, 'Feature');
    await tap(tester, '添加到电视播放队列');
    final (action, payload) = bus.client.commands.single;
    expect(action, 'media.enqueue');
    expect(payload['revision'], 0);
    expect(payload['next'], false);
    expect(payload['reference']['path'], 'Feature.mkv');
    expect(payload.toString(), isNot(contains('nas.invalid')));
  });
  testWidgets('late query cannot replace a more recent search', (tester) async {
    await open(tester);
    api.stale = Completer<MediaPage>();
    await tester.enterText(find.byType(TextField), 'old');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.enterText(find.byType(TextField), 'new');
    await tester.pump(const Duration(milliseconds: 350));
    api.stale!.complete(MediaPage([_movie], 1));
    await tester.pumpAndSettle();
    expect(api.terms, ['', 'old', 'new']);
    expect(find.text('Chapter'), findsOneWidget);
    expect(find.text('Feature'), findsNothing);
  });
  for (final mode in ['account', 'device', 'back']) {
    testWidgets('late detail after $mode cannot enqueue', (tester) async {
      await open(tester);
      api.detail = Completer<MediaItem>();
      await tester.tap(find.text('Feature'));
      await tester.pump();
      if (mode == 'device') bus.client.switchTv();
      if (mode == 'account') app.clear();
      if (mode == 'back') await tester.binding.handlePopRoute();
      api.detail!.complete(_movie);
      await tester.pumpAndSettle();
      expect(bus.client.commands, isEmpty);
      expect(find.text('添加到电视播放队列'), findsNothing);
    });
  }
  for (final mode in ['account', 'device']) {
    testWidgets(
      '$mode change before the first options frame retires the route',
      (tester) async {
        await open(tester);
        await search(tester, 'chapter');
        var changed = false;
        sheets.beforeBuild = () {
          changed = true;
          if (mode == 'account') {
            app.clear();
          } else {
            bus.client.switchTv();
          }
        };
        await tester.tap(toggle(_episode));
        await tester.idle();
        expect(changed, isTrue);
        expect(sheets.routes, hasLength(1));
        await tester.pumpAndSettle();
        expect(sheets.routes.single.isActive, isFalse);
        expect(find.text('选择播放版本', skipOffstage: false), findsNothing);
        expect(find.text('在电视下一部播放', skipOffstage: false), findsNothing);
        expect(bus.client.commands, isEmpty);
        expect(tester.takeException(), isNull);
        await back(tester);
        expect(find.text('Open'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'Android backgrounding drops an unconfirmed version while still connected',
    (tester) async {
      await open(tester);
      await search(tester, 'chapter');
      await tester.tap(toggle(_episode));
      await tester.pumpAndSettle();
      await tap(tester, 'UHD #2');
      final action = find.widgetWithText(ListTile, '在电视下一部播放');
      expect(tester.widget<ListTile>(action).enabled, isTrue);
      expect(sheets.routes.single.isActive, isTrue);
      final target = bus.client.device;
      final binding = tester.binding;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      try {
        await tester.idle();
        expect(bus.client.connected, isTrue);
        expect(bus.client.commands, isEmpty);
      } finally {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      }
      await tester.pumpAndSettle();
      expect(bus.client.device, same(target));
      expect(bus.client.connected, isTrue);
      expect(sheets.routes.single.isActive, isFalse);
      expect(find.text('选择播放版本', skipOffstage: false), findsNothing);
      expect(bus.client.commands, isEmpty);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'chapter',
      );
      expectToggle(tester, _episode, Icons.add_circle_outline);
      await tester.tap(toggle(_episode));
      await tester.pumpAndSettle();
      expect(sheets.routes, hasLength(2));
      expect(sheets.routes.last.isActive, isTrue);
      expect(find.text('选择播放版本'), findsOneWidget);
      expect(tester.widget<ListTile>(action).enabled, isFalse);
      expect(bus.client.commands, isEmpty);
      await back(tester);
      expectToggle(tester, _episode, Icons.add_circle_outline);
      expect(bus.client.commands, isEmpty);
    },
  );

  testWidgets('device switch dismisses options without sending', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, 'Feature');
    bus.client.switchTv();
    await tester.pumpAndSettle();
    expect(find.text('在电视下一部播放'), findsNothing);
    expect(bus.client.commands, isEmpty);
  });
  testWidgets('no account offers library navigation', (tester) async {
    await open(tester, empty: true);
    await tap(tester, '首页');
    expect(browsed, isTrue);
    expect(api.terms, isEmpty);
  });
  testWidgets('missing playback info prevents loading or submitting', (
    tester,
  ) async {
    await open(tester, forbidden: true);
    expect(api.terms, isEmpty);
    expect(bus.client.commands, isEmpty);
  });
}
