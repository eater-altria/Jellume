part of 'queue_picker.dart';

/// Match only the mounted library rows. The TV alone decides which entries
/// exist, including any added by another controller or outside the first page.
class _QueueMark {
  const _QueueMark({
    this.id,
    this.current = false,
    this.checking = false,
    this.failed = false,
    this.ambiguous = false,
  });
  final String? id;
  final bool current, checking, failed, ambiguous;
}

const _absent = _QueueMark();
const _checking = _QueueMark(checking: true);
const _failed = _QueueMark(failed: true);
const _ambiguous = _QueueMark(ambiguous: true);

class _PickerMarks extends ChangeNotifier {
  _PickerMarks(this.bus, this.server);

  final ConnectBus bus;
  final Server server;
  final _mounted = <MediaItem, int>{};
  final _results = <MediaItem, _QueueMark>{};
  final _last = <MediaItem, _QueueMark>{};
  final _clock = Stopwatch()..start();
  ConnectController get _client => bus.client;
  RequestScope? _request;
  Timer? _timer;
  int _next = 0;
  String? _stableId;
  bool _active = false;
  ({int revision, String? playing})? _queue;

  void activate(bool value) {
    _active = value;
    sync(force: true);
  }

  void sync({bool force = false}) {
    final q = object(_client.state['queue']);
    final revision = q['revision'];
    final next = _active && q['match'] == true && revision is int
        ? (revision: revision, playing: q['currentId'] as String?)
        : null;
    if (!force && _queue == next) return;
    _timer?.cancel();
    _timer = null;
    _request?.cancel();
    _request = null;
    // Keep unrelated buttons stable during a revision change so an editor
    // can tap several different episodes in rapid succession. A stale
    // removal still names its exact row, never its changing list position.
    if (next == null || force) {
      _last.clear();
    } else if (_queue == null) {
      for (final item in _mounted.keys) {
        _last[item] = _absent;
      }
    } else {
      _last.addAll(_results);
    }
    _queue = next;
    _results.clear();
    if (_active) {
      _schedule();
      // This can run while a route is restoring its visibility.
      scheduleMicrotask(() {
        if (_active) notifyListeners();
      });
    }
  }

  void watch(MediaItem item) {
    if (item.isSeries) return;
    _mounted[item] = (_mounted[item] ?? 0) + 1;
    _schedule();
  }

  void unwatch(MediaItem item) {
    final count = _mounted[item] ?? 0;
    if (count <= 1) {
      _mounted.remove(item);
      _results.remove(item);
      _last.remove(item);
    } else {
      _mounted[item] = count - 1;
    }
  }

  _QueueMark mark(MediaItem item) {
    if (item.isSeries || _queue == null) return _absent;
    final row = _results[item] ?? _last[item] ?? _checking;
    if (row.id != null && row.id == _queue?.playing) {
      return _QueueMark(id: row.id, current: true);
    }
    return row;
  }

  void edited(MediaItem item) {
    if (_queue != null && !_results.containsKey(item)) _last.remove(item);
  }

  void _schedule() {
    if (!_active ||
        _queue == null ||
        _request != null ||
        _timer != null ||
        _mounted.length == _results.length) {
      return;
    }
    // Coalesce a sliver's layout pass and cap lookups during rapid scrolling.
    final delay = (_next - _clock.elapsedMilliseconds).clamp(0, 160);
    _timer = Timer(Duration(milliseconds: delay), () {
      _timer = null;
      unawaited(_lookup());
    });
  }

