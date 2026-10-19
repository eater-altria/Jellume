import 'dart:async';
import 'package:flutter/foundation.dart';
import 'api.dart';
import 'models.dart';

typedef PageFetcher =
    Future<MediaPage> Function(int offset, RequestScope scope);

/// Similar/season endpoints support fetching the entire collection. Keep that
/// full result separate from its bounded grid presentation, and refetch on a
/// refresh instead of reusing the twelve preview cards from the detail page.
PageFetcher fullCollectionPages(
  Future<MediaPage> Function(RequestScope) fetch, {
  int batchSize = 36,
}) {
  List<MediaItem>? items;
  return (offset, scope) async {
    scope.check();
    if (offset == 0 || items == null) {
      final page = await fetch(scope);
      scope.check();
      items = page.items;
    }
    final current = items!;
    return MediaPage(
      current.skip(offset).take(batchSize).toList(),
      current.length,
    );
  };
}

/// Keeps the server offset separate from the deduplicated presentation. Pausing
/// retains the interrupted operation, including whether it was a refresh.
class MediaPager extends ChangeNotifier {
  final PageFetcher fetch;
  final int batchSize;
  List<MediaItem> items = [];
  int offset = 0;
  int? total;
  bool loading = false, refreshing = false, complete = false, disposed = false;
  bool _active = true;
  bool? _pendingRefresh;
  Object? error;
  RequestScope _scope = RequestScope();
  int _generation = 0;
  Future<void>? _job;
  MediaPager(this.fetch, {this.batchSize = 24});

  bool get active => _active;
  bool get interrupted => _pendingRefresh != null;
  Future<void> load({bool refresh = false}) {
    if (disposed) return Future.value();
    if (!_active) {
      _pendingRefresh = (_pendingRefresh ?? false) || refresh;
      return Future.value();
    }
    if (loading) return _job ?? Future.value();
    if (complete && !refresh) return Future.value();
    _pendingRefresh = null;
    loading = true;
    refreshing = refresh;
    error = null;
    final generation = _generation;
    final scope = _scope;
    // Set the job before notifying: listeners may synchronously request the
    // same page, and must join this operation rather than start another one.
    final completer = Completer<void>();
    _job = completer.future;
    notifyListeners();
    () async {
      try {
        final page = await fetch(refresh ? 0 : offset, scope);
        if (disposed || generation != _generation || scope.cancelled) return;
        final previous = refresh ? <MediaItem>[] : items;
        final ids = previous.map((i) => i.id).toSet();
        final incoming = page.items.where((i) => ids.add(i.id)).toList();
        items = [...previous, ...incoming];
        offset = (refresh ? 0 : offset) + page.rawCount;
        total = page.total;
        complete =
            page.rawCount == 0 ||
            incoming.isEmpty ||
            (total != null ? offset >= total! : page.rawCount < batchSize);
      } catch (e) {
        if (!disposed && generation == _generation && !scope.cancelled) {
          error = e;
        }
      } finally {
        if (!disposed && generation == _generation && !scope.cancelled) {
          loading = false;
          refreshing = false;
          _job = null;
          notifyListeners();
        }
        completer.complete();
      }
    }();
    return completer.future;
  }

  void _cancel() {
    _generation++;
    _scope.cancel();
    _scope = RequestScope();
    loading = false;
    refreshing = false;
    _job = null;
  }

  void cancel() {
    _pendingRefresh = null;
    _cancel();
  }

  void pause() {
    if (!_active || disposed) return;
    _active = false;
    if (loading) _pendingRefresh = refreshing;
    _cancel();
  }

  Future<void> resume() {
    if (disposed) return Future.value();
    _active = true;
    final pending = _pendingRefresh;
    if (pending != null) return load(refresh: pending);
    return Future.value();
  }

  /// A server-side filtered item was removed. An in-flight page uses a now
  /// stale offset, so restart that page from the adjusted offset as well.
  void removeWhere(bool Function(MediaItem) predicate) {
    final next = items.where((i) => !predicate(i)).toList();
    final removed = items.length - next.length;
    if (removed == 0) return;
    final interrupted = loading ? refreshing : _pendingRefresh;
    _cancel();
    items = next;
    offset = (offset - removed).clamp(0, offset);
    if (total != null) total = (total! - removed).clamp(0, total!);
    complete = total != null ? offset >= total! : complete;
    _pendingRefresh = interrupted;
    notifyListeners();
    if (_active && interrupted != null) unawaited(resume());
  }

  @override
  void dispose() {
    disposed = true;
    _scope.cancel();
    super.dispose();
  }
}
