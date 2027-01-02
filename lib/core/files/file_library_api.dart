import 'dart:typed_data';

import '../../l10n/strings.dart';
import '../api.dart';
import '../artwork_cache.dart';
import '../models.dart';
import 'file_catalog.dart';
import 'file_source.dart';

class _Library extends MediaItem {
  _Library(String type, String label)
    : super({
        'Id': type,
        'Type': 'CollectionFolder',
        'CollectionType': type,
        'Name': label,
      });

  @override
  String localizedName(AppStrings strings) =>
      strings.text(string(data['Name']));
}

/// FileMediaService owns the provider. Closing this facade must not interrupt
/// a concurrent scan or a player using that same connection.
class FileLibraryApi extends MediaApi {
  FileLibraryApi(
    super.server, {
    required super.identity,
    required this.catalog,
    required this.provider,
  });

  final FileCatalog catalog;
  final FileSystemProvider provider;

  Future<T> _scoped<T>(RequestScope scope, Future<T> Function() action) async {
    scope.check();
    try {
      return await action();
    } finally {
      scope.check();
    }
  }

  @override
  Future<MediaPage> views(RequestScope scope) async {
    scope.check();
    return MediaPage([_Library('movies', '电影'), _Library('tvshows', '电视剧')], 2);
  }

  @override
  Future<MediaItem> item(String id, RequestScope scope) =>
      _scoped(scope, () => catalog.item(server.id, id));

  @override
  Future<Json> filters(String parent, String types, RequestScope scope) =>
      _scoped(scope, () => catalog.filters(server.id, parent, types));

  @override
  Future<MediaPage> query(Json params, RequestScope scope) {
    // Reuse MediaApi.watchHistory's series projection and raw page offsets.
    // File history includes partial plays as well as completed ones.
    final history =
        params['Filters'] == 'IsPlayed' && params['SortBy'] == 'DatePlayed';
    final query = {...params};
    if (history) {
      query.remove('Filters');
      query['FileHistory'] = true;
    }
    return _scoped(scope, () => catalog.query(server.id, query));
  }

  @override
  Future<MediaPage> resume(int start, RequestScope scope) => query({
    'FileResume': true,
    'SortBy': 'DatePlayed',
    'SortOrder': 'Descending',
    'StartIndex': start,
    'Limit': 24,
  }, scope);

  @override
  Future<MediaPage> nextUp(int start, RequestScope scope) =>
      query({'FileNextUp': true, 'StartIndex': start, 'Limit': 24}, scope);

  @override
  Future<MediaPage> seasons(String id, RequestScope scope) => query({
    'ParentId': id,
    'FileSeasons': true,
    'IncludeItemTypes': 'Season',
    'SortBy': 'IndexNumber',
    'SortOrder': 'Ascending',
  }, scope);

  Future<MediaPage> _episodes(
    String parent,
    int offset,
    int limit,
    RequestScope scope,
  ) => query({
    'ParentId': parent,
    'IncludeItemTypes': 'Episode',
    'SortBy': 'ParentIndexNumber,IndexNumber',
    'SortOrder': 'Ascending,Ascending',
    'StartIndex': offset,
    'Limit': limit,
  }, scope);

  @override
  Future<MediaPage> episodes(
    String id,
    String? season,
    int offset,
    RequestScope scope,
  ) => _episodes(
    season == null || season.isEmpty ? id : season,
    offset,
    MediaApi.episodePageSize,
    scope,
  );

  @override
  Future<MediaPage> queueEpisodes(String id, int offset, RequestScope scope) =>
      _episodes(id, offset, 100, scope);

  @override
  Future<MediaPage> similar(String id, RequestScope scope, {int? limit}) async {
    final current = await item(id, scope);
    if ((!current.isSeries && current.type != 'Movie') ||
        current.genres.isEmpty) {
      return MediaPage([], 0);
    }
    final count = limit ?? 100;
    final page = await query({
      'IncludeItemTypes': current.type,
      'Genres': current.genres.first,
      'SortBy': 'CommunityRating',
      'SortOrder': 'Descending',
      'Limit': count + 1,
    }, scope);
    final items = page.items
        .where((entry) => entry.id != id)
        .take(count)
        .toList();
    return MediaPage(items, items.length);
  }

