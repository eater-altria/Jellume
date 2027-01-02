import 'package:flutter/foundation.dart';

import '../core/api.dart';
import '../core/connect/protocol.dart';
import '../core/connect/queue_membership.dart';
import '../core/continuation.dart';
import '../core/models.dart';

/// A unique season number can fill a gap in the queue, never in server data.
final class EpisodeWithSeasonHint extends MediaItem {
  EpisodeWithSeasonHint(MediaItem episode, this.seasonId)
    : super(episode.data, latestWatchedEpisode: episode.latestWatchedEpisode);

  @override
  final String seasonId;
}

// The TV owns the public server-ID request. One phone can stop waiting
// without cancelling another phone's lookup against the same queue.
final class _QueueIdentity {
  _QueueIdentity(Future<String> Function(RequestScope) resolve) {
    result = Future.sync(() => resolve(scope));
  }
  final scope = RequestScope();
  late final Future<String> result;
  int readers = 0;
}

/// Keeps the supplied order, or discovers episodes for a single-item entry.
class PlaybackQueue extends ChangeNotifier {
  final MediaApi api;
  MediaItem initial;
  List<MediaItem> items;
  late String currentId = initial.id;
  final _confirmedSeasons = <String, String>{};
  RequestScope _scope = RequestScope();
  bool loading = false, _disposed = false;
  Object? error;

  PlaybackQueue(this.api, this.initial, List<MediaItem> supplied)
    : items = List.unmodifiable(supplied) {
    _rememberSeason(initial);
    // Some supplied lists contain the same object more than once.
    final seen = Set<MediaItem>.identity();
    if (items.any((e) => !seen.add(e))) {
      seen.clear();
      items = List.unmodifiable([
        for (final e in items)
          seen.add(e)
              ? e
              : MediaItem(e.data, latestWatchedEpisode: e.latestWatchedEpisode),
      ]);
    }
  }

  // Retain only the parent ID from a full lookup. Keep the queue's order,
  // progress and media URLs independent of the lifetime of that response.
  void _rememberSeason(MediaItem item) {
    if (!item.isEpisode || item is EpisodeWithSeasonHint) return;
    final season = item.seasonId;
    if (season.isEmpty) return;
    // A partial lookup can give just ParentId for an episode directly
    // under its series. In that case only the index knows the series ID.
    if (item.seriesId.isEmpty &&
        season == item.parentId &&
        items.any((entry) => entry.id == item.id && entry.seriesId == season)) {
      return;
    }
    _confirmedSeasons[item.id] = season;
  }

  String _seasonOf(MediaItem item) =>
      _confirmedSeasons[item.id] ?? item.seasonId;

  bool get hasContext => items.length > 1 || initial.isEpisode;

  /// The picker is scoped to one season. Keep the original queue intact for
  /// previous/next and automatic continuation across seasons.
  List<MediaItem> seasonEpisodes(MediaItem playing) {
    if (!playing.isEpisode) return const [];
    final indexed = items.where((item) => item.id == playing.id).firstOrNull;
    final current = indexed == null || identical(playing, indexed)
        ? playing
        : MediaItem({
            ...indexed.data,
            ...playing.data,
            if (playing.seriesId.isEmpty) 'SeriesId': indexed.seriesId,
          });
    // The merged record may have no season, even when the queue knows it
    // from the series' season list. Prefer any actual ID or parent.
    final resolved = _seasonOf(current);
    final season = resolved.isEmpty ? indexed?.seasonId ?? '' : resolved;
    final number = current.seasonNumber;
    final episodes = <String, MediaItem>{};
    for (final item in items) {
      if (item.id == current.id) {
        episodes[item.id] = current;
        continue;
      }
      if (!item.isAvailableEpisode || item.id.isEmpty) continue;
      if (item.seriesId.isNotEmpty &&
          current.seriesId.isNotEmpty &&
          item.seriesId != current.seriesId) {
        continue;
      }
      final id = _seasonOf(item);
      final matches = season.isNotEmpty && id.isNotEmpty
          ? season == id
          : current.seriesId.isNotEmpty &&
                current.seriesId == item.seriesId &&
                number != null &&
                number == item.seasonNumber;
      if (matches) episodes.putIfAbsent(item.id, () => item);
    }
    episodes[current.id] = current;
    return episodes.values.toList(growable: false);
  }

