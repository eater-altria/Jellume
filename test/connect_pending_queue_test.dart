import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/connect_state.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/connect/pending_queue.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';
import 'support/trakt_fixture.dart';

class _Bus extends Fake implements ConnectBus {
  _Bus(this.app);
  @override
  final AppState app;
  @override
  bool television = true, blocked = false;
  @override
  final ValueNotifier<bool> localPlayback = ValueNotifier(false),
      observing = ValueNotifier(true),
      technical = ValueNotifier(false);
  @override
  ConnectPlayer? player;
  @override
  final Json state = {};
  ConnectHandler? handler;
  @override
  VoidCallback bind(
    String namespace,
    ConnectHandler callback, {
    void Function(String)? disconnected,
  }) {
    final old = handler;
    if (namespace == 'queue') handler = callback;
    return () {
      if (handler == callback) handler = old;
    };
  }

  @override
  VoidCallback attachPlayer(ConnectPlayer value) {
    player = value;
    return () => player = null;
  }

  @override
  void setLocalPlayback(bool value) => localPlayback.value = value;
  @override
  VoidCallback blockRemote() {
    blocked = true;
    return () => blocked = false;
  }

  @override
  void publish(String section, Json? value) {
    if (value == null) {
      state.remove(section);
    } else {
      state[section] = value;
    }
  }

  Json get queue => object(state['queue']);
  List<Json> get items => objects(queue['items']);
  int get revision => queue['revision'] ?? 0;
  Future<void> add(String id, {bool next = false, int? expected}) =>
      enqueuePending(
        this,
        (server: fixtureServer, item: media(id), sourceId: 'source-$id'),
        next: next,
        revision: expected ?? revision,
      );
  Future<Json> send(
    String action, [
    Json args = const {},
    RequestScope? scope,
  ]) async => await handler!(
    ConnectCommand(
      'test',
      'queue.$action',
      {'revision': revision, ...args},
      scope ?? RequestScope(),
      connectPermissions,
    ),
  );
}

Matcher failure(String code) =>
    throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', code));

class _FailApi extends FixtureApi {
  Completer<void>? gate;
  @override
  Future<String> request(
    String method,
    String path, {
    Json params = const {},
    Object? body,
    RequestScope? scope,
    bool redirects = true,
    int maxBytes = 32 * 1024 * 1024,
  }) async {
    await gate?.future;
    return '{}';
  }
}

