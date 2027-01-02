import 'dart:async';

import 'package:flutter/services.dart';

import '../../l10n/strings.dart';
import 'scrape_models.dart';

class ScrapeNotifications {
  ScrapeNotifications({required this.onOpen, required this.onExpired});

  final void Function(String id) onOpen;
  final void Function() onExpired;
  static const _channel = MethodChannel('app.altriayu.jellume/scrape');
  final _sinceUpdate = Stopwatch();
  Timer? _trailing;
  static int _sequence = 0;
  Future<void>? _initialization;
  bool _disposed = false;
  String? _id;
  String? _run;
  String? _lastBody;
  ScrapeStatus? _lastPhase;
  Future<bool>? _starting;

  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<void> initialize() => _initialization ??= _initialize();

  Future<void> _initialize() async {
    if (_disposed) return;
    _channel.setMethodCallHandler((call) async {
      if (_disposed) return;
      final value = call.arguments;
      if (call.method == 'open' && value is String && value.isNotEmpty) {
        onOpen(value);
      } else if (call.method == 'expired' && value != null && value == _run) {
        _reset();
        onExpired();
      }
    });
    final initial = await _call<String>('initialize');
    if (!_disposed && initial != null && initial.isNotEmpty) onOpen(initial);
  }

  String _counts(ScrapeTask task, AppStrings strings) => [
    strings.text('成功 {0} · 失败 {1} · 待确认 {2} · 跳过 {3}', [
      task.success,
      task.failed,
      task.pending,
      task.skipped,
    ]),
    if (task.directoryErrors > 0)
      strings.text('目录错误 {0}', [task.directoryErrors]),
  ].join(' · ');

  Map<String, Object> _message(
    ScrapeTask task,
    AppStrings strings,
    String run,
  ) {
    final scraping = task.status == ScrapeStatus.scraping;
    return {
      'id': task.id,
      'run': run,
      'channel': strings.text('媒体刮削进度'),
      'title': strings.text(scraping ? '正在获取媒体信息' : '正在扫描媒体文件'),
      'body': scraping
          ? [
              if (task.total > 0)
                '${(task.processed * 100 ~/ task.total).clamp(0, 100)}%',
              strings.text('已处理 {0} / {1}', [task.processed, task.total]),
              _counts(task, strings),
            ].join(' · ')
          : strings.text('已扫描 {0} 个文件 · 发现 {1} 个视频', [
              task.scanned,
              task.total,
            ]),
      'done': task.processed,
      'total': scraping ? task.total : 0,
    };
  }

  Future<bool> begin(ScrapeTask task, AppStrings strings) async {
    if (_disposed) return false;
    if (_id == task.id && _starting != null) return _starting!;
    final old = _id;
    if (old != null) unawaited(clear(old));
    _id = task.id;
    final run = _run =
        '${DateTime.now().microsecondsSinceEpoch}-${++_sequence}';
    final message = _message(task, strings, run);
    _remember(task, message);
    return _starting = _start(message, run);
  }

  Future<bool> _start(Map<String, Object> message, String run) async {
    await initialize();
    if (_disposed || _run != run) return false;
    final allowed = await _call<bool>('begin', message);
    return allowed == true && _run == run && !_disposed;
  }

  void _remember(ScrapeTask task, Map<String, Object> message) {
    _lastBody = message['body'] as String;
    _lastPhase = task.status;
    _sinceUpdate
      ..reset()
      ..start();
  }

  Future<void> progress(ScrapeTask task, AppStrings strings) async {
    final run = _run;
    if (_disposed || run == null || task.id != _id || !task.active) return;
    final message = _message(task, strings, run);
    _trailing?.cancel();
    if (_lastPhase == task.status) {
      if (message['body'] == _lastBody) return;
      final remaining = 1000 - _sinceUpdate.elapsedMilliseconds;
      if (remaining > 0) {
        _trailing = Timer(Duration(milliseconds: remaining), () {
          if (_run != run) return;
          _remember(task, message);
          unawaited(_call<void>('progress', message));
        });
        return;
      }
    }
    _remember(task, message);
    await _call<void>('progress', message);
  }

  Future<void> finish(ScrapeTask task, AppStrings strings) async {
    if (_disposed || task.id != _id) return;
    final title = switch (task.status) {
      ScrapeStatus.completed => '媒体刮削已完成',
      ScrapeStatus.partiallyCompleted => '媒体刮削部分完成',
      ScrapeStatus.failed => '媒体刮削失败',
      _ => null,
    };
    if (title == null) return;
    final run = _run;
    _reset();
    await _call<void>('finish', {
      'id': task.id,
      'run': run,
      'channel': strings.text('媒体刮削结果'),
      'title': strings.text(title),
      'body': _counts(task, strings),
    });
  }

  void _reset() {
    _id = null;
    _run = null;
    _starting = null;
    _trailing?.cancel();
    _trailing = null;
    _sinceUpdate.stop();
  }

  Future<void> clear(String id) async {
    if (_disposed) return;
    final run = id == _id ? _run : null;
    if (run != null) _reset();
    await _call<void>('clear', {'id': id, 'run': run});
  }

  void dispose() {
    if (_disposed) return;
    if (_id != null) unawaited(clear(_id!));
    _disposed = true;
    if (_initialization != null) _channel.setMethodCallHandler(null);
    _reset();
  }
}
