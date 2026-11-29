import 'package:screen_brightness/screen_brightness.dart';

abstract interface class BrightnessDevice {
  Future<double> read();
  Future<bool> hasOverride();
  Future<void> set(double value);
  Future<void> reset();
}

class ApplicationBrightnessDevice implements BrightnessDevice {
  Future<void>? _immediate;
  @override
  Future<double> read() => ScreenBrightness.instance.application;
  @override
  Future<bool> hasOverride() =>
      ScreenBrightness.instance.hasApplicationScreenBrightnessChanged;
  @override
  Future<void> set(double value) async {
    // The plugin's one-second animation lags behind continuous drags and can
    // leave a brightness read reporting the previous frame during restoration.
    try {
      await (_immediate ??= ScreenBrightness.instance.setAnimate(false));
    } catch (_) {
      _immediate = null;
      rethrow;
    }
    await ScreenBrightness.instance.setApplicationScreenBrightness(value);
  }

  @override
  Future<void> reset() =>
      ScreenBrightness.instance.resetApplicationScreenBrightness();
}

/// Serializes native writes and restores the entry state after the last write.
class PlaybackBrightness {
  final BrightnessDevice device;
  Future<void>? _capture, _writer, _closing;
  double? _original, _pending;
  bool _hadOverride = false, _changed = false, _closed = false;
  PlaybackBrightness({BrightnessDevice? device})
    : device = device ?? ApplicationBrightnessDevice();

  Future<void> _initialize() => _capture ??= _captureOriginal();

  Future<void> _captureOriginal() async {
    try {
      _hadOverride = await device.hasOverride();
      _original = await device.read();
    } catch (_) {
      _capture = null;
      rethrow;
    }
  }

  Future<double> read() async {
    await _initialize();
    return device.read();
  }

  Future<void> set(double value) {
    if (_closed) return Future.value();
    _pending = value.clamp(0.05, 1);
    return _writer ??= _write().whenComplete(() => _writer = null);
  }

  Future<void> _write() async {
    await _initialize();
    while (!_closed && _pending != null) {
      final value = _pending!;
      _pending = null;
      _changed = true;
      await device.set(value);
    }
  }

  Future<void> close() => _closing ??= () async {
    _closed = true;
    _pending = null;
    try {
      await _writer;
    } catch (_) {
      // A failed gesture must still restore any earlier successful write.
    }
    if (!_changed) return;
    if (_hadOverride) {
      await device.set(_original!);
    } else {
      await device.reset();
    }
  }();
}