  Future<void> _lookup() async {
    final q = _queue;
    if (!_active || q == null || _request != null) return;
    final rows = _mounted.keys.where((e) => !_results.containsKey(e)).toList();
    if (rows.isEmpty) return;
    final scope = _request = RequestScope();
    try {
      if (!server.isFileSource && server.remoteServerId.isEmpty) {
        final id =
            _stableId ?? await resolveConnectServerId(bus.app, server, scope);
        scope.check();
        if (id.trim().isEmpty) throw const ConnectFailure('sourceMissing');
        _stableId = id;
      }
      final keys = <MediaItem, Set<String>>{};
      for (final item in rows) {
        if (!_mounted.containsKey(item)) continue;
        final candidates = connectQueueKeys(
          server,
          item,
          stableId: _stableId,
        ).toSet();
        keys[item] = candidates;
      }
      final all = keys.values.expand((v) => v).toSet().toList();
      final hits = <String, String>{};
      final ambiguous = <String>{};
      for (var index = 0; index < all.length; index += connectQueueBatch) {
        final batch = all.skip(index).take(connectQueueBatch).toSet();
        if (index > 0) await scope.delay(const Duration(milliseconds: 160));
        _next = _clock.elapsedMilliseconds + 160;
        final answer = await _client.sendScoped('queue.match', {
          'revision': q.revision,
          'keys': batch.toList(),
        }, scope);
        scope.check();
        final entries = answer['entries'];
        if (answer['revision'] != q.revision ||
            entries is! List ||
            entries.length > batch.length) {
          throw const ConnectFailure('conflict');
        }
        final multiple = answer['ambiguous'] ?? const [];
        if (multiple is! List ||
            multiple.length + entries.length > batch.length) {
          throw const ConnectFailure('invalid');
        }
        for (final key in multiple) {
          if (key is! String || !batch.contains(key) || !ambiguous.add(key)) {
            throw const ConnectFailure('invalid');
          }
        }
        for (final result in entries) {
          final entry = object(result);
          final String? key = entry['key'], id = entry['id'];
          if (key == null ||
              !batch.contains(key) ||
              hits.containsKey(key) ||
              ambiguous.contains(key) ||
              id == null ||
              id.isEmpty) {
            throw const ConnectFailure('invalid');
          }
          hits[key] = id;
        }
      }
      for (final row in keys.entries) {
        if (!_mounted.containsKey(row.key)) continue;
        final ids = row.value
            .map((key) => hits[key])
            .whereType<String>()
            .toSet();
        final id = ids.singleOrNull;
        // Never offer removal of an ambiguous selection or the playing row.
        _results[row.key] = ids.length > 1 || row.value.any(ambiguous.contains)
            ? _ambiguous
            : _QueueMark(id: id, current: id != null && id == q.playing);
      }
    } catch (_) {
      if (!scope.cancelled) {
        for (final item in rows.where(_mounted.containsKey)) {
          _results[item] = _failed;
        }
      }
    } finally {
      scope.cancel();
      if (_request == scope) {
        _request = null;
        notifyListeners();
        _schedule();
      }
    }
  }

  @override
  void dispose() {
    _active = false;
    _timer?.cancel();
    _request?.cancel();
    _request = null;
    super.dispose();
  }
}

class _PickRow extends StatefulWidget {
  const _PickRow({
    super.key,
    required this.marks,
    required this.item,
    required this.inSeries,
    required this.pending,
    required this.pick,
  });
  final _PickerMarks marks;
  final MediaItem item;
  final bool pending, inSeries;
  final void Function(MediaItem item, String? remove, {required bool quick})
  pick;

  @override
  State<_PickRow> createState() => _PickRowState();
}

class _PickRowState extends State<_PickRow> {
  @override
  void initState() {
    super.initState();
    widget.marks.watch(widget.item);
  }

  @override
  void didUpdateWidget(_PickRow old) {
    super.didUpdateWidget(old);
    if (widget.item != old.item || widget.marks != old.marks) {
      old.marks.unwatch(old.item);
      widget.marks.watch(widget.item);
    }
  }

  @override
  void dispose() {
    widget.marks.unwatch(widget.item);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return ListenableBuilder(
      listenable: widget.marks,
      builder: (context, _) {
        final mark = widget.marks.mark(item);
        final disabled = widget.pending || mark.current || mark.checking;
        void pick(bool quick) {
          if (mark.ambiguous) {
            toast(context, context.tr('有多个匹配项，请在播放队列中选择要移除的项目。'));
          } else if (mark.failed) {
            widget.marks.sync(force: true);
          } else {
            widget.pick(item, mark.id, quick: quick);
          }
        }

        final label = switch (mark) {
          _ when item.isSeries => '剧集',
          _ when widget.pending => '正在更新播放队列',
          _ when mark.ambiguous => '有多个匹配项，请在播放队列中选择要移除的项目。',
          _ when mark.failed => '重新核对播放队列',
          _ when mark.checking => '正在核对播放队列',
          _ when mark.current => '正在播放',
          _ when mark.id != null => '从电视播放队列移除',
          _ => '添加到电视播放队列',
        };
        final icon = switch (mark) {
          _ when item.isSeries => Icons.chevron_right,
          _ when mark.ambiguous => Icons.playlist_add_check,
          _ when mark.failed => Icons.refresh,
          _ when mark.current => Icons.equalizer_rounded,
          _ when mark.id != null => Icons.remove_circle_outline,
          _ => Icons.add_circle_outline,
        };
        return Row(
          children: [
            Expanded(
              child: ExcludeFocus(
                excluding: disabled,
                child: IgnorePointer(
                  ignoring: disabled,
                  child: MediaCard(
                    key: ValueKey(item.id),
                    server: widget.marks.server,
                    item: item,
                    horizontal: true,
                    landscape: item.isEpisode,
                    showEpisodeSeason: true,
                    showSeriesName: !widget.inSeries,
                    onTap: () => pick(false),
                  ),
                ),
              ),
            ),
            IconButton(
              key: ValueKey('queue-picker-toggle-${item.id}'),
              tooltip: context.tr(label),
              onPressed: disabled ? null : () => pick(true),
              icon: Icon(widget.pending ? Icons.schedule_rounded : icon),
            ),
          ],
        );
      },
    );
  }
}
