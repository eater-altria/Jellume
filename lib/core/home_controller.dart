import 'dart:async';
import 'package:flutter/foundation.dart';
import 'api.dart';
import 'models.dart';
import 'pagination.dart';

class HomeController extends ChangeNotifier {
  final MediaApi api;
  List<MediaItem> libraries = [];
  final Map<String, MediaPager> rows = {};
  RequestScope _scope = RequestScope();
  bool active, loading = false, disposed = false;
  bool _refreshPending = false;
  Object? error;
  String? heroId;
  HomeController(this.api, {this.active = true});

  Iterable<MapEntry<String, MediaPager>> get sections sync* {
    for (final key in ['resume', 'next', ...libraries.map((l) => l.id)]) {
      if (rows.containsKey(key)) yield MapEntry(key, rows[key]!);
    }
  }

  List<MediaItem> get heroes {
    final ids = <String>{};
    return sections
        .where((e) => !['resume', 'next'].contains(e.key))
        .expand((e) => e.value.items)
        .where((i) => !i.isContainer && ids.add(i.id))
        .toList();
  }

  MediaItem? get hero =>
      heroes.where((i) => i.id == heroId).firstOrNull ?? heroes.firstOrNull;
  void selectHero(MediaItem item) {
    if (heroId == item.id || disposed) return;
    heroId = item.id;
    notifyListeners();
  }

  Future<MediaPage> _fetch(String key, int offset, RequestScope scope) {
    if (key == 'resume') return api.resume(offset, scope);
    if (key == 'next') return api.nextUp(offset, scope);
    final library = libraries.firstWhere((l) => l.id == key);
    return api.query({
      'ParentId': library.id,
      'IncludeItemTypes': libraryTypes(library),
      'StartIndex': offset,
      'Limit': 24,
      'SortBy': 'DateCreated,SortName',
      'SortOrder': 'Descending,Ascending',
      'GroupItemsIntoCollections': false,
    }, scope);
  }

  void _changed() {
    if (!disposed) notifyListeners();
  }

  Future<void> refresh() async {
    if (disposed || loading) return;
    if (!active) {
      _refreshPending = true;
      return;
    }
    _refreshPending = false;
    _scope.cancel();
    _scope = RequestScope();
    final work = _scope;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final views = await api.views(work);
      work.check();
      if (disposed) return;
      libraries = views.items;
      final keys = ['resume', 'next', ...libraries.map((l) => l.id)];
      for (final key in rows.keys.where((k) => !keys.contains(k)).toList()) {
        rows.remove(key)!.dispose();
      }
      final requests = <Future<void>>[];
      for (final key in keys) {
        final existing = rows[key];
        if (existing == null) {
          final pager = MediaPager(
            (offset, scope) => _fetch(key, offset, scope),
          )..addListener(_changed);
          rows[key] = pager;
          requests.add(pager.load());
        } else {
          // Preserve the pager, foreground cards and scroll controller while
          // replacing its first page. Do not append a pagination spinner.
          existing.cancel();
          requests.add(existing.load(refresh: true));
        }
      }
      notifyListeners();
      await Future.wait(requests);
      work.check();
    } catch (e) {
      if (!work.cancelled && !disposed) error = e;
    } finally {
      if (!work.cancelled && !disposed) {
        loading = false;
        notifyListeners();
      }
    }
  }

  void setActive(bool value) {
    if (disposed || active == value) return;
    active = value;
    if (!value) {
      _refreshPending = loading || _refreshPending;
      _scope.cancel();
      loading = false;
      for (final row in rows.values) {
        row.pause();
      }
    } else if (_refreshPending) {
      // refresh() owns replacement of all rows; resume their activity without
      // launching interrupted pages that it is about to replace.
      for (final row in rows.values) {
        row.cancel();
        unawaited(row.resume());
      }
      unawaited(refresh());
    } else {
      for (final row in rows.values) {
        unawaited(row.resume());
      }
    }
    notifyListeners();
  }

  @override
  void dispose() {
    disposed = true;
    _scope.cancel();
    for (final row in rows.values) {
      row.dispose();
    }
    super.dispose();
  }
}
