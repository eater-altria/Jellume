import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:jellume/ui/connect/television.dart';
import 'package:jellume/ui/link_qr.dart';
import 'package:jellume/ui/search_history.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _playOnTv = bool.fromEnvironment('CAMERA_PLAY_ON_TV');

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

// Repaint the displayed painter at an integral module pitch with white margins.
Future<String> _frame(LinkQr qr) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
  final modules = qr.image.moduleCount + 8;
  // Emulator imagefile crops the input for a portrait back-facing camera.
  // Keep the quiet zone within its visible region on the API 36 phone AVD.
  final side = (306 ~/ modules * modules).toDouble();
  canvas.translate(362 - side / 2, (720 - side) / 2);
  qr.paint(canvas, Size.square(side));
  final picture = recorder.endRecording();
  final image = await picture.toImage(1280, 720);
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return base64Encode(bytes!.buffer.asUint8List());
  } finally {
    image.dispose();
    picture.dispose();
  }
}

// On the dedicated Android TV AVD, adb forward reaches only the guest
// loopback. Copy the bytes unchanged to this process's actual LAN listener.
// There is no request parameter for the target address or port.
Future<Future<void> Function()> _tvRelay(
  ConnectTelevision host,
  Uri link,
) async {
  final address = InternetAddress(link.host);
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
  );
  if (!Platform.isAndroid ||
      !RegExp(r'^10\.0\.2\.\d+$').hasMatch(address.address) ||
      !interfaces.any(
        (network) =>
            RegExp(r'^(eth|wlan)\d+$').hasMatch(network.name) &&
            network.addresses.any((a) => a.address == address.address),
      ) ||
      host.address != address.address ||
      !host.listening ||
      host.link != link) {
    fail('Unexpected Android TV test interface');
  }
  final relay = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    link.port,
    backlog: 8,
  );
  final sockets = <Socket>{};
  var active = true;
  Future<void> close() async {
    if (!active) return;
    active = false;
    for (final socket in sockets.toList()) {
      socket.destroy();
    }
    await relay.close();
  }

  bool current() => active && host.listening && host.address == address.address;
  Future<void> bridge(Socket client) async {
    if (!current() ||
        !client.remoteAddress.isLoopback ||
        sockets.length >= 24) {
      client.destroy();
      return;
    }
    sockets.add(client);
    Socket? upstream;
    try {
      upstream = await Socket.connect(
        address,
        link.port,
        timeout: const Duration(seconds: 4),
      );
      if (!current()) return;
      sockets.add(upstream);
      await Future.wait([
        client.cast<List<int>>().pipe(upstream),
        upstream.cast<List<int>>().pipe(client),
      ], eagerError: true).timeout(const Duration(minutes: 3));
    } catch (_) {
      // Browser teardown can race either side of a keep-alive connection.
    } finally {
      sockets.remove(client);
      sockets.remove(upstream);
      client.destroy();
      upstream?.destroy();
    }
  }

  relay.listen(
    (client) => unawaited(bridge(client)),
    onError: (Object _) => unawaited(close()),
  );
  return close;
}

Future<void> _verifyTarget(String expected, bool browser) async {
  if (Platform.isAndroid) {
    if (!browser ||
        expected != 'Jellume_Connect_TV' ||
        !await TvMode.detectAndroidTv()) {
      fail('Run on the dedicated Android TV emulator');
    }
    final process = await File('/proc/self/cmdline').readAsBytes();
    if (utf8.decode(process.takeWhile((byte) => byte != 0).toList()) !=
        'app.altriayu.jellume.performance') {
      fail('Android TV requires the isolated performance build');
    }
    return;
  }
  if (!isAppleTv) fail('Camera host requires a TV simulator');
  final simulator = Platform.environment['SIMULATOR_UDID'];
  if (!RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(expected)) {
    fail('Missing simulator identifier');
  }
  // Some flutter-tvos builds remove the simulator environment variables.
  // Its app container still lives under the exact device selected by simctl.
  final marker = '/coresimulator/devices/${expected.toLowerCase()}/data/';
  if (simulator != null
      ? simulator.toLowerCase() != expected.toLowerCase()
      : !Directory.systemTemp.path.toLowerCase().contains(marker) &&
            !Platform.resolvedExecutable.toLowerCase().contains(marker)) {
    fail('Run on the dedicated tvOS simulator');
  }
}

