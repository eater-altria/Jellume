import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/connect/media_resolver.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/main.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/connect/media.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show MediaKit, NativePlayer;

import 'support/connect_file_device.dart';

// tool/file_media_fixture/run.sh, Android reverse ports 5268 and 5445.
// --dart-define=FILE_TEST_HOST=127.0.0.1
// FILE_TEST_ADVANCED=true requires ADVANCED=1 HIGH_BITRATE=1 on both sources.
const _enabled = String.fromEnvironment('FILE_TEST_HOST') == '127.0.0.1';
const _advanced = bool.fromEnvironment('FILE_TEST_ADVANCED');
const _folder = '影片 中文';
const _film = '$_folder/Film.2024.mp4';
const _pattern = connectHighBitrateFile;
const _clips = {
  _film: (640, 360),
  if (_advanced) ...{
    _pattern: (1920, 1080),
    'advanced/TrueHD.mkv': (160, 90),
    'advanced/HDR10.mkv': (640, 360),
    'advanced/Dolby.mkv': (320, 180),
    if (bool.fromEnvironment('FILE_TEST_UHD')) 'advanced/UHD.mkv': (3840, 2160),
  },
};

Future<void> _until(
  String step,
  bool Function() ready, {
  int seconds = 15,
}) async {
  final timer = Stopwatch()..start();
  while (!ready()) {
    if (timer.elapsed.inSeconds >= seconds) fail('Timeout waiting for $step');
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
}

class _Run {
  _Run(this.tester, this.tv, this.phone);
  final WidgetTester tester;
  final ConnectFileDevice tv, phone;
  ConnectController get client => phone.bus.client;
  Json get playback => object(client.state['playback']);
  final page = find.byType(PlayerPage);
  PlaybackSession? get session => page.evaluate().isEmpty
      ? null
      : (tester.state(page) as dynamic).session as PlaybackSession?;

  Future<void> choose(String label) async {
    final choice = find.descendant(
      of: find.byType(GlassConfirmation),
      matching: find.descendant(
        of: find.byType(TvAction),
        matching: find.text(label),
      ),
    );
    await _until('local mapping choice', () => choice.evaluate().length == 1);
    expect(tv.bus.blocked, isTrue);
    await tester.ensureVisible(choice);
    await tester.pump(const Duration(milliseconds: 350));
    final focus = Focus.of(tester.element(choice));
    focus.requestFocus();
    await _until('local mapping focus', () => focus.hasPrimaryFocus);
    await tester.sendKeyEvent(
      isAppleTv ? LogicalKeyboardKey.enter : LogicalKeyboardKey.select,
      platform: isAppleTv ? 'ios' : 'android',
    );
  }

  Future<void> recover(
    PlaybackSession s,
    String id, {
    required bool network,
  }) async {
    final host = tv.bus.host;
    if (network) {
      tv.online = false;
      host.networkChanged();
    } else {
      phone.bus.setForeground(false);
    }
    await _until(
      'controller offline',
      () =>
          host.onlineCount == 0 &&
          !client.connected &&
          (!network || !host.listening),
    );
    final before = s.player.state.position;
    await _until(
      'independent TV playback',
      () =>
          s.player.state.playing &&
          !s.player.state.buffering &&
          s.player.state.position > before + const Duration(seconds: 1),
    );
    if (network) {
      tv.online = true;
      host.networkChanged();
      await _until('restored loopback listener', () => host.listening);
      phone.bus.client.networkChanged();
    } else {
      phone.bus.setForeground(true);
    }
    await _until(
      'fresh playback snapshot',
      () =>
          client.connected &&
          playback['playbackId'] == id &&
          playback['playing'] == true &&
          (playback['positionMs'] as int? ?? 0) > before.inMilliseconds,
      seconds: 30,
    );
    expect(identical(session, s), isTrue);
    expect(tv.approvals, 1);
  }

  Future<Json> play(Server local, Server remote, String path) async {
    final mapped = local.fileSource!.root.isNotEmpty;
    final localPath = mapped ? RemotePath.name(path) : path;
    final item = await phone.index(remote, path);
    final indexed = await tv.index(local, localPath);
    expect(indexed.id, isNot(item.id));
    final reference = await describeMedia(
      phone.app,
      remote,
      item,
      null,
      phone.work,
    );
    expect(reference.path, path);
    expect(reference.matches(local), !mapped);
    final payload = {'reference': reference.data, 'restart': true};
    final encoded = jsonEncode(payload);
    for (final secret in ['fixture-pass', '127.0.0.1', remote.id, item.id]) {
      expect(encoded.contains(secret), isFalse);
    }
    final start = Stopwatch()..start();
    final bytes = tv.reads.bytes;
    final phoneBytes = phone.reads.bytes;
    final launch = client.send('media.play', payload);
    // Surface command failures immediately while waiting for physical choices.
    Future<void> prepare() async {
      if (mapped) {
        await choose('${local.name} · ${local.userName} · ${local.protocol}');
        await choose(localPath);
      }
      await _until('PlayerPage session', () => session != null, seconds: 45);
      if (session!.player.platform case final NativePlayer mpv) {
        if ((Platform.isIOS || isAppleTv) &&
            (const bool.fromEnvironment('FILE_TEST_HEADLESS_AUDIO') ||
                Platform.environment.containsKey('SIMULATOR_DEVICE_NAME'))) {
          await mpv.setProperty('ao', 'null');
        }
        await mpv.setProperty('mute', 'yes');
      }
    }

    await Future.wait<void>([
      launch.then<void>((_) {}),
      prepare(),
    ], eagerError: true);
    final id = (await launch)['playbackId'] as String;
    final s = session!;
    int position() => s.player.state.position.inMilliseconds;
    final (width, height) = _clips[path]!;
    await _until('native video and remote clock', () {
      if (s.error != null) fail('Decoder failure (${s.error.runtimeType})');
      final state = s.player.state;
      return s.ready &&
          s.hasValidPosition &&
          state.playing &&
          !state.buffering &&
          (state.width ?? state.videoParams.dw) == width &&
          (state.height ?? state.videoParams.dh) == height &&
          playback['playbackId'] == id &&
          playback['playing'] == true &&
          position() > 150;
    }, seconds: 45);
    final outputMs = start.elapsedMilliseconds;
    expect(tv.bus.player!.server.id, local.id);
    expect(tv.bus.player!.item.id, indexed.id);
    expect(tv.app.files.playing, isTrue);
    expect(s.source?['Path'], localPath);
    expect(s.source?['Id'], indexed.sources.single['Id']);
    expect(s.source?['SupportsTranscoding'], false);
    expect(tv.reads.path, localPath);
    expect(tv.reads.bytes, greaterThan(bytes));
    final streams = objects(s.source?['MediaStreams']);
    if (path.endsWith('TrueHD.mkv')) {
      expect(streams.map((e) => e['Codec']), contains('truehd'));
    }
    if (path.endsWith('Dolby.mkv')) expect(streams.first['DvProfile'], 8);
    if (path.endsWith('HDR10.mkv') || path.endsWith('UHD.mkv')) {
      expect(streams.first['VideoRangeType'], 'HDR10');
    }
    final args = {'playbackId': id};
    final window = <String, int>{};
    if (path == _film || path == _pattern) {
      await client.send('playback.setPlaying', {...args, 'playing': false});
      await _until(
        'pause',
        () => !s.player.state.playing && playback['playing'] == false,
      );
      final paused = position();
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect((position() - paused).abs(), lessThan(300));
      final target = path == _film ? 30000 : 90000;
      await client.send('playback.seek', {...args, 'positionMs': target});
      await _until(
        'paused seek',
        () =>
            (position() - target).abs() < 2200 &&
            ((playback['positionMs'] as int? ?? 0) - target).abs() < 2200,
      );
      await client.send('playback.setPlaying', {...args, 'playing': true});
      await _until(
        'resume',
        () =>
            s.player.state.playing &&
            playback['playing'] == true &&
            position() > target + 500,
      );
      if (path == _film) {
        await recover(s, id, network: false);
        await recover(s, id, network: true);
      } else {
        final before = position();
        final at = start.elapsedMilliseconds;
        await _until('high bitrate playback', () => position() > before + 5000);
        window['wallMs'] = start.elapsedMilliseconds - at;
        window['advancedMs'] = position() - before;
      }
    } else {
      final before = position();
      await _until('advanced media clock', () => position() > before + 400);
    }
    expect(phone.reads.bytes, phoneBytes);
    expect(s.transcode, isFalse);
    expect(s.bitrate, isNull);
    expect(s.reportBody()['PlayMethod'], 'DirectPlay');
    expect(s.error, isNull);
    final result = <String, dynamic>{
      'protocol': local.protocol,
      'sample': RemotePath.name(path),
      'mapped': mapped,
      'outputMs': outputMs,
      if (window.isNotEmpty) 'highBitrateWindow': window,
      'positionMs': position(),
      'streamBytes': tv.reads.bytes - bytes,
      'sourceCodecs': streams.map((e) => e['Codec']).toList(),
      'sourceRange': streams.firstOrNull?['VideoRangeType'],
      'sourceDvProfile': streams.firstOrNull?['DvProfile'],
      'backend': s.applePlayer != null
          ? 'apple'
          : s.androidDolby != null
          ? 'androidDolby'
          : s.tvSurface?.attached == true
          ? 'tvSurface'
          : 'texture',
    };
    await client.send('playback.stop', args);
    await _until(
      'TV playback teardown',
      () =>
          page.evaluate().isEmpty &&
          !tv.app.files.playing &&
          tv.bus.player == null &&
          playback.isEmpty,
    );
    expect(tester.takeException(), isNull);
    return result;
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
    'Connect file launch, local ranges and socket recovery',
    (tester) async {
      if (isAppleTv) {
        await Glass.initialize();
      } else {
        expect(await TvMode.detectAndroidTv(), isTrue);
        MediaKit.ensureInitialized();
      }
      final tv = ConnectFileDevice(), phone = ConnectFileDevice();
      await phone.start(tv: false);
      await tv.start(tv: true);
      final nav = GlobalKey<NavigatorState>();
      final bridge = ConnectMediaBridge(tv.bus, () => nav.currentState);
      addTearDown(() async {
        bridge.dispose();
        await tester.pumpWidget(const SizedBox.shrink());
      });
      final runs = <Json>[];
      binding.reportData ??= {};
      binding.reportData!['connect_files'] = {
        'tv': isAppleTv ? 'tvOS' : 'Android TV',
        'runs': runs,
      };
      final run = _Run(tester, tv, phone);
      final davPhone = await phone.mount(false);
      final davTv = await tv.mount(false);
      await tester.pumpWidget(
        JellumeApp(app: tv.app, television: !isAppleTv, appleTv: isAppleTv),
      );
      final shell = find.byType(MobileShell);
      await _until('TV shell', () => shell.evaluate().isNotEmpty);
      // Keep the app's public listener disabled. Scope the real media bridge
      // and all routes it pushes to a separate loopback-only navigator.
      unawaited(
        Navigator.of(tester.element(shell)).push<void>(
          MaterialPageRoute(
            builder: (_) => ConnectScope(
              bus: tv.bus,
              child: Navigator(
                key: nav,
                onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (_) => const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
      await _until('TV navigator', () => nav.currentState != null);
      await tv.bus.host.enable();
      await tv.bus.host.showPairing();
      final link = tv.bus.host.link!;
      expect(link.host, '127.0.0.1');
      await phone.bus.client.pair(link.toString());
      tv.bus.host.hidePairing();
      expect(phone.bus.client.permissions, unorderedEquals(connectPermissions));

      Future<void> exercise(Server local, Server remote, String path) async {
        expect(local.id, isNot(remote.id));
        debugPrint(
          'CONNECT_FILES_START ${local.protocol} ${RemotePath.name(path)}',
        );
        final report = await run.play(local, remote, path);
        runs.add(report);
        debugPrint('CONNECT_FILES_NATIVE ${jsonEncode(report)}');
      }

      await exercise(davTv, davPhone, _film);
      final smbPhone = await phone.mount(true);
      final mounted = await tv.mount(true, root: _folder);
      await exercise(mounted, smbPhone, _film);
      if (_advanced) {
        final smbTv = await tv.mount(true);
        for (final path in _clips.keys.where((p) => p != _film)) {
          for (final (local, remote) in [
            (davTv, davPhone),
            (smbTv, smbPhone),
          ]) {
            await tv.app.select(local);
            await phone.app.select(remote);
            await exercise(local, remote, path);
          }
        }
      }
      expect(runs, hasLength(_clips.length * 2));
      await phone.bus.client.disconnect();
      await tv.bus.host.disable();
    },
    skip: !_enabled,
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