  static int _serial = DateTime.now().millisecondsSinceEpoch;
  static const modes = [
    'sequential',
    'single',
    'repeatOne',
    'repeatAll',
    'shuffle',
  ];
  static const pageSize = 80, capacity = 5000;
  int revision = ++_serial;
  String mode = 'sequential';
  bool _stopAfterCurrent = false;
  String get effectiveMode => _stopAfterCurrent ? 'single' : mode;
  void setStopAfterCurrent(bool value) {
    if (_stopAfterCurrent == value) return;
    _stopAfterCurrent = value;
    _changed();
  }

  bool managed = false;
  final _ids = Map<MediaItem, String>.identity();
  MediaItem? _selection;
  MediaItem get currentEntry =>
      _selection ??
      items.where((e) => e.id == currentId).firstOrNull ??
      initial;
  // A failed local open can be retried after its row was removed and a
  // different version of that same item was queued. Keep each cut on its row.
  final _sources = Map<MediaItem, String>.identity();

  String entryId(MediaItem item) =>
      _ids.putIfAbsent(item, () => 'q${++_serial}');
  String? sourceFor(MediaItem item) {
    final source = _sources[item];
    if (source != null || items.contains(item)) return source;
    // The detail page can supply a fuller object than the queued listing.
    if (item.id == currentId) return _sources[currentEntry];
    return _sources[items.where((e) => e.id == item.id).singleOrNull];
  }

  List<MediaItem> get entries =>
      items.contains(currentEntry) ? items : [currentEntry, ...items];
  int get initialOffset => entries.indexOf(currentEntry) ~/ pageSize * pageSize;

  // Built only on a controller's explicit query. Repeated pages share one
  // lookup, and a reorder can reuse each surviving row's opaque keys.
  final _rowKeys = Expando<({String? source, List<String> keys})>();
  Future<Map<String, String?>>? _memberIndex;
  String? _indexedSource, _resolvedIdentity;
  _QueueIdentity? _identityLookup;

  Future<String> _sharedIdentity(
    RequestScope caller,
    Future<String> Function(RequestScope) resolve,
  ) async {
    caller.check();
    final lookup = _identityLookup ??= _QueueIdentity(resolve);
    lookup.readers++;
    final wait = RequestScope.linked([caller, lookup.scope]);
    try {
      return await Future.any([
        lookup.result,
        wait.whenCancelled.then<String>((_) {
          caller.check();
          throw const ConnectFailure('stale');
        }),
      ]);
    } finally {
      wait.cancel();
      if (--lookup.readers == 0) {
        _identityLookup = null;
        lookup.scope.cancel();
      }
    }
  }

  Future<({List<Json> entries, List<String> ambiguous})> matchKeys(
    List<String> keys, {
    required RequestScope scope,
    required Future<String> Function(RequestScope) resolveIdentity,
    String? currentSource,
  }) async {
    final expected = revision;
    checkRevision(expected);
    final server = api.server;
    if (!server.isFileSource &&
        server.remoteServerId.isEmpty &&
        _resolvedIdentity == null) {
      final stable = await _sharedIdentity(scope, resolveIdentity);
      scope.check();
      checkRevision(expected);
      _resolvedIdentity = stable;
    }
    if (_indexedSource != currentSource) {
      _memberIndex = null;
      _indexedSource = currentSource;
    }
    final build = _memberIndex ??= _buildIndex(expected, currentSource);
    final index = await build;
    checkRevision(expected);
    if (!identical(build, _memberIndex)) throw const ConnectFailure('conflict');
    return (
      entries: [
        for (final key in keys)
          if (index[key] case final String id) {'key': key, 'id': id},
      ],
      ambiguous: [
        for (final key in keys)
          if (index.containsKey(key) && index[key] == null) key,
      ],
    );
  }

