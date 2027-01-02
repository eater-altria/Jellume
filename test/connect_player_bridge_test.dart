import 'dart:async';

import 'package:jellume/core/api.dart' show ApiException;
import 'package:jellume/core/models.dart' show MediaItem, Server, objects;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/next_episode_card.dart';
import 'package:jellume/player/playback_menus.dart';
import 'package:jellume/core/playback_quality.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _Bus extends Fake implements ConnectBus {
  _Bus(this.app);
  @override
  final FixtureApp app;
  @override
  bool television = true, blocked = false;
  @override
  final ValueNotifier<bool> observing = ValueNotifier(true),
      technical = ValueNotifier(false),
      localPlayback = ValueNotifier(false);
  @override
  ConnectPlayer? player;
  @override
  final Json state = {};
  final handlers = <String, ConnectHandler>{};
  @override
  void setLocalPlayback(bool active) => localPlayback.value = active;
  @override
  void publish(String section, Json? value) {
    if (value == null) {
      state.remove(section);
    } else {
      state[section] = value;
    }
  }

  @override
  VoidCallback attachPlayer(ConnectPlayer player) {
    this.player = player;
    return () => this.player = null;
  }

  @override
  VoidCallback bind(
    String namespace,
    ConnectHandler handler, {
    void Function(String)? disconnected,
  }) {
    handlers[namespace] = handler;
    return () => handlers.remove(namespace);
  }
}

class _Api extends FixtureApi {
  Completer<MediaItem>? lookup;
  Completer<String>? negotiation;
  RequestScope? opening;
  bool networkFailure = false;
  final encoding = <bool>[];
  @override
  Future<MediaItem> item(String id, RequestScope scope) async =>
      lookup?.future ?? Future.value(media(id));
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
    if (networkFailure && path.endsWith('/PlaybackInfo')) {
      encoding.add(object(body)['EnableTranscoding'] == true);
      throw const ApiException(503);
    }
    if (path.contains('/b/PlaybackInfo') && negotiation != null) {
      opening = scope;
      return negotiation!.future;
    }
    return '{}';
  }
}

