import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/connect/connect.dart';
import 'package:jellume/core/connect/connection.dart';
import 'package:jellume/core/connect/platform.dart';
import 'package:jellume/core/connect/security.dart';
import 'package:jellume/core/connect/service.dart';
import 'package:jellume/core/connect/transport.dart';

import 'support/connect_fixture.dart';
import 'support/connect_wire.dart';

class _Gate {
  final started = Completer<void>();
  final _resume = Completer<void>();

  Future<void> wait() {
    started.complete();
    return _resume.future;
  }

  void open() {
    if (!_resume.isCompleted) _resume.complete();
  }
}

class _SlowVault extends ConnectVault {
  final gate = _Gate();
  bool delayNextRead = false;
  bool delayNextWrite = false;
  int writes = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #read && delayNextRead) {
      delayNextRead = false;
      return _read(invocation);
    }
    if (invocation.memberName == #write) {
      writes++;
      if (delayNextWrite) {
        delayNextWrite = false;
        return _defer(invocation);
      }
    }
    return super.noSuchMethod(invocation);
  }

  Future<String?> _read(Invocation invocation) async {
    await gate.wait();
    return await super.noSuchMethod(invocation);
  }

  Future<void> _defer(Invocation invocation) async {
    await gate.wait();
    await super.noSuchMethod(invocation);
  }
}

class _SlowName extends FixturePlatform {
  final gate = _Gate();

  @override
  Future<String> name(String fallback) async {
    await gate.wait();
    return fallback;
  }
}

class _RemoteMediaPlatform extends FixturePlatform {
  @override
  bool get supportsMediaSession => true;
}

/// Real loopback socket with one controlled delay in front of a frame.
class _PacedSocket extends Stream<dynamic> implements WebSocket {
  _PacedSocket(this.socket);
  final WebSocket socket;
  final gate = _Gate();
  bool delayNextWrite = false;
  int writes = 0;

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => socket.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  void add(dynamic data) => socket.add(data);

  @override
  Future<void> addStream(Stream<dynamic> stream) async {
    if (delayNextWrite) {
      delayNextWrite = false;
      await gate.wait();
    }
    writes++;
    await socket.addStream(stream);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    await socket.close(code, reason);
  }

  @override
  int? get closeCode => socket.closeCode;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  connectTestBinding();

  test(
    'a new network with the same IP republishes without replacing the listener',
    () async {
      final platform = FixturePlatform();
      final tv = await connectFixture(host: true, platform: platform);
      final phone = await connectFixture();
      await tv.host.showPairing();
      final original = tv.host.link!;
      await phone.client.pair(original.toString());
      await platform.handler!('networkChanged', {});
      await until(
        () => platform.calls.where((m) => m == 'advertise').length == 2,
      );
      expect(tv.app.preferences.getInt('connect.port'), original.port);
      expect(tv.host.onlineCount, 1);
      expect(phone.client.connected, isTrue);
      expect(platform.calls, isNot(contains('stopAdvertising')));
      await tv.host.disable();
    },
  );

  test('the device picker is notified immediately when the previous link disappears', () async {
    final platform = FixturePlatform();
    final phone = await connectFixture(platform: platform);
    final client = phone.client;
    final endpoint = ConnectEndpoint(
      randomId(),
      'TV',
      Uri.parse('http://192.168.1.42:51234'),
    );
    await client.discover();
    client.found(endpoint);
    expect(client.devices, hasLength(1));
    var empty = false;
    client.addListener(() => empty = client.devices.isEmpty);
    await platform.handler!('networkChanged', {});
    expect(empty, isTrue);
    client.found(endpoint);
    expect(empty, isFalse);
    expect(client.devices.single.id, endpoint.id);
  });