void main() {
  late _Bus bus;
  late ConnectPendingQueue pending;
  late GlobalKey<NavigatorState> nav;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    bus = _Bus(FixtureApp(await SharedPreferences.getInstance(), _FailApi()));
    nav = GlobalKey<NavigatorState>();
    pending = ConnectPendingQueue(bus, () => nav.currentState);
  });
  tearDown(() {
    pending.dispose();
    bus.app.dispose();
  });

  test(
    'append, insert next, move and hand off once with stable ids and sources',
    () async {
      await bus.add('a');
      final first = bus.items.single['id'];
      await bus.add('b');
      await bus.add('c', next: true);
      expect(bus.queue.containsKey('currentId'), false);
      expect(bus.items.map((e) => e['title']), ['c', 'a', 'b']);
      await bus.send('move', {'id': first, 'beforeId': null});
      await bus.send('mode', {'mode': 'repeatAll'});
      final page = await bus.send('page', {'offset': 1});
      expect(page['items'], bus.items.skip(1).toList());
      expect(page['total'], 3);
      expect(page['offset'], 1);
      final revision = bus.revision;
      final items = bus.items;
      final queue = takeConnectQueue(
        bus,
        bus.app.api(fixtureServer),
        media('b'),
        null,
      )!;
      addTearDown(queue.dispose);
      expect(queue.managed, true);
      expect(queue.revision, greaterThan(revision));
      expect(queue.mode, 'repeatAll');
      expect(queue.currentEntry.id, 'b');
      expect(queue.adjacent(1)?.id, 'a');
      expect(queue.sourceFor(queue.currentEntry), 'source-b');
      expect(connectQueueState(queue)['items'], items);
      expect(
        takeConnectQueue(bus, bus.app.api(fixtureServer), media('a'), null),
        isNull,
      );
    },
  );

  test(
    'reject stale, duplicate and cancelled edits without side effects',
    () async {
      await bus.add('a');
      final old = bus.revision;
      final id = bus.items.first['id'];
      await bus.add('b');
      final current = bus.revision;
      await expectLater(
        bus.send('remove', {'id': id, 'revision': old}),
        failure('conflict'),
      );
      await expectLater(bus.add('a'), failure('conflict'));
      await expectLater(bus.add('c', expected: old), failure('conflict'));
      await expectLater(
        bus.send('clear', {}, RequestScope()..cancel()),
        throwsA(isA<Cancelled>()),
      );
      await expectLater(bus.send('play', {'id': id}), failure('unavailable'));
      await expectLater(bus.send('page', {'offset': 2}), failure('invalid'));
      expect(bus.revision, current);
      expect(await bus.send('thumbnail', {'id': id}), isEmpty);
      await bus.send('remove', {'id': id});
      await expectLater(bus.send('remove', {'id': id}), failure('stale'));
      await bus.send('clear');
      expect(bus.state, isEmpty);
      await bus.add('c', expected: 0);
      expect(bus.items.single['title'], 'c');
    },
  );

  test(
    'account change invalidates queue; disposal unbinds both entry points',
    () async {
      await bus.add('a');
      final foreign = MediaApi(
        Server.fromJson({...fixtureServer.toJson(), 'token': 'other'}),
      );
      addTearDown(foreign.close);
      expect(takeConnectQueue(bus, foreign, media('a'), null), isNull);
      bus.app.servers = [foreign.server];
      bus.app.notifyListeners();
      expect(bus.state, isEmpty);
      await expectLater(bus.add('a'), failure('wrongAccount'));
      pending.dispose();
      expect(bus.handler, isNull);
      await expectLater(bus.add('a'), failure('unavailable'));
    },
  );

  test(
    'same login with a different upstream identity invalidates pending media',
    () async {
      await bus.add('a');
      final changed = Server.fromJson({
        ...fixtureServer.toJson(),
        'remoteServerId': 'replacement',
      });
      expect(fixtureServer.sameLogin(changed), isTrue);
      bus.app.servers = [changed];
      bus.app.notifyListeners();
      expect(bus.queue, isEmpty);
      await expectLater(bus.add('b'), failure('wrongAccount'));
    },
  );

  test(
    'local retry of a removed row keeps the remaining playback order',
    () async {
      for (final id in ['a', 'b', 'c']) {
        await bus.add(id);
      }
      final queue = takeConnectQueue(
        bus,
        bus.app.api(fixtureServer),
        media('a'),
        null,
      )!;
      addTearDown(queue.dispose);
      final failed = queue.adjacent(1)!;
      final removed = queue.entryId(failed);
      queue.edit('queue.remove', {'revision': queue.revision, 'id': removed});
      expect(queue.currentEntry.id, 'a');
      expect(queue.adjacent(1)?.id, 'c');
      final version = queue.revision;
      queue.select(failed, entry: failed, sourceId: 'source-b');
      expect(queue.revision, greaterThan(version));
      expect(queue.entryId(queue.currentEntry), isNot(removed));
      expect(queue.entries.map((e) => e.id), ['a', 'b', 'c']);
      expect(queue.adjacent(-1)?.id, 'a');
      expect(queue.automaticNext(failed, sourceId: 'source-b')?.id, 'c');
      expect(() => queue.resolve(removed), failure('stale'));
    },
  );

  test(
    'successful TV retry preserves a requeued cut of the same item',
    () async {
      await bus.add('a');
      await bus.add('b');
      final queue = takeConnectQueue(
        bus,
        bus.app.api(fixtureServer),
        media('a'),
        null,
      )!;
      addTearDown(queue.dispose);
      finishConnectQueue(queue, started: true);
      final failed = queue.adjacent(1)!;
      final removed = queue.entryId(failed);
      queue.edit('queue.remove', {'revision': queue.revision, 'id': removed});
      final replacement = media('b');
      queue.insert(
        replacement,
        sourceId: 'second-cut',
        next: true,
        expected: queue.revision,
      );
      final replacementId = queue.entryId(replacement);
      queue.select(failed, entry: failed, sourceId: 'source-b');
      final retry = queue.currentEntry;
      final retryId = queue.entryId(retry);
      expect(retryId, isNot(removed));
      expect(retryId, isNot(replacementId));
      expect(queue.sourceFor(retry), 'source-b');
      expect(queue.sourceFor(replacement), 'second-cut');
      expect(queue.automaticNext(failed, sourceId: 'source-b'), replacement);
      expect(queue.resolve(replacementId), replacement);
      expect(() => queue.resolve(removed), failure('stale'));
      queue.select(replacement, entry: replacement, sourceId: 'second-cut');
      // Replay can receive the detailed playback item instead of its row.
      final details = media('b');
      expect(queue.sourceFor(details), 'second-cut');
      queue.select(details, entry: details);
      expect(queue.currentEntry, replacement);
      expect(queue.adjacent(-1), retry);
      expect(queue.sourceFor(retry), 'source-b');
      queue.edit('queue.remove', {'revision': queue.revision, 'id': retryId});
      expect(queue.resolve(replacementId), replacement);
      expect(queue.sourceFor(replacement), 'second-cut');
      expect(queue.entries.map((e) => e.id), ['a', 'b']);
    },
  );

  test('bounded and redacted, other initial media becomes current', () async {
    await bus.add('https://fixture.invalid/private');
    for (var i = 1; i < 80; i++) {
      await bus.add('$i');
    }
    expect(bus.items.length, 80);
    expect(bus.queue.toString(), isNot(contains('private')));
    await expectLater(bus.add('overflow'), failure('queueFull'));
    final queue = takeConnectQueue(
      bus,
      bus.app.api(fixtureServer),
      media('local'),
      'new',
    )!;
    addTearDown(queue.dispose);
    expect(queue.entries.length, 81);
    expect(queue.sourceFor(queue.currentEntry), 'new');
    expect(queue.adjacent(1)?.id, 'https://fixture.invalid/private');
  });

  test(
    'failed direct play restores only pending items and settles once',
    () async {
      await bus.add('a');
      await bus.add('b');
      await bus.send('mode', {'mode': 'repeatAll'});
      final items = bus.items;
      final api = bus.app.api(fixtureServer);
      final direct = takeConnectQueue(bus, api, media('c'), 'source-c')!;
      expect(direct.entries.map((item) => item.id), ['c', 'a', 'b']);
      direct.dispose();
      finishConnectQueue(direct, started: false);
      final restored = bus.revision;
      expect(restored, greaterThan(direct.revision));
      expect(bus.items, items);
      expect(bus.queue['mode'], 'repeatAll');
      expect(bus.queue.containsKey('currentId'), false);
      finishConnectQueue(direct, started: false);
      expect(bus.revision, restored);
      final retry = takeConnectQueue(bus, api, media('b'), null)!;
      expect(retry.sourceFor(retry.currentEntry), 'source-b');
      finishConnectQueue(retry, started: true);
      retry.dispose();
      bus.publish('queue', null);
      finishConnectQueue(retry, started: false);
      finishConnectQueue(direct, started: false);
      expect(bus.state, isEmpty);
      await bus.add('new', expected: 0);
    },
  );

  test(
    'account changes and disposal invalidate unconfirmed transfers',
    () async {
      final api = bus.app.api(fixtureServer);
      await bus.add('a');
      final first = takeConnectQueue(bus, api, media('c'), null)!;
      bus.app.servers = [];
      bus.app.notifyListeners();
      bus.app.servers = [fixtureServer];
      bus.app.notifyListeners();
      finishConnectQueue(first, started: false);
      first.dispose();
      expect(bus.state, isEmpty);
      await bus.add('b');
      final second = takeConnectQueue(bus, api, media('c'), null)!;
      pending.dispose();
      finishConnectQueue(second, started: false);
      second.dispose();
      expect(bus.state, isEmpty);
    },
  );

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(
      AppScope(
        state: bus.app,
        child: ConnectScope(
          bus: bus,
          child: TvMode(
            enabled: true,
            appleTv: true,
            reduceMotion: true,
            child: MaterialApp(navigatorKey: nav, home: const SizedBox()),
          ),
        ),
      ),
    );
  }

  testWidgets(
    'a managed route survives a rename and exits on upstream replacement',
    (tester) async {
      await mount(tester);
      await bus.add('a');
      final gate = Completer<void>();
      (bus.app.api(fixtureServer) as _FailApi).gate = gate;
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final route = MaterialPageRoute<void>(
        builder: (_) => PlayerPage(server: fixtureServer, item: media('a')),
      );
      unawaited(nav.currentState!.push(route));
      // The loading indicator animates until the playback request completes.
      // Only the route transition needs to finish for the account change.
      await tester.pump();
      await tester.pump(route.transitionDuration);
      final owner = bus.player;
      expect(owner, isNotNull);
      bus.app.servers = [
        Server.fromJson({...fixtureServer.toJson(), 'name': 'renamed'}),
      ];
      bus.app.notifyListeners();
      await tester.pump();
      await tester.pump();
      expect(bus.player, same(owner));
      expect(route.isCurrent, isTrue);
      bus.app.servers = [
        Server.fromJson({
          ...fixtureServer.toJson(),
          'remoteServerId': 'changed',
        }),
      ];
      bus.app.notifyListeners();
      await tester.pump();
      gate.complete();
      for (var i = 0; i < 30 && route.navigator != null; i++) {
        await tester.runAsync(drain);
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(route.isActive, isFalse);
      expect(find.byType(PlayerPage, skipOffstage: false), findsNothing);
      expect(bus.player, isNull);
      expect(bus.queue, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final explicit in [false, true]) {
    testWidgets(
      'local entry passes the queued cut to the decoder unless explicitly overridden: $explicit',
      (tester) async {
        await mount(tester);
        final movie = MediaItem({
          ...media('film').data,
          'MediaSources': [
            {'Id': 'first'},
            {'Id': 'chosen'},
          ],
        });
        await enqueuePending(
          bus,
          (server: fixtureServer, item: movie, sourceId: 'chosen'),
          next: false,
          revision: 0,
        );
        final gate = Completer<void>();
        (bus.app.api(fixtureServer) as _FailApi).gate = gate;
        unawaited(
          nav.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => PlayerPage(
                server: fixtureServer,
                item: explicit
                    ? movie
                    : MediaItem({'Id': 'film', 'Type': 'Movie'}),
                sourceId: explicit ? 'first' : null,
              ),
            ),
          ),
        );
        await tester.pump();
        final page = tester.state(
          find.byType(PlayerPage, skipOffstage: false),
        ) as dynamic;
        final session = page.session as PlaybackSession;
        expect(session.requestedSource, explicit ? 'first' : 'chosen');
        expect(session.item.sources.map((s) => s['Id']), ['first', 'chosen']);
        expect(session.connectLaunch, isTrue);
        gate.complete();
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets('failed direct PlayerPage disposal returns the pending queue', (
    tester,
  ) async {
    await mount(tester);
    await bus.add('a');
    await bus.add('b');
    final before = bus.items;
    final revision = bus.revision;
    final started = Completer<bool>();
    final route = MaterialPageRoute<void>(
      builder: (_) => PlayerPage(
        server: fixtureServer,
        item: media('c'),
        sourceId: 'source-c',
        onConnectStarted: started.complete,
      ),
    );
    unawaited(nav.currentState!.push(route));
    await tester.pump();
    final finder = find.byType(PlayerPage, skipOffstage: false);
    final page = tester.state(finder) as dynamic;
    final session = page.session as PlaybackSession;
    session.error = StateError('synthetic decoder failure');
    session.connectChanges.value++;
    await tester.pump();
    expect(started.isCompleted, isTrue);
    expect(await started.future, false);
    expect(bus.items.map((e) => e['title']), ['c', 'a', 'b']);
    nav.currentState!.removeRoute(route);
    await tester.pumpAndSettle();
    expect(bus.items, before);
    expect(bus.revision, greaterThan(revision));
    expect(bus.queue.containsKey('currentId'), false);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'a local first open cannot acknowledge edits that rollback would lose',
    (tester) async {
      await mount(tester);
      await bus.add('a');
      await bus.add('b');
      final initial = bus.items;
      final gate = Completer<void>();
      (bus.app.api(fixtureServer) as _FailApi).gate = gate;
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final route = MaterialPageRoute<void>(
        builder: (_) => PlayerPage(server: fixtureServer, item: media('c')),
      );
      unawaited(nav.currentState!.push(route));
      await tester.pump();
      await tester.pump(route.transitionDuration);
      final revision = bus.revision;
      final page = tester.state(find.byType(PlayerPage)) as dynamic;
      final session = page.session as PlaybackSession;
      expect(connectQueueAwaitingStart(page.queue), isTrue);
      expect(bus.items.map((e) => e['title']), ['c', 'a', 'b']);
      Future<void> append() => bus.player!.enqueue(
        media('d'),
        sourceId: 'source-d',
        next: false,
        revision: revision,
      );
      await expectLater(append(), failure('busy'));

      // A failed local route remains open for a retry or a queue jump.
      session
        ..loading = false
        ..ready = false
        ..error = const FormatException();
      session.connectChanges.value++;
      await tester.pump();
      final rows = await bus.send('page', {'offset': 0});
      expect(rows['items'], bus.items);
      await expectLater(append(), failure('busy'));
      await expectLater(
        bus.send('remove', {'id': initial.last['id']}),
        failure('busy'),
      );
      await expectLater(bus.send('clear'), failure('busy'));
      await expectLater(bus.send('mode', {'mode': 'shuffle'}), failure('busy'));
      expect(bus.revision, revision);
      nav.currentState!.removeRoute(route);
      await tester.pump();
      gate.complete();
      await tester.pumpAndSettle();
      expect(bus.player, isNull);
      expect(bus.items, initial);
      expect(bus.queue.containsKey('currentId'), isFalse);
      expect(bus.revision, greaterThan(revision));
      await bus.add('d');
      expect(bus.items.map((e) => e['title']), ['a', 'b', 'd']);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'queue play resolves the current Trakt plan before pushing PlayerPage',
    (tester) async {
      pending.dispose();
      bus.app.dispose();
      final trakt = TraktFixture()..seed();
      final gate = Completer<void>();
      final api = _FailApi()..gate = gate;
      bus = _Bus(await trakt.app(library: api));
      bus.app.settings = {
        ...AppState.defaults,
        'language': 'zh-Hans',
        'resumeFromLastPosition': true,
      };
      pending = ConnectPendingQueue(bus, () => nav.currentState);
      await mount(tester);
      trakt.playback.add(
        paused(trakt.now.subtract(const Duration(minutes: 2)), 50),
      );
      await enqueuePending(
        bus,
        (server: fixtureServer, item: movie(), sourceId: null),
        next: false,
        revision: 0,
      );
      final started = bus.send('play', {'id': bus.items.single['id']});
      expect(bus.blocked, true);
      for (var i = 0; i < 20 && bus.player == null; i++) {
        await tester.runAsync(drain);
        await tester.pump(const Duration(milliseconds: 50));
      }
      final page = tester.widget<PlayerPage>(
        find.byType(PlayerPage, skipOffstage: false),
      );
      expect(page.traktPlan?.position, const Duration(minutes: 30));
      expect(page.restart, false);
      expect(bus.blocked, false);
      page.onConnectStarted!(true);
      await tester.pump();
      await started;
      gate.complete();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'disconnect before the first frame cancels without consuming the queue',
    (tester) async {
      await mount(tester);
      await bus.add('a');
      final scope = RequestScope();
      final id = bus.items.single['id'];
      final cancelled = expectLater(
        bus.send('play', {'id': id}, scope),
        failure('cancelled'),
      );
      scope.cancel();
      await tester.pumpAndSettle();
      await cancelled;
      expect(bus.items.single['id'], id);
      expect(bus.blocked, false);
      expect(nav.currentState!.canPop(), false);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('second controller cannot clear with a pre-play revision', (
    tester,
  ) async {
    await mount(tester);
    await bus.add('a');
    await bus.add('b');
    final staleClear = ConnectCommand(
      'second',
      'queue.clear',
      {'revision': bus.revision},
      RequestScope(),
      connectPermissions,
    );
    final entries = bus.items;
    final gate = Completer<void>();
    (bus.app.api(fixtureServer) as _FailApi).gate = gate;
    final started = bus.send('play', {'id': entries.first['id']});
    await tester.pump();
    final finder = find.byType(PlayerPage, skipOffstage: false);
    final page = tester.state(finder) as dynamic;
    final session = page.session as PlaybackSession;
    session
      ..loading = false
      ..ready = true
      ..error = null;
    session.connectChanges.value++;
    tester.widget<PlayerPage>(finder).onConnectStarted!(true);
    await tester.pump(const Duration(milliseconds: 500));
    await started;
    await expectLater(
      Future.sync(() => bus.handler!(staleClear)),
      failure('conflict'),
    );
    expect(bus.queue['currentId'], entries.first['id']);
    expect(bus.items, entries);
    final current = await bus.send('page', {'offset': 0});
    expect(current['items'], entries);
    expect(connectQueueAwaitingStart(page.queue), isFalse);
    await bus.player!.enqueue(
      media('c'),
      sourceId: 'source-c',
      next: true,
      revision: bus.revision,
    );
    await tester.pump();
    expect(bus.items.map((e) => e['title']), ['a', 'c', 'b']);
    await bus.send('remove', {'id': bus.items[1]['id']});
    await tester.pump();
    expect(bus.items, entries);
    gate.complete();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('confirmed startup wins a simultaneous disconnect', (
    tester,
  ) async {
    await mount(tester);
    await bus.add('a');
    final gate = Completer<void>();
    (bus.app.api(fixtureServer) as _FailApi).gate = gate;
    final scope = RequestScope();
    final id = bus.items.single['id'];
    final result = bus.send('play', {'id': id}, scope);
    await tester.pump();
    final page = tester.widget<PlayerPage>(
      find.byType(PlayerPage, skipOffstage: false),
    );
    expect(page.sourceId, 'source-a');
    scope.cancel();
    page.onConnectStarted!(true);
    await tester.pump();
    await result;
    expect(find.byType(PlayerPage, skipOffstage: false), findsOneWidget);
    expect(bus.player, isNotNull);
    gate.complete();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
  testWidgets(
    'a failed player relinquishes the route and restores pending media',
    (tester) async {
      await mount(tester);
      await bus.add('a');
      await bus.add('b');
      await bus.send('mode', {'mode': 'repeatOne'});
      final id = bus.items.last['id'];
      final before = bus.revision;
      final failed = expectLater(
        bus.send('play', {'id': id}),
        failure('unavailable'),
      );
      await expectLater(bus.send('play', {'id': id}), failure('busy'));
      await tester.pumpAndSettle();
      await failed;
      expect(find.byType(PlayerPage, skipOffstage: false), findsNothing);
      expect(bus.items.map((e) => e['title']), ['a', 'b']);
      expect(bus.queue['mode'], 'repeatOne');
      expect(bus.revision, greaterThan(before));
      expect(bus.items.last['id'], id);
      await bus.send('remove', {'id': id});
      expect(bus.items.single['title'], 'a');
      expect(bus.blocked, false);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
