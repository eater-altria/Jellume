import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/connect/connect.dart';
import 'package:jellume/core/connect/interfaces.dart';
import 'package:jellume/core/connect/platform.dart';
import 'package:jellume/core/connect/security.dart' show randomId;
import 'package:jellume/core/connect/service.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/connect_fixture.dart' show ConnectVault, failsWith;

// Verify emulator-5562 is the Jellume_Connect_Phone AVD on the host first.
// python3 tool/run_android_test.py emulator-5562 --mode debug
//   --target integration_test/connect_discovery_native_test.dart
//   --define CONNECT_DISCOVERY_AVD=true
const _enabled = bool.fromEnvironment('CONNECT_DISCOVERY_AVD');
const _avd = 'Jellume_Connect_Phone';

Future<InternetAddress> _privateInterface() async {
  if (!Platform.isAndroid) fail('Android emulator required');
  final process = await File('/proc/self/cmdline').readAsBytes();
  if (utf8.decode(process.takeWhile((byte) => byte != 0).toList()) !=
      'app.altriayu.jellume.performance') {
    fail('Use the isolated performance APK');
  }
  Future<String> property(String name) async {
    final result = await Process.run('/system/bin/getprop', [name]);
    return result.exitCode == 0 ? result.stdout.toString().trim() : '';
  }

  final avdName = await property('ro.boot.qemu.avd_name');
  final emulator =
      await property('ro.kernel.qemu') == '1' ||
      await property('ro.boot.qemu') == '1' ||
      await property('ro.hardware') == 'ranchu';
  if (!emulator ||
      avdName.isNotEmpty && avdName != _avd ||
      await TvMode.detectAndroidTv()) {
    fail('Dedicated Connect phone emulator required');
  }
  final addresses = await ConnectInterfaces().list();
  final local = addresses.where(
    (ip) =>
        ip.type == InternetAddressType.IPv4 &&
        ip.address.startsWith('10.0.2.') &&
        ip.rawAddress.last >= 15 &&
        ip.rawAddress.last < 255,
  );
  if (local.isEmpty) fail('No emulator NAT interface');
  return local.firstWhere(
    (ip) => ip.rawAddress.last >= 16,
    orElse: () => local.first,
  );
}

