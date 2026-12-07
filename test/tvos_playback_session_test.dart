import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/apple_tv_player.dart';
import 'package:jellume/player/session.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _Api extends FixtureApi {
  final events = <({String path, Json values})>[];
  int negotiations = 0;
  Completer<void>? pending;
  final source = <String, dynamic>{
    'Id': 'disc',
    'Container': 'mp4',
    'SupportsDirectPlay': true,
    'SupportsDirectStream': true,
    'SupportsTranscoding': true,
    'MediaStreams': [
      {'Index': 0, 'Type': 'Video', 'Codec': 'h264'},
      {'Index': 2, 'Type': 'Audio', 'Codec': 'aac', 'Language': 'eng'},
      {
        'Index': 8,
        'Type': 'Subtitle',
        'Codec': 'srt',
        'Language': 'eng',
        'IsExternal': true,
        'DisplayTitle': 'English',
      },
    ],
  };

  @override
  Future<Object?> post(
    String path, {
    Object? body,
    Json params = const {},
    RequestScope? scope,
  }) async {
    final values = object(body);
    if (path.endsWith('/PlaybackInfo')) {
      final id = ++negotiations;
      await pending?.future;
      final copy = values['AllowVideoStreamCopy'] == true;
      final audio = values['AudioStreamIndex'] ?? 2;
      final sourceAudio = objects(source['MediaStreams'])
          .singleWhere((s) => s['Type'] == 'Audio' && s['Index'] == audio);
      final audioCodec = values['AllowAudioStreamCopy'] == false
          ? 'aac'
          : sourceAudio['Codec'];
      return {
        'PlaySessionId': 's$id',
        'MediaSources': [
          {
            ...source,
            'DefaultAudioStreamIndex': audio,
            'TranscodingUrl':
                '/Videos/test/master.m3u8?SegmentContainer=mp4&VideoCodec=h264&AudioCodec=$audioCodec&AudioStreamIndex=$audio&AllowVideoStreamCopy=$copy',
          },
        ],
      };
    }
    events.add((path: path, values: values));
    return {};
  }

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
    events.add((path: path, values: params));
    return '';
  }

  @override
  Future<Uint8List> subtitleBytes(Uri address, RequestScope scope) async =>
      Uint8List.fromList([1]);
}