  test('an explicit Bonjour denial stops publication retries without disabling QR or active control', () async {
    final tvPlatform = FixturePlatform();
    final phonePlatform = FixturePlatform();
    final tv = await connectFixture(host: true, platform: tvPlatform);
    final phone = await connectFixture(platform: phonePlatform);
    final host = tv.host;
    final client = phone.client;
    var hostNotified = false, clientNotified = false;
    host.addListener(() => hostNotified = host.localNetworkDenied);
    client.addListener(() => clientNotified = client.localNetworkDenied);
    await host.showPairing();
    await tvPlatform.handler!('discoveryFailed', {'denied': true});
    expect(hostNotified, isTrue);
    expect(tvPlatform.calls, contains('stopAdvertising'));
    await host.refreshPairing();
    expect(host.localNetworkDenied, isTrue);
    expect(tvPlatform.calls.where((m) => m == 'advertise'), hasLength(1));
    expect(host.link, isNotNull);
    await client.pair(host.link.toString());
    expect(host.onlineCount, 1);
    await client.discover();
    await phonePlatform.handler!('discoveryFailed', {'denied': true});
    expect(clientNotified, isTrue);
    expect(client.connected, isTrue);
    expect(phonePlatform.calls, contains('stopDiscovery'));
    await client.discover();
    expect(client.localNetworkDenied, isFalse);
    await host.enable();
    expect(host.localNetworkDenied, isFalse);
    expect(tvPlatform.calls.where((m) => m == 'advertise'), hasLength(2));
    expect(host.onlineCount, 1);
    await host.disable();
  });

  test(
    'a delayed automatic dial cannot outlive an explicit local network denial',
    () async {
      final tv = await connectFixture(
        host: true,
        approve: (_) async => ConnectDecision.always,
      );
      final phone = await connectFixture();
      await tv.host.showPairing();
      await phone.client.pair(tv.host.link.toString());
      phone.setForeground(false);
      await until(() => tv.host.onlineCount == 0);
      final platform = _SlowName();
      addTearDown(platform.gate.open);
      final restored = ConnectService(
        phone.app,
        television: false,
        loopback: true,
        platform: platform,
        approve: (_) async => fail('unexpected pairing'),
      );
      addTearDown(restored.dispose);
      await restored.start();
      await platform.gate.started.future;
      expect(restored.client.status, ConnectStatus.reconnecting);
      await platform.handler!('discoveryFailed', {'denied': true});
      platform.gate.open();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(restored.client.localNetworkDenied, isTrue);
      expect(restored.client.errorCode, 'network');
      expect(tv.host.onlineCount, 0);
      restored.setForeground(false);
      restored.setForeground(true);
      await until(() => restored.client.connected);
      expect(restored.client.localNetworkDenied, isFalse);
      await tv.host.disable();
    },
  );

  test(
    'permission denial cancels reconnect until deliberate rediscovery',
    () async {
      final tv = await connectFixture(
        host: true,
        approve: (_) async => ConnectDecision.always,
      );
      final platform = FixturePlatform();
      final phone = await connectFixture(platform: platform);
      final client = phone.client;
      final attempts = <Duration>[];
      client.retryDelayForTesting = (duration) {
        attempts.add(duration);
        return const Duration(milliseconds: 300);
      };
      await tv.host.showPairing();
      final link = tv.host.link!;
      await client.pair(link.toString());
      final id = client.device!.id;
      tv.setForeground(false);
      await until(() => attempts.isNotEmpty);
      await platform.handler!('discoveryFailed', {'denied': true});
      tv.setForeground(true);
      await until(() => tv.host.listening);
      client.networkChanged();
      await Future<void>.delayed(const Duration(milliseconds: 375));
      expect(client.localNetworkDenied, isTrue);
      expect(client.connected, isFalse);
      expect(attempts, hasLength(1));
      await client.discover();
      client.found(ConnectEndpoint(id, 'TV', Uri.parse(link.origin)));
      await until(() => client.connected);
      expect(client.localNetworkDenied, isFalse);
      await tv.host.disable();
    },
  );

