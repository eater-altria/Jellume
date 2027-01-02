import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/connect/connect.dart';
import 'package:jellume/core/connect/interfaces.dart';
import 'package:jellume/core/connect/platform.dart';
import 'package:jellume/core/connect/security.dart';
import 'package:jellume/core/connect/state.dart';
import 'package:jellume/core/connect/transport.dart';
import 'package:jellume/l10n/catalog.dart';

import 'support/connect_fixture.dart';
import 'support/connect_wire.dart';

void main() {
  connectTestBinding();
  test(
    'dual-stack LAN is one choice, separate network adapters need consent',
    () {
      expect(ConnectInterfaces.needsSelection([]), isFalse);
      expect(
        ConnectInterfaces.needsSelection(['en0/IPv4', 'en0/IPv6', 'en0/IPv6']),
        isFalse,
      );
      expect(
        ConnectInterfaces.needsSelection(['en0/IPv4', 'en1/IPv4']),
        isTrue,
      );
      expect(
        ConnectInterfaces.needsSelection(['wlan0/IPv4', 'eth0/IPv6']),
        isTrue,
      );
    },
  );

  test('only literal private LAN Connect links, physical interfaces and bounded capabilities', () {
    final secret = encodeConnect(randomBytes(32));
    for (final host in ['192.168.0.5', '10.0.0.1', '172.16.0.1', '[fd00::1]']) {
      expect(
        connectLink('http://$host:5070/connect#$secret').address.port,
        5070,
      );
    }
    for (final host in [
      'example.invalid',
      '10.1',
      '0x7f000001',
      '127.0.0.1',
      '169.254.1.1',
      '[2001:db8::1]',
      '[::1]',
      '10.0.0.1@127.0.0.1',
      '192.168.0.1:65536',
      '192.168.0.1:0',
    ]) {
      expect(
        () => connectLink('http://$host/connect#$secret'),
        throwsA(isA<ConnectFailure>()),
        reason: host,
      );
    }
    const base = 'http://10.0.0.1:5001';
    for (final target in [
      '$base/?key=$secret',
      '$base/#$secret',
      '$base/connect?x=1#$secret',
      '$base/%63onnect#$secret',
      '$base/connect#x',
    ]) {
      expect(() => connectLink(target), throwsA(isA<ConnectFailure>()));
    }
    for (final name in [
      'utun1',
      'pdp_ip0',
      'rmnet_data1',
      'wg0',
      'lo0',
      'tun0',
      'awdl0',
      'llw0',
    ]) {
      expect(ConnectInterfaces.physical(name), isFalse, reason: name);
    }
    for (final name in ['en0', 'eth0', 'wlan0', 'enp7s0', 'wifi1']) {
      expect(ConnectInterfaces.physical(name), isTrue);
    }
    final data = {
      'name': '客厅',
      'id': randomId(),
      'address': '192.168.1.2',
      'version': 1,
      'port': 5236,
      'addresses': ['[not-an-ip]', 'fd00::1', '127.0.0.1', '8.8.8.8'],
    };
    final peer = ConnectEndpoint.parse(data)!;
    expect(peer.alternates.single.host, 'fd00::1');
    expect(ConnectEndpoint.parse({...data, 'id': 'invalid'}), isNull);
    expect(ConnectEndpoint.parse({...data, 'version': 2}), isNull);
    expect(connectAllows(connectPermissions, 'config.save'), isFalse);
    expect(
      connectAllows({ConnectPermission.mediaLaunch}, 'media.enqueue'),
      isFalse,
    );
    for (final key in connectErrors.values) {
      expect(messageCatalog[key], hasLength(3), reason: key);
    }
  });

  test('state projection drops sensitive and undeclared data, deltas are field level', () {
    expect(
      connectSection('input', {'isSensitive': true, 'currentText': 'secret'}),
      isNull,
    );
    expect(connectSection('input', {'currentText': 'secret'}), isNull);
    expect(connectSection('settings', {'password': 'secret'}), isNull);
    final filtered = connectSection('playback', {
      'server': 'example',
      'token': 'secret',
      'subtitle': 'http://private.invalid/',
      'subtitleTracks': [
        {'label': 'file:///secret', 'id': 'redacted', 'Password': 'secret'},
      ],
      'title': 'Test',
      'positionMs': 1,
    })!;
    expect(jsonEncode(filtered), isNot(matches('secret|example|private')));
    final start = <String, dynamic>{
      'playback': filtered,
      'input': {'revision': 3},
    };
    final end = <String, dynamic>{
      'playback': {...filtered, 'positionMs': 1001},
    };
    final delta = connectDelta(start, end);
    expect(delta, {
      'playback': {'positionMs': 1001},
      'input': null,
    });
    expect(applyConnectDelta(start, delta), end);
    expect(connectDelta(end, end), isEmpty);
    expect(connectErrorCode(StateError('account token')), 'failed');
  });

  for (final reason in ['incompatible', 'unauthorized']) {
    test('rejects $reason before invoking the TV approval', () async {
      final tv = await connectFixture(
        host: true,
        approve: (_) async => fail('approval invoked'),
      );
      await tv.host.showPairing();
      final link = tv.host.link!;
      final raw = await WireController.connect(link);
      addTearDown(raw.close);
      await raw.authenticate(
        link,
        version: reason == 'incompatible' ? 2 : 1,
        wrongCode: reason == 'unauthorized',
      );
      expect(await raw.readFrame(), isNull);
      expect(closeError(raw.socket.closeCode), reason);
      expect(tv.host.link, link);
      expect(tv.host.devices, isEmpty);
      await tv.host.disable();
    });
  }

  for (final scenario in [
    'corrupt',
    'duplicate',
    'out-of-order',
    'oversized',
    'text',
  ]) {
    test(
      '$scenario packet terminates only its own session before dispatch',
      () async {
        final tv = await connectFixture(host: true);
        var calls = 0;
        tv.bind('playback', (_) {
          calls++;
          return {};
        });
        await tv.host.showPairing();
        final link = tv.host.link!;
        final raw = await WireController.connect(link);
        addTearDown(raw.close);
        await raw.open(link);
        final packet = await raw.cipher.seal(
          raw.command('playback.next', {'playbackId': 'film'}),
        );
        switch (scenario) {
          case 'corrupt':
            packet.last ^= 1;
            raw.socket.add(packet);
          case 'duplicate':
            raw.socket.add(packet);
            await raw.receive('result');
            raw.socket.add(packet);
          case 'out-of-order':
            await raw.send(raw.command('playback.next', {}));
          case 'oversized':
            raw.socket.add(Uint8List(connectCommandLimit + 1));
          case 'text':
            raw.socket.add(
              '{"messageType":"command","action":"playback.next"}',
            );
        }
        expect(await raw.readFrame(), isNull);
        expect(calls, scenario == 'duplicate' ? 1 : 0);
        expect(tv.host.listening, isTrue);
        await tv.host.disable();
      },
    );
  }

  test('request IDs survive reconnect, errors are redacted, revocation cancels in-flight work', () async {
    final tv = await connectFixture(host: true);
    final started = Completer<void>(), end = Completer<void>();
    var calls = 0;
    tv.bind('playback', (c) async {
      calls++;
      if (c.action == 'playback.stop') throw StateError('private-response');
      if (c.action == 'playback.next') {
        started.complete();
        await end.future;
        return {'late': 'private-response'};
      }
      return {};
    });
    await tv.host.showPairing();
    final uri = tv.host.link!;
    final raw = await WireController.connect(uri);
    addTearDown(raw.close);
    await raw.open(uri);
    final id = randomId();
    expect(
      (await raw.request('playback.previous', {}, id: id))['errorCode'],
      isNull,
    );
    expect(
      (await raw.request('playback.previous', {}, id: id))['errorCode'],
      'duplicate',
    );
    await raw.socket.close(WebSocketStatus.goingAway);
    await until(() => tv.host.onlineCount == 0);
    final resumed = await WireController.connect(uri);
    addTearDown(resumed.close);
    await resumed.open(uri.removeFragment(), previous: raw);
    expect(resumed.deviceId, raw.deviceId);
    expect(
      (await resumed.request('playback.previous', {}, id: id))['errorCode'],
      'duplicate',
    );
    expect(calls, 1);
    final failure = await resumed.request('playback.stop', {});
    expect(failure['errorCode'], 'failed');
    expect(jsonEncode(failure), isNot(contains('private-response')));
    final result = resumed.request('playback.next', {});
    await started.future;
    await tv.host.grant(raw.deviceId!, {ConnectPermission.navigation});
    end.complete();
    final cancelled = await result;
    expect(cancelled['errorCode'], 'cancelled');
    expect(cancelled['payload'], isEmpty);
    expect(calls, 3);
    await tv.host.disable();
  });

  test('no unauthenticated command can operate the app', () async {
    final tv = await connectFixture(host: true);
    tv.bind('navigation', (_) => fail('unexpected command'));
    await tv.host.showPairing();
    final socket = await openConnectSocket(Uri.parse(tv.host.link!.origin));
    final frames = StreamIterator(socket);
    expect(await frames.moveNext(), isTrue);
    socket.add(
      jsonEncode({
        'protocolVersion': 1,
        'messageType': 'command',
        'action': 'navigation.key',
      }),
    );
    expect(await frames.moveNext(), isFalse);
    expect(tv.host.onlineCount, 0);
    await tv.host.disable();
  });
}
