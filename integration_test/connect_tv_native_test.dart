import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/connect/connection.dart';
import 'package:jellume/core/connect/device_store.dart';
import 'package:jellume/core/connect/media.dart';
import 'package:jellume/core/connect/security.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/core/tvos_media_compatibility.dart'
    show tvAudioLanguage;
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/main.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:jellume/ui/connect/television.dart';
import 'package:jellume/ui/link_qr.dart';
import 'package:jellume/ui/remote_configuration.dart';
import 'package:jellume/ui/search_history.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _server = Server(
  id: 'connect-fixture',
  remoteServerId: 'synthetic-server',
  name: 'TV fixture',
  address: 'http://127.0.0.1:5277/proxy',
  protocol: 'jellyfin',
  userId: 'fixture-user',
  userName: 'fixture',
  token: 'synthetic-token',
  deviceId: 'connect-fixture',
);

Future<Object?> _fixture(String path) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 4)
    ..findProxy = (_) => 'DIRECT';
  try {
    final request = await client.getUrl(
      Uri.http('127.0.0.1:5277', '/fixture/$path'),
    );
    request.followRedirects = false;
    final response = await request.close();
    expect(response.statusCode, 200);
    return jsonDecode(await utf8.decoder.bind(response).join());
  } finally {
    client.close(force: true);
  }
}

Future<List<Json>> _events() async =>
    (await _fixture('events') as List).cast<Json>();

// A separate protocol endpoint. Only the camera is bypassed. Never include
// pairing data, state snapshots or widget trees in failure diagnostics.
class _Phone {
  _Phone(
    Uri origin, {
    String? fragment,
    ConnectRecord? resume,
    String name = 'Fixture phone',
  }) {
    socket = ConnectConnection(
      address: origin,
      ticket: fragment == null ? null : decodeConnect(fragment, length: 32),
      record: resume,
      type: 'android',
      name: name,
      onCode: (value) => code = value,
      onState: (_, snapshot, _) => state = snapshot,
      onClosed: (reason) {
        state = const {};
        closed = reason ?? 'disconnected';
      },
    );
    unawaited(
      socket.open().catchError((Object error) {
        closed = connectErrorCode(error);
      }),
    );
  }

  late final ConnectConnection socket;
  String? code, closed;
  Json state = const {};
  Json get navigation => object(state['navigation']);
  Json get playback => object(state['playback']);
  Json get input => object(state['input']);

  Future<Json> send(String action, [Json payload = const {}]) async {
    try {
      return await socket.send(action, payload);
    } on ConnectFailure catch (error) {
      fail('$action failed (${error.code})');
    }
  }

  Future<Json> navigate(String key) =>
      send('navigation.key', {'key': key, 'revision': navigation['revision']});

  Json edit(String text) => {
    'inputSessionId': input['inputSessionId'],
    'revision': input['revision'],
    'text': text,
    'selection': {'base': text.length, 'extent': text.length},
  };