  for (final method in [
    'discovery',
    'saved address',
    'disconnect',
    'auto off',
    'revoked',
  ]) {
    test(
      'a remembered TV beyond the fast retry limit handles $method',
      () async {
        var address = InternetAddress.loopbackIPv4;
        final tv = await connectFixture(
          host: true,
          approve: (_) async => ConnectDecision.always,
          interfaces: () async => [address],
        );
        final platform = FixturePlatform();
        final phone = await connectFixture(platform: platform);
        final client = phone.client;
        final advertised = method == 'discovery';
        if (method == 'saved address') {
          await phone.app.preferences.setBool('connect.autoDiscover', false);
        }
        final delays = <Duration>[];
        client.retryDelayForTesting = (delay) {
          delays.add(delay);
          if (delay.inSeconds < 60) return const Duration(milliseconds: 8);
          // Discovery must wake the client before the slow deadline.
          return advertised
              ? const Duration(minutes: 1)
              : const Duration(milliseconds: 250);
        };
        await tv.host.showPairing();
        await client.pair(tv.host.link.toString());
        final hostId = client.device!.id;
        final controllerId = tv.host.devices.single.id;
        tv.setForeground(false);
        await until(() => delays.length >= 8);
        expect(delays.take(7).every((delay) => delay.inSeconds < 18), isTrue);
        expect(delays[7].inSeconds, inInclusiveRange(60, 89));
        expect(client.errorCode, 'network');
        expect(client.connected, isFalse);
        switch (method) {
          case 'discovery':
            address = InternetAddress.loopbackIPv6;
          case 'disconnect':
            await client.disconnect();
          case 'auto off':
            await phone.app.preferences.setBool('connect.autoReconnect', false);
          case 'revoked':
            await tv.host.revoke(controllerId);
        }
        tv.setForeground(true);
        if (method == 'revoked') {
          // A TV with no grants only accepts connections while the QR is open.
          await tv.host.showPairing();
        }
        await until(() => tv.host.listening);
        if (advertised) {
          final uri = Uri(
            scheme: 'http',
            host: address.address,
            port: tv.app.preferences.getInt('connect.port'),
          );
          client.found(ConnectEndpoint(hostId, 'Changed route', uri));
        }
        if (method == 'auto off' || method == 'disconnect') {
          await Future<void>.delayed(const Duration(milliseconds: 350));
          expect(client.status, ConnectStatus.disconnected);
          expect(tv.host.onlineCount, 0);
        } else if (method == 'revoked') {
          await until(() => client.status == ConnectStatus.unauthorized);
          expect(tv.host.onlineCount, 0);
          expect(phone.app.preferences.getString('connect.last'), isNull);
        } else {
          await until(() => client.connected);
          expect(client.device!.id, hostId);
          expect(client.store.records[hostId]!.endpoint!.host, address.address);
          expect(tv.host.onlineCount, 1);
          if (method == 'saved address') {
            expect(platform.calls, isNot(contains('discover')));
          }
        }
        await tv.host.disable();
      },
    );
  }

  test('a one-time controller never enters long-term recovery', () async {
    var online = true;
    final tv = await connectFixture(
      host: true,
      interfaces: () async => [if (online) InternetAddress.loopbackIPv4],
    );
    final phone = await connectFixture();
    final delays = <Duration>[];
    phone.client.retryDelayForTesting = (delay) {
      delays.add(delay);
      return const Duration(milliseconds: 8);
    };
    await tv.host.showPairing();
    await phone.client.pair(tv.host.link.toString());
    online = false;
    tv.host.networkChanged();
    await until(() => phone.client.errorCode == 'network');
    expect(delays, hasLength(7));
    expect(phone.client.device, isNull);
    expect(phone.client.devices, isEmpty);
    expect(phone.app.preferences.getString('connect.last'), isNull);
    await tv.host.disable();
  });

