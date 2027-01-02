import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/files/file_database.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/main.dart';
import 'package:jellume/player/file_tracks.dart';
import 'package:jellume/player/hardware_decoding.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show MediaKit, NativePlayer;
import 'package:shared_preferences/shared_preferences.dart';

// Requires the synthetic advanced directory on both loopback fixtures.
// Android uses adb reverse for 5268 and 5445. No external metadata service.
const _host = String.fromEnvironment('FILE_TEST_HOST');
const _uhd = bool.fromEnvironment('FILE_TEST_UHD');
const _preferHardware = bool.fromEnvironment('FILE_TEST_PREFER_HARDWARE');
const _headlessAudio = bool.fromEnvironment('FILE_TEST_HEADLESS_AUDIO');
const _enabled =
    _host == '127.0.0.1' && bool.fromEnvironment('FILE_TEST_ADVANCED');

enum _Clip {
  trueHd('TrueHD', 160, 90, 20, ['h264', 'truehd', 'ac3']),
  dolby('Dolby', 320, 180, 8, [
    'hevc',
    'truehd',
    'flac',
    'srt',
    'pgssub',
    'ass',
  ]),
  hdr('HDR10', 640, 360, 10, ['hevc', 'ac3']),
  uhd('UHD', 3840, 2160, 10, ['hevc', 'ac3']);

  const _Clip(
    this.nameOnDisk,
    this.width,
    this.height,
    this.seconds,
    this.codecs,
  );
  final String nameOnDisk;
  final int width, height, seconds;
  final List<String> codecs;
  String get path => 'advanced/$nameOnDisk.mkv';
  bool get hdrPattern => this == hdr || this == uhd;

  void validate(List<Json> streams) {
    expect(streams.map((s) => s['Codec']), codecs, reason: nameOnDisk);
    expect(
      streams.map((s) => s['Index']),
      List.generate(codecs.length, (i) => i),
    );
    final video = streams.first;
    expect(video['Width'], width);
    expect(video['Height'], height);
    expect(streams[1]['Channels'], 6);
    if (!hdrPattern) expect(streams[1]['Language'], 'jpn');
    if (this == dolby) {
      expect(video['DvProfile'], 8);
      expect(video['DvBlSignalCompatibilityId'], 1);
      expect(video['VideoRange'], 'HDR');
      expect(video['VideoRangeType'], 'DOVI');
      expect(video['BitDepth'], 10);
      expect(streams[4]['Type'], 'Subtitle');
      expect(streams[4]['Language'], 'chi');
    } else {
      expect(video['DvProfile'], isNull);
      if (hdrPattern) {
        expect(video['VideoRangeType'], 'HDR10');
        expect(video['ColorTransfer'], 'smpte2084');
        expect(video['ColorPrimaries'], 'bt2020');
        expect(video['BitDepth'], 10);
      }
    }
  }
}

class _Run {
  _Run(this.tester, this.app, this.server, this.clip);
  final WidgetTester tester;
  final AppState app;
  final Server server;
  final _Clip clip;
  final sample = <String, dynamic>{};
  final route = find.byType(PlayerPage);
  dynamic get page => tester.state(route);
  PlaybackSession get session => page.session as PlaybackSession;
  int get position => session.player.state.position.inMilliseconds;
  bool get texture =>
      session.applePlayer == null &&
      session.androidDolby == null &&
      session.tvSurface?.attached != true;

  Future<void> until(
    String step,
    FutureOr<bool> Function() done, {
    int seconds = 15,
    Future<String> Function()? diagnostics,
  }) async {
    final timer = Stopwatch()..start();
    while (timer.elapsed.inSeconds < seconds) {
      await tester.pump(const Duration(milliseconds: 60));
      if (route.evaluate().isNotEmpty &&
          page.session != null &&
          session.error != null) {
        fail('$step failed: ${session.error.runtimeType}');
      }
      if (await done()) return;
    }
    final details = diagnostics == null ? '' : ' ${await diagnostics()}';
    fail('${server.protocol} ${clip.nameOnDisk} timed out at $step$details');
  }

