import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/connect/connect.dart';
import 'package:jellume/core/connect/platform.dart';
import 'package:jellume/core/connect/security.dart';
import 'package:jellume/core/connect/transport.dart';

import 'support/connect_fixture.dart';
import 'support/connect_wire.dart';

class _AndroidPlatform extends FixturePlatform {
  @override
  bool get supportsMediaSession => true;
}

void main() {
  connectTestBinding();

  test(
    'native policy denial does not revoke QR access or the active controller',
    () async {
      final publish = FixturePlatform();
      final browse = FixturePlatform();
      final tv = await connectFixture(host: true, platform: publish);
      final phone = await connectFixture(platform: browse);
      await tv.host.showPairing();
      final link = tv.host.link!;
      await publish.handler!('discoveryFailed', {'denied': true});
      expect(tv.host.localNetworkDenied, isTrue);
      expect(tv.host.link, link);
      expect(tv.host.listening, isTrue);
      expect(publish.calls.last, 'stopAdvertising');
      await phone.client.discover();
      await browse.handler!('discoveryFailed', {'denied': true});
      expect(phone.client.localNetworkDenied, isTrue);
      expect(phone.client.status, ConnectStatus.error);
      expect(browse.calls.last, 'stopDiscovery');
      await tv.host.enable();
      expect(tv.host.localNetworkDenied, isFalse);
      expect(publish.calls.last, 'advertise');
      await phone.client.discover();
      expect(phone.client.localNetworkDenied, isFalse);
      await phone.client.pair(tv.host.link.toString());
      await phone.client.discover();
      await browse.handler!('discoveryFailed', {'denied': true});
      await publish.handler!('discoveryFailed', {'denied': true});
      expect(phone.client.localNetworkDenied, isTrue);
      expect(phone.client.connected, isTrue);
      expect(tv.host.onlineCount, 1);
      await phone.client.disconnect();
      await tv.host.disable();
    },
  );

  test('100 bind, pairing and shutdown cycles release listeners, sockets and timers', () async {
    final platform = FixturePlatform();
    final tv = await connectFixture(host: true, platform: platform);
    final timers = <Timer>[];
    final allocated = <int>{};
    await runZoned(
      () async {
        for (var i = 0; i < 100; i++) {
          await tv.host.enable();
          await tv.host.showPairing();
          final uri = tv.host.link!;
          allocated.add(uri.port);
          final peer = await WireController.connect(uri);
          await peer.open(uri);
          expect(tv.host.onlineCount, 1);
          await tv.host.disable();
          await peer.close();
          expect(tv.host.listening, isFalse);
          expect(tv.host.onlineCount, 0);
          expect(tv.host.devices, isEmpty);
        }
      },
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          final timer = parent.createTimer(zone, duration, callback);
          timers.add(timer);
          return timer;
        },
        createPeriodicTimer: (self, parent, zone, duration, callback) {
          final timer = parent.createPeriodicTimer(zone, duration, callback);
          timers.add(timer);
          return timer;
        },
      ),
    );
    for (final port in allocated) {
      await expectLater(
        Socket.connect(InternetAddress.loopbackIPv4, port),
        throwsA(isA<SocketException>()),
      );
    }
    await until(() => timers.every((timer) => !timer.isActive), seconds: 7);
    expect(platform.calls.where((v) => v == 'advertise'), hasLength(100));
    expect(platform.calls.where((v) => v == 'stopAdvertising'), hasLength(100));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('temporary approval, closing the window, explicit off and restore are independent', () async {
    final tv = await connectFixture(host: true);
    await tv.host.showPairing();
    tv.host.hidePairing();
    expect(tv.host.listening, isFalse);
    tv.setForeground(false);
    tv.setForeground(true);
    expect(tv.host.listening, isFalse);
    await tv.host.showPairing();
    final client = (await connectFixture()).client;
    await client.pair(tv.host.link.toString());
    tv.host.hidePairing();
    expect(tv.host.listening, isTrue);
    expect(tv.app.preferences.getBool('connect.enabled'), isNot(true));
    await client.disconnect();
    await until(() => !tv.host.listening);
    await tv.host.disable();
    await tv.host.showPairing();
    expect(tv.host.link, isNull);
    expect(tv.host.enabled, isFalse);
    await tv.host.enable();
    expect(tv.host.link, isNotNull);
    await tv.host.disable();
  });

  test(
    'a late decision cannot restore a cancelled approval or a closed host',
    () async {
      final waiting = Completer<ConnectApproval>();
      final decision = Completer<ConnectDecision>();
      final tv = await connectFixture(
        host: true,
        approve: (request) {
          waiting.complete(request);
          return decision.future;
        },
      );
      final controller = (await connectFixture()).client;
      await tv.host.showPairing();
      final attempt = expectLater(
        controller.pair(tv.host.link.toString()),
        throwsA(isA<ConnectFailure>()),
      );
      final request = await waiting.future;
      await tv.host.disable();
      expect(request.scope.cancelled, isTrue);
      decision.complete(ConnectDecision.always);
      await attempt;
      expect(tv.host.devices, isEmpty);
      expect(tv.host.onlineCount, 0);
      expect(controller.connected, isFalse);
    },
  );

  test('authorization storage failure cannot reactivate a revoked record on restart', () async {
    final vault = ConnectVault();
    final tv = await connectFixture(
      host: true,
      vault: vault,
      approve: (_) async => ConnectDecision.always,
    );
    final client = (await connectFixture()).client;
    await tv.host.showPairing();
    await client.pair(tv.host.link.toString());
    final id = tv.host.devices.single.id;
    vault.fail = true;
    await expectLater(tv.host.revoke(id), failsWith('storage'));
    expect(tv.host.listening, isFalse);
    expect(tv.host.devices, isEmpty);
    expect(tv.app.preferences.getBool('connect.invalidated'), isTrue);
    vault.fail = false;
    final restarted = await connectFixture(
      host: true,
      vault: vault,
      preferences: tv.app.preferences,
    );
    await restarted.host.enable();
    expect(restarted.host.devices, isEmpty);
    expect(jsonDecode(vault.values['connect.host.v1']!)['records'], isEmpty);
    expect(tv.app.preferences.getBool('connect.invalidated'), isNull);
    await restarted.host.disable();
  });

  test(
    'missing pinned interface waits for selection before listening',
    () async {
      final platform = FixturePlatform();
      final tv = await connectFixture(host: true, platform: platform);
      await tv.app.preferences.setString('connect.interface', 'eth0/IPv4');
      await tv.host.showPairing();
      expect(tv.host.addresses, [InternetAddress.loopbackIPv4.address]);
      expect(tv.host.errorCode, 'selectNetwork');
      expect(tv.host.listening, isFalse);
      expect(tv.host.link, isNull);
      expect(platform.calls, isNot(contains('advertise')));
      await tv.host.enable(address: tv.host.addresses.single);
      expect(tv.host.errorCode, isNull);
      expect(tv.host.listening, isTrue);
      expect(tv.host.link, isNotNull);
      expect(platform.calls, contains('advertise'));
      await tv.host.disable();
    },
  );

  test('temporary network isolation and explicit interface loss never move a listener to another adapter', () async {
    var interfaces = <InternetAddress>[];
    final platform = FixturePlatform()..denied = true;
    final tv = await connectFixture(
      host: true,
      platform: platform,
      interfaces: () async => interfaces,
    );
    await tv.host.showPairing();
    expect(tv.host.listening, isFalse);
    expect(tv.host.errorCode, 'noNetwork');
    interfaces = [InternetAddress.loopbackIPv4];
    await platform.handler!('networkChanged', {});
    await until(() => tv.host.link != null);
    await tv.host.enable(address: '127.0.0.1');
    final client = (await connectFixture()).client;
    await client.pair(tv.host.link.toString());
    expect(client.connected, isTrue);
    interfaces = [InternetAddress.loopbackIPv6];
    tv.host.networkChanged();
    await until(() => !tv.host.listening);
    expect(tv.host.address, isNull);
    await tv.host.disable();
  });

  test('IPv6 endpoint and temporary socket recovery obtain a fresh snapshot without replay', () async {
    final tv = await connectFixture(
      host: true,
      interfaces: () async => [InternetAddress.loopbackIPv6],
    );
    final phone = await connectFixture();
    await tv.host.showPairing();
    final link = tv.host.link!;
    expect(link.host, '::1');
    final commands = <String>[];
    tv.bind('navigation', (c) {
      commands.add(c.action);
      return {};
    });
    tv.publish('navigation', {
      'page': 'home',
      'revision': 0,
      'actions': ['right'],
    });
    await phone.client.pair('$link');
    await phone.client.send('navigation.key', {'key': 'right', 'revision': 0});
    phone.setForeground(false);
    expect(phone.client.status, ConnectStatus.suspended);
    await until(() => tv.host.onlineCount == 0);
    tv.publish('navigation', {
      'page': 'detail',
      'revision': 2,
      'actions': ['left'],
    });
    phone.setForeground(true);
    await until(() => phone.client.connected);
    expect(phone.client.state['navigation']['page'], 'detail');
    expect(commands, ['navigation.key']);
    await tv.host.disable();
  });

  test('Android remote session retains playback priority only while no local player is active', () async {
    final tv = await connectFixture(host: true);
    final platform = _AndroidPlatform();
    final phone = await connectFixture(platform: platform);
    final calls = <String>[];
    tv.bind('playback', (c) {
      calls.add(c.action);
      return {};
    });
    tv.publish('playback', {
      'playbackId': 'tv-player',
      'title': '合成影片',
      'actions': ['playback.setPlaying'],
      'playing': true,
      'rate': 1,
    });
    await tv.host.showPairing();
    await phone.client.pair(tv.host.link.toString());
    expect(platform.calls, contains('nowPlaying'));
    phone.setForeground(false);
    expect(phone.client.connected, isTrue);
    Future<void> key(String id) => platform.handler!('command', {
      'action': 'playback.setPlaying',
      'payload': {'playing': false, 'playbackId': id},
    });
    await key('old');
    await key('tv-player');
    expect(calls, ['playback.setPlaying']);
    phone.setForeground(true);
    phone.setLocalPlayback(true);
    expect(platform.calls, contains('clearNowPlaying'));
    await key('tv-player');
    expect(calls, hasLength(1));
    phone.setLocalPlayback(false);
    expect(platform.calls.last, 'nowPlaying');
    await tv.host.disable();
  });

  test('a TV-initiated disconnect is not undone on network changes; discovery refresh clears stale rows', () async {
    final tv = await connectFixture(
      host: true,
      approve: (_) async => ConnectDecision.always,
    );
    final platform = FixturePlatform();
    final phone = await connectFixture(platform: platform);
    await tv.host.showPairing();
    await phone.client.pair(tv.host.link.toString());
    tv.host.disconnect(tv.host.devices.single.id);
    await until(() => phone.client.status == ConnectStatus.disconnected);
    phone.client.networkChanged();
    expect(phone.client.status, ConnectStatus.disconnected);
    expect(phone.app.preferences.getString('connect.last'), isNull);
    await phone.client.discover();
    await platform.handler!('found', {
      'name': '附近电视',
      'id': randomId(),
      'address': '10.0.0.2',
      'port': 5512,
      'version': 1,
    });
    expect(phone.client.devices, hasLength(2));
    await phone.client.discover();
    expect(phone.client.devices, hasLength(1));
    expect(platform.calls.where((m) => m == 'discover'), hasLength(2));
    await platform.handler!('discoveryFailed', {});
    expect(phone.client.errorCode, 'network');
    await tv.host.disable();
  });

  for (final change in ['stop', 'local', 'revoke']) {
    test('Android background controls drop the session on $change', () async {
      final tv = await connectFixture(host: true);
      final phone = await connectFixture(platform: _AndroidPlatform());
      tv.publish('playback', {
        'playbackId': 'a',
        'title': 'TV',
        'playing': true,
        'actions': ['playback.setPlaying'],
      });
      await tv.host.showPairing();
      await phone.client.pair(tv.host.link.toString());
      phone.setForeground(false);
      expect(phone.client.connected, isTrue);
      switch (change) {
        case 'stop':
          tv.publish('playback', null);
        case 'local':
          phone.setLocalPlayback(true);
        case 'revoke':
          await tv.host.grant(tv.host.devices.single.id, {
            ConnectPermission.navigation,
            ConnectPermission.playbackInfo,
          });
      }
      await until(() => phone.client.status == ConnectStatus.suspended);
      await until(() => tv.host.onlineCount == 0);
      expect(phone.client.state, isEmpty);
      expect(tv.technical.value, isFalse);
      await tv.host.disable();
    });
  }

  test(
    'bounded controller window rejects excess work; disconnect releases owners',
    () async {
      final tv = await connectFixture(host: true);
      final client = (await connectFixture()).client;
      final ready = Completer<void>();
      var released = 0;
      tv.bind('navigation', (command) async {
        if (!ready.isCompleted) ready.complete();
        await command.scope.whenCancelled;
        return {};
      }, disconnected: (_) => released++);
      await tv.host.showPairing();
      await client.pair(tv.host.link.toString());
      final calls = [
        for (var i = 0; i < connectPendingLimit; i++)
          expectLater(client.send('navigation.key'), failsWith('disconnected')),
      ];
      await ready.future;
      await expectLater(client.send('navigation.key'), failsWith('busy'));
      await client.disconnect();
      await Future.wait(calls);
      await until(() => released == 1);
      await tv.host.disable();
    },
  );

  testWidgets('a QR returned while hidden is not used before resume', (
    tester,
  ) async {
    const channel = MethodChannel('app.altriayu.jellume/connect');
    final messenger = tester.binding.defaultBinaryMessenger;
    final result = Completer<String>();
    messenger.setMockMethodCallHandler(channel, (_) => result.future);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final link =
        'http://192.168.1.9:5080/connect#${encodeConnect(randomBytes(32))}';
    var done = false;
    final scan = ConnectPlatform.scan().then((data) {
      done = true;
      return data;
    });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    result.complete(link);
    await tester.pump();
    expect(done, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(done, isTrue);
    expect(await scan, link);
    expect(connectLink(link).address.host, '192.168.1.9');
  });
}