  @override
  Future<void> favorite(String id, bool value, RequestScope scope) => _scoped(
    scope,
    () => catalog.patchUserData(server.id, id, {'IsFavorite': value}),
  );

  @override
  Future<void> played(String id, bool value, RequestScope scope) => _scoped(
    scope,
    () => catalog.patchUserData(server.id, id, {
      'Played': value,
      'PlaybackPositionTicks': 0,
      'PlayedPercentage': value ? 100.0 : 0.0,
      'LastPlayedDate': value ? DateTime.now().toUtc().toIso8601String() : null,
    }),
  );

  // Metadata is persisted and can outlive the scraper that validated it.
  // Accept only TMDB image paths, never credentials or query parameters.
  static final _tmdbImage = RegExp(
    r'^https://image\.tmdb\.org/t/p/(?:original|[wh][0-9]+)/[A-Za-z0-9_-]+\.(?:jpg|jpeg|png|webp)$',
  );

  @override
  String get artworkAccount => 'file:${server.id}';

  @override
  String image(
    String id,
    String type, {
    String? tag,
    int width = 600,
    int? index,
  }) => tag != null && _tmdbImage.hasMatch(tag) ? tag : '';

  @override
  String? artwork(MediaItem item, [String type = 'Primary', int width = 600]) {
    String? valid(Object? tag) =>
        tag is String && _tmdbImage.hasMatch(tag) ? tag : null;
    final tags = object(item.data['ImageTags']);
    if (type == 'Backdrop') {
      for (final key in ['BackdropImageTags', 'ParentBackdropImageTags']) {
        final images = item.data[key];
        if (images is! List) continue;
        for (final tag in images) {
          final url = valid(tag);
          if (url != null) return url;
        }
      }
    }
    final direct = valid(tags[type]);
    if (direct != null) return direct;
    if (type == 'Primary') return valid(item.data['SeriesPrimaryImageTag']);
    if (type == 'Thumb') {
      return (item.isEpisode ? valid(tags['Primary']) : null) ??
          artwork(item, 'Backdrop', width) ??
          artwork(item, 'Primary', width);
    }
    return null;
  }

  @override
  Future<Uint8List?> posterBytes(MediaItem item, RequestScope scope) =>
      _scoped(scope, () async {
        final url = artwork(item);
        if (url == null) return null;
        final cache = ArtworkCache.instance;
        final key = await cache.keyFor(url, artworkAccount);
        scope.check();
        return cache.load(url, key, scope: scope);
      });

  @override
  Json get authFields => const {};

  @override
  Map<String, String> get headers => const {};

  @override
  Map<String, String> resourceHeaders(Uri target) => const {};

  @override
  Uri mediaResourceTarget(Uri next, {bool authenticate = true}) => next;

  @override
  Future<bool> allowsVideoTranscoding(RequestScope scope) async {
    scope.check();
    return false;
  }

  // File playback and sidecars are resolved through FileSystemProvider.
  // Never resolve a relative Jellyfin route against a WebDAV endpoint.
  @override
  Uri resolveMedia(String input, {bool authenticate = true}) =>
      throw const FormatException('媒体地址协议无效');

  @override
  Future<Uint8List> subtitleBytes(Uri address, RequestScope scope) async {
    scope.check();
    throw UnsupportedError('Media server API');
  }

  @override
  Uri url(String path, [Json params = const {}]) =>
      throw UnsupportedError('Media server API');

  @override
  Future<String> request(
    String method,
    String path, {
    Json params = const {},
    Object? body,
    RequestScope? scope,
    bool redirects = true,
    int maxBytes = 32 * 1024 * 1024,
  }) async {
    scope?.check();
    throw UnsupportedError('Media server API');
  }
}