  Future<void> open(MediaItem item) async {
    final launch = Stopwatch()..start();
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    unawaited(
      nav.push<void>(
        MaterialPageRoute(
          builder: (_) => PlayerPage(
            item: item,
            server: server,
            sourceId: item.sources.single['Id'] as String,
          ),
        ),
      ),
    );
    await tester.pump();
    if (route.evaluate().isEmpty || page.session == null) {
      await until(
        'mount',
        () => route.evaluate().isNotEmpty && page.session != null,
      );
    }
    final s = session;
    if (s.player.platform case final NativePlayer mpv) {
      // The simulator may omit SIMULATOR_DEVICE_NAME from the Dart process.
      // Its headless driver still runs mpv's real decoder and PCM filters.
      if (Platform.isIOS &&
          (_headlessAudio ||
              Platform.environment.containsKey('SIMULATOR_DEVICE_NAME'))) {
        await mpv.setProperty('ao', 'null');
        sample['headlessAudio'] = true;
      }
      await mpv.setProperty('mute', 'yes');
    }
    await until('video output', () {
      final state = s.player.state;
      return s.ready &&
          state.playing &&
          !state.buffering &&
          (state.width ?? state.videoParams.dw) == clip.width &&
          (state.height ?? state.videoParams.dh) == clip.height &&
          state.duration.inMilliseconds > clip.seconds * 1000 - 800;
    }, seconds: 45);
    if (texture) {
      await s.video.waitUntilFirstFrameRendered.timeout(
        const Duration(seconds: 10),
      );
    }
    sample['outputMs'] = launch.elapsedMilliseconds;
    sample['texture'] = texture;
    expect(app.files.playing, isTrue);
    expect(s.source?['Path'], clip.path);
    expect(s.source?['Id'], item.sources.single['Id']);
    expect(s.source?['SupportsDirectPlay'], isTrue);
    expect(s.source?['SupportsTranscoding'], isFalse);
    clip.validate(objects(s.source?['MediaStreams']));
    direct();
    await advance();
  }

  void direct() {
    expect(session.transcode, isFalse);
    expect(session.bitrate, isNull);
    expect(session.reportBody()['PlayMethod'], 'DirectPlay');
    expect(session.error, isNull);
  }

  Future<void> advance() async {
    final initial = position;
    await until(
      'advancing clock',
      () =>
          position >= initial + 400 &&
          session.player.state.playing &&
          !session.player.state.buffering &&
          !session.player.state.completed,
    );
  }

  Future<void> audio(int index) async {
    final s = session;
    final codec = clip.codecs[index];
    final id = isAppleTv ? 'server:$index' : '$index';
    await until('$codec track', () => s.audioTracks.any((t) => t.id == id));
    final track = s.audioTracks.singleWhere((t) => t.id == id);
    if (s.audioTrackId != id) await s.selectAudio(track);
    await until('$codec selection', () => s.ready && s.audioTrackId == id);
    expect(s.reportBody()['AudioStreamIndex'], index);
    if (s.player.platform case final NativePlayer mpv) {
      await until(
        '$codec PCM',
        () async {
          final input = await mpv.getProperty('audio-codec-name');
          final output = await mpv.getProperty('audio-out-params/samplerate');
          return input == codec && (int.tryParse(output) ?? 0) > 0;
        },
        diagnostics: () async {
          // Never dump the full player state, URLs, or server information.
          final state = {
            for (final key in const [
              'audio-codec-name',
              'audio-params/samplerate',
              'audio-out-params/samplerate',
              'current-ao',
              'ao',
              'aid',
              'eof-reached',
              'pause',
            ])
              key: await mpv.getProperty(key),
          };
          return state.toString();
        },
      );
      expect(await mpv.getProperty('audio-params/samplerate'), '48000');
      sample['${codec}PcmHz'] = int.parse(
        await mpv.getProperty('audio-out-params/samplerate'),
      );
      sample['audioOutput'] = await mpv.getProperty('current-ao');
      if (sample['headlessAudio'] == true) {
        expect(sample['audioOutput'], 'null');
      }
      final url = Uri.parse(await mpv.getProperty('path'));
      expect(url.scheme, 'http');
      expect(url.host, _host);
      expect(url.userInfo, isEmpty);
      expect(url.hasQuery, isFalse);
    } else if (s.androidDolby case final native?) {
      await until(
        'Media3 rendered audio',
        () => native.audioRendered > 0 && native.audioMime == 'audio/flac',
      );
      sample['media3Audio'] = native.audioMime;
    } else if (s.appleTvDolby case final manifest?) {
      expect(manifest.profile, 8);
      expect(manifest.audioRate, 48000);
      expect(manifest.sourceAudio, 'FLAC');
      sample['appleAudio'] = manifest.audioPath;
    } else {
      final local = s.appleTvPlayer!;
      expect(local.useLocalDecoder, isTrue);
      expect(local.localAudioTracks[index]?.id, s.player.state.track.audio.id);
      sample['tvLocalDecoder'] = local.decoder;
    }
    direct();
  }