  test(
    'backgrounding during keychain restore retries once on resume',
    () async {
      final vault = _SlowVault();
      addTearDown(vault.gate.open);
      final tv = await connectFixture(
        host: true,
        approve: (_) async => ConnectDecision.always,
      );
      final first = await connectFixture(vault: vault);
      await tv.host.showPairing();
      await first.client.pair(tv.host.link.toString());
      first.setForeground(false);
      await until(() => tv.host.onlineCount == 0);
      final next = ConnectService(
        first.app,
        television: false,
        loopback: true,
        platform: FixturePlatform(),
        approve: (_) async => fail('should not prompt'),
      );
      addTearDown(next.dispose);
      vault.delayNextRead = true;
      final starting = next.start();
      await vault.gate.started.future;
      next.setForeground(false);
      vault.gate.open();
      await starting;
      expect(next.client.connected, isFalse);
      expect(tv.host.onlineCount, 0);
      next.setForeground(true);
      await until(() => next.client.connected);
      expect(tv.host.onlineCount, 1);
      expect(next.client.device?.id, tv.host.store.id);
      await tv.host.disable();
    },
  );

  test('auto-reconnect disabled between attempts stops discovery and exits backoff', () async {
    final tv = await connectFixture(
      host: true,
      approve: (_) async => ConnectDecision.always,
    );
    final platform = FixturePlatform();
    final phone = await connectFixture(platform: platform);
    await tv.host.showPairing();
    await phone.client.pair(tv.host.link.toString());
    tv.setForeground(false);
    await until(() => phone.client.status == ConnectStatus.reconnecting);
    await phone.app.preferences.setBool('connect.autoReconnect', false);
    await until(() => phone.client.status == ConnectStatus.disconnected);
    expect(platform.calls, contains('stopDiscovery'));
    expect(phone.client.devices.single.remembered, isTrue);
    await tv.host.disable();
  });

  test(
    'resuming on a restored network retries a previously offline remembered TV',
    () async {
      final tv = await connectFixture(
        host: true,
        approve: (_) async => ConnectDecision.always,
      );
      final phone = await connectFixture();
      await tv.host.showPairing();
      await phone.client.pair(tv.host.link.toString());
      await phone.app.preferences.setBool('connect.autoReconnect', false);
      tv.setForeground(false);
      await until(() => phone.client.errorCode == 'network');
      await phone.app.preferences.setBool('connect.autoReconnect', true);
      phone.setForeground(false);
      expect(phone.client.status, ConnectStatus.suspended);
      tv.setForeground(true);
      await until(() => tv.host.listening);
      phone.setForeground(true);
      await until(() => phone.client.connected);
      expect(phone.client.device?.id, tv.host.store.id);
      await tv.host.disable();
    },
  );

  test(
    'a remote without any system play command is suspended in the background',
    () async {
      final platform = _RemoteMediaPlatform();
      final tv = await connectFixture(host: true);
      final phone = await connectFixture(platform: platform);
      tv.publish('playback', {
        'playbackId': 'test',
        'actions': ['playback.stop'],
      });
      await tv.host.showPairing();
      await phone.client.pair(tv.host.link.toString());
      expect(platform.calls, isNot(contains('nowPlaying')));
      phone.setForeground(false);
      await until(() => tv.host.onlineCount == 0);
      expect(phone.client.status, ConnectStatus.suspended);
      expect(phone.client.state, isEmpty);
      await tv.host.disable();
    },
  );

  test(
    'discovery cannot replace a verified TV with another DHCP occupant',
    () async {
      final tv = await connectFixture(
        host: true,
        approve: (_) async => ConnectDecision.always,
      );
      final phone = await connectFixture();
      final client = phone.client;
      await tv.host.showPairing();
      final original = tv.host.link!;
      await client.pair(original.toString());
      final id = client.device!.id;
      await client.disconnect();
      await until(() => tv.host.onlineCount == 0);
      await phone.app.preferences.setBool('connect.autoReconnect', false);
      final stale = <Uri>[];
      for (var i = 0; i < 5; i++) {
        final other = await connectFixture(
          host: true,
          approve: (_) async => fail('unexpected pairing'),
        );
        await other.host.showPairing();
        stale.add(Uri.parse(other.host.link!.origin));
        addTearDown(other.host.disable);
      }
      await client.discover();
      client.found(
        ConnectEndpoint(id, 'Old address', stale.first, stale.sublist(1)),
      );
      await client.reconnect(id);
      expect(tv.host.onlineCount, 1);
      expect(client.device!.id, tv.host.store.id);
      expect(client.store.records[id]!.endpoint!.origin, original.origin);
      expect(phone.app.preferences.getString('connect.last'), id);
      await tv.host.revoke(tv.host.devices.single.id);
      await until(() => client.status == ConnectStatus.unauthorized);
      expect(phone.app.preferences.getString('connect.last'), isNull);
      await tv.host.disable();
    },
  );