// The driver selects a film using accessibility controls on a separate phone.
// This side observes the real player, without issuing playback commands.
Future<void> _verifyPlayback(
  WidgetTester tester,
  ConnectBus tv,
  Socket ipc,
  Future<void> Function(String, bool Function(), int) wait,
  Future<String> Function(String, int) reply,
) async {
  const movie = 'movie-0';
  const cut = 'source-$movie';
  const details = '/Users/fixture-user/Items/$movie';
  const negotiation = '/Items/$movie/PlaybackInfo';
  final player = find.byType(PlayerPage);
  PlaybackSession? current() => player.evaluate().length == 1
      ? (tester.state(player) as dynamic).session as PlaybackSession?
      : null;
  Json playback() => object(tv.state['playback']);
  await wait('film selected on phone', () {
    final session = current();
    return session != null &&
        session.connectStarted &&
        session.hasValidPosition &&
        session.player.state.position.inMilliseconds > 350 &&
        playback()['playing'] == true;
  }, 90);
  final session = current()!;
  final owner = tv.player!;
  final instance = owner.playbackId;
  bool sameSession() =>
      identical(session, current()) &&
      identical(tv.player, owner) &&
      owner.playbackId == instance &&
      session.error == null &&
      !session.closed;
  expect(session.appleTvPlayer, isNotNull);
  expect(session.connectLaunch && session.restart, isTrue);
  expect(session.server.id == _server.id, isTrue);
  expect(session.item.id, movie);
  expect(session.source?['Id'], cut);
  expect(session.bitrate, isNull);
  expect(session.transcode, isFalse);
  expect(session.reportBody()['PlayMethod'], 'DirectPlay');
  expect(playback()['playbackId'] == instance, isTrue);
  expect(playback()['title'], '星际漫游');
  expect(tv.host.onlineCount, 1);
  ipc.writeln('playing');
  await ipc.flush();

  // The first pause comes from the named Android MediaSession, the second
  // from the on-screen transport. Both resumes use the visible Play button.
  for (var attempt = 0; attempt < 2; attempt++) {
    await wait(
      'phone pauses TV',
      () =>
          sameSession() &&
          !session.player.state.playing &&
          !session.player.state.completed &&
          playback()['playing'] == false,
      50,
    );
    final paused = session.player.state.position;
    await tester.pump(const Duration(milliseconds: 700));
    expect(
      (session.player.state.position - paused).abs().inMilliseconds,
      lessThan(350),
    );
    expect(session.player.state.playing, isFalse);
    expect(tv.host.onlineCount, 1);
    ipc.writeln('paused');
    await ipc.flush();
    await wait(
      'phone resumes TV',
      () =>
          sameSession() &&
          session.connectStarted &&
          session.player.state.position >
              paused + const Duration(milliseconds: 600) &&
          playback()['playing'] == true,
      35,
    );
    ipc.writeln('resumed');
    await ipc.flush();
  }
  if (await reply('isolated controller exit', 25) != 'stopped') {
    fail('Phone process exit was not confirmed');
  }
  await wait('controller socket closed', () => tv.host.onlineCount == 0, 35);
  // The controller snapshot may be dropped when the last observer leaves.
  // The native presentation clock remains authoritative.
  final disconnected = session.player.state.position;
  await wait(
    'TV continues without the controller',
    () =>
        sameSession() &&
        session.connectStarted &&
        session.player.state.position >
            disconnected + const Duration(seconds: 2),
    12,
  );
  expect(tv.host.onlineCount, 0);
  expect(session.transcode, isFalse);
  expect(session.source?['Id'], cut);
  expect(session.reportBody()['PlayMethod'], 'DirectPlay');
  final events = objects(await _fixture('events'));
  bool fetched(String raw) => events.any(
    (e) => e['kind'] == 'api' && e['rawPath'] == raw && e['auth'] == true,
  );
  expect(fetched('/proxy/en$details'), isTrue, reason: 'phone library details');
  expect(
    fetched('/proxy$details'),
    isTrue,
    reason: 'independent TV item lookup',
  );
  final plans = events.where(
    (e) =>
        e['kind'] == 'api' && (e['path'] as String).endsWith('/PlaybackInfo'),
  );
  expect(plans.isNotEmpty, isTrue);
  expect(
    plans.every(
      (e) =>
          e['rawPath'] == '/proxy$negotiation' &&
          e['auth'] == true &&
          e['original'] == true,
    ),
    isTrue,
  );
  final reads = events.where((e) => e['kind'] == 'media');
  expect(reads.isNotEmpty, isTrue);
  expect(
    reads.every((e) => e['itemId'] == movie && e['direct'] == true),
    isTrue,
  );
  expect(
    events.any(
      (e) => e['rawPath'] == '/proxy/Sessions/Playing' && e['itemId'] == movie,
    ),
    isTrue,
  );
  expect(
    events.any(
      (e) => e['rawPath']?.toString().startsWith('/proxy/en/Sessions/') == true,
    ),
    isFalse,
  );
  expect(tester.takeException(), isNull);
  await owner.close();
  await wait(
    'TV player cleanup',
    () => current() == null && tv.player == null,
    15,
  );
  await tv.host.disable();
  expect(tv.host.listening, isFalse);
  ipc.writeln('independent');
  await ipc.flush();
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  if (isAppleTv) {
    setUpAll(() => binding.platformDispatcher.semanticsEnabledTestValue = true);
    tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  }
  testWidgets('External Connect controller on a TV simulator', (tester) async {
    const port = int.fromEnvironment('CAMERA_PORT');
    const browser = bool.fromEnvironment('CAMERA_BROWSER');
    const searchOnly = bool.fromEnvironment('CAMERA_SEARCH_ONLY');
    if (port <= 0 ||
        searchOnly && !browser ||
        _playOnTv && (browser || searchOnly || !isAppleTv)) {
      fail('Run via tool/connect_camera_check.py');
    }
    const expected = String.fromEnvironment('CAMERA_SIM');
    await _verifyTarget(expected, browser);
    final apple = isAppleTv;
    if (apple) {
      await Glass.initialize();
    } else {
      MediaKit.ensureInitialized();
    }
    await _fixture('reset');
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance())
      ..servers = [_server]
      ..activeId = _server.id
      ..settings['language'] = 'zh-Hans';
    final focus = FocusManager.instance;
    final strategy = focus.highlightStrategy;
    focus.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      focus.highlightStrategy = strategy;
      app.dispose();
    });

    Future<void> wait(
      String step,
      bool Function() ready, [
      int seconds = 25,
    ]) async {
      final watch = Stopwatch()..start();
      while (watch.elapsed < Duration(seconds: seconds)) {
        await tester.pump(const Duration(milliseconds: 100));
        if (ready()) return;
      }
      fail('Timeout at $step');
    }

    final select = apple ? LogicalKeyboardKey.enter : LogicalKeyboardKey.select;
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key, platform: apple ? 'ios' : 'android');
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    bool focused(Finder target) => find
        .ancestor(
          of: find.byElementPredicate(
            (e) => identical(e, focus.primaryFocus?.context),
          ),
          matching: target,
        )
        .evaluate()
        .isNotEmpty;
    final trigger = find.byWidgetPredicate(
      (w) =>
          w is IconButton &&
          w.tooltip == (searchOnly ? '扫码输入' : 'Jellume Connect'),
    );
    await tester.pumpWidget(
      JellumeApp(app: app, television: !apple, appleTv: apple),
    );
    await wait('home', () => focused(find.widgetWithText(TextButton, '首页')));
    final tv = ConnectScope.read(tester.element(find.byType(MobileShell)))!;
    if (_playOnTv) await tv.host.setName('Fixture TV');
    final page = find.byType(SearchHistoryPage);
    final target = searchOnly ? find.widgetWithText(TextButton, '搜索') : trigger;
    for (var i = 0; i < AppModule.values.length && !focused(target); i++) {
      await press(LogicalKeyboardKey.arrowRight);
    }
    expect(focused(target), isTrue);
    if (searchOnly) {
      await press(select);
      await wait('TV search tab', () => trigger.evaluate().isNotEmpty);
      if (!focused(find.byType(TvKeyboardTarget)) && !focused(trigger)) {
        await press(LogicalKeyboardKey.arrowDown);
      }
      for (var i = 0; i < 2 && !focused(trigger); i++) {
        await press(LogicalKeyboardKey.arrowRight);
      }
    }
    expect(focused(trigger), isTrue);
    final ipc = await Socket.connect(InternetAddress.loopbackIPv4, port);
    addTearDown(ipc.destroy);
    Future<void> Function()? releaseRelay;
    var closed = false;
    void finish() {
      closed = true;
      unawaited(releaseRelay?.call());
    }

    final replies = <String>[];
    ipc
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(replies.add, onDone: finish, onError: (Object _) => finish());
    Future<String> reply(String stage, [int timeout = 25]) async {
      await wait(stage, () => replies.isNotEmpty || closed, timeout);
      if (replies.isEmpty) fail('Controller closed during $stage');
      return replies.removeAt(0);
    }

    await press(select);
    final qr = find.descendant(
      of: find.byType(TvConnectPage),
      matching: find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is LinkQr,
      ),
    );
    final host = tv.host;
    await wait(
      'TV interface',
      () => host.link != null || host.errorCode == 'selectNetwork',
    );
    if (host.errorCode == 'selectNetwork') {
      expect(host.listening, isFalse);
      await host.enable(address: host.addresses.first);
    }
    await wait(
      'QR',
      () => tv.blocked && host.link != null && qr.evaluate().length == 1,
    );
    final link = host.link!;
    final painter = tester.widget<CustomPaint>(qr).painter! as LinkQr;
    if (!apple) {
      if (closed) fail('Test bridge closed');
      final stop = releaseRelay = await _tvRelay(host, link);
      addTearDown(stop);
      ipc.writeln('avd ${link.host} ${link.port}');
      if (await reply('guest bridge') != 'ready') fail('Missing bridge');
    }
    ipc.writeln(browser ? link.toString() : await _frame(painter));
    final code = await reply('controller code', 165);
    if (!RegExp(r'^[0-9]{6}$').hasMatch(code)) fail('Missing code');
    await wait(
      'matching TV code',
      () =>
          focused(find.byKey(const ValueKey('拒绝'))) &&
          find.text(code).evaluate().isNotEmpty,
    );
    expect(host.onlineCount, 0);
    await press(LogicalKeyboardKey.arrowRight);
    const approval = searchOnly ? '仅允许本次输入' : '仅本次允许';
    expect(focused(find.byKey(const ValueKey(approval))), isTrue);
    await press(select);
    await wait(
      'focus restoration',
      () =>
          host.onlineCount == 1 &&
          !tv.blocked &&
          find.byType(TvConnectPage).evaluate().isEmpty &&
          (searchOnly
              ? focused(find.byType(TvKeyboardTarget)) &&
                    object(tv.state['input'])['fieldType'] == 'search'
              : focused(trigger)),
    );
    final controller = host.devices.single;
    expect(controller.remembered, isFalse);
    expect(controller.inputOnly, searchOnly);
    expect(controller.type, browser ? 'browser' : 'android');
    if (searchOnly) {
      expect(controller.permissions, {ConnectPermission.textInput});
    } else {
      expect(controller.permissions, contains(ConnectPermission.navigation));
    }
    ipc.writeln('approved');

    final term = browser ? '星际' : '02';
    final result = browser ? 'movie-0' : 'movie-1';
    Future<List<Object?>> searches() async => [
      for (final event in (await _fixture('events') as List).cast<Json>())
        if (object(event['params']).containsKey('SearchTerm'))
          object(event['params'])['SearchTerm'],
    ];
    if (searchOnly) {
      if (await reply('composition') != 'composing') fail('Missing input');
      await tester.pump(const Duration(milliseconds: 650));
      final input = object(tv.state['input']);
      expect(input['currentText'], isEmpty);
      expect(input['revision'], 0);
      expect(input['owner'], isNull);
      expect(
        find.descendant(of: page, matching: find.text('xingji')),
        findsNothing,
      );
      expect(await searches(), isEmpty);
      ipc.writeln('commit');
    }
    await wait(
      'remote draft',
      () => find
          .descendant(of: page, matching: find.text(term))
          .evaluate()
          .isNotEmpty,
      50,
    );
    expect(object(tv.state['input'])['currentText'], term);
    await tester.pump(const Duration(milliseconds: 650));
    expect((await searches()).isEmpty, isTrue);
    ipc.writeln('submit');
    await wait(
      'matched result',
      () => find
          .descendant(of: page, matching: find.byKey(ValueKey(result)))
          .evaluate()
          .isNotEmpty,
    );
    final queries = await searches();
    expect(queries, isNotEmpty);
    expect(queries, everyElement(term));
    if (searchOnly) {
      await wait(
        'one-time grant and listener cleanup',
        () =>
            host.onlineCount == 0 &&
            host.devices.isEmpty &&
            host.link == null &&
            !host.listening &&
            !host.enabled &&
            tv.state['input'] == null,
      );
    }
    expect(tester.takeException(), isNull);
    ipc.writeln('passed');
    await ipc.flush();
    if (searchOnly && await reply('browser closure') != 'released') {
      fail('Controller did not observe one-shot release');
    }
    if (_playOnTv) {
      await _verifyPlayback(tester, tv, ipc, wait, reply);
      expect(tester.takeException(), isNull);
    }
  }, timeout: const Timeout(Duration(minutes: _playOnTv ? 8 : 5)));
}
