import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/connect/connect.dart';
import 'package:jellume/core/connect/service.dart';
import 'package:jellume/core/models.dart' show Server;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/connect_fixture.dart';
import 'support/connect_wire.dart';

class _SwitchFailure extends Fake implements SharedPreferences {
  final _values = <String, Object>{};
  bool failEnabled = false;
  bool failMarker = false, throwAfterCaching = false;
  @override
  bool? getBool(String key) => _values[key] as bool?;
  @override
  String? getString(String key) => _values[key] as String?;
  @override
  int? getInt(String key) => _values[key] as int?;
  @override
  Future<bool> setBool(String key, bool value) async {
    if (key == 'connect.enabled' && failEnabled) return false;
    if (key == 'connect.invalidated' && failMarker) {
      if (throwAfterCaching) {
        _values[key] = value;
        throw StateError('simulated preferences failure');
      }
      return false;
    }
    _values[key] = value;
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    _values.remove(key);
    return true;
  }

  @override
  Future<bool> setInt(String key, int value) async {
    _values[key] = value;
    return true;
  }
}

void main() {
  connectTestBinding();

  for (final action in ['revoke', 'revokeAll', 'reduce']) {
    test('vault persists $action when preferences refuse the marker', () async {
      final prefs = _SwitchFailure();
      final vault = ConnectVault();
      final tv = await connectFixture(
        host: true,
        approve: (_) async => ConnectDecision.always,
        preferences: prefs,
        vault: vault,
      );
      final client = (await connectFixture()).client;
      await tv.host.showPairing();
      await client.pair(tv.host.link.toString());
      final device = tv.host.devices.single.id;
      final id = tv.host.store.id;
      prefs
        ..failMarker = true
        ..throwAfterCaching = action == 'revokeAll';
      switch (action) {
        case 'revoke':
          await tv.host.revoke(device);
        case 'revokeAll':
          await tv.host.revokeAll();
        case 'reduce':
          await tv.host.grant(device, {ConnectPermission.navigation});
          await until(() => client.permissions.length == 1);
      }
      expect(prefs.getBool('connect.invalidated'), isNull);
      await tv.host.disable();
      await until(() => !client.connected);
      final next = await connectFixture(
        host: true,
        vault: vault,
        preferences: prefs,
      );
      await next.host.enable();
      await next.host.showPairing();
      expect(next.host.store.id, id);
      if (action == 'reduce') {
        await client.reconnect(id);
        expect(client.permissions, {ConnectPermission.navigation});
        await expectLater(client.send('media.current'), failsWith('forbidden'));
      } else {
        expect(next.host.devices, isEmpty);
        await expectLater(client.reconnect(id), failsWith('unauthorized'));
        expect(next.host.onlineCount, 0);
      }
      await next.host.disable();
    });
  }

  test(
    'failed marker and vault writes end the listener and report failure',
    () async {
      final prefs = _SwitchFailure();
      final vault = ConnectVault();
      final tv = await connectFixture(
        host: true,
        approve: (_) async => ConnectDecision.always,
        preferences: prefs,
        vault: vault,
      );
      final client = (await connectFixture()).client;
      await tv.host.showPairing();
      await client.pair(tv.host.link.toString());
      prefs.failMarker = vault.fail = true;
      await expectLater(tv.host.revokeAll(), failsWith('storage'));
      await until(() => !client.connected);
      expect(tv.host.listening, isFalse);
      expect(prefs.getBool('connect.enabled'), isFalse);
      expect(tv.host.devices, isEmpty);
    },
  );

  test(
    'Web may play the TV selection but cannot read or supply a locator',
    () async {
      final tv = await connectFixture(host: true);
      tv.publish('navigation', {
        'revision': 2,
        'page': 'detail',
        'actions': ['select', 'longSelect', 'back'],
        'requiresLaunch': true,
      });
      tv.bind('navigation', (c) => {'selectable': c.canActivateMedia});
      tv.bind('media', (_) => fail('Browser has no media source access'));
      await tv.host.showPairing();
      final link = tv.host.link!;
      final browser = await WireController.connect(link);
      addTearDown(browser.close);
      final state = await browser.open(link, type: 'browser');
      expect(state['navigation']['actions'], contains('select'));
      expect(
        (await browser.request('navigation.key', {
          'key': 'select',
        }))['payload']['selectable'],
        isTrue,
      );
      for (final action in [
        'media.play',
        'media.current',
        'media.detail',
        'media.enqueue',
      ]) {
        expect((await browser.request(action, {}))['errorCode'], 'forbidden');
      }
      await tv.host.grant(browser.deviceId!, {ConnectPermission.navigation});
      final reduced = (await browser.receive('snapshot'))['payload'];
      expect(reduced['navigation']['actions'], ['back']);
      expect(
        (await browser.request('navigation.key', {
          'key': 'select',
        }))['payload']['selectable'],
        isFalse,
      );
      tv.publish('navigation', {
        'revision': 3,
        'page': 'player',
        'inPlayback': true,
        'actions': ['back', 'right'],
      });
      expect(
        (await browser.receive('event'))['payload']['navigation']['actions'],
        isEmpty,
      );
      await tv.host.disable();
    },
  );

  test(
    'player queries are never disclosed to an input-only controller',
    () async {
      final tv = await connectFixture(host: true);
      final phone = (await connectFixture()).client;
      await tv.host.showPairing();
      await phone.pair(tv.host.link.toString());
      var edits = 0;
      tv.bind('input', (cmd) {
        edits++;
        return {};
      });
      final id = tv.host.devices.single.id;
      for (final type in ['subtitle', 'danmaku']) {
        for (final extra in [
          ConnectPermission.playbackInfo,
          ConnectPermission.playbackControl,
        ]) {
          await tv.host.grant(id, {ConnectPermission.textInput, extra});
          await until(
            () =>
                phone.permissions.length == 2 &&
                phone.permissions.contains(extra),
          );
          tv.publish('input', {
            'fieldType': type,
            'inputSessionId': 'hidden',
            'currentText': '私人节目',
            'isSensitive': false,
          });
          await expectLater(
            phone.send('input.request'),
            failsWith('forbidden'),
          );
          await expectLater(
            phone.send('input.submit', {'inputSessionId': 'hidden'}),
            failsWith('forbidden'),
          );
          expect(phone.state.containsKey('input'), isFalse);
          expect(edits, 0);
        }
      }
      await tv.host.grant(id, connectPermissions);
      await until(() => phone.state['input'] != null);
      await phone.send('input.request');
      expect(edits, 1);
      await tv.host.disable();
    },
  );

  test(
    'one-time search authorization cannot be attached to other text fields',
    () async {
      final tv = await connectFixture(
        host: true,
        approve: (_) async => ConnectDecision.inputOnly,
      );
      final phone = (await connectFixture()).client;
      tv.bind('input', (cmd) => {});
      tv.publish('input', {
        'fieldType': 'text',
        'inputSessionId': 'x',
        'currentText': 'private',
        'isSensitive': false,
      });
      final restored = tv.host.reserveSearch('files')!;
      await tv.host.showPairing(inputOnly: true);
      await phone.pair(tv.host.link.toString());
      expect(tv.host.devices.single.inputOnly, isTrue);
      expect(phone.state, isEmpty);
      await expectLater(phone.send('input.request'), failsWith('forbidden'));
      tv.publish('input', {
        'fieldType': 'files',
        'inputSessionId': 'a',
        'currentText': '',
        'isSensitive': false,
      });
      await expectLater(phone.send('input.request'), failsWith('noInput'));
      expect(phone.state, isEmpty);
      restored('a');
      await until(() => phone.state['input'] != null);
      await phone.send('input.request');
      tv.publish('input', {
        'fieldType': 'files',
        'inputSessionId': 'b',
        'currentText': '',
        'isSensitive': false,
      });
      await until(() => phone.status == ConnectStatus.disconnected);
      expect(tv.host.devices, isEmpty);
    },
  );

  test(
    'an input-only QR without a pending or active search fails closed',
    () async {
      final tv = await connectFixture(host: true);
      await tv.host.showPairing(inputOnly: true);
      expect(tv.host.link, isNull);
      expect(tv.host.errorCode, 'noInput');
      tv.host.hidePairing();
      expect(tv.host.listening, isFalse);
    },
  );

  test(
    'refreshing a direct search QR never transfers it to a later field',
    () async {
      final tv = await connectFixture(
        host: true,
        approve: (_) async =>
            fail('a stale field must not prompt for approval'),
      );
      final phone = (await connectFixture()).client;
      void focus(String id) => tv.publish('input', {
        'fieldType': 'search',
        'inputSessionId': id,
        'currentText': 'query',
        'isSensitive': false,
      });
      focus('original');
      await tv.host.showPairing(inputOnly: true);
      final original = tv.host.link!;
      focus('another');
      await expectLater(phone.pair(original.toString()), failsWith('expired'));
      await tv.host.refreshPairing();
      expect(tv.host.link, isNull);
      expect(tv.host.errorCode, 'noInput');
      expect(tv.host.devices, isEmpty);
      await tv.host.showPairing(inputOnly: true);
      expect(tv.host.link, isNotNull);
      expect(tv.host.errorCode, isNull);
      tv.host.hidePairing();
      expect(tv.host.listening, isFalse);
    },
  );

  for (final change in ['field', 'account', 'unavailable', 'session']) {
    test(
      'one-time search does not inherit another input after a $change change',
      () async {
        final tv = await connectFixture(
          host: true,
          approve: (_) async => ConnectDecision.inputOnly,
        );
        final phone = (await connectFixture()).client;
        final restore = tv.host.reserveSearch('search')!;
        final release = tv.blockRemote();
        await tv.host.showPairing(inputOnly: true);
        await phone.pair(tv.host.link.toString());
        expect(phone.state, isEmpty);
        release();
        if (change == 'account') {
          tv.app.servers = const [
            Server(
              id: 'another',
              name: 'Other',
              address: 'https://example.invalid',
              protocol: 'jellyfin',
              userId: 'another-user',
              userName: 'Other',
              token: 'fixture',
              deviceId: 'fixture',
            ),
          ];
          expect(tv.app.active, isNotNull);
        }
        tv.publish('input', {
          'fieldType': change == 'field' ? 'files' : 'search',
          'inputSessionId': 'new',
          'currentText': 'another query',
          'isSensitive': false,
        });
        await expectLater(phone.send('input.request'), failsWith('noInput'));
        expect(phone.state, isEmpty);
        restore(switch (change) {
          'session' => 'previous',
          'unavailable' => null,
          _ => 'new',
        });
        restore('new');
        await until(() => phone.status == ConnectStatus.disconnected);
        expect(phone.state, isEmpty);
        expect(tv.host.devices, isEmpty);
        expect(tv.host.listening, isFalse);
      },
    );
  }

  test(
    'interface switch storage failure closes the prior listener and sessions',
    () async {
      final prefs = _SwitchFailure();
      final platform = FixturePlatform();
      final tv = await connectFixture(
        host: true,
        preferences: prefs,
        platform: platform,
        interfaces: () async => [
          InternetAddress.loopbackIPv4,
          InternetAddress.loopbackIPv6,
        ],
      );
      final phone = (await connectFixture()).client;
      await tv.host.showPairing();
      final address = tv.host.link!;
      await phone.pair(address.toString());
      await tv.host.showPairing();
      expect(tv.host.onlineCount, 1);
      expect(tv.host.link, isNotNull);
      prefs.failEnabled = true;
      await expectLater(
        tv.host.enable(address: InternetAddress.loopbackIPv6.address),
        failsWith('storage'),
      );
      expect(tv.host.enabled, isFalse);
      expect(tv.host.listening, isFalse);
      expect(tv.host.onlineCount, 0);
      expect(tv.host.devices, isEmpty);
      expect(tv.host.link, isNull);
      expect(
        platform.calls,
        containsAll(['stopAdvertising', 'stopWatchingNetwork']),
      );
      await until(() => phone.status == ConnectStatus.disconnected);
      await expectLater(
        phone.send('navigation.key'),
        failsWith('disconnected'),
      );
      await expectLater(
        Socket.connect(
          address.host,
          address.port,
          timeout: const Duration(seconds: 1),
        ),
        throwsA(isA<SocketException>()),
      );
      await tv.host.showPairing();
      expect(tv.host.listening, isFalse);
      prefs.failEnabled = false;
      await tv.host.enable();
      expect(tv.host.link, isNotNull);
      await tv.host.disable();
    },
  );

  test('disable ends active control, retaining grants without reactivating listeners', () async {
    final tv = await connectFixture(
      host: true,
      approve: (_) async => ConnectDecision.always,
    );
    final platform = FixturePlatform();
    final phone = await connectFixture(platform: platform);
    await tv.host.showPairing();
    await phone.client.pair(tv.host.link.toString());
    expect(platform.calls, contains('watchNetwork'));
    await tv.host.disable();
    await until(() => phone.client.status == ConnectStatus.disconnected);
    expect(platform.calls.last, 'stopWatchingNetwork');
    expect(phone.client.devices.single.remembered, isTrue);
    await tv.host.enable();
    phone.client.networkChanged();
    expect(phone.client.status, ConnectStatus.disconnected);
    expect(phone.app.preferences.getString('connect.last'), isNull);
    await phone.client.reconnect(phone.client.devices.single.id);
    expect(phone.client.connected, isTrue);
    await tv.host.disable();
  });

  test(
    'a temporary connection does not restore a previous room after restart',
    () async {
      final a = await connectFixture(
        host: true,
        approve: (_) async => ConnectDecision.always,
      );
      final b = await connectFixture(host: true);
      final phone = await connectFixture();
      await a.host.showPairing();
      await phone.client.pair(a.host.link.toString());
      expect(phone.app.preferences.getString('connect.last'), a.host.store.id);
      await b.host.showPairing();
      await phone.client.pair(b.host.link.toString());
      expect(phone.app.preferences.getString('connect.last'), isNull);
      expect(phone.client.device?.id, b.host.store.id);
      await a.host.disable();
      await b.host.disable();
    },
  );

  test('mDNS denial keeps direct QR available, retry and shutdown release native state', () async {
    final platform = FixturePlatform()..denied = true;
    final tv = await connectFixture(host: true, platform: platform);
    await tv.host.showPairing();
    expect(tv.host.link, isNotNull);
    platform.denied = false;
    await until(
      () => platform.calls.where((c) => c == 'advertise').length == 2,
    );
    await platform.handler!('discoveryFailed', {});
    await tv.host.disable();
    expect(
      platform.calls,
      containsAllInOrder(['advertise', 'advertise', 'stopAdvertising']),
    );
    expect(tv.host.listening, isFalse);
  });

  test(
    'a background launch defers restoring the TV listener to the foreground',
    () async {
      final tv = await connectFixture(
        host: true,
        approve: (_) async => ConnectDecision.always,
      );
      final phone = await connectFixture();
      await tv.host.showPairing();
      await phone.client.pair(tv.host.link.toString());
      await phone.client.disconnect();
      tv.setForeground(false);
      final service = ConnectService(
        tv.app,
        television: true,
        approve: (_) async => ConnectDecision.deny,
        interfaces: () async => [InternetAddress.loopbackIPv4],
        platform: FixturePlatform(),
      );
      addTearDown(service.dispose);
      service.setForeground(false);
      await service.start();
      expect(service.host.enabled, isFalse);
      service.setForeground(true);
      await until(() => service.host.listening);
      await service.host.disable();
    },
  );
}
