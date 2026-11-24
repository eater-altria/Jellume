import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:volume_controller/volume_controller.dart';

abstract interface class VolumeDevice {
  Future<double> read();
  Future<void> set(double percent);
  StreamSubscription<double> listen(
    void Function(double) changed,
    void Function(Object) error,
  );
}

class SystemVolumeDevice implements VolumeDevice {
  @override
  Future<double> read() async =>
      await VolumeController.instance.getVolume() * 100;
  @override
  Future<void> set(double percent) {
    VolumeController.instance.showSystemUI = false;
    return VolumeController.instance.setVolume(percent / 100);
  }

  @override
  StreamSubscription<double> listen(
    void Function(double) changed,
    void Function(Object) error,
  ) => VolumeController.instance.addListener(
    (value) => changed(value * 100),
    fetchInitialVolume: false,
  )..onError(error);
}

/// System media volume is shared across episodes and survives leaving playback.
/// Player gain stays at unity. Never persist or restore a separate app volume.
class PlaybackVolume extends ChangeNotifier with WidgetsBindingObserver {
  final VolumeDevice device;
  StreamSubscription<double>? _subscription;
  Future<void>? _writer;
  double? value, _pending;
  Object? error;
  bool _closed = false, _started = false, _interactive = true;
  int _revision = 0;
  PlaybackVolume({VolumeDevice? device})
    : device = device ?? SystemVolumeDevice();

  Future<void> start() async {
    if (_started || _closed) return;
    _started = true;
    _interactive =
        (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) ==
        AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _subscription = device.listen(
      (next) {
        if (_closed) return;
        _revision++;
        _publish(next);
      },
      (failure) {
        if (_closed) return;
        error = failure;
        notifyListeners();
      },
    );
    try {
      await read();
    } catch (_) {}
  }

  void _publish(double next) {
    if (_closed || !next.isFinite) return;
    final bounded = next.clamp(0.0, 100.0);
    if (value == bounded && error == null) return;
    value = bounded;
    error = null;
    notifyListeners();
  }

  Future<double> read() async {
    final revision = _revision;
    try {
      final next = await device.read();
      if (!next.isFinite) throw StateError('Invalid system volume');
      if (!_closed && revision == _revision) _publish(next);
      return value ?? next.clamp(0.0, 100.0);
    } catch (failure) {
      if (!_closed && revision == _revision) {
        error = failure;
        notifyListeners();
      }
      rethrow;
    }
  }

  Future<void> set(double percent) {
    if (_closed || !_interactive) return Future.value();
    if (!percent.isFinite) return Future.error(ArgumentError.value(percent));
    _revision++;
    _pending = percent.clamp(0.0, 100.0);
    return _writer ??= _write().whenComplete(() => _writer = null);
  }

  Future<void> _write() async {
    while (!_closed && _interactive && _pending != null) {
      final next = _pending!;
      _pending = null;
      try {
        await device.set(next);
        if (_closed) return;
        // Read back the platform's quantized level (and fixed-volume policies).
        await read();
      } catch (failure) {
        _pending = null;
        rethrow;
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _interactive = state == AppLifecycleState.resumed;
    if (!_interactive) {
      _pending = null;
      _revision++;
    } else if (!_closed) {
      unawaited(read().catchError((Object _) => value ?? 0));
    }
  }

  @override
  void dispose() {
    _closed = true;
    _pending = null;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_subscription?.cancel());
    super.dispose();
  }
}
