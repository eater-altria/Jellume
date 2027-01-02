part of '../strm_playback_native_test.dart';

// CONNECT_STRM=true adds a second test on the isolated Android TV AVD or
// tvOS simulator. The same loopback proxy serves all synthetic media roles.
const _detail = '/library/emby/Users/u/Items/demo';
const _serverStream = '/library/emby/Videos/demo/stream';
const _phoneToken = 'synthetic-strm-controller';

Future<void> _verifyConnectStrmTarget() async {
  if (Platform.isAndroid) {
    final process = await File('/proc/self/cmdline').readAsBytes();
    if (utf8.decode(process.takeWhile((b) => b != 0).toList()) !=
            'app.altriayu.jellume.performance' ||
        !await TvMode.detectAndroidTv()) {
      fail('Connect STRM requires the isolated Android TV test APK');
    }
    Future<String> prop(String name) async {
      final result = await Process.run('/system/bin/getprop', [name]);
      return result.exitCode == 0 ? result.stdout.toString().trim() : '';
    }

    final emulated =
        await prop('ro.kernel.qemu') == '1' ||
        await prop('ro.boot.qemu') == '1' ||
        await prop('ro.hardware') == 'ranchu';
    if (!emulated ||
        await prop('ro.boot.qemu.avd_name') != 'Jellume_Connect_TV') {
      fail('Dedicated Connect TV AVD required');
    }
    return;
  }
  if (!isAppleTv) fail('Connect STRM requires a TV simulator');
  final simulator =
      Platform.environment['SIMULATOR_UDID']?.toLowerCase() ??
      RegExp(r'/coresimulator/devices/([0-9a-f-]{36})/data/')
          .firstMatch(
            '${Directory.systemTemp.path} ${Platform.resolvedExecutable}'
                .toLowerCase(),
          )
          ?.group(1);
  const expected = String.fromEnvironment('CONNECT_STRM_SIMULATOR');
  if (simulator == null ||
      !RegExp(r'^[0-9a-f-]{36}$').hasMatch(simulator) ||
      expected.isNotEmpty && simulator != expected.toLowerCase()) {
    fail('Dedicated tvOS simulator required');
  }
}

MediaItem _strmItem(Json source) => MediaItem({
  'Id': 'demo',
  'Name': 'Synthetic STRM',
  'Type': 'Movie',
  'MediaType': 'Video',
  'RunTimeTicks': 600000000,
  'MediaSources': [
    {...source, 'Id': 'other', 'Path': 'http://192.168.1.27:8080/wrong'},
    source,
  ],
});

