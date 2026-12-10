import 'dart:convert';

import 'support/static_media.dart';

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/session.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Run bash tool/generate_truehd_fixture.sh and node tool/fixture_server.cjs.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('TrueHD direct playback, local track recovery without server encoding', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    const base =
        'http://127.0.0.1:${String.fromEnvironment('TRUEHD_FIXTURE_PORT', defaultValue: '5277')}/fixture/truehd';
    final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final requests = <Json>[];
    host.listen((request) async {
      if (request.uri.path.endsWith('/PlaybackInfo')) {
        final body =
            jsonDecode(await utf8.decoder.bind(request).join()) as Json;
        requests.add(body);
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'PlaySessionId': 'session-${requests.length}',
            'MediaSources': [
              {
                'Id': 'source',
                'SupportsDirectPlay': true,
                'SupportsTranscoding': true,
                'DirectStreamUrl': '$base/sample.mkv',
                'TranscodingUrl':
                    '$base/master.m3u8?AudioStreamIndex=3&AudioCodec=aac&VideoCodec=h264',
                'MediaStreams': [
                  {'Type': 'Video', 'Codec': 'h264', 'Index': 0},
                  {
                    'Type': 'Audio',
                    'Codec': 'truehd',
                    'Index': 3,
                    'Language': 'jpn',
                    'IsDefault': true,
                  },
                  {
                    'Type': 'Audio',
                    'Codec': 'ac3',
                    'Index': 6,
                    'Language': 'jpn',
                  },
                ],
              },
            ],
          }),
        );
      } else if (request.uri.path == '/Videos/test/stream') {
        await serveStaticFixture(request, Uri.parse('$base/sample.mkv'));
      } else {
        await request.drain<void>();
        request.response.statusCode = 204;
      }
      await request.response.close();
    });
    final server = Server(
      id: 'truehd',
      name: 'test',
      address: 'http://127.0.0.1:${host.port}',
      protocol: 'jellyfin',
      userId: 'test',
      userName: 'test',
      token: 'test',
      deviceId: 'test',
    );
    final app = AppState(await SharedPreferences.getInstance());
    app.settings = {...AppState.defaults, 'rememberAudioTrack': false};
    final session = PlaybackSession(
      app: app,
      // Android test images without a working EGL surface still run the
      // video decoder and PCM chain with mpv's null video output.
      videoConfiguration: const bool.fromEnvironment('HEADLESS_AUDIO_TEST')
          ? const VideoControllerConfiguration(vo: 'null')
          : null,
      server: server,
      item: MediaItem({'Id': 'test', 'Type': 'Movie'}),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Video(controller: session.video, controls: null),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await session.stop();
      await host.close(force: true);
      app.dispose();
    });
    final mpv = session.player.platform as NativePlayer;
    await mpv.setProperty('mute', 'yes');
    // The headless simulator may have no output device. mpv's null output
    // still opens the real decoder and runs the PCM filter chain in real time.
    if (Platform.isIOS) await mpv.setProperty('ao', 'null');
    Future<void> waitForCodec(String codec) async {
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if ((await mpv.getProperty('audio-codec-name')) == codec &&
            (await mpv.getProperty('audio-out-params/samplerate')).isNotEmpty) {
          return;
        }
      }
      final props = {
        for (final key in [
          'audio-params/samplerate',
          'audio-out-params/samplerate',
          'pause',
          'aid',
          'eof-reached',
          'time-pos',
          'duration',
          'current-ao',
        ])
          key: await mpv.getProperty(key),
      };
      fail(
        'State $props. Expected $codec with active PCM output, got ${await mpv.getProperty("audio-codec-name")}, requests=${requests.length}, diagnostics=${session.diagnostics}, error=${session.error}',
      );
    }

    await session.open();
    await waitForCodec('truehd');
    expect(requests, hasLength(1));
    await session.seek(const Duration(seconds: 3));
    await mpv.setProperty('ad', 'ac3,aac,-');
    await session.open(position: const Duration(seconds: 3));
    await waitForCodec('ac3');
    expect(requests, hasLength(3));
    expect(requests.last['EnableDirectPlay'], true);
    final original = session.audioTracks.singleWhere(
      (t) => t.codec == 'truehd',
    );
    await session.selectAudio(original);
    for (var i = 0; i < 60 && session.error == null; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(session.error, isA<FormatException>());
    expect(requests, hasLength(3));
    expect(requests.every((r) => r['EnableTranscoding'] == false), true);
    await session.selectAudio(
      session.audioTracks.singleWhere((t) => t.codec == 'ac3'),
    );
    await waitForCodec('ac3');
    expect(session.transcode, false);
  });
}