class _Player extends AppleTvPlayer {
  _Player(PlayerConfiguration configuration)
    : super(configuration: configuration);
  final starts = <({Duration? position, bool play})>[];
  bool failOpen = false;
  List<AudioTrack> nativeTracks = [];
  @override
  Future<Json?> capabilities() async => {
    'hevcHardware': true,
    'hdr10': true,
    'dolbyVision': true,
    'hlg': true,
  };

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    final media = playable as Media;
    starts.add((position: media.start, play: play));
    if (failOpen) throw const FormatException('decode failed');
    playbackRequested = play;
    state = PlayerState(
      duration: const Duration(minutes: 10),
      playing: play,
      tracks: Tracks(audio: nativeTracks, subtitle: [SubtitleTrack.no()]),
      position: media.start ?? Duration.zero,
    );
  }

  @override
  Future<void> setAudioTrack(AudioTrack track) async =>
      state = state.copyWith(track: state.track.copyWith(audio: track));

  @override
  Future<void> pause() async {
    playbackRequested = false;
    state = state.copyWith(playing: false);
  }

  @override
  Future<void> stop() async => state = PlayerState();
  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    state = state.copyWith(
      track: state.track.copyWith(subtitle: track),
      tracks: Tracks(
        audio: state.tracks.audio,
        subtitle: [SubtitleTrack.no(), track],
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Api api;
  late _Player player;
  late PlaybackSession session;
  late FixtureApp app;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    api = _Api();
    app = FixtureApp(await SharedPreferences.getInstance(), api);
    app.settings['rememberSubtitle'] = false;
    session = PlaybackSession(
      app: app,
      server: fixtureServer,
      item: MediaItem({
        'Id': 'film',
        'MediaSources': [api.source],
      }),
      appleTv: true,
      appleTvPlayerFactory: (config) => player = _Player(config),
    );
  });
  tearDown(() async {
    await session.stop();
    session.dispose();
    app.dispose();
  });

  test('runtime fallback restores paused checkpoint and subtitle without a preference', () async {
    await session.open();
    expect(session.error, isNull);
    await session.seek(const Duration(seconds: 37));
    await session.selectServerSubtitle(session.serverSubtitles.single);
    final local = player.state.track.subtitle.id;
    await player.pause();
    final oldFailure = player.onTerminalError!;
    oldFailure(null);
    await drain();
    expect(session.ready, isTrue);
    expect(session.error, isNull);
    expect(session.reportBody()['PlayMethod'], 'DirectStream');
    expect(player.starts.last, (
      position: const Duration(seconds: 37),
      play: false,
    ));
    expect(player.state.track.subtitle.id, local);
    expect(session.reportBody()['AudioStreamIndex'], 2);
    expect(session.reportBody()['SubtitleStreamIndex'], 8);
    oldFailure(null);
    await drain();
    expect(player.starts, hasLength(2));
    final reports = api.events.where((e) => !e.path.endsWith('/Progress'));
    expect(reports.map((e) => (e.path, e.values['PlaySessionId'])), [
      ('/Sessions/Playing', 's1'),
      ('/Sessions/Playing/Stopped', 's1'),
      ('/Sessions/Playing', 's2'),
    ]);
    expect(reports.last.values['PositionTicks'], 370000000);
    await session.stop();
    expect(api.events.last.path, '/Videos/ActiveEncodings');
    expect(api.events.last.values, {
      'DeviceId': fixtureServer.deviceId,
      'PlaySessionId': 's2',
    });
    expect(await File.fromUri(Uri.parse(local)).exists(), isFalse);
  });

  test(
    'initial failure tries each route once and never reports a false start',
    () async {
      player.failOpen = true;
      await session.open();
      expect(session.ready, isFalse);
      expect(session.error, isA<FormatException>());
      expect(player.starts, hasLength(3));
      await session.stop();
      expect(
        api.events.map((e) => e.path),
        List.filled(2, '/Videos/ActiveEncodings'),
      );
      expect(api.events.map((e) => e.values['PlaySessionId']), ['s2', 's3']);
    },
  );

  test(
    'exit while renegotiating retains local progress and ignores late response',
    () async {
      await session.open();
      await session.seek(const Duration(seconds: 19));
      api.pending = Completer<void>();
      player.onTerminalError!(null);
      await drain();
      expect(api.negotiations, 2);
      final stopped = session.stop();
      api.pending!.complete();
      await stopped;
      expect(player.starts, hasLength(1));
      expect(app.current(fixtureServer, session.item).positionTicks, 190000000);
      expect(
        api.events.where((e) => e.path.endsWith('/Stopped')),
        hasLength(1),
      );
    },
  );

  test('native audio switch keeps the original connection and pins the source index on recovery', () async {
    (api.source['MediaStreams'] as List).add({
      'Index': 7,
      'Type': 'Audio',
      'Codec': 'ac3',
      'Language': 'jpn',
    });
    player.nativeTracks = [
      AudioTrack('av:0', 'English', 'en'),
      AudioTrack('av:1', 'Japanese', 'ja'),
    ];
    await session.open();
    expect(api.negotiations, 1);
    await session.selectAudio(
      session.audioTracks.singleWhere((t) => t.id == 'server:7'),
    );
    expect(player.state.track.audio.id, 'av:1');
    expect(session.reportBody()['AudioStreamIndex'], 7);
    expect(api.negotiations, 1);
    player.onTerminalError!(null);
    await drain();
    expect(session.ready, true);
    expect(session.reportBody()['AudioStreamIndex'], 7);
    expect(session.reportBody()['PlayMethod'], 'DirectStream');
  });

  test('server-indexed audio survives remux and encoder fallback', () async {
    final streams = api.source['MediaStreams'] as List;
    streams.add({
      'Index': 7,
      'Type': 'Audio',
      'Codec': 'truehd',
      'Language': 'jpn',
      'Channels': 8,
    });
    await session.open();
    expect(session.ready, isTrue);
    final choice = session.audioTracks.singleWhere((t) => t.id == 'server:7');
    await session.selectAudio(choice);
    expect(session.audioTrackId, 'server:7');
    expect(session.reportBody()['AudioStreamIndex'], 7);
    expect(session.reportBody()['PlayMethod'], 'Transcode');
    await session.seek(const Duration(seconds: 103));
    player.onTerminalError!(null);
    await drain();
    expect(session.ready, isTrue);
    expect(session.audioTrackId, 'server:7');
    expect(session.reportBody()['AudioStreamIndex'], 7);
    expect(session.reportBody()['PositionTicks'], 1030000000);
    expect(player.starts.last.position, const Duration(seconds: 103));
  });

  test(
    'network and authorization failures stop at the current route',
    () async {
      await session.open();
      player.onTerminalError!(const ApiException(403));
      await drain();
      expect(api.negotiations, 1);
      expect(session.error, isA<ApiException>());
      expect(session.ready, isFalse);
    },
  );
}
