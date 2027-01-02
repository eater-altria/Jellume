import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/connect/connect.dart';

import 'support/connect_fixture.dart';

/// Android may reject the NSD operation synchronously. The denial event can
/// reach the service before the original method call's successful reply.
class _AndroidDiscovery extends FixturePlatform {
  bool reject = true;

  @override
  Future<bool> invoke(String method, [Json? data]) async {
    final response = super.invoke(method, data);
    if (reject && (method == 'discover' || method == 'advertise')) {
      await handler!('discoveryFailed', {'denied': true});
    }
    return response;
  }
}

void main() {
  connectTestBinding();

  test('a synchronous NSD denial stops discovery without blocking direct QR pairing', () async {
    final tvPlatform = _AndroidDiscovery();
    final phonePlatform = _AndroidDiscovery();
    var probes = 0;
    final tv = await connectFixture(
      host: true,
      platform: tvPlatform,
      interfaces: () async {
        probes++;
        return [InternetAddress.loopbackIPv4];
      },
    );
    final phone = await connectFixture(platform: phonePlatform);
    await tv.host.showPairing();
    await phone.client.discover();
    expect(tv.host.localNetworkDenied, isTrue);
    expect(tv.host.listening, isTrue);
    expect(tv.host.link, isNotNull);
    expect(phone.client.localNetworkDenied, isTrue);
    expect(phone.client.status, ConnectStatus.error);
    expect(
      tvPlatform.calls,
      containsAllInOrder(['advertise', 'stopAdvertising']),
    );
    expect(
      phonePlatform.calls,
      containsAllInOrder(['discover', 'stopDiscovery']),
    );

    tv.host.networkChanged();
    phone.client.networkChanged();
    await until(() => probes == 2);
    await phone.client.pair(tv.host.link.toString());
    expect(phone.client.connected, isTrue);
    expect(tvPlatform.calls.where((v) => v == 'advertise'), hasLength(1));
    expect(phonePlatform.calls.where((v) => v == 'discover'), hasLength(1));

    tvPlatform.reject = phonePlatform.reject = false;
    await tv.host.enable();
    await phone.client.discover();
    expect(tv.host.localNetworkDenied, isFalse);
    expect(phone.client.localNetworkDenied, isFalse);
    expect(tvPlatform.calls.where((v) => v == 'advertise'), hasLength(2));
    expect(phonePlatform.calls.where((v) => v == 'discover'), hasLength(2));
    expect(phone.client.connected, isTrue);
    await phone.client.disconnect();
    await tv.host.disable();
  });
}
