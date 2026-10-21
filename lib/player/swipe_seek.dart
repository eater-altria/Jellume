import 'dart:async';

/// Capture the position and sensitivity once so native progress updates cannot
/// move the drag's origin. A screen width has the same meaning in either layout.
class SwipeSeekDrag {
  final Duration origin, duration;
  final double width, secondsPerScreen;
  double _distance = 0;
  SwipeSeekDrag({
    required Duration position,
    required this.duration,
    required this.width,
    required double sensitivity,
  }) : origin = Duration(
         microseconds: position.inMicroseconds.clamp(
           0,
           duration.inMicroseconds,
         ),
       ),
       secondsPerScreen = sensitivity.isFinite
           ? sensitivity.clamp(30, 300)
           : 120;

  void move(double dx) {
    if (dx.isFinite) _distance += dx;
  }

  Duration get target {
    if (width <= 0 || !width.isFinite) return origin;
    final seconds = (_distance / width * secondsPerScreen).round();
    return Duration(
      microseconds:
          (origin.inMicroseconds + seconds * Duration.microsecondsPerSecond)
              .clamp(0, duration.inMicroseconds),
    );
  }

  Duration get delta => target - origin;
}

/// Seek the real video while dragging. Keep only the latest pending position;
/// native seeks never overlap, and release flushes the final target immediately.
class LiveSeekDispatcher {
  final Future<void> Function(Duration) seek;
  final void Function(Object) onError;
  final Duration interval;
  Timer? _timer;
  Duration? _pending, _last;
  bool _writing = false, _finishing = false, _closed = false;
  Completer<void>? _finished;
  bool get closed => _closed;

  LiveSeekDispatcher({
    required this.seek,
    required this.onError,
    this.interval = const Duration(milliseconds: 80),
  });

  void update(Duration target) {
    if (_closed || _finishing) return;
    _pending = target;
    if (!_writing && _timer == null) unawaited(_write());
  }

  Future<void> finish(Duration target) {
    if (_closed) return Future.value();
    _finished ??= Completer<void>();
    _finishing = true;
    _pending = target;
    _timer?.cancel();
    _timer = null;
    if (!_writing) unawaited(_write());
    return _finished!.future;
  }

  Future<void> _write() async {
    if (_closed || _writing || _pending == null) return;
    final target = _pending!;
    _pending = null;
    _writing = true;
    try {
      if (target != _last) {
        await seek(target);
        _last = target;
      }
    } catch (error) {
      if (!_closed) {
        cancel();
        onError(error);
      }
    } finally {
      _writing = false;
    }
    if (_closed) return;
    if (_finishing) {
      if (_pending != null) {
        unawaited(_write());
      } else {
        cancel();
      }
    } else {
      _timer = Timer(interval, () {
        _timer = null;
        if (_pending != null) unawaited(_write());
      });
    }
  }

  /// Already submitted native seeks may finish, but queued seeks are discarded.
  void cancel() {
    _closed = true;
    _pending = null;
    _timer?.cancel();
    _timer = null;
    if (_finished?.isCompleted == false) _finished!.complete();
  }
}