  Future<void> dolby() async {
    final s = session;
    if (s.androidDolby case final native?) {
      await until('Dolby Vision RPU', () => native.rpuSeen);
      expect(native.profile, 8);
      sample['media3Rpu'] = true;
    }
    // FLAC is the default in dolby-edit. The first audio stream is silent
    // TrueHD, so validate that decoder separately with the 440 Hz fixture.
    await audio(2);
    const codecs = {'hdmv_pgs_subtitle', 'pgssub', 'pgs'};
    await until(
      'embedded PGS',
      () => s.player.state.tracks.subtitle.any((t) => codecs.contains(t.codec)),
    );
    final pgs = s.player.state.tracks.subtitle.singleWhere(
      (t) => codecs.contains(t.codec),
    );
    await s.selectSubtitle(pgs);
    await until(
      'PGS selection',
      () => s.player.state.track.subtitle.id == pgs.id,
    );
    expect(s.reportBody()['SubtitleStreamIndex'], 4);
    if (s.player.platform case final NativePlayer mpv) {
      await until(
        'mpv bitmap subtitle',
        () async =>
            await mpv.getProperty('current-tracks/sub/codec') ==
                'hdmv_pgs_subtitle' &&
            (s.tvSurface?.attached == true ||
                await mpv.getProperty('sub-visibility') == 'yes'),
      );
    }
    sample['pgsSelected'] = true;
  }

  Future<Digest> frame([Digest? previous]) async {
    Digest? next;
    await until('decoded frame', () async {
      final raw = await session.player
          .screenshot(format: null)
          .timeout(const Duration(seconds: 5));
      if (raw == null || raw.isEmpty) return false;
      next = sha256.convert(raw);
      return next != previous;
    });
    return next!;
  }

  Future<void> exercise() async {
    switch (clip) {
      case _Clip.trueHd:
        await audio(1);
        await audio(2);
        await audio(1);
      case _Clip.dolby:
        await dolby();
      case _Clip.hdr:
      case _Clip.uhd:
        await audio(1);
        // This MKV carries PQ in the HEVC bitstream. Inspect the decoded
        // video independently of the container tags and display capabilities.
        if (session.player.platform case final NativePlayer mpv) {
          final transfer = await mpv.getProperty('video-params/gamma');
          final primaries = await mpv.getProperty('video-params/primaries');
          final pixels = await mpv.getProperty('video-params/pixelformat');
          sample['decodedPixels'] = pixels;
          sample['decodedTransfer'] = transfer;
          sample['decodedPrimaries'] = primaries;
          // mpv exposes the native-endian planar format without an LE suffix.
          expect(pixels, anyOf('yuv420p10', 'yuv420p10le', 'p010le', 'p010'));
          expect(transfer, 'pq');
          expect(primaries, 'bt.2020');
        }
    }
    final player = session.player;
    await player.pause();
    await until('pause', () => !player.state.playing);
    // Only the HDR10 test pattern moves. TrueHD and Dolby use static frames.
    final compare = clip.hdrPattern && texture;
    Digest? previous = compare ? await frame() : null;
    final seeks = <int>[];
    for (final seconds in [clip.seconds - 3, 1]) {
      await session.seek(Duration(seconds: seconds));
      await until(
        'seek $seconds',
        () =>
            (position - seconds * 1000).abs() < 750 &&
            !player.state.buffering &&
            !player.state.playing,
      );
      if (compare) previous = await frame(previous);
      seeks.add(position);
    }
    sample['seekPositionsMs'] = seeks;
    sample['changedFrame'] = compare ? true : null;
    await player.play();
    await advance();
    direct();
    if (clip == _Clip.dolby) {
      expect(session.reportBody()['SubtitleStreamIndex'], 4);
    }
    sample['positionAfterSeekMs'] = position;
    final closing = page.exit() as Future<void>;
    await until('exit', () => route.evaluate().isEmpty && !app.files.playing);
    await closing;
    expect(tester.takeException(), isNull);
  }