  test('a stale saved endpoint never forgets the paired host before discovery recovers', () async {
    final tv = await connectFixture(
      host: true,
      approve: (_) async => ConnectDecision.always,
    );
    final other = await connectFixture(host: true);
    final phone = await connectFixture();
    await tv.host.showPairing();
    await other.host.showPairing();
    final verified = Uri.parse(tv.host.link!.origin);
    await phone.client.pair(tv.host.link.toString());
    final id = phone.client.device!.id;
    phone.setForeground(false);
    await until(() => tv.host.onlineCount == 0);
    final record = phone.client.store.records[id]!;
    final obsolete = Uri.parse(other.host.link!.origin);
    record.endpoint = obsolete;
    final attempted = Completer<void>();
    void observe() {
      if (phone.client.status == ConnectStatus.reconnecting &&
          !attempted.isCompleted) {
        attempted.complete();
      }
    }

    phone.setForeground(true);
    // The first attempt starts synchronously. Wait for the subsequent retry.
    phone.client.addListener(observe);
    await attempted.future.timeout(const Duration(seconds: 4));
    phone.client.removeListener(observe);
    expect(other.host.onlineCount, 0);
    expect(phone.app.preferences.getString('connect.last'), id);
    phone.client.found(ConnectEndpoint(id, 'Updated address', verified));
    await until(() => phone.client.connected);
    expect(tv.host.onlineCount, 1);
    expect(record.endpoint, verified);
    await tv.host.disable();
    await other.host.disable();
  });

  test('turning off Connect while granting a new device rolls back only the pending record', () async {
    final vault = _SlowVault();
    addTearDown(vault.gate.open);
    final tv = await connectFixture(
      host: true,
      vault: vault,
      approve: (_) async => ConnectDecision.always,
    );
    final known = (await connectFixture()).client;
    await tv.host.showPairing();
    await known.pair(tv.host.link.toString());
    final id = tv.host.devices.single.id;
    await known.disconnect();
    await until(() => tv.host.onlineCount == 0);
    await tv.host.showPairing();
    vault.delayNextWrite = true;
    final added = (await connectFixture()).client;
    final pairing = expectLater(
      added.pair(tv.host.link.toString()),
      throwsA(isA<ConnectFailure>()),
    );
    await vault.gate.started.future;
    expect(tv.host.devices.single.id, id);
    await tv.host.disable();
    await pairing;
    vault.gate.open();
    await until(
      () =>
          vault.writes >= 3 &&
          tv.app.preferences.getBool('connect.invalidated') == null,
    );
    expect(tv.app.preferences.getBool('connect.enabled'), isFalse);
    expect(tv.host.onlineCount, 0);
    final data = jsonDecode(vault.values['connect.host.v1']!) as Json;
    expect((data['records'] as List).single['deviceId'], id);
    final restarted = await connectFixture(
      host: true,
      vault: vault,
      preferences: tv.app.preferences,
    );
    expect(restarted.host.listening, isFalse);
    await restarted.host.showPairing();
    expect(restarted.host.devices.single.id, id);
    expect(restarted.host.link, isNull);
    await restarted.host.disable();
  });

  test('interruption before the native name lookup completes cannot leave pairing stuck', () async {
    final platform = _SlowName();
    addTearDown(platform.gate.open);
    final tv = await connectFixture(host: true);
    final phone = await connectFixture(platform: platform);
    await tv.host.showPairing();
    final attempt = expectLater(
      phone.client.pair(tv.host.link.toString()),
      failsWith('cancelled'),
    );
    await platform.gate.started.future;
    phone.setForeground(false);
    expect(phone.client.status, ConnectStatus.suspended);
    phone.setForeground(true);
    platform.gate.open();
    await attempt;
    expect(phone.client.status, ConnectStatus.disconnected);
    expect(tv.host.devices, isEmpty);
    await tv.host.disable();
  });

