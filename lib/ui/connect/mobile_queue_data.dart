part of 'mobile.dart';

class _LibraryImage extends StatelessWidget {
  const _LibraryImage({
    required this.hint,
    required this.width,
    required this.fallback,
  });
  final Object? hint;
  final int width;
  final Widget fallback;

  @override
  Widget build(BuildContext context) {
    if (hint == null) return fallback;
    final state = AppScope.select(
      context,
      (s) => (s.active, s.flag('showPreviewImage')),
    );
    final server = state?.active;
    if (state == null || server == null || !state.flag('showPreviewImage')) {
      return fallback;
    }
    final api = state.api(server);
    final url = ConnectLibraryArt.resolve(api, hint, width: width);
    if (url == null) return fallback;
    return Artwork(api: api, url: url, fallback: fallback);
  }
}

/// A contiguous window around the TV's current snapshot. Discard the entire
/// window on revision changes instead of rebasing edits by list position.
class _QueueWindow {
  _QueueWindow(this.client, this.device, this.revision, Json state)
    : canLoadArt = client.permissions.contains(ConnectPermission.mediaLaunch),
      items = objects(state['items']),
      offset = state['offset'] as int? ?? 0,
      total =
          state['total'] as int? ??
          (state['items'] as List? ?? const []).length {
    _addArt(state, items);
  }
  final bool canLoadArt;
  final art = <String, Json>{};
  void _addArt(Json state, List<Json> rows) {
    if (!canLoadArt) return;
    final ids = rows.map((e) => e['id']).toSet();
    for (final hint in objects(state['queueArt']).take(80)) {
      final id = hint['id'];
      if (id is String && ids.contains(id)) {
        art[id] = {...hint}..remove('id');
      }
    }
  }

  final ConnectController client;
  final Object? device, revision;
  final int total;
  int offset;
  List<Json> items;
  bool loading = false;
  bool get before => offset > 0;
  bool get after => offset + items.length < total;

  Future<void> load(bool previous) async {
    final start = previous ? math.max(0, offset - 80) : offset + items.length;
    final page = await client.send('queue.page', {
      'offset': start,
      'revision': revision,
    });
    if (page['revision'] != revision ||
        page['total'] != total ||
        page['offset'] != start) {
      throw const ConnectFailure('conflict');
    }
    final batch = objects(page['items']);
    if (batch.isEmpty ||
        batch.length > 80 ||
        start + batch.length > total ||
        (previous && start + batch.length < offset)) {
      throw const ConnectFailure('conflict');
    }
    final merged = previous
        ? [...batch.take(offset - start), ...items]
        : [...items, ...batch];
    final ids = <String>{};
    for (final row in merged) {
      if (row['id'] is! String ||
          row['title'] is! String ||
          !ids.add(row['id'])) {
        throw const ConnectFailure('conflict');
      }
    }
    _addArt(page, batch);
    items = merged;
    if (previous) offset = start;
  }
}

/// Demand comes from mounted rows, never the length of the queue. Keep a
/// single request in flight across window changes and cache negative results.
class _QueueImages {
  final _rows = <_ThumbState>{};
  final _cache = <String, Uint8List?>{};
  _QueueWindow? window;
  bool active = false;
  bool fetching = false;
  Timer? delay;
  void attach(_QueueWindow? next, bool enabled) {
    if (next != window) {
      _cache.clear();
      window = next;
    }
    active = enabled && next != null;
    if (active) {
      schedule();
    } else {
      delay?.cancel();
      delay = null;
    }
  }

  void schedule() {
    if (!active || fetching || delay != null || _rows.isEmpty) return;
    delay = Timer(const Duration(milliseconds: 220), () {
      delay = null;
      fetch();
    });
  }

  Future<void> fetch() async {
    final request = window;
    if (!active || request == null || fetching) return;
    final row = _rows
        .where(
          (r) =>
              r.widget.window == request &&
              !_cache.containsKey(r.widget.id) &&
              r.visible,
        )
        .firstOrNull;
    if (row == null) return;
    fetching = true;
    final id = row.widget.id;
    Uint8List? bytes;
    try {
      final result = await request.client.send('queue.thumbnail', {
        'id': id,
        'revision': request.revision,
      });
      final data = result['data'];
      if (data is String &&
          data.isNotEmpty &&
          data.length <= 131072 &&
          result['mime'] == 'image/jpeg') {
        bytes = base64Decode(data);
      }
    } catch (_) {
      // Decorations must not interrupt queue management.
    } finally {
      fetching = false;
      if (window == request) {
        if (_cache.length >= 40) _cache.remove(_cache.keys.first);
        _cache[id] = bytes;
        for (final r in _rows) {
          if (r.widget.id == id) r.refresh();
        }
      }
      schedule();
    }
  }

  void dispose() {
    attach(null, false);
    _rows.clear();
  }
}

class _Thumb extends StatefulWidget {
  const _Thumb({
    required this.pool,
    required this.window,
    required this.id,
    required this.color,
  });
  final _QueueImages pool;
  final _QueueWindow window;
  final String id;
  final Color color;
  @override
  State<_Thumb> createState() => _ThumbState();
}

class _ThumbState extends State<_Thumb> {
  ScrollPosition? scroll;
  bool get visible {
    if (!mounted || scroll == null || scroll!.isScrollingNotifier.value) {
      return false;
    }
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return false;
    final origin = box.localToGlobal(Offset.zero, ancestor: viewport);
    return viewport.paintBounds.overlaps(origin & box.size);
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  void wake() => widget.pool.schedule();
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    scroll?.isScrollingNotifier.removeListener(wake);
    scroll = Scrollable.maybeOf(context)?.position;
    scroll?.isScrollingNotifier.addListener(wake);
    widget.pool._rows.add(this);
    wake();
  }

  @override
  void dispose() {
    scroll?.isScrollingNotifier.removeListener(wake);
    widget.pool._rows.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bytes = widget.pool._cache[widget.id];
    final placeholder = ColoredBox(
      color: widget.color,
      child: const Icon(Icons.movie_outlined),
    );
    if (bytes == null) {
      wake();
      return placeholder;
    }
    return Image.memory(
      bytes,
      cacheWidth: 180,
      fit: BoxFit.cover,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => placeholder,
    );
  }
}