  Future<Map<String, String?>> _buildIndex(
    int expected,
    String? currentSource,
  ) async {
    final index = <String, String?>{};
    final current = currentEntry;
    final rows = entries;
    for (final (i, row) in rows.indexed) {
      if (row.id.isEmpty) continue; // Private pre-play anchor.
      if (i > 0 && i % 64 == 0) {
        await Future<void>.delayed(Duration.zero);
        checkRevision(expected);
      }
      final source = identical(row, current)
          ? currentSource ?? _sources[row]
          : _sources[row];
      var memo = _rowKeys[row];
      if (memo == null || memo.source != source) {
        memo = (
          source: source,
          keys: connectQueueRowKeys(
            api.server,
            row,
            sourceId: source,
            stableId: _resolvedIdentity,
          ).toSet().toList(growable: false),
        );
        _rowKeys[row] = memo;
      }
      if (memo.keys.isEmpty) continue;
      final id = entryId(row);
      for (final key in memo.keys) {
        // Imported lists and physical retries can contain multiple cuts.
        // Never return a removal handle if more than one row owns a key.
        if (!index.containsKey(key)) {
          index[key] = id;
        } else if (index[key] != id) {
          index[key] = null;
        }
      }
    }
    return index;
  }

  void _changed() {
    _memberIndex = null;
    revision = ++_serial;
    notifyListeners();
  }

  void checkRevision(Object? value) {
    if (_disposed) throw const ConnectFailure('stale');
    if (value is! int || value != revision) {
      throw const ConnectFailure('conflict');
    }
    if (loading) throw const ConnectFailure('busy');
  }

  MediaItem resolve(Object? id) =>
      entries.where((e) => _ids[e] != null && _ids[e] == id).firstOrNull ??
      (throw const ConnectFailure('stale'));

  void _commit(List<MediaItem> list) {
    managed = true;
    error = null;
    items = List.unmodifiable(list);
    _changed();
  }

  void insert(
    MediaItem target, {
    required String? sourceId,
    required bool next,
    required int expected,
  }) {
    checkRevision(expected);
    final list = entries.toList();
    if (list.any((e) => e.id == target.id)) {
      throw const ConnectFailure('conflict');
    }
    if (list.length >= capacity) throw const ConnectFailure('queueFull');
    list.insert(next ? list.indexOf(currentEntry) + 1 : list.length, target);
    rememberSource(target, sourceId);
    _commit(list);
  }

  void edit(String action, Json payload) {
    checkRevision(payload['revision']);
    final list = entries.toList();
    switch (action) {
      case 'queue.clear':
        final current = currentEntry;
        list.removeWhere((e) => e != current);
      case 'queue.mode':
        final next = payload['mode'];
        if (next is! String || !modes.contains(next)) {
          throw const ConnectFailure('invalid');
        }
        if (next == 'shuffle') {
          final current = currentEntry;
          list.remove(current);
          list.shuffle();
          list.insert(0, current);
        }
        mode = next;
      case 'queue.remove':
        final target = resolve(payload['id']);
        if (target == currentEntry) throw const ConnectFailure('invalid');
        list.remove(target);
      case 'queue.move':
        final target = resolve(payload['id']);
        if (!payload.containsKey('beforeId')) {
          throw const ConnectFailure('invalid');
        }
        final before = payload['beforeId'] == null
            ? null
            : resolve(payload['beforeId']);
        if (target == before) throw const ConnectFailure('invalid');
        list.remove(target);
        list.insert(
          before == null ? list.length : list.indexOf(before),
          target,
        );
      default:
        throw const ConnectFailure('unsupported');
    }
    final kept = list.map((e) => e.id).toSet();
    _confirmedSeasons.removeWhere((id, _) => !kept.contains(id));
    final entriesKept = Set<MediaItem>.identity()..addAll(list);
    _sources.removeWhere((k, _) => !entriesKept.contains(k));
    _ids.removeWhere((k, _) => !entriesKept.contains(k));
    _commit(list);
  }

