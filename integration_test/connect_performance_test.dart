import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ffi';
import 'dart:io';
import 'dart:ui' show FrameTiming, FramePhase;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/connect/connection.dart';
import 'package:jellume/core/connect/security.dart';
import 'package:jellume/core/connect/service.dart';
import 'package:jellume/core/connect/transport.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/connect_fixture.dart'
    show ConnectVault, FixturePlatform;
import 'support/connect_file_device.dart';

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

Future<void> _delay(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

Future<void> _until(
  String step,
  bool Function() ready, {
  int seconds = 5,
}) async {
  final watch = Stopwatch()..start();
  while (!ready()) {
    if (watch.elapsed.inSeconds >= seconds) fail('Timeout waiting for $step');
    await _delay(25);
  }
}

// POSIX clock() reports process CPU microseconds on Bionic and Darwin.
// Both controllers share this process with Flutter and the native player.
int Function()? _cpuClock() {
  try {
    return DynamicLibrary.process()
        .lookupFunction<Long Function(), int Function()>('clock');
  } catch (_) {
    return null;
  }
}

Json _ms(Iterable<int> micros) {
  final sorted = micros.toList()..sort();
  double? percentile(int p) => sorted.isEmpty
      ? null
      : sorted[(sorted.length * p / 100).ceil() - 1] / 1000;
  return {
    'samples': sorted.length,
    'p50': percentile(50),
    'p95': percentile(95),
  };
}

Future<int?> _counter(PlaybackSession session, String key) async {
  final backend = session.player.platform;
  if (backend is! NativePlayer) return null;
  try {
    final raw = await backend
        .getProperty(key, waitForInitialization: false)
        .timeout(const Duration(milliseconds: 400));
    return int.tryParse(raw);
  } catch (_) {
    return null;
  }
}

// Count encrypted WebSocket payloads without retaining any frames. Excludes
// WebSocket headers, TCP overhead, and the independent media stream.
class _Traffic {
  int rx = 0, tx = 0, states = 0, positions = 0;
  int progressOnly = 0, technical = 0;
  int size(dynamic frame) =>
      frame is String ? utf8.encode(frame).length : (frame as List<int>).length;
}

class _Metered extends StreamView<dynamic> implements WebSocket {
  _Metered(this.socket, this.phone)
    : super(
        socket.map((frame) {
          final meter = phone.meter;
          if (meter != null) meter.rx += meter.size(frame);
          return frame;
        }),
      );
  final WebSocket socket;
  final _Phone phone;
  dynamic _sent(dynamic frame) {
    final meter = phone.meter;
    if (meter != null) meter.tx += meter.size(frame);
    return frame;
  }

  @override
  void add(dynamic data) => socket.add(_sent(data));
  @override
  Future addStream(Stream stream) => socket.addStream(stream.map(_sent));
  @override
  Future close([int? code, String? reason]) => socket.close(code, reason);
  @override
  int? get closeCode => socket.closeCode;
  @override
  Future get done => socket.done;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Phone {
  _Phone(Uri link, int index) {
    connection = ConnectConnection(
      address: Uri.parse(link.origin),
      ticket: decodeConnect(link.fragment, length: 32),
      name: 'Performance $index',
      type: 'android',
      dial: (uri) async => _Metered(await openConnectSocket(uri), this),
      onCode: (_) {},
      onClosed: (_) {},
      onState: (_, next, snapshot) {
        final previous = playback;
        final technical = state['technical'];
        state = next;
        observe?.call();
        final sample = meter;
        if (sample == null) return;
        sample.states++;
        // applyConnectDelta preserves references for unchanged sections
        // and for fields omitted from the playback patch.
        if (next['technical'] != null &&
            !identical(technical, next['technical'])) {
          sample.technical++;
        }
        final current = playback;
        if (previous['positionMs'] != current['positionMs']) {
          sample.positions++;
          if (!snapshot &&
              previous.length == current.length &&
              current.keys.every(
                (key) =>
                    key == 'positionMs' ||
                    key == 'bufferedMs' ||
                    previous[key] == current[key],
              )) {
            sample.progressOnly++;
          }
        }
      },
    );
  }
  late final ConnectConnection connection;
  Json state = const {};
  Json get playback => object(state['playback']);
  _Traffic? meter;
  VoidCallback? observe;
  void dispose() {
    connection.close();
    connection.record?.destroy();
  }
}

// Install the observer before sending. State can arrive before the result.
// Measure at receipt, independently of native seek settling and test polling.
class _Commands {
  final replies = <int>[], feedback = <int>[];
  final seeks = <Json>[];
  Future<void> run(
    _Phone phone,
    String action,
    Json args,
    bool Function() matches,
  ) async {
    expect(matches(), isFalse, reason: 'Command must change observable state');
    final received = Completer<void>();
    final watch = Stopwatch()..start();
    phone.observe = () {
      if (!received.isCompleted && matches()) {
        feedback.add(watch.elapsedMicroseconds);
        received.complete();
      }
    };
    try {
      await phone.connection
          .send(action, args)
          .timeout(const Duration(seconds: 5));
      replies.add(watch.elapsedMicroseconds);
      await received.future.timeout(const Duration(seconds: 5));
    } finally {
      phone.observe = null;
    }
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  if (isAppleTv) {
    // The tvOS engine may enable accessibility after the app launches. Keep
    // the same semantics baseline for every phase, including the first one.
    setUpAll(() => binding.platformDispatcher.semanticsEnabledTestValue = true);
    tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  }
  testWidgets('Connect native playback comparison', (tester) async {
    final apple = isAppleTv;
    if (apple) {
      await Glass.initialize();
    } else {
      expect(await TvMode.detectAndroidTv(), isTrue);
      MediaKit.ensureInitialized();
    }
    const protocol = String.fromEnvironment(
      'CONNECT_BENCH_SOURCE',
      defaultValue: 'jellyfin',
    );
    expect(['webdav', 'smb', 'jellyfin'], contains(protocol));
    final files = protocol == 'jellyfin' ? null : ConnectFileDevice();
    late final AppState app;
    late final Server server;
    late final ConnectService tv;
    late final MediaItem movie;
    // Keep both pairing and all fixture traffic on loopback, using the
    // exact same file provider and isolated vault as the file launch tests.
    if (files != null) {
      expect(const String.fromEnvironment('FILE_TEST_HOST'), '127.0.0.1');
      await files.start(tv: true);
      app = files.app;
      tv = files.bus;
      server = await files.mount(protocol == 'smb');
      movie = await files.index(server, connectHighBitrateFile);
    } else {
      SharedPreferences.setMockInitialValues({});
      app =
          AppState(
              await SharedPreferences.getInstance(),
              secure: ConnectVault(),
            )
            ..servers = [_server]
            ..activeId = _server.id
            ..settings['language'] = 'zh-Hans';
      server = _server;
      tv = ConnectService(
        app,
        television: true,
        appleTv: apple,
        platform: FixturePlatform(),
        interfaces: () async => [InternetAddress.loopbackIPv4],
        loopback: true,
        approve: (_) async => ConnectDecision.once,
      );
      addTearDown(app.dispose);
      addTearDown(tv.dispose);
      await tv.start();
      movie = await app
          .api(server)
          .item('movie-0', RequestScope())
          .timeout(const Duration(seconds: 8));
    }
    final phones = <_Phone>[];
    final frames = <FrameTiming>[];
    binding.addTimingsCallback(frames.addAll);
    addTearDown(() async {
      binding.removeTimingsCallback(frames.addAll);
      for (final phone in phones) {
        phone.dispose();
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
    await tester.pumpWidget(
      JellumeApp(app: app, television: !apple, appleTv: apple),
    );
    final shell = find.byType(MobileShell);
    await _until('TV shell', () => shell.evaluate().isNotEmpty);
    unawaited(
      Navigator.of(tester.element(shell)).push<void>(
        MaterialPageRoute(
          builder: (_) => ConnectScope(
            bus: tv,
            child: PlayerPage(server: server, item: movie, restart: true),
          ),
        ),
      ),
    );
    final page = find.byType(PlayerPage);
    PlaybackSession? current() => page.evaluate().isEmpty
        ? null
        : (tester.state(page) as dynamic).session as PlaybackSession?;
    if (files != null) {
      await _until('player', () => current() != null);
      if (current()!.player.platform case final NativePlayer mpv) {
        if (apple && const bool.fromEnvironment('FILE_TEST_HEADLESS_AUDIO')) {
          await mpv.setProperty('ao', 'null');
        }
        await mpv.setProperty('mute', 'yes');
      }
    }
    await _until('native media clock', () {
      final s = current();
      return s != null &&
          s.hasValidPosition &&
          s.player.state.playing &&
          !s.player.state.buffering &&
          s.player.state.position.inMilliseconds >= 2000;
    }, seconds: 30);
    final session = current()!;
    expect(session.transcode, isFalse);
    if (files != null) {
      final video = session.player.state;
      expect(video.width ?? video.videoParams.dw, 1920);
      expect(video.height ?? video.videoParams.dh, 1080);
      expect(files.reads.path, connectHighBitrateFile);
      expect(files.reads.bytes, greaterThan(0));
    }
    int position() => session.player.state.position.inMilliseconds;
    final cpu = _cpuClock();
    final refresh = tester.view.display.refreshRate;
    final report = <String, dynamic>{
      'platform': Platform.operatingSystem,
      'protocol': protocol,
      'mode': kProfileMode
          ? 'profile'
          : kDebugMode
          ? 'debug'
          : 'release',
      'refreshHz': refresh,
      'loopback': true,
      'sameProcess': true,
      'nominalWindowMs': 5000,
      'nativeMpv': session.player.platform is NativePlayer,
    };
    final windows = <String, ({int start, int end})>{};

    Future<void> measure(
      String name, {
      Future<void> Function(_Commands)? exercise,
    }) async {
      await _delay(500);
      expect(tv.host.onlineCount, phones.length);
      expect(tv.observing.value, phones.isNotEmpty);
      expect(tv.host.listening, !name.startsWith('disabled'));
      expect(identical(session, current()), isTrue);
      const decoder = 'decoder-frame-drop-count', output = 'frame-drop-count';
      final d0 = await _counter(session, decoder),
          o0 = await _counter(session, output);
      final commands = _Commands();
      final traffic = [for (final phone in phones) phone.meter = _Traffic()];
      final rss0 = ProcessInfo.currentRss;
      var peak = rss0;
      final sampler = Timer.periodic(const Duration(milliseconds: 250), (_) {
        final value = ProcessInfo.currentRss;
        if (value > peak) peak = value;
      });
      final start = developer.Timeline.now;
      final watch = Stopwatch()..start();
      final cpu0 = cpu?.call();
      final p0 = position();
      final bytesBefore = files?.reads.bytes;
      int? buffering = session.player.state.buffering ? 0 : null;
      var stalls = 0, bufferUs = 0;
      final sub = session.player.stream.buffering.listen((active) {
        final now = watch.elapsedMicroseconds;
        if (active && buffering == null) {
          stalls++;
          buffering = now;
        } else if (!active && buffering != null) {
          bufferUs += now - buffering!;
          buffering = null;
        }
      });
      try {
        if (exercise != null) await exercise(commands);
        final remaining = 5000 - watch.elapsedMilliseconds;
        if (remaining > 0) await _delay(remaining);
      } finally {
        watch.stop();
        sampler.cancel();
        for (final phone in phones) {
          phone.meter = null;
        }
        unawaited(sub.cancel());
      }
      windows[name] = (start: start, end: developer.Timeline.now);
      final cpu1 = cpu?.call();
      final us = watch.elapsedMicroseconds;
      final rss1 = ProcessInfo.currentRss;
      final p1 = position();
      if (buffering != null) bufferUs += us - buffering!;
      Future<int?> delta(String key, int? before) async {
        if (before == null) return null;
        final after = await _counter(session, key);
        return after == null || after < before ? null : after - before;
      }

      report[name] = {
        'elapsedMs': us / 1000,
        'clients': phones.length,
        'processCpuPercentOneCore':
            cpu0 != null && cpu1 != null && cpu0 >= 0 && cpu1 >= cpu0
            ? 100 * (cpu1 - cpu0) / us
            : null,
        'rssStartBytes': rss0,
        'rssEndBytes': rss1,
        'sampledPeakRssBytes': peak > rss1 ? peak : rss1,
        'decoderDrops': await delta(decoder, d0),
        'outputDrops': await delta(output, o0),
        'positionStartMs': p0,
        'positionEndMs': p1,
        'positionDeltaMs': p1 - p0,
        if (files != null && bytesBefore != null)
          'videoStreamBytes': files.reads.bytes - bytesBefore,
        'bufferingStarts': stalls,
        'bufferingMs': bufferUs / 1000,
        'commandReplyMs': _ms(commands.replies),
        'commandStateMs': _ms(commands.feedback),
        if (commands.seeks.isNotEmpty) 'seekSamples': commands.seeks,
        'controllers': [
          for (final t in traffic)
            {
              'rxPayloadBytes': t.rx,
              'txPayloadBytes': t.tx,
              'statePackets': t.states,
              'positionChanges': t.positions,
              'positionHz': t.positions * 1e6 / us,
              'progressOnlyHz': t.progressOnly * 1e6 / us,
              'technicalPackets': t.technical,
            },
        ],
      };
      expect(tv.host.onlineCount, phones.length);
      expect(session.closed, isFalse);
      expect(session.player.state.playing, isTrue);
      if (commands.seeks.isEmpty) {
        expect(p1, greaterThan(p0), reason: 'Media stalled in $name');
      }
    }

    Future<_Phone> pair() async {
      await tv.host.showPairing();
      final link = tv.host.link!;
      expect(InternetAddress(link.host).isLoopback, isTrue);
      final phone = _Phone(link, phones.length + 1);
      phones.add(phone);
      await phone.connection.open().timeout(const Duration(seconds: 10));
      tv.host.hidePairing();
      await _until(
        'controller playback',
        () =>
            phone.playback['playing'] == true &&
            phone.playback['seekable'] == true,
      );
      return phone;
    }

    await measure('disabled');
    await tv.host.enable();
    await measure('enabledIdle');
    final a = await pair();
    await measure('oneController');
    final b = await pair();
    expect(
      a.connection.record!.deviceId == b.connection.record!.deviceId,
      isFalse,
    );
    await measure('twoControllers');
    final id = a.playback['playbackId'] as String;
    final initial = a.playback['volume'] as num;
    await measure(
      'continuous',
      exercise: (commands) async {
        for (var i = 0; i < 24; i++) {
          final target = i == 23
              ? initial
              : i.isEven
              ? (initial == 40 ? 45 : 40)
              : 50;
          await commands.run(a, 'playback.volume', {
            'playbackId': id,
            'volume': target,
          }, () => a.playback['volume'] == target);
          await _delay(160);
        }
      },
    );
    const targets = [8000, 32000, 14000, 36000, 18000, 28000];
    Future<void> seekSeries(_Commands commands, {required bool local}) async {
      for (final target in targets) {
        bool near(int ms) => (ms - target).abs() < 1800;
        final bytes = files?.reads.bytes;
        final watch = Stopwatch()..start();
        if (local) {
          await session.seek(Duration(milliseconds: target));
        } else {
          await commands.run(a, 'playback.seek', {
            'playbackId': id,
            'positionMs': target,
          }, () => near(a.playback['positionMs'] as int));
        }
        final returned = watch.elapsedMicroseconds;
        await _until(
          'native seek',
          () => near(position()) && !session.player.state.buffering,
        );
        commands.seeks.add({
          'targetMs': target,
          if (!local) 'stateMs': commands.feedback.last / 1000,
          'returnedMs': returned / 1000,
          'settledAfterReturnMs': watch.elapsedMicroseconds / 1000,
          if (bytes != null) 'bytes': files!.reads.bytes - bytes,
        });
        await _delay(450);
      }
    }

    await measure('seek', exercise: (c) => seekSeries(c, local: false));
    await measure(
      'technical',
      exercise: (commands) async {
        await commands.run(a, 'info.subscribe', {
          'enabled': true,
        }, () => object(a.state['technical'])['playbackId'] == id);
      },
    );
    expect(tv.technical.value, isTrue);
    expect(b.state.containsKey('technical'), isFalse);
    await a.connection.send('info.subscribe', {'enabled': false});
    await _until(
      'unsubscribe',
      () => !tv.technical.value && !a.state.containsKey('technical'),
    );
    var control = a;
    if (const bool.fromEnvironment('CONNECT_BENCH_LOCAL_SEEK')) {
      // Replay the same targets on the same open session with Connect off.
      // This is a warm run, not a comparison of independent cold caches.
      await tv.host.disable();
      for (final phone in phones) {
        phone.dispose();
      }
      phones.clear();
      await measure(
        'disabledSeek',
        exercise: (c) => seekSeries(c, local: true),
      );
      expect(tv.host.listening, isFalse);
      await tv.host.enable();
      control = await pair();
      expect(control.playback['playbackId'], id);
    }
    await control.connection.send('playback.stop', {'playbackId': id});
    await _until(
      'native shutdown',
      () => session.closed && current() == null,
      seconds: 10,
    );
    await tv.host.disable();
    expect(tv.host.listening, isFalse);
    expect(tv.host.onlineCount, 0);
    // Engine timing batches may arrive a second later in profile mode.
    await _delay(1400);
    for (final entry in windows.entries) {
      final window = entry.value;
      final selected = frames.where((frame) {
        final t = frame.timestampInMicroseconds(FramePhase.buildStart);
        return t >= window.start && t < window.end;
      }).toList();
      (report[entry.key] as Json).addAll({
        'flutterFramesPerSecond': window.end > window.start
            ? selected.length * 1e6 / (window.end - window.start)
            : null,
        'flutterOverBudgetFrames': refresh > 0
            ? selected
                  .where(
                    (f) =>
                        f.buildDuration.inMicroseconds > 1e6 / refresh ||
                        f.rasterDuration.inMicroseconds > 1e6 / refresh,
                  )
                  .length
            : null,
        'flutterBuildMs': _ms(
          selected.map((f) => f.buildDuration.inMicroseconds),
        ),
        'flutterRasterMs': _ms(
          selected.map((f) => f.rasterDuration.inMicroseconds),
        ),
        'flutterTotalMs': _ms(selected.map((f) => f.totalSpan.inMicroseconds)),
      });
    }
    binding.reportData = report;
  }, timeout: const Timeout(Duration(minutes: 4)));
}
