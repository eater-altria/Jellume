import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Device battery level and charging state snapshot.
@immutable
class BatterySnapshot {
  final int level;
  final bool charging;

  const BatterySnapshot({required this.level, required this.charging});

  static BatterySnapshot? fromPlatform(Object? value) {
    if (value is! Map) return null;
    final rawLevel = value['level'];
    if (rawLevel is! num || !rawLevel.isFinite) return null;
    final percent = rawLevel.round();
    if (percent < 0 || percent > 100) return null;
    return BatterySnapshot(
      level: percent,
      charging: value['charging'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BatterySnapshot &&
          level == other.level &&
          charging == other.charging;

  @override
  int get hashCode => Object.hash(level, charging);

  @override
  String toString() => 'BatterySnapshot(level: $level, charging: $charging)';
}

abstract interface class BatteryDevice {
  Stream<BatterySnapshot?> watch();
}

class PlatformBatteryDevice implements BatteryDevice {
  static const EventChannel channel = EventChannel(
    'app.altriayu.jellume/battery',
  );

  const PlatformBatteryDevice();

  @override
  Stream<BatterySnapshot?> watch() =>
      channel.receiveBroadcastStream().map(BatterySnapshot.fromPlatform);
}

/// Observes live device battery updates while the player page is active.
class PlaybackBattery extends ChangeNotifier {
  final BatteryDevice device;
  StreamSubscription<BatterySnapshot?>? _subscription;
  BatterySnapshot? _snapshot;
  bool _started = false;
  bool _closed = false;

  PlaybackBattery({BatteryDevice? device})
    : device = device ?? const PlatformBatteryDevice();

  BatterySnapshot? get snapshot => _snapshot;

  void start() {
    if (_started || _closed) return;
    _started = true;
    try {
      _subscription = device.watch().listen(
        (next) {
          if (_closed || _snapshot == next) return;
          _snapshot = next;
          notifyListeners();
        },
        onError: (Object _) {
          // Leave battery info hidden if the platform cannot report it.
        },
        cancelOnError: false,
      );
    } on MissingPluginException {
      // Tests and unsupported platforms simply omit the battery indicator.
    } on PlatformException {
      // Keep playback unaffected if the native battery channel fails.
    }
  }

  @override
  void dispose() {
    _closed = true;
    final sub = _subscription;
    _subscription = null;
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }
    super.dispose();
  }
}
