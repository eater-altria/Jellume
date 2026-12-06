import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class PlaybackFullscreen extends ChangeNotifier {
  static const _channel = MethodChannel('app.altriayu.jellume/duo_playback');

  static bool get _canReadDuo =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  static Future<bool> isDuoDevice() async {
    if (!_canReadDuo) return false;
    try {
      return await _channel.invokeMethod<bool>('isDuo') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  final bool television;
  bool _inner = false;
  bool _fullscreen = false;
  bool _landscape = false;
  bool _orientationChanged = false;
  bool _changing = false;
  bool _refreshRequested = false;
  bool _disposed = false;
  Future<void>? _operation;
  Future<void>? _restoration;

  PlaybackFullscreen({required this.television});

  bool get showExitIcon => _inner && _fullscreen;
  String get tooltipKey => !_inner ? '横竖屏切换' : (_fullscreen ? '退出全屏' : '全屏');

  Future<void> _readDisplay() async {
    if (television || !_canReadDuo) return;
    final Map<String, bool>? state;
    try {
      state = await _channel.invokeMapMethod<String, bool>('state');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
    if (state == null) return;

    final wasInner = _inner;
    final wasFullscreen = _fullscreen;
    _inner = state['inner'] == true;
    _fullscreen = state['fullscreen'] == true;
    if (_restoration != null) return;
    if (wasInner && !_inner && _fullscreen != _landscape) {
      await _setSystemUi(_landscape);
    }
    if (!_disposed &&
        (wasInner != _inner || (_inner && wasFullscreen != _fullscreen))) {
      notifyListeners();
    }
  }

  Future<void> refresh() async {
    if (television || !_canReadDuo || _restoration != null) return;
    _refreshRequested = true;
    if (_changing || _operation != null) return;
    await _track(_refreshDisplay());
  }

  Future<void> _refreshDisplay() async {
    do {
      _refreshRequested = false;
      await _readDisplay();
    } while (_refreshRequested && _restoration == null);
  }

  Future<void> toggle({bool enter = false}) async {
    if (television || _changing || _restoration != null) return;
    _changing = true;
    try {
      await _operation;
      if (_restoration == null) await _track(_change(enter: enter));
    } finally {
      _changing = false;
      if (_refreshRequested) await refresh();
    }
  }

  Future<void> _change({required bool enter}) async {
    // Sample again at the time of the action. The screen may have moved
    // since Flutter last delivered its metrics.
    await _readDisplay();
    if (_restoration != null) return;
    if (_inner) {
      if (!enter || !_fullscreen) await _setSystemUi(!_fullscreen);
      await _readDisplay();
      return;
    }

    _landscape = enter || !_landscape;
    _orientationChanged = true;
    await SystemChrome.setPreferredOrientations(
      _landscape
          ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
          : [DeviceOrientation.portraitUp],
    );
    await _setSystemUi(_landscape);
    await _readDisplay();
  }

  Future<void> _track(Future<void> operation) =>
      _operation = operation.whenComplete(() => _operation = null);

  Future<void> _setSystemUi(bool fullscreen) =>
      SystemChrome.setEnabledSystemUIMode(
        fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );

  Future<void> restore() => _restoration ??= _restore();

  Future<void> _restore() async {
    if (television) return;
    try {
      await _operation;
    } finally {
      try {
        if (!_inner || _orientationChanged) {
          await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
        }
      } finally {
        await _setSystemUi(false);
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