void main() {
  test('TV card activation by a controller stays in the Connect player', () {
    for (final remote in [true, false]) {
      final page = PlayerPage(
        server: fixtureServer,
        item: media('local'),
        remoteActivation: remote,
      );
      expect(page.connectLaunch, remote);
    }
  });
  testWidgets(
    'fixed bitrates are absent for Connect launches and physical-only for local playback',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(await SharedPreferences.getInstance(), _Api());
      addTearDown(app.dispose);
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final context = tester.element(find.byType(Scaffold));
      for (final remote in [true, false]) {
        final session = PlaybackSession(
          app: app,
          server: fixtureServer,
          item: media('movie'),
          appleTv: true,
          connectLaunch: remote,
        );
        final options = <Widget>[];
        PlaybackMenus(
          context,
          session,
          (_, choices, [trigger]) async {
            options.addAll(choices);
          },
          () => true,
          (_) async {},
        ).versions();
        expect(
          options.whereType<ConnectPhysicalOnly>(),
          hasLength(remote ? 0 : fixedPlaybackBitrates.length),
        );
        expect(
          options.whereType<ConnectNavigationArea>().where(
            (area) => area.launch && area.playback,
          ),
          hasLength(2),
        );
        expect(options.length, remote ? 3 : 3 + fixedPlaybackBitrates.length);
        session.dispose();
        await tester.pump();
        await tester.runAsync(drain);
        await tester.pump();
      }
    },
  );

  testWidgets('a failed local bitrate cannot be retried or reused by a phone', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final api = _Api()..networkFailure = true;
    final app = FixtureApp(await SharedPreferences.getInstance(), api);
    addTearDown(app.dispose);
    final bus = _Bus(app);
    final nav = ConnectNavigation(bus);
    addTearDown(nav.dispose);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('app.altriayu.jellume/tvos_playback'),
      (_) async => <String, Object>{},
    );
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: ConnectScope(
          bus: bus,
          child: TvMode(
            enabled: true,
            appleTv: true,
            reduceMotion: true,
            child: MaterialApp(
              navigatorObservers: [nav],
              home: PlayerPage(server: fixtureServer, item: media('a')),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final page = tester.state(find.byType(PlayerPage)) as dynamic;
    final session = page.session as PlaybackSession;
    expect(api.encoding, [false]);
    await session.open(maxBitrate: fixedPlaybackBitrates.last);
    await tester.pumpAndSettle();
    expect(session.error, isA<ApiException>());
    expect(session.bitrate, isNull);
    expect(session.retryMayTranscode, isTrue);
    final retry = find.widgetWithText(FilledButton, '重试');
    expect(
      find.ancestor(of: retry, matching: find.byType(ConnectPhysicalOnly)),
      findsOneWidget,
    );
    Focus.of(tester.element(find.text('重试'))).requestFocus();
    await tester.pumpAndSettle();
    final navigation = object(bus.state['navigation']);
    expect(navigation['actions'], isNot(contains('select')));
    await expectLater(
      Future.sync(
        () => bus.handlers['navigation']!(
          ConnectCommand(
            'phone',
            'navigation.key',
            {'key': 'select', 'revision': navigation['revision']},
            RequestScope(),
            connectPermissions,
          ),
        ),
      ),
      throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'forbidden')),
    );
    await session.retry(remoteActivation: true);
    await session.selectSource('cut', Duration.zero, remoteActivation: true);
    expect(api.encoding, [false, true]);
    final options = <Widget>[];
    PlaybackMenus(
      tester.element(find.byType(PlayerPage)),
      session,
      (_, choices, [trigger]) async => options.addAll(choices),
      () => true,
      (_) async {},
    ).versions();
    expect(options.first, isA<ConnectPhysicalOnly>());
    expect(options.whereType<ConnectNavigationArea>(), hasLength(1));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(api.encoding, [false, true, true]);
    await session.open();
    await tester.pumpAndSettle();
    expect(session.retryMayTranscode, isFalse);
    expect(
      find.ancestor(of: retry, matching: find.byType(ConnectPhysicalOnly)),
      findsNothing,
    );
    await session.retry(remoteActivation: true);
    expect(api.encoding, [false, true, true, false, false]);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await tester.runAsync(drain);
  });

  testWidgets(
    'TV bridge publishes state only to observers and rejects old player commands',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final api = _Api();
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      final bus = _Bus(app);
      final started = <bool>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('app.altriayu.jellume/tvos_playback'),
        (_) async => <String, Object>{},
      );
      final item = media('a');
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: ConnectScope(
            bus: bus,
            child: TvMode(
              enabled: true,
              appleTv: true,
              reduceMotion: true,
              child: MaterialApp(
                home: PlayerPage(
                  server: fixtureServer,
                  item: item,
                  queue: [
                    item,
                    MediaItem({'Id': 'b', 'Name': 'b'}),
                  ],
                  onConnectStarted: started.add,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final page = tester.state(find.byType(PlayerPage)) as dynamic;
      final session = page.session as PlaybackSession;
      expect(started, [false]);
      expect(bus.localPlayback.value, isTrue);
      session
        ..error = null
        ..loading = false
        ..ready = true;
      final player = session.appleTvPlayer!;
      player.state = player.state.copyWith(
        playing: true,
        position: const Duration(seconds: 15),
        duration: const Duration(minutes: 1),
      );
      session.connectChanges.value++;
      await tester.pumpAndSettle();
      final state = object(bus.state['playback']);
      expect(state['positionMs'], 15000);
      expect(state['rates'], playbackRates);
      expect(state['hasNext'], true);
      expect(state['actions'], isNot(contains('playback.audioDelay')));
      expect(bus.state['technical'], isNull);
      bus.technical.value = true;
      await tester.pump();
      expect(bus.state['technical'], isNotNull);
      bus.technical.value = false;
      expect(bus.state['technical'], isNull);
      final handler = bus.handlers['playback']!;
      Future<Json> send(String device, String action, Json payload) async =>
          await handler(
            ConnectCommand(
              device,
              'playback.$action',
              payload,
              RequestScope(),
              connectPermissions,
            ),
          );
      final id = state['playbackId'];
      expect(state['menus'], isNot(contains('subtitleSync')));
      final q = object(bus.state['queue']);
      final revision = q['revision'];
      Future<Json> query(
        String action,
        Json values, {
        Set<ConnectPermission> permissions = connectPermissions,
      }) async => await bus.handlers['queue']!(
        ConnectCommand(
          'phone',
          'queue.$action',
          values,
          RequestScope(),
          permissions,
        ),
      );
      expect(q['offset'], 0);
      expect(q['total'], 2);
      expect(await query('page', {'revision': revision, 'offset': 1}), {
        'offset': 1,
        'total': 2,
        'revision': revision,
        'items': objects(q['items']).skip(1).toList(),
      });
      final request = {'revision': revision, 'id': q['currentId']};
      expect(await query('thumbnail', request), isEmpty);
      await expectLater(
        query('thumbnail', request, permissions: {}),
        throwsA(isA<ConnectFailure>()),
      );
      await expectLater(
        query('page', {'revision': -1, 'offset': 0}),
        throwsA(isA<ConnectFailure>()),
      );
      final context = tester.element(find.byType(PlayerPage));
      unawaited(
        showDialog<void>(
          context: context,
          builder: (_) => const AlertDialog(title: Text('local only')),
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(
        send('a', 'volume', {'playbackId': id, 'volume': 5}),
        throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'busy')),
      );
      expect(player.state.volume, isNot(5));
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      final revoked = RequestScope();
      final lateItem = api.lookup = Completer<MediaItem>();
      final denied = expectLater(
        Future<Json>.sync(
          () => handler(
            ConnectCommand(
              'a',
              'playback.next',
              {'playbackId': id},
              revoked,
              connectPermissions,
            ),
          ),
        ),
        throwsA(
          isA<ConnectFailure>().having((e) => e.code, 'code', 'cancelled'),
        ),
      );
      await tester.pump();
      expect(page.switching, true);
      revoked.cancel();
      await tester.pump();
      await denied;
      expect(page.switching, false);
      lateItem.complete(media('b'));
      await tester.pump();
      expect(page.session, same(session));
      api.lookup = null;

      await send('a', 'setPlaying', {'playbackId': id, 'playing': false});
      expect(player.playbackRequested, false);
      player.state = player.state.copyWith(playing: false);
      session.connectChanges.value++;
      await tester.pump();
      expect(object(bus.state['playback'])['playing'], false);
      await send('b', 'setPlaying', {'playbackId': id, 'playing': true});
      expect(player.playbackRequested, true);
      await send('a', 'volume', {'playbackId': id, 'volume': 35});
      await send('b', 'mute', {'playbackId': id, 'muted': true});
      expect(player.state.volume, 0);
      await send('a', 'mute', {'playbackId': id, 'muted': false});
      expect(player.state.volume, 35);
      final seeks = [
        for (final ms in [10500, 12000, 22000])
          send('b', 'seek', {'playbackId': id, 'positionMs': ms}),
      ];
      await Future.wait(seeks);
      expect(session.lastPosition.inMilliseconds, 22000);
      player.state = player.state.copyWith(
        playing: false,
        position: const Duration(seconds: 22),
      );
      session.progress.value++;
      expect(object(bus.state['playback'])['positionMs'], 22000);
      await expectLater(
        send('a', 'handoff', {'playbackId': id, 'expectedPositionMs': 1000}),
        throwsA(
          isA<ConnectFailure>().having((e) => e.code, 'code', 'conflict'),
        ),
      );
      await expectLater(
        send('a', 'seek', {'playbackId': 'old', 'positionMs': 1}),
        throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'stale')),
      );
      await send('a', 'setting', {
        'playbackId': id,
        'id': 'danmaku.density',
        'value': .5,
      });
      await tester.pump();
      expect(
        objects(object(bus.state['playback'])['settings'])
            .singleWhere((e) => e['id'] == 'danmaku.density')['value'],
        .5,
      );
      await expectLater(
        send('b', 'setting', {
          'playbackId': id,
          'id': 'danmaku.density',
          'value': -1,
        }),
        throwsA(isA<ConnectFailure>()),
      );
      player.state = player.state.copyWith(buffering: true);
      session.connectChanges.value++;
      await tester.pump();
      expect(object(bus.state['playback'])['buffering'], true);
      player.state = player.state.copyWith(
        buffering: false,
        completed: true,
        playing: false,
      );
      session.connectChanges.value++;
      await tester.pump();
      expect(object(bus.state['playback'])['completed'], true);
      final stalled = api.negotiation = Completer<String>();
      final timeout = expectLater(
        send('a', 'next', {'playbackId': id}),
        throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'timeout')),
      );
      await tester.pump();
      for (var i = 0; i < 10 && api.opening == null; i++) {
        await tester.runAsync(drain);
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(api.opening, isNotNull);
      final replacement = page.session as PlaybackSession;
      expect(replacement.item.id, 'b');
      expect(page.switching, true);
      await page.adjacent(1);
      expect(page.session, same(replacement));
      await tester.pump(const Duration(seconds: 46));
      await timeout;
      expect(api.opening!.cancelled, true);
      expect(page.item.id, 'a');
      stalled.complete('{}');
      for (var i = 0; i < 10 && page.switching; i++) {
        await tester.runAsync(drain);
        await tester.pump(const Duration(milliseconds: 15));
      }
      expect(page.item.id, 'a');
      expect(page.switching, false);
      bus.observing.value = false;
      await tester.pump();
      expect(bus.state, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(bus.handlers, isEmpty);
      expect(bus.player, isNull);
      expect(bus.localPlayback.value, isFalse);
      await expectLater(
        send('a', 'setPlaying', {'playbackId': id, 'playing': true}),
        throwsA(isA<ConnectFailure>()),
      );
      await tester.runAsync(drain);
    },
  );

  testWidgets(
    'failed, cancelled and timed-out negotiations keep the live player and queue',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final api = _Api();
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      final bus = _Bus(app);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('app.altriayu.jellume/tvos_playback'),
        (_) async => <String, Object>{},
      );
      final a = media('a');
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: ConnectScope(
            bus: bus,
            child: TvMode(
              enabled: true,
              appleTv: true,
              reduceMotion: true,
              child: MaterialApp(
                home: PlayerPage(
                  server: fixtureServer,
                  item: a,
                  queue: [a, media('b')],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final page = tester.state(find.byType(PlayerPage)) as dynamic;
      final session = page.session as PlaybackSession;
      session
        ..ready = true
        ..error = null
        ..loading = false;
      final backend = session.appleTvPlayer!;
      final id = bus.player!.playbackId;
      final queue = object(bus.state['queue']);
      for (final failure in ['failed', 'cancelled', 'timeout', 'identity']) {
        backend.state = backend.state.copyWith(
          playing: true,
          duration: const Duration(minutes: 1),
          position: const Duration(seconds: 12),
        );
        session.connectChanges.value++;
        await tester.pump();
        api.opening = null;
        final gate = api.negotiation = Completer<String>();
        final scope = RequestScope();
        final result = expectLater(
          Future.sync(
            () => bus.handlers['playback']!(
              ConnectCommand(
                'phone',
                'playback.next',
                {'playbackId': id},
                scope,
                connectPermissions,
              ),
            ),
          ),
          throwsA(
            isA<ConnectFailure>().having(
              (e) => e.code,
              'code',
              failure == 'identity' ? 'cancelled' : failure,
            ),
          ),
        );
        for (var i = 0; i < 20 && api.opening == null; i++) {
          await tester.runAsync(drain);
          await tester.pump(const Duration(milliseconds: 10));
        }
        expect(api.opening, isNotNull);
        expect(page.switching, isTrue);
        expect(page.session, same(session));
        expect(session.closed, isFalse);
        expect(session.player.state.playing, isTrue);
        backend.state = backend.state.copyWith(
          position: const Duration(seconds: 21),
        );
        switch (failure) {
          case 'failed':
            gate.complete('{}');
          case 'cancelled':
            scope.cancel();
          case 'timeout':
            await tester.pump(const Duration(seconds: 46));
          case 'identity':
            final changed = Server.fromJson({
              ...fixtureServer.toJson(),
              'remoteServerId': 'replaced-upstream',
            });
            expect(fixtureServer.sameLogin(changed), isTrue);
            app.servers = [changed];
            app.notifyListeners();
        }
        await tester.pump();
        await result;
        expect(api.opening!.cancelled, isTrue);
        if (!gate.isCompleted) gate.complete('{}');
        await tester.pump();
        await tester.runAsync(drain);
        expect(page.session, same(session));
        expect(session.closed, isFalse);
        expect(session.player.state.playing, isTrue);
        expect(page.switching, isFalse);
        expect(bus.player!.playbackId, id);
        expect(bus.player!.position, const Duration(seconds: 21));
        if (failure == 'identity') {
          expect(bus.state, isEmpty);
          await expectLater(
            Future.sync(
              () => bus.handlers['playback']!(
                ConnectCommand(
                  'phone',
                  'playback.setPlaying',
                  {'playbackId': id, 'playing': false},
                  RequestScope(),
                  connectPermissions,
                ),
              ),
            ),
            throwsA(
              isA<ConnectFailure>().having((e) => e.code, 'code', 'stale'),
            ),
          );
          expect(session.player.state.playing, isTrue);
          expect(page.queue.revision, queue['revision']);
          continue;
        }
        expect(object(bus.state['playback'])['positionMs'], 21000);
        expect(object(bus.state['queue']), queue);
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.runAsync(drain);
    },
  );

  testWidgets(
    'A to B holds queue edits until motion, then failure permits removal and a C jump',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final api = _Api();
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      final bus = _Bus(app);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('app.altriayu.jellume/tvos_playback'),
        (_) async => <String, Object>{},
      );
      final a = media('a');
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: ConnectScope(
            bus: bus,
            child: TvMode(
              enabled: true,
              appleTv: true,
              reduceMotion: true,
              child: MaterialApp(
                home: PlayerPage(
                  server: fixtureServer,
                  item: a,
                  queue: [a, media('b'), media('c')],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final page = tester.state(find.byType(PlayerPage)) as dynamic;
      final first = page.session as PlaybackSession;
      first
        ..error = null
        ..loading = false
        ..ready = true;
      first.appleTvPlayer!.state = first.player.state.copyWith(
        completed: true,
        duration: const Duration(minutes: 2),
      );
      page.queue.edit('queue.mode', {
        'mode': 'sequential',
        'revision': page.queue.revision,
      });
      first.connectChanges.value++;
      await tester.pump();
      expect(find.byType(NextEpisodeCard), findsOneWidget);
      Json queue() => object(bus.state['queue']);
      final q = queue();
      final rows = objects(q['items']);
      final initial = rows.first['id'];
      final bad = rows[1]['id'];
      final next = rows[2]['id'];
      Future<Json> send(String action, [String? id]) async =>
          await bus.handlers['queue']!(
            ConnectCommand(
              'phone',
              'queue.$action',
              {'revision': queue()['revision'], 'id': ?id},
              RequestScope(),
              connectPermissions,
            ),
          );
      Future<void> drainPage() async {
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 10));
          await tester.runAsync(drain);
          if (!page.switching) break;
        }
        await tester.pump();
      }

      await tester.pump(const Duration(seconds: 10));
      await drainPage();
      final b = page.session as PlaybackSession;
      expect(b.item.id, 'b');
      expect(b.error, isNotNull);
      expect(queue()['currentId'], initial);
      expect(queue()['revision'], q['revision']);
      expect(bus.state.containsKey('playback'), false);

      // A local retry can be ready while still waiting for its first motion.
      b
        ..error = null
        ..ready = true
        ..loading = false;
      b.appleTvPlayer!.state = b.player.state.copyWith(
        playing: true,
        buffering: true,
      );
      b.connectChanges.value++;
      await tester.pump();
      final busy = throwsA(
        isA<ConnectFailure>().having((e) => e.code, 'code', 'busy'),
      );
      await expectLater(send('remove', bad), busy);
      await expectLater(send('clear'), busy);
      await expectLater(
        bus.player!.enqueue(
          media('d'),
          sourceId: null,
          next: false,
          revision: q['revision'],
        ),
        busy,
      );
      expect(queue(), q);
      b
        ..ready = false
        ..error = const FormatException();
      b.connectChanges.value++;
      await tester.pump();
      await send('remove', bad);
      await tester.pump();
      expect(objects(queue()['items']).map((e) => e['id']), [initial, next]);
      final failed = expectLater(
        send('play', next),
        throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'failed')),
      );
      await drainPage();
      await failed;
      expect(page.item.id, 'c');
      expect(queue()['currentId'], initial);
      expect((page.session as PlaybackSession).error, isA<FormatException>());
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.runAsync(drain);
      expect(bus.state, isEmpty);
    },
  );

  for (final viaPhone in [true, false]) {
    testWidgets(
      'failed B cannot overwrite a new cut selected by ${viaPhone ? 'phone' : 'TV'}',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final app = FixtureApp(await SharedPreferences.getInstance(), _Api());
        addTearDown(app.dispose);
        final bus = _Bus(app);
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('app.altriayu.jellume/tvos_playback'),
          (_) async => <String, Object>{},
        );
        final a = media('a');
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: ConnectScope(
              bus: bus,
              child: TvMode(
                enabled: true,
                appleTv: true,
                reduceMotion: true,
                child: MaterialApp(
                  home: PlayerPage(
                    server: fixtureServer,
                    item: a,
                    queue: [a, media('b')],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final page = tester.state(find.byType(PlayerPage)) as dynamic;
        Json queue() => object(bus.state['queue']);
        Future<Json> send(String action, String id) async =>
            await bus.handlers['queue']!(
              ConnectCommand(
                'phone',
                'queue.$action',
                {'revision': queue()['revision'], 'id': id},
                RequestScope(),
                connectPermissions,
              ),
            );
        Future<void> drive(Future<void> work) async {
          var done = false;
          final result = work.whenComplete(() => done = true);
          for (var i = 0; i < 30 && !done; i++) {
            await tester.pump(const Duration(milliseconds: 20));
            await tester.runAsync(drain);
          }
          expect(done, isTrue);
          await result;
          await tester.pump();
        }

        final initial = queue()['currentId'];
        final original = objects(queue()['items']).last['id'];
        await drive(page.adjacent(1));
        final failed = page.session as PlaybackSession;
        expect(failed.item.id, 'b');
        expect(failed.error, isNotNull);
        // A decoder can fail after negotiation has selected its source.
        failed.source = {'Id': 'first-cut'};
        await send('remove', original);
        await tester.pump();
        await bus.player!.enqueue(
          MediaItem({
            ...media('b').data,
            'MediaSources': [
              {'Id': 'first-cut'},
              {'Id': 'second-cut'},
            ],
          }),
          sourceId: 'second-cut',
          next: true,
          revision: queue()['revision'],
        );
        await tester.pump();
        final replacement = objects(queue()['items']).last['id'];
        expect(replacement, isNot(original));
        if (viaPhone) {
          await drive(
            expectLater(
              send('play', replacement),
              throwsA(
                isA<ConnectFailure>().having((e) => e.code, 'code', 'failed'),
              ),
            ),
          );
        } else {
          await drive(page.adjacent(1));
        }
        final attempted = page.session as PlaybackSession;
        expect(attempted, isNot(same(failed)));
        expect(attempted.item.id, 'b');
        expect(attempted.requestedSource, 'second-cut');
        expect(attempted.restart, isFalse);
        expect(attempted.error, isNotNull);
        expect(queue()['currentId'], initial);
        expect(objects(queue()['items']).last['id'], replacement);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        await tester.runAsync(drain);
      },
    );
  }
}
