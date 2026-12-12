import 'dart:async';

import '../core/api.dart';
import '../core/models.dart';

/// One playback route. At most one request and one pending snapshot.
class PlaybackReporter {
  PlaybackReporter(this._api);

  final MediaApi _api;
  Timer? _periodic;
  Json? _pending;
  Future<void>? _running, _finished;
  Completer<void>? _interrupt;
  static const _closingBudget = Duration(milliseconds: 500);

  void start(Json Function() snapshot) {
    if (_periodic != null || _finished != null) return;
    _periodic = Timer.periodic(
      const Duration(seconds: 10),
      (_) => progress(snapshot()),
    );
    _running = _drain('/Sessions/Playing', snapshot());
  }

  void pauseTimer() => _periodic?.cancel();

  void progress(Json body) {
    if (_periodic == null || _finished != null) return;
    if (_running != null) {
      _pending = body;
    } else {
      _running = _drain('/Sessions/Playing/Progress', body);
    }
  }

  Future<void> _drain(String path, Json body) async {
    await _send((scope) => _api.post(path, body: body, scope: scope));
    while (_pending != null) {
      final latest = _pending!;
      _pending = null;
      await _send(
        (scope) =>
            _api.post('/Sessions/Playing/Progress', body: latest, scope: scope),
      );
    }
    _running = null;
  }

  Future<void> finish(Json body, {required bool encoded}) =>
      _finished ??= _finish(body, encoded);

  Future<void> _finish(Json body, bool encoded) async {
    pauseTimer();
    // Shorten the deadline of an already running request as well.
    final interrupt = _interrupt;
    final timer = interrupt == null
        ? null
        : Timer(_closingBudget, interrupt.complete);
    await _running;
    timer?.cancel();
    if (_periodic != null) {
      await _send(
        (scope) =>
            _api.post('/Sessions/Playing/Stopped', body: body, scope: scope),
      );
    }
    if (encoded && string(body['PlaySessionId']).isNotEmpty) {
      await _send(
        (scope) => _api.request(
          'DELETE',
          '/Videos/ActiveEncodings',
          params: {
            'DeviceId': _api.server.deviceId,
            'PlaySessionId': body['PlaySessionId'],
          },
          scope: scope,
        ),
      );
    }
  }

  Future<void> _send(Future<Object?> Function(RequestScope) send) async {
    final scope = RequestScope();
    final interrupt = _interrupt = Completer<void>();
    try {
      await Future.any<Object?>([send(scope), interrupt.future]).timeout(
        _finished == null ? const Duration(seconds: 8) : _closingBudget,
      );
    } catch (_) {
      // Reports are best effort. A failure must not suppress cleanup.
    } finally {
      _interrupt = null;
      scope.cancel();
    }
  }
}
