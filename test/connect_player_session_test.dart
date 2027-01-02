import 'dart:async';

import 'package:jellume/player/playback_reporter.dart';
import 'package:jellume/player/progress_recovery.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/apple_tv_player.dart';
import 'package:jellume/player/session.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _Api extends FixtureApi {
  int negotiations = 0;
  final events = <String>[];
  final bodies = <Json>[];
  bool offline = false, failOpen = false;
  Completer<void>? retryGate;
  RequestScope? retryScope;
  Completer<void>? gate;
  RequestScope? active;

  final source = <String, dynamic>{
    'Id': 'original',
    'Container': 'mp4',
    'SupportsDirectPlay': true,
    'MediaStreams': [
      {'Index': 0, 'Type': 'Video', 'Codec': 'h264'},
      {'Index': 1, 'Type': 'Audio', 'Codec': 'aac'},
    ],
  };
  Json? requestBody;
  @override
  Future<Object?> post(
    String path, {
    Object? body,
    Json params = const {},
    RequestScope? scope,
  }) async {
    if (path.endsWith('/PlaybackInfo')) {
      negotiations++;
      requestBody = object(body);
      if (failOpen) throw const FormatException('missing');
      if (retryGate != null) {
        retryScope = scope;
        await retryGate!.future;
      }
      return {
        'PlaySessionId': 'fixture',
        'MediaSources': [source],
      };
    }
    events.add(path);
    bodies.add(object(body));
    active = scope;
    if (path.endsWith('Progress')) await gate?.future;
    if (offline) throw const FormatException('offline');
    return {};
  }
}

class _Backend extends AppleTvPlayer {
  _Backend(PlayerConfiguration configuration)
    : super(configuration: configuration);
  @override
  Future<Json?> capabilities() async => {};
  final opens = <bool>[];
  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    opens.add(play);
    playbackRequested = play;
    localAudioTracks[1] = const AudioTrack('1', 'English', 'en');
    state = PlayerState(
      playing: play,
      position: (playable as Media).start ?? Duration.zero,
      duration: const Duration(minutes: 12),
    );
  }

  @override
  Future<void> setAudioTrack(AudioTrack track) async {}
  @override
  Future<void> seek(Duration duration) async {
    state = state.copyWith(position: duration);
    positionController.add(duration);
  }

  @override
  Future<void> play() async {
    playbackRequested = true;
    state = state.copyWith(playing: true);
    playingController.add(true);
  }

  @override
  Future<void> stop() async {
    state = const PlayerState();
  }

  @override
  Future<void> pause() async {
    state = state.copyWith(playing: false);
    playingController.add(false);
  }

  Future<void> frame(int seconds, {bool buffering = false}) async {
    state = state.copyWith(
      position: Duration(seconds: seconds),
      buffering: buffering,
    );
    positionController.add(state.position);
    await drain();
  }
}

// Exercise the mobile negotiation path using the same in-memory decoder.
// The production player constructor still owns the test backend.
class _MobileSession extends PlaybackSession {
  _MobileSession({
    required super.app,
    required super.server,
    required super.item,
    required super.appleTvPlayerFactory,
    super.connectLaunch = true,
  }) : super(appleTv: true, requestedSource: 'original') {
    _mobile = true;
  }