  Future<Json> play(RequestScope work) async {
    final provider = app.files.provider(server);
    final file = await provider.resolvePlaybackSource(clip.path, work);
    final streams = await probeFileTracks(provider, file, work);
    clip.validate(streams);
    sample.addAll({
      'protocol': server.protocol,
      'sample': clip.nameOnDisk,
      'width': clip.width,
      'height': clip.height,
      'bytes': file.size,
      'hardwareRequested': app.flag('preferHwDecode'),
      'codecs': streams.map((t) => t['Codec']).toList(),
      'headerDvProfile': streams.first['DvProfile'],
      'headerRange': streams.first['VideoRangeType'],
      'headerBitDepth': streams.first['BitDepth'],
    });
    debugPrint('FILE_ADVANCED_PROBE ${jsonEncode(sample)}');
    final item = await app.files.registerVideo(server, file, work);
    expect(item.data['FileDirect'], isTrue);
    await open(item);
    await exercise();
    debugPrint('FILE_ADVANCED_NATIVE ${jsonEncode(sample)}');
    return sample;
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'WebDAV and SMB original playback with TrueHD, Dolby, PGS and HDR10',
    (tester) async {
      final androidTv = await TvMode.detectAndroidTv();
      if (!isAppleTv) MediaKit.ensureInitialized();
      if (!androidTv) await Glass.initialize();
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final temp = await Directory.systemTemp.createTemp('jellume-advanced-');
      final database = FileDatabase(path: '${temp.path}/index.sqlite');
      final scope = RequestScope();
      final app = AppState(
        await SharedPreferences.getInstance(),
        supportsDirectMediaCodec: await detectDirectMediaCodecSupport(
          androidTv: androidTv,
        ),
        filesFactory: (owner) => FileMediaService(
          secure: owner.secure,
          servers: () => owner.servers,
          strings: () => AppStrings.source,
          artworkAccount: (server) => owner.api(server).artworkAccount,
          database: database,
        ),
      );
      addTearDown(() async {
        scope.cancel();
        await tester.pumpWidget(const SizedBox.shrink());
        app.dispose();
        await database.close();
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      await app.load();
      expect(app.servers, isEmpty);
      app.settings = {
        ...AppState.defaults,
        defaultWifiBitrateSetting: 2000000,
        defaultCellularBitrateSetting: 2000000,
        'rememberAudioTrack': false,
        'rememberSubtitle': false,
        'preferredSubtitleLanguage': 'off',
        'externalSubtitleRule': 'none',
        'danmakuEnabled': false,
        'showPreviewImage': false,
        'language': 'zh-Hans',
      };
      final samples = <Json>[];
      binding.reportData ??= {};
      binding.reportData!['file_advanced'] = {
        'os': Platform.operatingSystem,
        'tv': androidTv || isAppleTv,
        'runs': samples,
      };
      for (final connection in [
        FileConnection.webDav(
          address: 'http://$_host:5268/dav/',
          username: 'fixture',
          password: 'fixture-pass',
        ),
        FileConnection.smb(
          host: _host,
          port: 5445,
          share: 'Media',
          username: 'fixture',
          password: 'fixture-pass',
        ),
      ]) {
        final server = await app.saveFileServer(
          name: 'Fixture ${connection.protocol.name}',
          connection: connection,
          scope: scope,
          confirmHttp: (origin) async => origin == 'http://127.0.0.1:5268',
        );
        expect(app.active?.id, server.id);
        expect(server.token, isEmpty);
      }
      await tester.pumpWidget(
        JellumeApp(app: app, television: androidTv, appleTv: isAppleTv),
      );
      for (final server in app.servers.toList()) {
        await app.select(server);
        await tester.pump();
        for (final clip in _Clip.values) {
          if (clip == _Clip.uhd && !_uhd) continue;
          // Exercise both the normal platform decoder preference and the
          // explicit software path. Keep identical output and seek checks.
          app.settings['preferHwDecode'] = _preferHardware || !clip.hdrPattern;
          samples.add(await _Run(tester, app, server, clip).play(scope));
        }
      }
      expect(samples, hasLength(_uhd ? 8 : 6));
    },
    skip: !_enabled,
    timeout: const Timeout(Duration(minutes: 12)),
  );
}