  // Multi-episode files should play once even when several entries reference them.
  MediaItem? automaticNext(MediaItem playing, {required String sourceId}) {
    if (effectiveMode == 'single' || loading || error != null) return null;
    if (mode == 'repeatOne') return playing;
    bool playable(MediaItem e) =>
        !api.server.isFileSource ||
        sourceId.isEmpty ||
        (_sources[e] != null
            ? _sources[e] != sourceId
            : !e.sources.any((s) => s['Id'] == sourceId));
    if (!managed) return nextEpisode(items.where(playable), playing);
    final index = items.indexOf(currentEntry);
    if (index < 0) return null;
    for (int i = 1; i <= items.length; i++) {
      if (index + i >= items.length && mode != 'repeatAll') break;
      final target = items[(index + i) % items.length];
      if (target.id == playing.id || playable(target)) return target;
    }
    return null;
  }

  // A failed local open is still the physical remote's navigation origin.
  // The published queue keeps its last confirmed playback until motion.
  MediaItem? adjacent(int direction, {MediaItem? from}) {
    final pending = from == null ? -1 : items.indexOf(from);
    final index = pending < 0 ? items.indexOf(currentEntry) : pending;
    if (loading || error != null || index < 0 || items.length < 2) return null;
    final target = index + direction;
    if (mode == 'repeatAll') return items[target % items.length];
    return target < 0 || target >= items.length ? null : items[target];
  }

  void replace(MediaItem target, String? sourceId, {MediaItem? original}) {
    _scope.cancel();
    loading = false;
    error = null;
    managed = false;
    mode = 'sequential';
    _confirmedSeasons.clear();
    if (original != null) inheritConnectQueueAlias(original, target);
    initial = target;
    items = const [];
    _ids.clear();
    _sources.clear();
    select(target, sourceId: sourceId);
  }

  Future<void> load() async {
    if (_disposed ||
        managed ||
        loading ||
        (items.length > 1 && items.any((item) => item.id == currentId)) ||
        !initial.isEpisode ||
        initial.seriesId.isEmpty) {
      return;
    }
    _scope.cancel();
    final work = _scope = RequestScope();
    loading = true;
    error = null;
    notifyListeners();
    try {
      final incoming = await seriesEpisodes(api, initial.seriesId, work);
      if (_disposed || work.cancelled) return;
      if (!incoming.any((item) => item.id == currentId)) {
        throw const FormatException('剧集列表未包含当前视频');
      }
      final previous = currentEntry;
      final existing = _ids[previous];
      final selectedSource = _sources[previous];
      _selection = null;
      items = List.unmodifiable(incoming);
      inheritConnectQueueAlias(previous, currentEntry);
      _ids.clear();
      _sources.clear();
      rememberSource(currentEntry, selectedSource);
      if (existing != null) _ids[currentEntry] = existing;
    } catch (e) {
      if (!_disposed && !work.cancelled) error = e;
    } finally {
      if (!_disposed && !work.cancelled) {
        loading = false;
        _changed();
      }
    }
  }

  void rememberSource(MediaItem item, String? sourceId) {
    if (sourceId != null && sourceId.isNotEmpty && _sources[item] != sourceId) {
      _sources[item] = sourceId;
      _memberIndex = null;
    }
  }

  void select(MediaItem item, {String? sourceId, MediaItem? entry}) {
    _stopAfterCurrent = false;
    final original = entry ?? item;
    var selected = items.contains(original)
        ? original
        : item.id == currentId && items.contains(currentEntry)
        ? currentEntry
        : items.where((e) => e.id == item.id).firstOrNull;
    final queuedVersion = _sources[selected];
    // A failed local selection may be removed by a controller before the
    // viewer retries it on the TV. Only real motion commits this fresh row,
    // leaving any newly queued cut and its public ID intact.
    if (managed &&
        entry != null &&
        (selected == null ||
            queuedVersion != null &&
                sourceId != null &&
                queuedVersion != sourceId)) {
      final index = items.indexOf(currentEntry);
      selected = items.contains(item)
          ? MediaItem(
              item.data,
              latestWatchedEpisode: item.latestWatchedEpisode,
            )
          : item;
      final list = items.toList()..insert(index + 1, selected);
      inheritConnectQueueAlias(entry, selected);
      items = List.unmodifiable(list);
    }
    _selection = selected ?? item;
    rememberSource(_selection!, sourceId);
    _rememberSeason(item);
    currentId = item.id;
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _memberIndex = null;
    _identityLookup?.scope.cancel();
    _scope.cancel();
    super.dispose();
  }
}
