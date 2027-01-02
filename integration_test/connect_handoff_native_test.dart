import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/connect/service.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/connect/media.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:jellume/ui/theme.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/connect_fixture.dart'
    show ConnectVault, FixturePlatform, failsWith;

// Run against tool/fixture_server.cjs on an isolated simulator/emulator.
// On Android reverse tcp:5277 first. Both roles use the installed platform's
// actual decoder. No scanner, discovery, platform keychain or LAN listener.
const _movie = 'movie-1';
const _cut = 'source-$_movie';
const _playing = '/Sessions/Playing';
const _stopped = '$_playing/Stopped';
const _progress = '$_playing/Progress';
const _negotiation = '/Items/$_movie/PlaybackInfo';

Server _server(String role) => Server(
  id: 'handoff-$role',
  remoteServerId: 'synthetic-server',
  address: 'http://127.0.0.1:5277/proxy',
  protocol: 'jellyfin',
  userId: 'fixture-user',
  userName: 'fixture',
  token: 'synthetic-$role',
  deviceId: 'device-$role',
  name: role,
);

Future<Object?> _fixture(String action) async {
  final http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 4)
    ..findProxy = (_) => 'DIRECT';
  try {
    final request = await http.getUrl(
      Uri.http('127.0.0.1:5277', '/fixture/$action'),
    );
    request.followRedirects = false;
    final response = await request.close().timeout(const Duration(seconds: 6));
    expect(response.statusCode, 200);
    return jsonDecode(await utf8.decoder.bind(response).join());
  } finally {
    http.close(force: true);
  }
}

