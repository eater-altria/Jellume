import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/connect/connect.dart';
import 'package:jellume/core/connect/platform.dart';
import 'package:jellume/core/connect/service.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/playback_window.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/connect_fixture.dart'
    show ConnectVault, FixturePlatform, connectFixture, until;

// Run only through tool/connect_system_media_check.py. The driver verifies
// the AVD and this process before allowing any Android media controls.
const _port = int.fromEnvironment('CONNECT_MEDIA_PORT');
const _nonce = String.fromEnvironment('CONNECT_MEDIA_NONCE');
const _package = 'app.altriayu.jellume.performance';

Future<Future<void> Function(String)> _driver() async {
  if (!Platform.isAndroid ||
      _port < 1024 ||
      _port > 65535 ||
      !RegExp(r'^[a-f0-9]{32}$').hasMatch(_nonce)) {
    fail('Use the dedicated Android Connect media runner');
  }
  final process = await File('/proc/self/cmdline').readAsBytes();
  if (utf8.decode(process.takeWhile((byte) => byte != 0).toList()) !=
      _package) {
    fail('The isolated performance APK is required');
  }
  final socket = await Socket.connect(
    InternetAddress.loopbackIPv4,
    _port,
    timeout: const Duration(seconds: 5),
  );
  final replies = StreamIterator<String>(
    utf8.decoder.bind(socket).transform(const LineSplitter()),
  );
  addTearDown(() async {
    socket.destroy();
    await replies.cancel();
  });
  Future<void> step(String name) async {
    socket.writeln(name == 'hello' ? 'hello $_nonce $pid' : name);
    await socket.flush();
    if (!await replies.moveNext().timeout(const Duration(seconds: 35)) ||
        replies.current != 'ok $name') {
      fail('Android session check failed during $name');
    }
  }

  await step('hello');
  return step;
}

/// Only the TV's media is synthetic. Commands reach this handler through
/// the authenticated socket, after Android delivers a session callback.
class _Tv {
  _Tv(this.service);
  final ConnectService service;
  final commands = <ConnectCommand>[];
  bool playing = true;
  int instance = 1, position = 11000;
  bool get second => instance.isEven;
  String get id => 'instance-$instance';
  String get title => 'Fixture ${second ? 'B' : 'A'} $pid';

  void publish() {
    service.publish('playback', {
      'playbackId': id,
      'title': title,
      'subtitle': 'Loopback',
      'durationMs': 180000,
      'positionMs': position,
      'rate': 1.25,
      'playing': playing,
      'seekable': true,
      'hasPrevious': second,
      'hasNext': !second,
      'actions': [
        'playback.setPlaying',
        'playback.seek',
        if (second) 'playback.previous' else 'playback.next',
      ],
    });
  }

  Json receive(ConnectCommand command) {
    command.check();
    commands.add(command);
    if (command.payload['playbackId'] != id) {
      throw const ConnectFailure('stale');
    }
    switch (command.action) {
      case 'playback.setPlaying':
        playing = command.payload['playing'] as bool;
      case 'playback.next' when !second:
      case 'playback.previous' when second:
        instance++;
        position = second ? 23000 : 11000;
      default:
        throw const ConnectFailure('unsupported');
    }
    publish();
    return {};
  }

  Future<void> synced(ConnectController client) => until(() {
    final value = object(client.state['playback']);
    return client.connected &&
        value['playbackId'] == id &&
        value['title'] == title &&
        value['positionMs'] == position &&
        value['playing'] == playing &&
        value['hasPrevious'] == second &&
        value['hasNext'] == !second;
  });
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  testWidgets('Android remote session publishes and routes system controls', (
    tester,
  ) async {
    final step = await _driver();
    expect(await TvMode.detectAndroidTv(), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    final host = await connectFixture(
      host: true,
      platform: FixturePlatform(),
      approve: (request) async =>
          request.device.type == 'android' && !request.inputOnly
          ? ConnectDecision.once
          : ConnectDecision.deny,
    );
    SharedPreferences.setMockInitialValues({
      'connect.autoDiscover': false,
      'connect.autoReconnect': false,
    });
    final app = AppState(
      await SharedPreferences.getInstance(),
      secure: ConnectVault(),
    );
    addTearDown(app.dispose);
    final phone = ConnectService(
      app,
      television: false,
      loopback: true,
      approve: (_) async => ConnectDecision.deny,
    );
    addTearDown(phone.dispose);
    expect(phone.platform.runtimeType, ConnectPlatform);
    expect(phone.platform.supportsMediaSession, isTrue);
    await phone.start();
    final tv = _Tv(host);
    addTearDown(host.bind('playback', tv.receive));
    await host.host.setName('Fixture TV');
    await host.host.showPairing();
    final link = host.host.link!;
    expect(link.host, '127.0.0.1');
    final client = phone.client;
    await client.pair(link.toString());
    host.host.hidePairing();
    expect(client.connected, isTrue);
    expect(host.host.onlineCount, 1);
    expect(client.device!.name, 'Fixture TV');
    final controller = host.host.devices.single.id;
    await step('idle');
    tv.publish();
    await tv.synced(client);
    await step('published');

    for (final button in ['pause', 'play', 'next', 'previous']) {
      final previousId = tv.id;
      final count = tv.commands.length;
      // No Dart-side command is sent here. The driver targets this APK's
      // session using Android's shell media controller.
      await step(button);
      await until(() => tv.commands.length > count);
      await tv.synced(client);
      expect(tv.commands, hasLength(count + 1));
      final command = tv.commands.last;
      expect(command.deviceId, controller);
      final transport = button == 'pause' || button == 'play';
      expect(
        command.action,
        transport ? 'playback.setPlaying' : 'playback.$button',
      );
      expect(command.payload, {
        'playbackId': previousId,
        if (transport) 'playing': button == 'play',
      });
      expect(tv.playing, button != 'pause');
      expect(tv.second, button == 'next');
      expect(tv.id == previousId, transport);
    }
    expect(tv.instance, 3);

    // Exercise the two priority checks separately. A paused local film
    // owns the playback window without starting audio or a keep-alive.
    final window = PlaybackWindow(
      onTogglePlayback: () => fail('Unexpected PiP action'),
    );
    addTearDown(window.dispose);
    await window.start();
    await window.configure(active: true, playing: false);
    tv.position = 16000;
    tv.publish();
    await tv.synced(client);
    await step('native-local');
    phone.setLocalPlayback(true);
    await window.configure(active: false, playing: false);
    tv.position = 17000;
    tv.publish();
    await tv.synced(client);
    await step('dart-local');
    phone.setLocalPlayback(false);
    await step('restored');
    host.publish('playback', null);
    await until(() => client.connected && client.state['playback'] == null);
    await step('ended');
    tv.publish();
    await tv.synced(client);
    await step('restarted');
    await client.disconnect();
    await until(() => !client.connected && host.host.onlineCount == 0);
    await step('disconnected');
    expect(tv.commands, hasLength(4));
    expect(tv.playing, isTrue);
    await host.host.disable();
    expect(tester.takeException(), isNull);
    binding.reportData ??= {};
    binding.reportData!['connect_system_media'] = {
      'transport': 'loopback',
      'syntheticTv': true,
      'commands': tv.commands.map((command) => command.action).toList(),
      'instances': tv.instance,
      'localPriority': ['native', 'dart'],
    };
    await step('done');
  }, timeout: const Timeout(Duration(minutes: 4)));
}