Future<void> _wait(String step, bool Function() ready) async {
  final clock = Stopwatch()..start();
  while (!ready()) {
    if (clock.elapsed > const Duration(seconds: 20)) {
      fail('Timed out during $step');
    }
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

/// Both sides use Android's real method channel. Only the controller installs
/// a callback. Filter the native events before they can populate its dial list.
class _Nsd extends ConnectPlatform {
  _Nsd(this.ip);
  final String ip;
  final tvName = 'Fixture TV ${randomId()}';
  final phoneName = 'Fixture phone ${randomId()}';
  final ports = <String, int>{};
  final seen = <String, int>{};
  int starts = 0, stops = 0, withdrawals = 0, failures = 0;

  @override
  Future<String> name(String fallback) async => phoneName;

  @override
  Future<bool> invoke(String method, [Json? data]) async {
    if (method == 'advertise') {
      if (data == null ||
          data['name'] != tvName ||
          data['address'] != ip ||
          data['version'] != connectVersion) {
        fail('Refusing non-fixture advertisement');
      }
      ports[data['id'] as String] = data['port'] as int;
    }
    final ok = await super.invoke(method, data);
    if (!ok) {
      failures++;
    } else if (method == 'discover') {
      starts++;
    } else if (method == 'stopDiscovery') {
      stops++;
    } else if (method == 'stopAdvertising') {
      withdrawals++;
    }
    return ok;
  }

  @override
  void listen(Future<void> Function(String, Json) receive) {
    super.listen((method, data) async {
      if (method == 'discoveryFailed') failures++;
      if (method == 'found' || method == 'lost') {
        final id = data['id'];
        if (id is! String || !ports.containsKey(id)) return;
        if (method == 'found') {
          final endpoint = ConnectEndpoint.parse(data);
          if (endpoint == null ||
              endpoint.name != tvName ||
              endpoint.uri.port != ports[id] ||
              ![
                endpoint.uri,
                ...endpoint.alternates,
              ].any((uri) => uri.host == ip)) {
            return;
          }
          seen[id] = endpoint.uri.port;
          // An AVD can also report IPv6. Never dial an alternate interface.
          data = {
            ...data,
            'address': ip,
            'addresses': [ip],
          };
        } else {
          seen.remove(id);
        }
      }
      await receive(method, data);
    });
  }
}

/// Count TCP attempts without processing any request or disclosing its data.
Future<({int port, int Function() hits})> _sink(
  InternetAddress ip,
  int port,
) async {
  late final ServerSocket server;
  try {
    server = await ServerSocket.bind(ip, port);
  } on SocketException {
    fail('Could not reserve the isolated fixture port');
  }
  var hits = 0;
  server.listen((socket) {
    hits++;
    socket.destroy();
  });
  addTearDown(server.close);
  return (port: server.port, hits: () => hits);
}

Future<AppState> _app() async {
  SharedPreferences.setMockInitialValues({});
  final app = AppState(
    await SharedPreferences.getInstance(),
    secure: ConnectVault(),
  );
  addTearDown(app.dispose);
  return app;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Android NSD rediscovery authenticates a remembered TV on a new port',
    (tester) async {
      final ip = await _privateInterface();
      await tester.pumpWidget(const SizedBox.shrink());
      final nsd = _Nsd(ip.address);
      final phone = ConnectService(
        await _app(),
        television: false,
        platform: nsd,
        approve: (_) async => ConnectDecision.deny,
      );
      addTearDown(phone.dispose);
      await phone.start();
      final client = phone.client;
      var pairing = false;
      var approvals = 0;
      final tv = ConnectService(
        await _app(),
        television: true,
        platform: nsd,
        interfaces: () async => [ip],
        approve: (request) async {
          if (!pairing ||
              request.device.type != 'android' ||
              request.device.name != nsd.phoneName ||
              request.inputOnly ||
              approvals != 0) {
            return ConnectDecision.deny;
          }
          await _wait('local approval challenge', () => client.code != null);
          if (!pairing || request.code != client.code) {
            return ConnectDecision.deny;
          }
          approvals++;
          return ConnectDecision.always;
        },
      );
      addTearDown(tv.dispose);
      final host = tv.host;
      addTearDown(() async {
        await client.disconnect();
        await client.stopDiscovery();
        await host.disable();
        await nsd.invoke('stopAdvertising');
      });
      final keys = <String>[];
      tv.bind('navigation', (command) {
        command.check();
        keys.add(command.payload['key'] as String);
        return {'count': keys.length};
      });
      tv.publish('navigation', {
        'page': 'home',
        'revision': 1,
        'actions': ['right'],
      });
      await host.setName(nsd.tvName);
      await client.discover();
      await host.showPairing();
      final link = host.link;
      if (link == null || link.host != ip.address) {
        fail('No private pairing link');
      }
      final id = host.store.id;
      await _wait(
        'first NSD resolution',
        () =>
            nsd.seen[id] == link.port &&
            client.devices.any((d) => d.id == id && !d.remembered && d.online),
      );
      await expectLater(client.reconnect(id), failsWith('unauthorized'));
      expect(host.onlineCount, 0);
      expect(approvals, 0);
      await client.stopDiscovery();
      expect(client.devices.isEmpty, isTrue);
      expect(nsd.stops, 1);

      pairing = true;
      await client.pair(link.toString());
      pairing = false;
      host.hidePairing();
      expect(client.connected && client.device?.id == id, isTrue);
      expect(
        client.device!.remembered && host.devices.single.remembered,
        isTrue,
      );
      expect(
        await client.send('navigation.key', {'key': 'right', 'revision': 1}),
        {'count': 1},
      );
      await client.disconnect();
      await _wait('intentional disconnect', () => host.onlineCount == 0);
      expect(client.devices.single.online, isFalse);
      await client.discover();
      await _wait('saved device online', () => client.devices.single.online);
      expect(client.connected, isFalse);
      await host.setAccepting(false);
      await _wait(
        'native service withdrawal',
        () => !nsd.seen.containsKey(id) && !client.devices.single.online,
      );
      expect(nsd.withdrawals, 1);
      await host.setAccepting(true);
      await _wait('saved device returns', () => client.devices.single.online);
      await client.reconnect(id);
      expect(host.onlineCount, 1);
      await host.setAccepting(false);
      await _wait(
        'withdrawal with existing socket',
        () => !nsd.seen.containsKey(id),
      );
      await client.stopDiscovery();
      expect(client.connected, isTrue);
      final scans = nsd.starts;

      // Force a real transport failure. Reserve the stale endpoint so that
      // neither a cached address nor an accidentally reused port can pass.
      tv.setForeground(false);
      await _wait(
        'automatic recovery scan',
        () =>
            !host.listening &&
            host.onlineCount == 0 &&
            client.status == ConnectStatus.reconnecting &&
            nsd.starts > scans,
      );
      final stale = await _sink(ip, link.port);
      expect(client.state.isEmpty, isTrue);
      tv.publish('navigation', {
        'page': 'detail',
        'revision': 2,
        'actions': ['left'],
      });
      final decoy = await _sink(ip, 0);
      final other = randomId();
      expect(
        await nsd.invoke('advertise', {
          'id': other,
          'name': nsd.tvName,
          'version': connectVersion,
          'address': ip.address,
          'port': decoy.port,
        }),
        isTrue,
      );
      await _wait(
        'unpaired namesake on recovery scan',
        () => client.devices.any(
          (d) => d.id == other && d.online && !d.remembered,
        ),
      );
      final attempts = stale.hits();
      await _wait(
        'retry while the namesake is visible',
        () => stale.hits() > attempts,
      );
      expect(decoy.hits(), 0);
      expect(client.connected, isFalse);
      expect(await nsd.invoke('stopAdvertising'), isTrue);
      await _wait('namesake withdrawal', () => !nsd.seen.containsKey(other));
      await host.setAccepting(true);
      tv.setForeground(true);
      await _wait(
        'authenticated recovery via NSD',
        () =>
            client.connected &&
            host.onlineCount == 1 &&
            nsd.seen.containsKey(id) &&
            nsd.seen[id] != link.port &&
            nsd.seen[id] == client.store.records[id]?.endpoint?.port,
      );
      await _wait('automatic browser shutdown', () => nsd.stops == nsd.starts);
      expect(client.device?.id == id, isTrue);
      expect(client.state['navigation']['page'], 'detail');
      expect(keys, ['right']);
      expect(
        await client.send('navigation.key', {'key': 'left', 'revision': 2}),
        {'count': 2},
      );
      expect(keys, ['right', 'left']);
      expect(approvals, 1);
      expect(decoy.hits(), 0);
      await client.disconnect();
      await host.disable();
      expect(host.listening, isFalse);
      expect(client.connected, isFalse);
      expect(nsd.withdrawals, 4);
      expect(nsd.failures, 0);
    },
    skip: !_enabled,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