  void dispose() {
    socket.close();
    socket.record?.destroy();
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // A command can await endOfFrame or native playback before replying.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  final apple = isAppleTv;
  if (apple) {
    setUpAll(() => binding.platformDispatcher.semanticsEnabledTestValue = true);
    tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  }
  testWidgets('Connect TV pairing, input, native playback and recovery', (
    tester,
  ) async {
    if (apple) {
      await Glass.initialize();
    } else {
      expect(await TvMode.detectAndroidTv(), isTrue);
      MediaKit.ensureInitialized();
    }
    await _fixture('reset');
    SharedPreferences.setMockInitialValues({});
    const language = String.fromEnvironment(
      'CONNECT_CAPTURE_LANGUAGE',
      defaultValue: 'zh-Hans',
    );
    final strings = AppStrings(appLocale(language)!);
    final home = find.widgetWithText(TextButton, strings.text('首页'));
    final app = AppState(await SharedPreferences.getInstance())
      ..servers = [_server]
      ..activeId = _server.id
      ..settings['language'] = language;
    final phones = <_Phone>[];
    final focus = FocusManager.instance;
    final strategy = focus.highlightStrategy;
    focus.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() async {
      for (final phone in phones) {
        phone.dispose();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      focus.highlightStrategy = strategy;
      app.dispose();
    });

    Future<void> wait(
      String step,
      FutureOr<bool> Function() done, {
      int seconds = 20,
    }) async {
      final watch = Stopwatch()..start();
      while (watch.elapsed < Duration(seconds: seconds)) {
        await tester.pump(const Duration(milliseconds: 100));
        if (await done()) return;
      }
      fail('Timed out waiting for $step');
    }

    final select = apple ? LogicalKeyboardKey.enter : LogicalKeyboardKey.select;
    Future<void> press(LogicalKeyboardKey key) async {
      // In profile mode Flutter strips the debug names used by the test
      // framework to infer the physical key. Supply the actual key explicitly.
      await tester.sendKeyEvent(
        key,
        platform: apple ? 'ios' : 'android',
        physicalKey: switch (key) {
          LogicalKeyboardKey.arrowRight => PhysicalKeyboardKey.arrowRight,
          LogicalKeyboardKey.enter => PhysicalKeyboardKey.enter,
          LogicalKeyboardKey.select => PhysicalKeyboardKey.select,
          _ => throw ArgumentError.value(key, 'key'),
        },
      );
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    bool focused(Finder widget) => find
        .ancestor(
          of: find.byElementPredicate(
            (e) => identical(e, focus.primaryFocus?.context),
          ),
          matching: widget,
        )
        .evaluate()
        .isNotEmpty;
    bool buttonFocused(String label) => focused(find.byKey(ValueKey(label)));
    bool iconFocused(String tooltip) => focused(
      find.byWidgetPredicate((w) => w is IconButton && w.tooltip == tooltip),
    );
    const captureTabs = bool.fromEnvironment('CONNECT_CAPTURE_TV_TABS');
    const screen = ValueKey('connect-test-tv-screen');
    final root = JellumeApp(app: app, television: !apple, appleTv: apple);
    await tester.pumpWidget(
      captureTabs ? RepaintBoundary(key: screen, child: root) : root,
    );
    final shell = find.byType(MobileShell);
    await wait(
      'initial home focus',
      () => shell.evaluate().isNotEmpty && focused(home),
    );
    final tv = ConnectScope.read(tester.element(shell))!;
    final host = tv.host;

    final qr = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is LinkQr,
    );
    // A profile build strips FocusNode.debugLabel. Inspect the actual
    // destinations under the TV toolbar in both profile and debug runs.
    final connect = find.byWidgetPredicate(
      (w) => w is IconButton && w.tooltip == 'Jellume Connect',
    );
    final toolbar = find
        .ancestor(of: connect, matching: find.byType(Glass))
        .first;
    final tabs = [
      for (final tab in AppModule.values)
        find.descendant(
          of: toolbar,
          matching: find.widgetWithText(TextButton, strings.text(tab.title)),
        ),
      connect,
    ];

    // Check both sides of every control in the platform font. Center-only
    // checks missed the clipped Connect button at 1080p / 320 dpi.
    Future<void> checkTabs(String step) async {
      final viewport = MediaQuery.of(tester.element(connect));
      expect(
        find.descendant(
          of: connect,
          matching: find.byIcon(
            host.onlineCount > 0 ? CupertinoIcons.tv_fill : CupertinoIcons.tv,
          ),
        ),
        findsOneWidget,
      );
      if (viewport.size.width >= 640 && viewport.textScaler.scale(16) <= 28) {
        for (final control in tabs) {
          for (final edge in [-.9, .9]) {
            expect(control.hitTestable(at: Alignment(edge, 0)), findsOneWidget);
          }
        }
      }
      if (!captureTabs) return;
      await tester.pump(const Duration(milliseconds: 520));
      expect(qr, findsNothing);
      expect(host.link == null, isTrue);
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(screen),
      );
      final image = await boundary.toImage(
        pixelRatio: viewport.devicePixelRatio,
      );
      try {
        final bytes = await image.toByteData(format: ImageByteFormat.png);
        final report = binding.reportData ??= <String, dynamic>{};
        report['tabs_$step'] = base64Encode(
          bytes!.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        );
      } finally {
        image.dispose();
      }
    }

    Future<_Phone> pair({bool inputOnly = false, bool second = false}) async {
      final existing = second ? 1 : 0;
      expect(host.onlineCount, existing);
      await press(select);
      await wait('TV pairing window', () {
        if (host.errorCode != null) fail('Host failed (${host.errorCode})');
        return find.byType(TvConnectPage).evaluate().isNotEmpty &&
            host.link != null &&
            qr.evaluate().isNotEmpty;
      });
      expect(tv.blocked, isTrue);
      final link = host.link!;
      final phone = _Phone(
        Uri.parse(link.origin),
        fragment: link.fragment,
        name: second ? 'Second phone' : 'Fixture phone',
      );
      phones.add(phone);
      await wait('physical approval and matching code', () {
        if (phone.closed != null) fail('Pairing failed (${phone.closed})');
        return phone.code != null &&
            buttonFocused('拒绝') &&
            find.text(phone.code!).evaluate().isNotEmpty;
      });
      expect(phone.socket.connected, isFalse);
      expect(host.onlineCount, existing);
      await press(LogicalKeyboardKey.arrowRight);
      expect(buttonFocused(inputOnly ? '仅允许本次输入' : '仅本次允许'), isTrue);
      await press(select);
      await wait('approved session and route dismissal', () {
        if (phone.closed != null) fail('Approval failed (${phone.closed})');
        return phone.socket.connected &&
            host.onlineCount == existing + 1 &&
            !tv.blocked &&
            find.byType(TvConnectPage).evaluate().isEmpty;
      });
      expect(phone.socket.record!.remembered, isFalse);
      return phone;
    }

    final config = find.byType(RemoteConfigurationPage);
    Future<RequestScope> openConfig(_Phone owner) async {
      final reply = await owner.send('config.open');
      expect(reply.isEmpty, isTrue);
      await wait(
        'independent configuration QR',
        () =>
            tv.blocked &&
            find.descendant(of: config, matching: qr).evaluate().length == 1,
      );
      final configuration = tester.widget<RemoteConfigurationPage>(config);
      final lease = configuration.session!;
      expect(lease.cancelled, isFalse);
      final addresses = await configuration.addresses();
      expect(addresses.length, 1);
      expect(addresses.single.address == host.address, isTrue);
      final endpoint = tester
          .widgetList<Text>(
            find.descendant(of: config, matching: find.byType(Text)),
          )
          .map((w) => Uri.tryParse('http://${w.data}'))
          .whereType<Uri>()
          .where((uri) => uri.hasPort && uri.host == owner.socket.address.host)
          .single;
      expect(endpoint.port == owner.socket.address.port, isFalse);
      expect(host.link == null, isTrue);
      expect(owner.socket.connected, isTrue);
      expect(
        owner.socket.record!.permissions.contains(
          ConnectPermission.configuration,
        ),
        isFalse,
      );
      await expectLater(
        owner.socket.send('navigation.key', {
          'key': 'back',
          'revision': owner.navigation['revision'],
        }),
        throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'busy')),
      );
      return lease;
    }