Future<void> _until(
  String step,
  bool Function() ready, {
  int seconds = 12,
}) async {
  final elapsed = Stopwatch()..start();
  while (!ready()) {
    if (elapsed.elapsed.inSeconds >= seconds) fail('Timeout waiting for $step');
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
}

// Hold a real PlaybackInfo response before the decoder can consume it.
// The negative case injects a receiver-side failure at that exact boundary.
class _Gate {
  _Gate(this.reject);
  final bool reject;
  bool waiting = false;
  final _release = Completer<void>();
  void release() {
    if (!_release.isCompleted) _release.complete();
  }

  Future<void> wait(RequestScope? scope) async {
    waiting = true;
    await Future.any([_release.future, if (scope != null) scope.whenCancelled])
        .timeout(const Duration(seconds: 15));
    scope?.check();
    if (reject) throw const ApiException(503);
  }
}

// The fixture assigns the same PlaySessionId to both devices for a given
// item. Count reports at each sender as well as checking server receipts.
class _ObservedApi extends MediaApi {
  _ObservedApi(super.server);
  _Gate? gate;
  int negotiations = 0;
  bool original = true;
  final reports = <({String path, int? ticks})>[];
  int count(String path) => reports.where((e) => e.path == path).length;

  @override
  Future<Object?> post(
    String path, {
    Object? body,
    Json params = const {},
    RequestScope? scope,
  }) async {
    final fields = object(body);
    if (path.startsWith(_playing)) {
      reports.add((path: path, ticks: fields['PositionTicks'] as int?));
    }
    final response = await super.post(
      path,
      body: body,
      params: params,
      scope: scope,
    );
    if (path == _negotiation) {
      negotiations++;
      final profiles = object(fields['DeviceProfile'])['TranscodingProfiles'];
      original =
          original &&
          fields['MediaSourceId'] == _cut &&
          fields['EnableDirectPlay'] == true &&
          fields['EnableDirectStream'] == false &&
          fields['EnableTranscoding'] == false &&
          profiles is List &&
          profiles.isEmpty;
      final barrier = gate;
      if (barrier != null) await barrier.wait(scope);
    }
    return response;
  }
}

class _App extends AppState {
  _App(super.preferences, Server server)
    : media = _ObservedApi(server),
      super(secure: ConnectVault()) {
    servers = [server];
    activeId = server.id;
    settings.addAll({
      'language': 'zh-Hans',
      'autoFullscreenOnPlay': false,
      'danmakuEnabled': false,
      'rememberAudioTrack': false,
      'rememberSubtitle': false,
      'preferredSubtitleLanguage': 'off',
      'externalSubtitleRule': 'none',
    });
  }
  final _ObservedApi media;

  @override
  MediaApi api(Server server) {
    if (!identical(server, media.server)) {
      throw StateError('Foreign connection');
    }
    return media;
  }

  @override
  void dispose() {
    media.gate?.release();
    media.close();
    super.dispose();
  }
}

class _Endpoint {
  _Endpoint(this.tester, this.tv);
  final WidgetTester tester;
  final bool tv;
  final nav = GlobalKey<NavigatorState>();
  final home = GlobalKey();
  late final _App app;
  late final ConnectService bus;
  int approvals = 0;
  _ObservedApi get api => app.media;
  Server get server => api.server;
  Finder get page => find.byWidgetPredicate(
    (w) => w is PlayerPage && identical(w.server, server),
  );
  PlaybackSession? get session => page.evaluate().isEmpty
      ? null
      : (tester.state(page) as dynamic).session as PlaybackSession?;
  Json get snapshot => object(bus.client.state['playback']);

  Future<void> start() async {
    SharedPreferences.setMockInitialValues({});
    app = _App(
      await SharedPreferences.getInstance(),
      _server(tv ? 'tv' : 'phone'),
    );
    addTearDown(app.dispose);
    bus = ConnectService(
      app,
      television: tv,
      appleTv: tv && isAppleTv,
      platform: FixturePlatform(),
      interfaces: () async => [InternetAddress.loopbackIPv4],
      loopback: true,
      approve: (request) async {
        if (!tv || bus.host.address != '127.0.0.1' || request.inputOnly) {
          return ConnectDecision.deny;
        }
        approvals++;
        return ConnectDecision.once;
      },
    );
    addTearDown(bus.dispose);
    await bus.start();
  }

  Widget root() {
    final theme = createAppTheme(Colors.white, Brightness.light);
    return AppScope(
      state: app,
      child: TvMode(
        enabled: tv,
        appleTv: isAppleTv,
        lightweightRendering: true,
        reduceMotion: true,
        child: ConnectScope(
          bus: bus,
          child: MaterialApp(
            theme: tv ? tvTheme(theme, lightweightRendering: true) : theme,
            navigatorKey: nav,
            home: Scaffold(key: home),
          ),
        ),
      ),
    );
  }

  Future<PlaybackSession> running() async {
    await _until('native video output', () {
      final s = session;
      if (s == null) return false;
      if (s.error != null) {
        fail('Native playback failed (${s.error.runtimeType})');
      }
      final state = s.player.state;
      return s.connectStarted &&
          s.hasValidPosition &&
          (state.width ?? state.videoParams.dw) == 1280 &&
          (state.height ?? state.videoParams.dh) == 720;
    }, seconds: 45);
    final s = session!;
    expect(s.item.id, _movie);
    expect(s.source?['Id'], _cut);
    expect(s.bitrate, isNull);
    expect(s.transcode, isFalse);
    expect(s.reportBody()['PlayMethod'], 'DirectPlay');
    expect(bus.player!.server.id, server.id);
    return s;
  }

  Future<void> exited() => _until(
    'player route teardown',
    () =>
        session == null &&
        bus.player == null &&
        !bus.localPlayback.value &&
        !nav.currentState!.canPop(),
  );
}

Future<void> _advance(PlaybackSession session, int milliseconds) async {
  final target =
      session.player.state.position + Duration(milliseconds: milliseconds);
  await _until(
    'native clock advance',
    () => session.connectStarted && session.player.state.position > target,
  );
}

Future<void> _transfer(
  _Endpoint sender,
  _Endpoint receiver, {
  required bool reject,
}) async {
  final phone = sender.tv ? receiver : sender;
  final source = await sender.running();
  final original = sender.bus.player!.playbackId;
  final before = source.player.state.position;
  final sourceStops = sender.api.count(_stopped);
  final targetReports = receiver.api.reports.length;
  final targetStarts = receiver.api.count(_playing);
  final gate = receiver.api.gate = _Gate(reject);
  var moved = false, paused = false, earlyPause = false;
  Duration? pauseSkew;
  PlaybackSession? target;
  void observe() {
    if (target?.connectStarted == true) moved = true;
  }

  final changes = source.player.stream.playing.listen((playing) {
    if (playing) return;
    observe();
    paused = true;
    if (!moved) earlyPause = true;
    if (target != null) {
      pauseSkew = (source.player.state.position - target.player.state.position)
          .abs();
    }
  });

  try {
    final operation = sender.tv
        ? handoffFromTv(phone.home.currentContext!)
        : handoffToTv(sender.tester.element(sender.page));
    var done = false;
    final completed = operation.whenComplete(() => done = true);
    await _until('receiver negotiation', () => gate.waiting || done);
    expect(gate.waiting, isTrue);
    expect(done, isFalse);
    target = receiver.session!;
    target.addListener(observe);
    target.progress.addListener(observe);
    final launch = receiver.tester.widget<PlayerPage>(receiver.page);
    expect(launch.connectLaunch, isTrue);
    expect(launch.sourceId, _cut);
    expect(
      (launch.connectPosition! - before).abs().inMilliseconds,
      lessThan(3000),
    );
    // Exercise real clock drift while the receiving decoder is still gated.
    // A normal handoff or a failed negotiation must never force a seek here.
    await _advance(source, reject ? 500 : 6200);
    expect(source.player.state.playing, isTrue);
    expect(target.seekRevision, 0);
    expect(sender.api.count(_stopped), sourceStops);
    expect(receiver.api.reports, hasLength(targetReports));
    expect(target.ready, isFalse);
    expect(done, isFalse);
    gate.release();
    await completed.timeout(const Duration(seconds: 55));
    expect(earlyPause, isFalse);
    expect(sender.bus.player!.playbackId, original);
    if (reject) {
      await receiver.exited();
      await _until(
        'handoff failure notice',
        () =>
            find.text(connectErrorMessage('unavailable')).evaluate().isNotEmpty,
      );
      expect(target.closed, isTrue);
      expect(moved, isFalse);
      expect(receiver.api.reports, hasLength(targetReports));
      expect(sender.api.count(_stopped), sourceStops);
      await _advance(source, 350);
      expect(paused, isFalse);
      if (sender.tv) {
        expect(phone.snapshot['playbackId'], original);
        expect(phone.snapshot['playing'], isTrue);
      } else {
        expect(phone.snapshot, isEmpty);
      }
      expect(phone.bus.client.connected, isTrue);
      return;
    }
    expect(moved, isTrue);
    final incoming = await receiver.running();
    expect(identical(incoming, target), isTrue);
    final tv = sender.tv ? sender : receiver;
    await _until(
      'receiver clock and source pause feedback',
      () =>
          paused &&
          !source.player.state.playing &&
          phone.snapshot['playbackId'] == tv.bus.player!.playbackId &&
          phone.snapshot['playing'] == !sender.tv &&
          phone.snapshot['title'] == source.item.name &&
          (phone.snapshot['positionMs'] as int? ?? 0) > 0,
    );
    expect(earlyPause, isFalse);
    expect(incoming.seekRevision, 1);
    expect(pauseSkew, isNotNull);
    expect(pauseSkew!, lessThanOrEqualTo(connectHandoffTolerance));
    expect(sender.api.count(_stopped), sourceStops + 1);
    expect(sender.api.reports.last.path, _stopped);
    expect(sender.api.reports.last.ticks, isNull);
    expect(receiver.api.count(_playing), targetStarts + 1);
    final stopped = sender.api.reports.length;
    final previous = receiver.api.count(_progress);
    source.reportProgress();
    incoming.reportProgress();
    await _until(
      'only receiving device reports progress',
      () => receiver.api.count(_progress) > previous,
    );
    await _advance(incoming, 500);
    expect(sender.api.reports, hasLength(stopped));
    expect(
      sender.app.preferences.getKeys().any(
        (k) => k.startsWith('pendingPlayback.'),
      ),
      isFalse,
    );
    await sender.bus.player!.close();
    await sender.exited();
    await _advance(incoming, 500);
    expect(sender.api.reports, hasLength(stopped));
    expect(incoming.closed, isFalse);
  } finally {
    gate.release();
    receiver.api.gate = null;
    target?.removeListener(observe);
    target?.progress.removeListener(observe);
    await changes.cancel();
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  if (isAppleTv) {
    setUpAll(() => binding.platformDispatcher.semanticsEnabledTestValue = true);
    tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  }
  testWidgets(
    'Connect native handoff preserves one progress owner in both directions',
    (tester) async {
      if (isAppleTv) {
        await Glass.initialize();
      } else {
        MediaKit.ensureInitialized();
      }
      await _fixture('reset');
      final phone = _Endpoint(tester, false), tv = _Endpoint(tester, true);
      await phone.start();
      await tv.start();
      expect(identical(phone.app.preferences, tv.app.preferences), isFalse);
      expect(phone.server.id, isNot(tv.server.id));
      final media = ConnectMediaBridge(tv.bus, () => tv.nav.currentState);
      addTearDown(() async {
        media.dispose();
        for (final endpoint in [phone, tv]) {
          endpoint.api.gate?.release();
          await endpoint.session?.stop();
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
      // Siblings keep rootNavigator lookups, scopes and route lifetimes separate.
      await tester.pumpWidget(
        Stack(
          textDirection: TextDirection.ltr,
          fit: StackFit.expand,
          children: [phone.root(), tv.root()],
        ),
      );
      await tv.bus.host.enable();
      await tv.bus.host.showPairing();
      final link = tv.bus.host.link!;
      expect(link.host, '127.0.0.1');
      await phone.bus.client.pair(link.toString());
      tv.bus.host.hidePairing();
      expect(phone.bus.client.connected, isTrue);
      expect(tv.bus.host.onlineCount, 1);
      expect(phone.bus.client.permissions, unorderedEquals(connectPermissions));
      final item = await phone.api.item(_movie, RequestScope());
      unawaited(
        phone.nav.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => PlayerPage(
              server: phone.server,
              item: item,
              sourceId: _cut,
              restart: true,
            ),
          ),
        ),
      );
      final first = await phone.running();
      await first.seek(const Duration(seconds: 10));
      await _until(
        'initial phone seek',
        () => first.player.state.position.inSeconds >= 9,
      );
      for (final endpoint in [phone, tv]) {
        endpoint.app.settings.addAll({
          defaultWifiBitrateSetting: 2000000,
          defaultCellularBitrateSetting: 2000000,
        });
      }
      await _transfer(phone, tv, reject: true);
      await _transfer(phone, tv, reject: false);
      final current = await tv.running();
      final tvBackend = current.connectDecoder;
      final guarded = {
        'playbackId': tv.bus.player!.playbackId,
        'expectedPositionMs': current.player.state.position.inMilliseconds,
      };
      await expectLater(
        phone.bus.client.send('playback.seek', {
          ...guarded,
          'positionMs': 24000,
        }),
        failsWith('invalid'),
      );
      await expectLater(
        phone.bus.client.send('playback.seek', {
          ...guarded,
          'expectedSeekRevision': 0,
          'positionMs': 24000,
        }),
        failsWith('conflict'),
      );
      await expectLater(
        phone.bus.client.send('playback.handoff', {
          ...guarded,
          'expectedSeekRevision': 0,
        }),
        failsWith('conflict'),
      );
      expect(current.seekRevision, 1);
      expect(current.player.state.playing, isTrue);
      await phone.bus.client.send('playback.seek', {
        'playbackId': tv.bus.player!.playbackId,
        'positionMs': 24000,
      });
      await _until(
        'TV seek and controller calibration',
        () =>
            current.player.state.position.inSeconds >= 23 &&
            (phone.snapshot['positionMs'] as int? ?? 0) >= 23000,
      );
      await _transfer(tv, phone, reject: true);
      await _transfer(tv, phone, reject: false);
      await _until('retired TV snapshot', () => phone.snapshot.isEmpty);
      final last = await phone.running();
      final phoneBackend = last.connectDecoder;
      expect(identical(first, last), isFalse);
      expect(tv.approvals, 1);
      await phone.bus.client.disconnect();
      await tv.bus.host.disable();
      await _advance(last, 500);
      await phone.bus.player!.close();
      await phone.exited();

      for (final endpoint in [phone, tv]) {
        expect(endpoint.api.original, isTrue);
        expect(
          endpoint.api.negotiations,
          greaterThanOrEqualTo(endpoint.tv ? 2 : 3),
        );
      }
      final events = objects(await _fixture('events'));
      final negotiations = events.where((e) => e['path'] == _negotiation);
      expect(negotiations.length, phone.api.negotiations + tv.api.negotiations);
      expect(negotiations.every((e) => e['original'] == true), isTrue);
      final reads = events.where((e) => e['kind'] == 'media');
      expect(reads.length, greaterThanOrEqualTo(3));
      expect(
        reads.every((e) => e['itemId'] == _movie && e['direct'] == true),
        isTrue,
      );
      final stops = events.where((e) => e['path'] == _stopped).toList();
      expect(events.where((e) => e['path'] == _playing), hasLength(3));
      expect(stops, hasLength(3));
      expect(stops.take(2).every((e) => !e.containsKey('position')), isTrue);
      expect(stops.last['position'] as int, greaterThan(230000000));
      expect(tester.takeException(), isNull);
      final report = {
        'platform': Platform.operatingSystem,
        'sameProcess': true,
        'phoneBackend': phoneBackend,
        'tvBackend': tvBackend,
        'originalRequests': negotiations.length,
        'directReads': reads.length,
        'rangeReads': reads.where((e) => e['range'] == true).length,
        'handoffs': 2,
        'guardedSeeks': 2,
        'injectedNegotiationFailures': 2,
        'stopsWithoutPosition': 2,
        'finalPositionMs': (stops.last['position'] as int) ~/ 10000,
      };
      binding.reportData ??= {};
      binding.reportData!['connect_handoff'] = report;
      debugPrint('CONNECT_HANDOFF_NATIVE ${jsonEncode(report)}');
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