  test(
    'expiration while waiting for TV approval is reported as expired',
    () async {
      final waiting = Completer<ConnectApproval>();
      final tv = await connectFixture(
        host: true,
        pairing: const Duration(seconds: 2),
        approve: (request) async {
          waiting.complete(request);
          await request.scope.whenCancelled;
          return ConnectDecision.deny;
        },
      );
      final phone = await connectFixture();
      await tv.host.showPairing();
      final previous = tv.host.link!;
      final attempt = expectLater(
        phone.client.pair(previous.toString()),
        failsWith('expired'),
      );
      final approval = await waiting.future;
      await attempt;
      expect(approval.scope.cancelled, isTrue);
      expect(phone.client.errorCode, 'expired');
      expect(tv.host.devices, isEmpty);
      expect(tv.host.link, isNotNull);
      expect(tv.host.link, isNot(previous));
      await tv.host.disable();
    },
  );

  test('a grant reduction replaces queued projections and preserves the revision stream', () async {
    final tv = await connectFixture(host: true);
    tv.bind('navigation', (_) => {'ok': true});
    await tv.host.showPairing();
    final link = tv.host.link!;
    final peer = await WireController.connect(link);
    addTearDown(peer.close);
    await peer.open(link);
    peer.events.clear();
    // Force a producer burst in the same turn before the socket can drain.
    for (var i = 0; i < 64; i++) {
      tv.publish('playback', {
        'playbackId': 'synthetic',
        'positionMs': i,
        'title': 'Before downgrade',
      });
      tv.host.push();
    }
    await tv.host.grant(peer.deviceId!, {ConnectPermission.navigation});
    final next = await peer.receive('snapshot');
    expect(next['permissions'], ['navigation']);
    expect(peer.events, hasLength(1));
    expect(peer.events.single.containsKey('playback'), isFalse);
    expect((await peer.request('navigation.key', {}))['payload']['ok'], isTrue);
    expect(tv.host.onlineCount, 1);
    await tv.host.disable();
  });

  for (final disconnect in [false, true]) {
    test(
      'queued navigation is never delivered after ${disconnect ? "disconnect" : "timeout"}',
      () async {
        final tv = await connectFixture(host: true);
        final actions = <String>[];
        tv.bind('playback', (_) => {});
        tv.bind('navigation', (command) {
          actions.add(command.payload['key']);
          return {};
        });
        await tv.host.showPairing();
        final link = tv.host.link!;
        final socket = _PacedSocket(
          await openConnectSocket(Uri.parse(link.origin)),
        );
        final connection = ConnectConnection(
          address: Uri.parse(link.origin),
          type: 'android',
          name: 'Test controller',
          ticket: decodeConnect(link.fragment, length: 32),
          dial: (_) async => socket,
          onCode: (_) {},
          onState: (_, _, _) {},
          onClosed: (_) {},
        );
        addTearDown(connection.close);
        addTearDown(socket.gate.open);
        await connection.open();
        final before = socket.writes;
        socket.delayNextWrite = true;
        final first = connection.send('playback.setPlaying', {'playing': true});
        await socket.gate.started.future;
        final queued = expectLater(
          connection.send('navigation.key', {'key': 'select'}),
          failsWith(disconnect ? 'disconnected' : 'timeout'),
        );
        if (disconnect) {
          final cancelled = expectLater(first, failsWith('disconnected'));
          final closed = connection.disconnect();
          await Future.wait([queued, cancelled]);
          socket.gate.open();
          await closed;
          await until(() => tv.host.onlineCount == 0);
          expect(actions, isEmpty);
        } else {
          await queued;
          socket.gate.open();
          await first;
          await connection.send('navigation.key', {'key': 'right'});
          expect(socket.writes - before, 2);
          expect(actions, ['right']);
          expect(connection.connected, isTrue);
        }
        await tv.host.disable();
      },
    );
  }
}