    Future<void> focusConnect() async {
      for (
        var i = 0;
        i < AppModule.values.length && !iconFocused('Jellume Connect');
        i++
      ) {
        await press(LogicalKeyboardKey.arrowRight);
      }
      expect(iconFocused('Jellume Connect'), isTrue);
    }

    await checkTabs('home');
    await focusConnect();
    await checkTabs('connect');
    await press(select);
    await wait(
      'TV interface selection',
      () => host.link != null || host.errorCode == 'selectNetwork',
    );
    if (host.errorCode == 'selectNetwork') {
      expect(host.listening, isFalse);
      expect(qr, findsNothing);
      await wait(
        'network selector focus',
        () =>
            focused(find.widgetWithText(FilledButton, strings.text('选择网络地址'))),
      );
      await press(select);
      await wait(
        'first available LAN',
        () => buttonFocused(host.addresses.first),
      );
      await press(select);
    }
    await wait(
      'pairing page before back',
      () => host.link != null && tv.blocked,
    );
    await tester.binding.handlePopRoute();
    await wait(
      'physical back releases unused listener',
      () => !tv.blocked && !host.listening && iconFocused('Jellume Connect'),
    );
    final phone = await pair();
    await wait(
      'Connect trigger focus restored',
      () =>
          iconFocused('Jellume Connect') &&
          (phone.navigation['actions'] as List?)?.contains('search') == true,
    );
    await expectLater(
      phone.socket.send('navigation.key', {
        'key': 'select',
        'revision': phone.navigation['revision'],
      }),
      throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'forbidden')),
    );
    expect(iconFocused('Jellume Connect'), isTrue);
    // Include the real app's navigation bridge, TV focus traversal and
    // end-of-frame acknowledgement in the loopback measurement. Keep the
    // finger-repeat interval outside the sample and check every destination.
    final samplesUs = <int>[];
    for (var lap = 0; lap < 4; lap++) {
      for (final delta in [-1, 1]) {
        for (var step = 1; step < tabs.length; step++) {
          final index = delta < 0 ? tabs.length - 1 - step : step;
          final timer = Stopwatch()..start();
          await phone.navigate(delta < 0 ? 'left' : 'right');
          samplesUs.add(timer.elapsedMicroseconds);
          await tester.pump(const Duration(milliseconds: 100));
          expect(focused(tabs[index]), isTrue, reason: 'TV destination $index');
          expect(phone.navigation['page'], 'home');
        }
      }
    }
    samplesUs.sort();
    double percentile(double q) =>
        samplesUs[(q * samplesUs.length).ceil() - 1] / 1000;
    (binding.reportData ??= <String, dynamic>{})['connect_navigation'] = {
      'platform': apple ? 'tvos' : 'android',
      'sameProcess': true,
      'samples': samplesUs.length,
      'p50Ms': percentile(.5),
      'p95Ms': percentile(.95),
      'maxMs': samplesUs.last / 1000,
    };
    final firstLease = await openConfig(phone);
    await tester.binding.handlePopRoute();
    await wait(
      'configuration back preserves controller',
      () =>
          firstLease.cancelled &&
          config.evaluate().isEmpty &&
          !tv.blocked &&
          phone.socket.connected &&
          iconFocused('Jellume Connect') &&
          (phone.navigation['actions'] as List?)?.contains('search') == true,
    );
    await phone.navigate('search');
    await wait(
      'remote search field',
      () => phone.input['fieldType'] == 'search',
    );
    expect(phone.input['isSensitive'], isFalse);
    await checkTabs('search');
    const draft = '星际🚀';
    final oldEdit = phone.edit(draft);
    final result = await phone.send('input.edit', oldEdit);
    await wait(
      'TV draft and lease',
      () =>
          phone.input['owner'] == 'mine' &&
          phone.input['revision'] == result['revision'] &&
          find.text(draft).evaluate().isNotEmpty,
    );
    await expectLater(
      phone.socket.send('input.submit', oldEdit),
      throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'stale')),
    );
    expect(
      (await _events()).any(
        (e) => object(e['params']).containsKey('SearchTerm'),
      ),
      isFalse,
    );
    await phone.send('input.submit', phone.edit('星际'));
    bool searchResult(String id) => find
        .descendant(
          of: find.byType(SearchHistoryPage),
          matching: find.byKey(ValueKey(id)),
        )
        .evaluate()
        .isNotEmpty;
    await wait('server search result', () => searchResult('movie-0'));
    expect(
      (await _events()).any((e) => object(e['params'])['SearchTerm'] == '星际'),
      isTrue,
    );

    final movie = await app.api(_server).item('movie-0', RequestScope());
    await phone.send('media.play', {
      'reference': ConnectMediaReference.create(_server, movie, null).data,
      'restart': true,
    });
    final page = find.byType(PlayerPage);
    PlaybackSession? current() => page.evaluate().isEmpty
        ? null
        : (tester.state(page) as dynamic).session as PlaybackSession?;
    await wait(
      'native media clock and playback snapshot',
      () =>
          current()?.hasValidPosition == true &&
          current()!.player.state.position.inMilliseconds > 0 &&
          phone.playback['playing'] == true &&
          phone.playback['seekable'] == true,
      seconds: 45,
    );
    final session = current()!;
    final id = phone.playback['playbackId'] as String;
    expect(session.item.id, movie.id);
    expect(phone.playback['title'], movie.name);
    Future<Json> playback(String action, [Json values = const {}]) =>
        phone.send('playback.$action', {'playbackId': id, ...values});
    await playback('setPlaying', {'playing': false});
    await wait(
      'native pause',
      () => !session.player.state.playing && phone.playback['playing'] == false,
    );
    await playback('seek', {'positionMs': 20000});
    bool nearTarget(int ms) => (ms - 20000).abs() < 2500;
    await wait(
      'seek on TV and phone',
      () =>
          nearTarget(session.player.state.position.inMilliseconds) &&
          nearTarget(phone.playback['positionMs'] as int),
    );
    await wait(
      'audio track list',
      () => objects(phone.playback['audioTracks']).isNotEmpty,
    );
    final tracks = objects(phone.playback['audioTracks']);
    final original = phone.playback['audioId'];
    final target = tracks.firstWhere(
      (t) => t['id'] != original && t['label'] != strings.text('自动'),
      orElse: () => tracks.first,
    );
    await playback('audio', {'id': target['id']});
    await wait(
      'audio selection',
      () => phone.playback['audioId'] == target['id'],
    );
    if (original != null && original != target['id']) {
      await playback('audio', {'id': original});
      await wait(
        'audio restoration',
        () => phone.playback['audioId'] == original,
      );
    }
    final next = await app.api(_server).item('movie-1', RequestScope());
    Json queue() => object(phone.state['queue']);
    await wait('current queue', () => queue()['revision'] is int);
    final previousRevision = queue()['revision'];
    await phone.send('media.enqueue', {
      'reference': ConnectMediaReference.create(_server, next, null).data,
      'next': true,
      'revision': previousRevision,
    });
    await wait(
      'queued movie',
      () => objects(queue()['items']).any((item) => item['title'] == next.name),
    );
    final queued = objects(queue()['items'])
        .singleWhere((item) => item['title'] == next.name);
    await expectLater(
      phone.socket.send('queue.remove', {
        'id': queued['id'],
        'revision': previousRevision,
      }),
      throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'conflict')),
    );
    await phone.send('queue.remove', {
      'id': queued['id'],
      'revision': queue()['revision'],
    });
    await wait(
      'queue removal',
      () => queue()['total'] == 1 && phone.playback['playbackId'] == id,
    );
    await phone.send('info.subscribe', {'enabled': true});
    await wait(
      'technical subscription',
      () => object(phone.state['technical'])['playbackId'] == id,
    );
    await playback('setPlaying', {'playing': true});
    await wait(
      'resume',
      () => session.player.state.playing && phone.playback['playing'] == true,
    );

    // Simulate loss of transport. An explicit end revokes a one-time grant.
    final record = phone.socket.record!;
    phone.socket.close();
    await wait(
      'offline and subscriptions released',
      () => host.onlineCount == 0 && !tv.technical.value,
    );
    final before = session.player.state.position;
    await wait(
      'continued playback offline',
      () =>
          session.player.state.position >
          before + const Duration(milliseconds: 500),
    );
    final resumed = _Phone(phone.socket.address, resume: record);
    phones.add(resumed);
    await wait('fresh snapshot after reconnect', () {
      if (resumed.closed != null) fail('Reconnect failed (${resumed.closed})');
      return resumed.socket.connected &&
          resumed.playback['playbackId'] == id &&
          resumed.playback['playing'] == true;
    });
    expect(resumed.code, isNull);
    expect(resumed.state.containsKey('technical'), isFalse);
    expect(identical(session, current()), isTrue);
    await resumed.send('playback.stop', {'playbackId': id});
    await wait(
      'player teardown',
      () =>
          session.closed &&
          current() == null &&
          tv.player == null &&
          !tv.localPlayback.value &&
          resumed.state['playback'] == null,
    );
    await wait(
      'server stop report',
      () async => (await _events()).any(
        (e) =>
            e['path'] == '/Sessions/Playing/Stopped' && e['itemId'] == movie.id,
      ),
    );
    final events = await _events();
    expect(events.any((e) => e['kind'] == 'media'), isTrue);
    expect(
      events
          .where(
            (e) => e['path'] == '/Sessions/Playing' && e['itemId'] == movie.id,
          )
          .length,
      1,
    );

    await wait(
      'return to shell',
      () =>
          resumed.navigation['page'] == 'search' &&
          (resumed.navigation['actions'] as List?)?.contains('search') == true,
    );
    await resumed.navigate('home');
    await wait(
      'home before second pairing',
      () => resumed.navigation['page'] == 'home' && focused(home),
    );
    await focusConnect();
    final second = await pair(second: true);
    await wait(
      'two independent controllers',
      () =>
          iconFocused('Jellume Connect') &&
          resumed.socket.connected &&
          host.onlineCount == 2 &&
          second.socket.record!.deviceId != record.deviceId,
    );

    final dual = await app.api(_server).item('connect-tracks', RequestScope());
    expect(dual.id, 'connect-tracks');
    await resumed.send('media.play', {
      'reference': ConnectMediaReference.create(_server, next, null).data,
      'restart': true,
    });
    bool shared(String key, Object value) =>
        resumed.playback[key] == value && second.playback[key] == value;
    Json activeQueue() => object(resumed.state['queue']);
    await wait(
      'second movie on both phones',
      () =>
          current()?.item.id == next.id &&
          shared('title', next.name) &&
          shared('playing', true) &&
          activeQueue()['revision'] is int,
    );
    final prior = resumed.playback['playbackId'] as String;
    await resumed.send('media.enqueue', {
      'reference': ConnectMediaReference.create(_server, dual, null).data,
      'next': true,
      'revision': activeQueue()['revision'],
    });
    await wait(
      'second controller sees updated queue',
      () =>
          objects(object(second.state['queue'])['items'])
              .any((e) => e['title'] == dual.name),
    );
    final secondQueue = object(second.state['queue']);
    await second.send('queue.play', {
      'revision': secondQueue['revision'],
      'id': objects(secondQueue['items'])
          .singleWhere((e) => e['title'] == dual.name)['id'],
    });
    await wait(
      'queue switch and synchronized IDs',
      () =>
          current()?.item.id == dual.id &&
          current()!.hasValidPosition &&
          shared('title', dual.name) &&
          shared('playing', true) &&
          resumed.playback['playbackId'] != prior &&
          shared('playbackId', tv.player!.playbackId),
      seconds: 45,
    );
    final dualSession = current()!;
    final activeId = resumed.playback['playbackId'] as String;
    await expectLater(
      resumed.socket.send('playback.setPlaying', {
        'playbackId': prior,
        'playing': false,
      }),
      throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'stale')),
    );
    expect(dualSession.player.state.playing, isTrue);

    Future<void> control(_Phone sender, String action, Json args) async {
      await sender.send('playback.$action', {'playbackId': activeId, ...args});
    }

    Future<void> setPlaying(_Phone sender, bool playing) async {
      await control(sender, 'setPlaying', {'playing': playing});
      await wait(
        'two-phone transport state ($playing)',
        () =>
            dualSession.player.state.playing == playing &&
            shared('playing', playing),
      );
    }

    await setPlaying(second, false);
    await setPlaying(resumed, true);
    await setPlaying(resumed, false);
    await setPlaying(second, true);

    // Compare the selected native track, not just a successful command.
    Json? audio(String language) =>
        objects(resumed.playback['audioTracks'])
            .where((t) => tvAudioLanguage(t['language'] as String?) == language)
            .firstOrNull;
    await wait(
      'English and Japanese AAC',
      () => audio('eng') != null && audio('jpn') != null,
    );
    String? firstNativeTrack;
    for (final language in ['eng', 'jpn']) {
      final remoteId = audio(language)!['id'] as String;
      final nativeId = dualSession.audioTracks
          .singleWhere((t) => tvAudioLanguage(t.language) == language)
          .id;
      final activeTrack = dualSession.player.state.track.audio.id;
      if (language == 'jpn') firstNativeTrack = activeTrack;
      await control(second, 'audio', {'id': remoteId});
      await wait(
        'native $language audio',
        () =>
            dualSession.audioTrackId == nativeId &&
            dualSession.player.state.track.audio.id != firstNativeTrack &&
            shared('audioId', remoteId),
      );
    }
    if (dualSession.selectedServerSubtitle != null) {
      await control(resumed, 'subtitle', {'id': 'off'});
      await wait(
        'clear automatically selected SRT',
        () =>
            dualSession.selectedServerSubtitle == null &&
            shared('subtitleId', 'off'),
      );
    }
    final subtitle = objects(resumed.playback['subtitleTracks'])
        .singleWhere((t) => t['label'] == 'Connect SRT');
    await control(resumed, 'subtitle', {'id': subtitle['id']});
    await wait(
      'external SRT installed',
      () =>
          dualSession.selectedServerSubtitle == 3 &&
          dualSession.player.state.track.subtitle.id != 'no' &&
          shared('subtitleId', subtitle['id']),
    );
    await control(second, 'subtitleDelay', {'delayMs': 750});
    await wait(
      'external subtitle offset',
      () =>
          dualSession.subtitleDelayMs == 750 && shared('subtitleDelayMs', 750),
    );
    await control(resumed, 'subtitle', {'id': 'off'});
    await wait(
      'external subtitle disabled',
      () =>
          dualSession.selectedServerSubtitle == null &&
          dualSession.player.state.track.subtitle.id == 'no' &&
          shared('subtitleId', 'off'),
    );
    expect(dualSession.transcode, isFalse);
    await control(second, 'stop', {});
    await wait(
      'both phones release switched player',
      () =>
          dualSession.closed &&
          current() == null &&
          tv.player == null &&
          resumed.state['playback'] == null &&
          second.state['playback'] == null &&
          second.navigation['page'] == 'home',
    );
    final requests = await _events();
    expect(requests.any((e) => e['kind'] == 'connectSubtitle'), isTrue);
    final streams = requests.where((e) => e['kind'] == 'media');
    expect(streams.every((e) => e['direct'] == true), isTrue);
    final plans = requests.where((e) => e['original'] != null);
    expect(plans.every((e) => e['original'] == true), isTrue);
    for (final item in [movie, next, dual]) {
      expect(streams.any((e) => e['itemId'] == item.id), isTrue);
      expect(
        plans.any((e) => e['path'] == '/Items/${item.id}/PlaybackInfo'),
        isTrue,
      );
    }

    final secondLease = await openConfig(second);
    final secondRecord = second.socket.record!;
    second.socket.close();
    await wait(
      'configuration closes on owner loss',
      () =>
          secondLease.cancelled &&
          !tv.blocked &&
          config.evaluate().isEmpty &&
          qr.evaluate().isEmpty &&
          host.onlineCount == 1 &&
          resumed.socket.connected,
    );
    await host.revoke(secondRecord.deviceId);
    final revoked = _Phone(
      second.socket.address,
      resume: secondRecord,
      name: 'Second phone',
    );
    phones.add(revoked);
    await wait('revoked device rejected', () => revoked.closed != null);
    expect(revoked.closed, 'unauthorized');
    expect(revoked.socket.connected, isFalse);
    expect(host.devices.single.id == record.deviceId, isTrue);
    await wait(
      'surviving controller recovers navigation',
      () =>
          (resumed.navigation['actions'] as List?)?.contains('search') == true,
    );
    await resumed.navigate('search');
    await wait(
      'return to search target',
      () => resumed.input['fieldType'] == 'search',
    );
    final physicalLease = await openConfig(resumed);
    await wait('local takeover', () => buttonFocused('用这部手机扫码'));
    final oldQr = tester
        .widget<CustomPaint>(find.descendant(of: config, matching: qr))
        .painter;
    await press(select);
    await wait(
      'TV reissues a separate setup QR',
      () =>
          buttonFocused('刷新二维码') &&
          find.descendant(of: config, matching: qr).evaluate().length == 1 &&
          tester
                  .widget<CustomPaint>(
                    find.descendant(of: config, matching: qr),
                  )
                  .painter !=
              oldQr,
    );
    await resumed.socket.disconnect();
    await wait(
      'explicit disconnect revokes grant',
      () => host.devices.isEmpty && !host.listening,
    );
    expect(physicalLease.cancelled, isFalse);
    expect(tv.blocked, isTrue);
    expect(find.descendant(of: config, matching: qr), findsOneWidget);
    await tester.binding.handlePopRoute();
    await wait(
      'local setup ends with its route',
      () => physicalLease.cancelled && !tv.blocked && config.evaluate().isEmpty,
    );
    final scanInput = strings.text('扫码输入');
    for (var i = 0; i < 2 && !iconFocused(scanInput); i++) {
      await press(LogicalKeyboardKey.arrowRight);
    }
    expect(iconFocused(scanInput), isTrue);
    final textOnly = await pair(inputOnly: true);
    await wait(
      'search focus after input QR',
      () =>
          textOnly.input['fieldType'] == 'search' &&
          focused(find.byType(TvKeyboardTarget)),
    );
    expect(textOnly.socket.record!.permissions, {ConnectPermission.textInput});
    expect(textOnly.state.containsKey('navigation'), isFalse);
    await expectLater(
      textOnly.socket.send('navigation.key', {'key': 'home', 'revision': 0}),
      throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', 'forbidden')),
    );
    await textOnly.send('input.submit', textOnly.edit('群星'));
    await wait(
      'one-shot search result and listener cleanup',
      () =>
          searchResult('series-1') &&
          textOnly.closed != null &&
          host.devices.isEmpty &&
          !host.listening &&
          !host.enabled,
    );
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 9)));
}
