import 'dart:io';

import '../network_policy.dart';

/// LAN listeners opt in to physical Wi-Fi and Ethernet interfaces only. In
/// particular, never "fall back" to a private address on a VPN, cellular
/// modem, peer-to-peer interface or container bridge.
class ConnectInterfaces {
  static bool physical(String name) =>
      RegExp(r'^(?:en|eth|wlan|wifi|lan|usb|ap)\d+$').hasMatch(name) ||
      RegExp(r'^(?:en|wl)[opsx][a-z0-9]+$').hasMatch(name);

  final _identities = <String, String>{};

  // IPv4 and IPv6 from a single adapter do not constitute two LANs.
  static bool needsSelection(Iterable<String> identities) =>
      identities.map((id) => id.split('/').first).toSet().length > 1;

  Future<List<InternetAddress>> list() async {
    final networks = await NetworkInterface.list();
    _identities.clear();
    final result = <InternetAddress>[];
    for (final family in [InternetAddressType.IPv4, InternetAddressType.IPv6]) {
      for (final network in networks) {
        if (!physical(network.name)) continue;
        for (final ip in network.addresses) {
          if (ip.type != family ||
              ip.isLoopback ||
              ip.isLinkLocal ||
              !isAllowedHttpHost(ip.address) ||
              _identities.containsKey(ip.address)) {
            continue;
          }
          _identities[ip.address] = '${network.name}/${family.name}';
          result.add(ip);
        }
      }
    }
    return result;
  }

  String? identity(String address) => _identities[address];
}