Future<void> _untilStrm(String stage, bool Function() ready) async {
  final elapsed = Stopwatch()..start();
  while (!ready()) {
    if (elapsed.elapsed > const Duration(seconds: 30)) {
      fail('Timed out during $stage');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<ConnectService> _strmService(Server origin, {required bool tv}) async {
  SharedPreferences.setMockInitialValues({});
  final server = Server(
    id: tv ? origin.id : 'mobile-strm-row',
    name: origin.name,
    address: origin.address,
    protocol: origin.protocol,
    userId: origin.userId,
    userName: origin.userName,
    token: tv ? origin.token : _phoneToken,
    deviceId: tv ? origin.deviceId : 'mobile-strm-device',
    remoteServerId: 'stable-strm-server',
  );
  final app =
      AppState(await SharedPreferences.getInstance(), secure: ConnectVault())
        ..servers = [server]
        ..activeId = server.id
        ..settings.addAll({
          'autoFullscreenOnPlay': false,
          'danmakuEnabled': false,
          'rememberAudioTrack': false,
          'rememberSubtitle': false,
          'preferredSubtitleLanguage': 'off',
          'externalSubtitleRule': 'none',
        });
  late final ConnectService service;
  service = ConnectService(
    app,
    television: tv,
    appleTv: tv && isAppleTv,
    platform: FixturePlatform(),
    interfaces: () async => [InternetAddress.loopbackIPv4],
    loopback: true,
    approve: (request) async =>
        tv && service.host.address == '127.0.0.1' && !request.inputOnly
        ? ConnectDecision.once
        : ConnectDecision.deny,
  );
  try {
    await service.start();
    return service;
  } catch (_) {
    service.dispose();
    app.dispose();
    rethrow;
  }
}

void _assertSafeStrm(Json data) {
  final encoded = jsonEncode(data);
  // Only boolean assertions so a failed test never prints a message body.
  for (final field in [
    '://',
    '192.168.1.27',
    '/strm',
    '/cdn',
    'sig=test',
    'fixture-token',
    _phoneToken,
    'fixture-device',
    'mobile-strm-device',
  ]) {
    expect(
      encoded.contains(field),
      isFalse,
      reason: 'Unexpected STRM data on the control channel',
    );
  }
}

Future<Json> _exerciseConnectStrm(
  WidgetTester tester,
  Server origin,
  Json source,
  void Function(bool) blockDirect,
  List<String> requests,
  List<Json> progress,
  List<String> ranged,
) async {
  final tv = await _strmService(origin, tv: true);
  addTearDown(tv.app.dispose);
  addTearDown(tv.dispose);
  final nav = GlobalKey<NavigatorState>();
  final bridge = ConnectMediaBridge(tv, () => nav.currentState);
  final page = find.byType(PlayerPage);
  PlaybackSession? session() => page.evaluate().isEmpty
      ? null
      : (tester.state(page) as dynamic).session as PlaybackSession?;
  addTearDown(() async {
    bridge.dispose();
    await session()?.stop();
    await tester.pumpWidget(const SizedBox.shrink());
  });
  final theme = createAppTheme(Colors.white, Brightness.light);
  await tester.pumpWidget(
    AppScope(
      state: tv.app,
      child: TvMode(
        enabled: true,
        appleTv: isAppleTv,
        lightweightRendering: true,
        reduceMotion: true,
        child: ConnectScope(
          bus: tv,
          child: MaterialApp(
            theme: tvTheme(theme, lightweightRendering: true),
            navigatorKey: nav,
            home: const Scaffold(),
          ),
        ),
      ),
    ),
  );
  final local = tv.app.active!;
  expect(tv.app.strmPlaybackMode(local), StrmPlaybackMode.auto);
  final runs = <Json>[];
  for (final denied in [false, true]) {
    blockDirect(denied);
    final begin = requests.length, ranges = ranged.length;
    final phone = await _strmService(origin, tv: false);
    final client = phone.client;
    late final PlaybackSession owner;
    late final String id;
    try {
      final remote = phone.app.active!;
      expect(local.id == remote.id, isFalse);
      expect(local.remoteServerId, remote.remoteServerId);
      expect(local.userId, remote.userId);
      expect(local.token == remote.token, isFalse);
      expect(identical(phone.app.preferences, tv.app.preferences), isFalse);
      await tv.host.showPairing();
      final link = tv.host.link!;
      expect(link.host, '127.0.0.1');
      await client.pair(link.toString());
      tv.host.hidePairing();
      expect(tv.host.onlineCount, 1);
      final scope = RequestScope();
      final ref = await describeMedia(
        phone.app,
        remote,
        _strmItem(source),
        'selected',
        scope,
      );
      scope.cancel();
      final payload = <String, dynamic>{'reference': ref.data, 'restart': true};
      _assertSafeStrm(payload);
      expect(ref.data['version'], matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(ref.data.containsKey('path'), false);
      final result = await client.send('media.play', payload);
      _assertSafeStrm(result);
      id = result['playbackId'] as String;
      Json snapshot() => object(client.state['playback']);
      await _untilStrm(
        'TV first motion',
        () =>
            session()?.connectStarted == true &&
            snapshot()['playbackId'] == id &&
            snapshot()['playing'] == true &&
            snapshot()['seekable'] == true,
      );
      owner = session()!;
      expect(owner.connectLaunch, isTrue);
      expect(owner.server.id, local.id);
      expect(owner.source?['Id'], 'selected');
      expect(owner.transcode, isFalse);
      expect(owner.bitrate, isNull);
      expect(owner.reportBody()['PlayMethod'], 'DirectPlay');
      expect(snapshot()['seekable'], isTrue);
      await client.send('playback.seek', {
        'playbackId': id,
        'positionMs': 31000,
      });
      await _untilStrm('remote seek and state feedback', () {
        final state = owner.player.state;
        return owner.connectStarted &&
            state.position.inMilliseconds >= 32000 &&
            (state.width ?? state.videoParams.dw) == 1280 &&
            (state.height ?? state.videoParams.dh) == 720 &&
            snapshot()['playbackId'] == id &&
            number(snapshot()['positionMs']) >= 31000;
      });
      _assertSafeStrm(client.state);
      _assertSafeStrm(await client.send('media.current', {'playbackId': id}));
      expect(phone.player, isNull);
      expect(phone.localPlayback.value, isFalse);
    } finally {
      // Destroy the entire controller endpoint without issuing a remote stop.
      phone.dispose();
      phone.app.dispose();
    }
    await _untilStrm('controller teardown', () => tv.host.onlineCount == 0);
    final previous = owner.player.state.position;
    await _untilStrm(
      'TV motion after phone exit',
      () =>
          owner.connectStarted &&
          owner.player.state.position > previous + const Duration(seconds: 1),
    );
    expect(identical(session(), owner), isTrue);
    expect(tv.player?.playbackId, id);
    expect(owner.error, isNull);
    owner.reportProgress();
    await _untilStrm(
      'independent Emby progress',
      () => progress.any(
        (p) =>
            p['PlaySessionId'] == owner.playSessionId &&
            p['MediaSourceId'] == 'selected' &&
            p['PlayMethod'] == 'DirectPlay' &&
            number(p['PositionTicks']) > previous.inMicroseconds * 10,
      ),
    );
    await tv.player!.close();
    await _untilStrm(
      'TV route teardown',
      () =>
          tv.player == null &&
          page.evaluate().isEmpty &&
          !nav.currentState!.canPop(),
    );
    final calls = requests.skip(begin).toList();
    final mediaPath = denied ? _serverStream : '/cdn';
    expect(calls.where((p) => p == _detail), hasLength(1));
    expect(calls.where((p) => p.endsWith('/PlaybackInfo')), hasLength(1));
    expect(
      calls.where((p) => p.endsWith('/Sessions/Playing/Stopped')),
      hasLength(1),
    );
    expect(calls.contains('/strm'), isTrue);
    if (denied) expect(calls.where((p) => p == '/strm'), hasLength(1));
    expect(calls.contains('/cdn'), !denied);
    expect(calls.contains(_serverStream), denied);
    final reads = ranged.skip(ranges).where((p) => p == mediaPath).length;
    expect(reads, greaterThan(0));
    expect(tester.takeException(), isNull);
    runs.add({
      'route': denied ? 'staticFallback' : 'direct',
      'rangeReads': reads,
      'original': true,
      'seekMs': 31000,
      'continuedAfterDisconnect': true,
    });
  }
  await tv.host.disable();
  return {'platform': Platform.operatingSystem, 'runs': runs};
}