  bool _mobile = false;
  @override
  AppleTvPlayer? get appleTvPlayer => _mobile ? null : super.appleTvPlayer;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PlaybackSession session;
  late _Backend backend;
  late FixtureApp app;
  late _Api api;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    api = _Api();
    app = FixtureApp(await SharedPreferences.getInstance(), api);
    session = PlaybackSession(
      app: app,
      server: fixtureServer,
      item: MediaItem({
        'Id': 'fixture',
        'MediaSources': [api.source],
      }),
      connectLaunch: true,
      appleTv: true,
      appleTvPlayerFactory: (config) => backend = _Backend(config),
    );
    await session.open(
      maxBitrate: 500000,
      useBitratePreset: true,
      position: const Duration(seconds: 12),
    );
    expect(session.error, isNull);
  });
  tearDown(() async {
    await session.stop();
    session.dispose();
    app.dispose();
  });

  for (final preset in [false, true]) {
    test(
      'mobile remote retry cannot reuse a fixed rate or preset: $preset',
      () async {
        api.failOpen = true;
        final local = _MobileSession(
          app: app,
          server: fixtureServer,
          item: session.item,
          appleTvPlayerFactory: _Backend.new,
          connectLaunch: false,
        );
        addTearDown(() async {
          await local.stop();
          local.dispose();
        });
        await local.open(
          maxBitrate: preset ? null : 5000000,
          useBitratePreset: preset,
        );
        expect(local.error, isA<FormatException>());
        expect(local.retryMayTranscode, isTrue);
        final attempts = api.negotiations;
        await local.retry(remoteActivation: true);
        await local.selectSource(
          'original',
          Duration.zero,
          remoteActivation: true,
        );
        expect(api.negotiations, attempts);
        await local.retry();
        expect(api.negotiations, attempts + 1);
        expect(api.requestBody?['EnableTranscoding'], !preset);
      },
    );
  }

  for (final mobile in [false, true]) {
    test('one negotiation before decoder handover, mobile=$mobile', () async {
      await backend.frame(12);
      await backend.frame(13);
      expect(session.connectStarted, isTrue);
      final target = MediaItem({
        'Id': 'next',
        'MediaSources': [api.source],
      });
      late _Backend receiver;
      _Backend create(PlayerConfiguration config) =>
          receiver = _Backend(config);
      final next = mobile
          ? _MobileSession(
              app: app,
              server: fixtureServer,
              item: target,
              appleTvPlayerFactory: create,
            )
          : PlaybackSession(
              app: app,
              server: fixtureServer,
              item: target,
              requestedSource: 'original',
              connectLaunch: true,
              appleTv: true,
              appleTvPlayerFactory: create,
            );
      addTearDown(() async {
        await next.stop();
        next.dispose();
      });
      final gate = api.retryGate = Completer<void>();
      final before = api.negotiations;
      final captured = <ConnectPlaybackCheckpoint>[];
      final retiring = Completer<void>();
      next.holdConnectReport();
      final opening = next.open(
        useBitratePreset: true,
        maxBitrate: 500000,
        beforeConnectDecoder: () async {
          captured.add(session.connectCheckpoint);
          await retiring.future;
          await session.stop();
        },
      );
      await drain();
      expect(api.negotiations, before + 1);
      expect(api.requestBody?['EnableTranscoding'], isFalse);
      expect(api.requestBody?['EnableDirectStream'], isFalse);
      expect(api.requestBody?['EnableDirectPlay'], isTrue);
      expect(captured, isEmpty);
      expect(receiver.opens, isEmpty);
      await backend.frame(23);
      await backend.pause();
      await drain();
      gate.complete();
      await drain();
      expect(captured.single, (
        source: 'original',
        position: const Duration(seconds: 23),
        paused: true,
        ownedProgress: true,
      ));
      expect(session.closed, isFalse);
      expect(receiver.opens, isEmpty);
      retiring.complete();
      await opening;
      expect(session.closed, isTrue);
      expect(next.error, isNull);
      expect(next.ready, isTrue);
      expect(next.transcode, isFalse);
      expect(next.source?['Id'], 'original');
      expect(receiver.opens, hasLength(1));
      expect(api.negotiations, before + 1);
      expect(captured, hasLength(1));
    });
  }

  test(
    'paused rollback accepts a later seek, resume and final progress',
    () async {
      session.holdConnectReport();
      await session.open(position: const Duration(seconds: 23), play: false);
      expect(backend.opens.last, isFalse);
      expect(backend.state.playing, isFalse);
      expect(api.events, isEmpty);
      session.commitConnectReport(restorePaused: true);
      await drain();
      expect(api.events, ['/Sessions/Playing']);
      expect(api.bodies.single['IsPaused'], isTrue);
      expect(api.bodies.single['PositionTicks'], 230000000);
      await session.seek(const Duration(seconds: 80));
      await drain();
      expect(api.bodies.last['PositionTicks'], 800000000);
      await backend.play();
      // media_kit suppresses a repeated seek position. The decoder must emit
      // two different post-resume positions before motion is confirmed.
      await backend.frame(81);
      expect(session.connectStarted, isFalse);
      await backend.frame(82);
      expect(session.connectStarted, isTrue);
      await session.stop();
      expect(api.events.where((e) => e == '/Sessions/Playing'), hasLength(1));
      expect(api.events.last, '/Sessions/Playing/Stopped');
      expect(api.bodies.last['PositionTicks'], 820000000);
    },
  );

  test(
    'restoring an already handed-off pause cannot reclaim progress',
    () async {
      await backend.frame(12);
      await backend.frame(13);
      await session.pauseAfterHandoff();
      final saved = session.connectCheckpoint;
      expect(saved.ownedProgress, isFalse);
      expect(saved.paused, isTrue);
      final before = api.events.toList();
      session.holdConnectReport();
      await session.open(position: saved.position, play: false);
      session.commitConnectReport(restorePaused: saved.ownedProgress);
      await session.seek(const Duration(seconds: 70));
      await drain();
      expect(api.events, before);
      await backend.play();
      await backend.frame(71);
      expect(session.connectStarted, isFalse);
      expect(api.events, before);
      await backend.frame(72);
      expect(session.connectStarted, isTrue);
      expect(api.events.skip(before.length), ['/Sessions/Playing']);
    },
  );

  test('resume position and buffering do not acknowledge playback or start reporting', () async {
    expect(backend.state.position, const Duration(seconds: 12));
    expect(
      object(api.requestBody?['DeviceProfile'])['TranscodingProfiles'],
      isEmpty,
    );
    expect(session.connectStarted, isFalse);
    await backend.frame(12);
    await backend.frame(13, buffering: true);
    expect(session.connectStarted, isFalse);
    expect(api.events, isEmpty);
    await backend.frame(14);
    expect(session.connectStarted, isTrue);
    expect(api.events, ['/Sessions/Playing']);
    expect(api.bodies.single['PositionTicks'], 140000000);
    await session.pauseAfterHandoff();
    expect(backend.state.playing, isFalse);
    expect(api.events.last, '/Sessions/Playing/Stopped');
    expect(
      api.bodies.last.keys,
      unorderedEquals(['ItemId', 'MediaSourceId', 'PlaySessionId']),
    );
    final before = api.events.toList();
    session.reportProgress();
    await session.stop();
    expect(api.events, before);
  });

  test(
    'decoder closed before its first advance leaves history untouched',
    () async {
      await backend.frame(12);
      await session.stop();
      expect(api.events, isEmpty);
      expect(session.connectStarted, isFalse);
    },
  );

  test(
    'wrong resume point never starts reporting or acknowledges handoff',
    () async {
      await backend.frame(80);
      await backend.frame(81);
      expect(session.connectStarted, isFalse);
      await session.stop();
      expect(api.events, isEmpty);
    },
  );
  test('local tvOS decoder is mpv, not inferred from the AV wrapper', () {
    expect(session.connectDecoder, 'AVPlayer');
    backend.useLocalDecoder = true;
    expect(session.connectDecoder, 'mpv');
  });
  test('handoff cancels old progress and erases recovery without overwriting the receiving session', () async {
    final recovery = ProgressRecovery(app);
    final reporter = PlaybackReporter(api, recovery: recovery);
    Json at(int ticks) => {
      'ItemId': 'handoff',
      'PlaySessionId': 'old',
      'PositionTicks': ticks,
      'IsPaused': true,
    };
    api.offline = true;
    reporter.start(() => at(12));
    await drain();
    Iterable<String> pending() => app.preferences.getKeys().where(
      (key) => key.startsWith('pendingPlayback.'),
    );
    expect(pending(), isNotEmpty);
    final gate = api.gate = Completer<void>();
    reporter.progress(at(20));
    final oldScope = api.active!;
    reporter.progress(at(30));
    api.offline = false;
    await api.post(
      '/Sessions/Playing',
      body: {'ItemId': 'handoff', 'PlaySessionId': 'new', 'PositionTicks': 14},
    );
    api.offline = true;
    final finish = reporter.finishHandoff(at(40));
    expect(oldScope.cancelled, true);
    expect(reporter.finish(at(41), encoded: false), same(finish));
    await finish;
    gate.complete();
    await drain();
    expect(pending(), isEmpty);
    expect(api.events, [
      '/Sessions/Playing',
      '/Sessions/Playing/Progress',
      '/Sessions/Playing',
      '/Sessions/Playing/Stopped',
    ]);
    expect(api.bodies.last, {'ItemId': 'handoff', 'PlaySessionId': 'old'});
    expect(
      api.bodies
          .where((e) => e.containsKey('PositionTicks'))
          .last['PositionTicks'],
      14,
    );
  });

  test(
    'late motion on a cancelled replacement cannot create history',
    () async {
      session.holdConnectReport();
      await backend.frame(12);
      await backend.frame(13);
      expect(session.connectStarted, true);
      expect(api.events, isEmpty);
      session.cancelConnectOpen();
      await backend.frame(14);
      await session.stop();
      expect(api.events, isEmpty);
    },
  );
  test(
    'confirmed replacement reports the actual target exactly once',
    () async {
      session.holdConnectReport();
      await backend.frame(12);
      await backend.frame(13);
      session.commitConnectReport();
      session.commitConnectReport();
      await drain();
      expect(api.events, ['/Sessions/Playing']);
      expect(api.bodies.single['PositionTicks'], 130000000);
    },
  );

  test('tvOS terminal failure before first motion changes decoder but keeps the launch intent', () async {
    session.holdConnectReport();
    final intent = session.playbackIntent;
    final generation = session.mediaGeneration;
    final old = backend.onTerminalError!;
    old(null);
    await drain();
    expect(session.playbackIntent, intent);
    expect(session.mediaGeneration, greaterThan(generation));
    expect(session.error, isNull);
    expect(session.connectDecoder, 'mpv');
    await backend.frame(12);
    await backend.frame(13);
    expect(session.connectStarted, true);
    expect(api.events, isEmpty);
    session.commitConnectReport();
    expect(api.events, ['/Sessions/Playing']);
    final next = session.open(position: const Duration(seconds: 20));
    expect(session.playbackIntent, isNot(intent));
    final nextGeneration = session.mediaGeneration;
    old(null);
    await next;
    expect(session.mediaGeneration, nextGeneration);
    expect(session.connectDecoder, 'AVPlayer');
  });
  test(
    'tvOS failed fallback remains owned for cancellation and rollback',
    () async {
      session.holdConnectReport();
      final intent = session.playbackIntent;
      backend.onTerminalError!(null);
      await drain();
      backend.onTerminalError!(const ApiException(403));
      await drain();
      expect(session.error, isNotNull);
      expect(session.playbackIntent, intent);
      expect(session.connectStarted, false);
      session.cancelConnectOpen();
      expect(session.playbackIntent, isNot(intent));
      expect(api.events, isEmpty);
    },
  );
  test(
    'deadline during automatic tvOS retry cancels the newest decoder request',
    () async {
      session.holdConnectReport();
      final intent = session.playbackIntent;
      final gate = api.retryGate = Completer<void>();
      final old = backend.onTerminalError!;
      old(null);
      await drain();
      expect(session.playbackIntent, intent);
      expect(api.retryScope, isNotNull);
      session.cancelConnectOpen();
      expect(api.retryScope!.cancelled, true);
      expect(session.playbackIntent, isNot(intent));
      gate.complete();
      await drain();
      final generation = session.mediaGeneration;
      old(null);
      expect(session.mediaGeneration, generation);
      expect(session.connectStarted, false);
      expect(api.events, isEmpty);
    },
  );

  test(
    'terminal failure releases the reporting hold for a physical retry',
    () async {
      api.failOpen = true;
      session.holdConnectReport();
      await session.open(position: const Duration(seconds: 12));
      expect(session.error, isA<FormatException>());
      expect(api.events, isEmpty);
      session.cancelConnectOpen();
      expect(session.error, isA<FormatException>());
      api.failOpen = false;
      await session.retry();
      await backend.frame(12);
      await backend.frame(13);
      expect(session.connectStarted, true);
      expect(api.events, ['/Sessions/Playing']);
      expect(api.bodies.single['PositionTicks'], 130000000);
    },
  );
}
