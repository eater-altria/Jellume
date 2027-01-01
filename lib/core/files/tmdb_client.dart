import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../http_transport.dart';
import '../models.dart' show Json, object, objects, string;
import '../network_proxy.dart';
import 'media_parser.dart';
import 'metadata_models.dart';

class _Pending {
  final scope = RequestScope();
  late final Future<Json> result;
  int readers = 0;
}

typedef _Entry = ({Json data, int size, Duration expires});
Never _fail(MatchIssue issue) => throw MetadataFailure(issue);

Object? _freeze(Object? value) => switch (value) {
  Json map => Map<String, dynamic>.unmodifiable(
    map.map((k, v) => MapEntry(k, _freeze(v))),
  ),
  List<Json> rows => List<Json>.unmodifiable(rows.map(_immutable)),
  List list => List.unmodifiable(list.map(_freeze)),
  _ => value,
};
Json _immutable(Json row) => _freeze(row) as Json;
String _text(Object? field) => string(field).trim();
int? _positive(Object? field) => field is int && field > 0 ? field : null;
final _imdb = RegExp(r'^tt[0-9]{1,14}$');
final _image = RegExp(r'^/[a-zA-Z0-9_-]+\.(jpg|jpeg|png|webp)$');
String _language(String value) => switch (value) {
  'zh-Hans' || 'zh' => 'zh-CN',
  'zh-Hant' => 'zh-TW',
  'en' => 'en-US',
  'ja' => 'ja-JP',
  _ => RegExp(r'^[a-z]{2}(-[A-Z]{2})?$').hasMatch(value) ? value : 'en-US',
};

class TmdbClient {
  TmdbClient({
    required String token,
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  }) : _token = token.trim(),
       _client = client ?? AppNetwork.client();

  final String _token;
  final http.Client _client;
  final Duration timeout;
  final _lifetime = RequestScope();
  final _pending = <Uri, _Pending>{};
  final _cache = <Uri, _Entry>{};
  int _bytes = 0;
  final _clock = Stopwatch()..start();
  Duration _next = Duration.zero, _blocked = Duration.zero;

  Duration get retryAfter {
    final remaining = _blocked - _clock.elapsed;
    return remaining.isNegative ? Duration.zero : remaining;
  }

  void close() {
    if (_lifetime.cancelled) return;
    _lifetime.cancel();
    for (final p in _pending.values) {
      p.scope.cancel();
    }
    _pending.clear();
    _cache.clear();
    _bytes = 0;
    _client.close();
  }

  void _check(RequestScope scope) {
    _lifetime.check();
    scope.check();
    if (!RegExp(r'^[A-Za-z0-9._~+/=-]+$').hasMatch(_token)) {
      _fail(MatchIssue.credentials);
    }
  }

  Future<Json> _get(
    String path,
    RequestScope scope, [
    Map<String, String> query = const {},
  ]) async {
    _check(scope);
    final uri = Uri.https(
      'api.themoviedb.org',
      '/3/$path',
      query.isEmpty ? null : query,
    );
    final cached = _cache.remove(uri);
    if (cached != null) {
      if (cached.expires > _clock.elapsed) {
        _cache[uri] = cached;
        return cached.data;
      }
      _bytes -= cached.size;
    }
    final pending = _pending.putIfAbsent(uri, () {
      final p = _Pending();
      p.result = _load(uri, p.scope);
      return p;
    });
    pending.readers++;
    final waiter = RequestScope.linked([scope, _lifetime]);
    try {
      final data = await Future.any<Json>([
        pending.result,
        waiter.whenCancelled.then<Json>((_) => throw const Cancelled()),
      ]);
      waiter.check();
      return data;
    } finally {
      waiter.cancel();
      if (--pending.readers == 0) {
        _pending.remove(uri);
        pending.scope.cancel();
      }
    }
  }

  // Recheck after each wait because other requests can extend the cooldown.
  Future<void> _pace(RequestScope scope) async {
    while (true) {
      scope.check();
      final now = _clock.elapsed;
      final wait = (_next > _blocked ? _next : _blocked) - now;
      if (wait <= Duration.zero) {
        _next = now + const Duration(milliseconds: 65);
        return;
      }
      if (wait > const Duration(seconds: 8)) _fail(MatchIssue.rateLimit);
      await scope.delay(wait);
    }
  }

  Duration _retryAfter(String raw, int attempt) {
    final seconds = int.tryParse(raw);
    if (seconds != null && seconds >= 0) {
      return Duration(seconds: seconds.clamp(0, 86400));
    }
    if (raw.isNotEmpty) {
      try {
        final delta = HttpDate.parse(raw).difference(DateTime.now().toUtc());
        if (delta > Duration.zero) return delta;
      } on Exception {
        /* Use backoff below. */
      }
    }
    return Duration(seconds: 1 << attempt);
  }

  Future<Json> _load(Uri uri, RequestScope scope) async {
    for (int attempt = 0; ; attempt++) {
      await _pace(scope);
      final request = RequestScope.linked([scope]);
      var retry = '';
      MatchIssue issue;
      try {
        final bytes = await readHttpBytes(
          _client,
          uri,
          limit: 4 * 1024 * 1024,
          sizeError: 'size',
          addressError: 'url',
          scope: request,
          timeout: timeout,
          redirects: false,
          apiRedirectErrors: true,
          requireOk: true,
          headers: {
            'Authorization': 'Bearer $_token',
            'Accept': 'application/json',
          },
          onResponse: (_, headers) => retry = headers['retry-after'] ?? '',
        ).timeout(timeout);
        scope.check();
        final raw = jsonDecode(utf8.decode(bytes));
        if (raw is! Json || raw['success'] == false) {
          _fail(MatchIssue.malformed);
        }
        _validate(uri, raw);
        final data = _immutable(raw);
        _cache[uri] = (
          data: data,
          size: bytes.length,
          expires: _clock.elapsed + const Duration(minutes: 30),
        );
        _bytes += bytes.length;
        while (_bytes > 8 * 1024 * 1024 || _cache.length > 256) {
          _bytes -= _cache.remove(_cache.keys.first)!.size;
        }
        return data;
      } on Cancelled {
        rethrow;
      } on MetadataFailure {
        rethrow;
      } on FormatException {
        _fail(MatchIssue.malformed);
      } on ApiException catch (e) {
        if (e.status == 401 || e.status == 403) _fail(MatchIssue.credentials);
        if (e.status == 404) _fail(MatchIssue.noMatch);
        if (e.status == 429) {
          final until = _clock.elapsed + _retryAfter(retry, attempt);
          if (until > _blocked) _blocked = until;
          issue = MatchIssue.rateLimit;
        } else if (e.status >= 500) {
          issue = MatchIssue.server;
        } else if (e.status == 408) {
          issue = MatchIssue.network;
        } else {
          _fail(MatchIssue.server);
        }
      } on Exception {
        issue = MatchIssue.network;
      } finally {
        request.cancel();
      }
      scope.check();
      if (attempt >= 2) _fail(issue);
      if (issue != MatchIssue.rateLimit) {
        await scope.delay(Duration(milliseconds: 250 << attempt));
      }
    }
  }

  // A 200 with the wrong payload must not poison subsequent retries.
  void _validate(Uri uri, Json row) {
    final parts = uri.pathSegments;
    bool validRows(Object? rows) =>
        rows is List &&
        rows.every((r) => r is Json && _positive(r['id']) != null);
    switch (parts[1]) {
      case 'configuration':
        final images = object(row['images']);
        final posters = images['poster_sizes'];
        if (images['secure_base_url'] != 'https://image.tmdb.org/t/p/' ||
            posters is! List ||
            posters.isEmpty) {
          _fail(MatchIssue.malformed);
        }
      case 'search':
        final results = row['results'];
        final movie = parts.last == 'movie';
        if (results is! List ||
            results.any(
              (r) =>
                  r is! Json ||
                  _positive(r['id']) == null ||
                  (_text(r[movie ? 'title' : 'name']).isEmpty &&
                      _text(r[movie ? 'original_title' : 'original_name'])
                          .isEmpty),
            )) {
          _fail(MatchIssue.malformed);
        }
      case 'find':
        for (final key in [
          'movie_results',
          'tv_results',
          'tv_episode_results',
        ]) {
          if (row.containsKey(key) && !validRows(row[key])) {
            _fail(MatchIssue.malformed);
          }
        }
        if (!row.containsKey('movie_results') &&
            !row.containsKey('tv_results')) {
          _fail(MatchIssue.malformed);
        }
      default:
        if (parts.length == 5) {
          if (!validRows(row['episodes']) ||
              _positive(row['id']) == null ||
              row['season_number'] != int.parse(parts.last)) {
            _fail(MatchIssue.malformed);
          }
        } else if (row['id'] != int.parse(parts[2])) {
          _fail(MatchIssue.malformed);
        }
    }
  }

  Future<void> testConnection(RequestScope scope) async {
    final images = object((await _get('configuration', scope))['images']);
    _check(scope);
    for (final key in _sizes.keys) {
      final sizes = images[key];
      if (sizes is! List) continue;
      final width = int.parse(_sizes[key]!.substring(1));
      final available = sizes
          .whereType<String>()
          .where((s) => RegExp(r'^w[0-9]{1,4}$').hasMatch(s))
          .toList();
      if (available.isNotEmpty) {
        available.sort(
          (a, b) => (int.parse(a.substring(1)) - width).abs().compareTo(
            (int.parse(b.substring(1)) - width).abs(),
          ),
        );
        _sizes[key] = available.first;
      }
    }
  }

  final _sizes = {
    'poster_sizes': 'w500',
    'backdrop_sizes': 'w1280',
    'profile_sizes': 'w185',
    'still_sizes': 'w300',
  };
  String? _url(Object? path, [String type = 'poster_sizes']) {
    if (path is! String || !_image.hasMatch(path)) return null;
    final size = _sizes[type];
    return 'https://image.tmdb.org/t/p/$size$path';
  }

  Future<List<TmdbCandidate>> search(
    String title,
    MediaKind kind,
    String language,
    RequestScope scope, {
    int? year,
    int page = 1,
    void Function(bool)? onMore,
  }) async {
    _check(scope);
    final term = title.trim();
    if (term.isEmpty ||
        term.length > 300 ||
        RegExp(r'[\x00-\x1f\\]|://').hasMatch(term) ||
        term.startsWith('/')) {
      _fail(MatchIssue.invalidTitle);
    }
    if (page < 1 || page > 500) _fail(MatchIssue.noMatch);
    final kinds = kind == MediaKind.auto
        ? [MediaKind.movie, MediaKind.tv]
        : [kind];
    final batches = await Future.wait(
      kinds.map((type) async {
        final movie = type == MediaKind.movie;
        final endpoint = type.name;
        final data = await _get('search/$endpoint', scope, {
          'query': term,
          'language': _language(language),
          'page': '$page',
          'include_adult': 'false',
          if (year != null)
            (movie ? 'primary_release_year' : 'first_air_date_year'): '$year',
        });
        final rows = <TmdbCandidate>[];
        for (final row in objects(data['results'])) {
          final name = _text(row[movie ? 'title' : 'name']);
          final original = _text(
            row[movie ? 'original_title' : 'original_name'],
          );
          if (row['adult'] == true) continue;
          rows.add(
            TmdbCandidate(
              id: row['id'] as int,
              kind: type,
              title: name.isEmpty ? original : name,
              originalTitle: original,
              year: _year(row[movie ? 'release_date' : 'first_air_date']),
              overview: _text(row['overview']),
              poster: _url(row['poster_path']),
            ),
          );
        }
        return (rows: rows, pages: _positive(data['total_pages']) ?? 0);
      }),
    );
    _check(scope);
    onMore?.call(page < 500 && batches.any((batch) => page < batch.pages));
    return List.unmodifiable(batches.expand((batch) => batch.rows));
  }

  Future<TmdbCandidate> _withAliases(
    TmdbCandidate candidate,
    RequestScope scope,
  ) async {
    final kind = candidate.kind;
    final path = kind.name;
    final id = candidate.id;
    final data = await _get('$path/$id/alternative_titles', scope);
    final field = kind == MediaKind.movie ? 'titles' : 'results';
    if (data[field] is! List || data['id'] != id) _fail(MatchIssue.malformed);
    final names = objects(data[field])
        .map((r) => _text(r['title']))
        .where((s) => s.isNotEmpty);
    return TmdbCandidate(
      id: id,
      kind: kind,
      title: candidate.title,
      originalTitle: candidate.originalTitle,
      overview: candidate.overview,
      year: candidate.year,
      poster: candidate.poster,
      aliases: List.unmodifiable(names),
    );
  }

  Future<TmdbCandidate> _select(
    ParsedMedia media,
    String language,
    RequestScope scope,
  ) async {
    final choices = <TmdbCandidate>[];
    final terms = [
      media.title,
      ...media.aliases,
    ].map((s) => s.trim()).where((s) => s.isNotEmpty).toSet().take(4);
    if (terms.isEmpty) _fail(MatchIssue.invalidTitle);
    for (final term in terms) {
      var batch = await search(
        term,
        media.kind,
        language,
        scope,
        year: media.year,
      );
      if (batch.isEmpty && media.year != null) {
        batch = await search(term, media.kind, language, scope);
      }
      choices.addAll(batch);
    }
    // A different alias can tie an otherwise exact first hit.
    final ranked = rankCandidates(media, choices);
    if (ranked.isEmpty) _fail(MatchIssue.noMatch);
    final best = confidentMatch(ranked);
    if (best != null) return best;
    if (ranked.first.score < .90) {
      // Localized titles can differ from the regional release name.
      final extended = await Future.wait(
        ranked.take(4).map((c) => _withAliases(c, scope)),
      );
      final match = confidentMatch(
        rankCandidates(media, [...ranked, ...extended]),
      );
      if (match != null) return match;
    }
    _fail(MatchIssue.ambiguous);
  }

  Future<MediaMatch> identify(
    ParsedMedia media,
    String language,
    RequestScope scope,
  ) async {
    _check(scope);
    if (media.invalidEpisodes) _fail(MatchIssue.missingEpisode);
    var kind = media.kind;
    var id = media.tmdbId;
    final imdb = media.imdbId;
    if (id == null && imdb != null) {
      if (!_imdb.hasMatch(imdb)) _fail(MatchIssue.invalidTitle);
      final found = await _get('find/$imdb', scope, {
        'external_source': 'imdb_id',
        'language': _language(language),
      });
      final hits = <(MediaKind, int)>{};
      for (final type in [MediaKind.movie, MediaKind.tv]) {
        if (kind != MediaKind.auto && type != kind) continue;
        final name = type.name;
        final results = found['${name}_results'];
        if (results is! List) _fail(MatchIssue.malformed);
        for (final row in objects(results)) {
          final key = _positive(row['id']);
          if (key == null) _fail(MatchIssue.malformed);
          hits.add((type, key));
        }
      }
      final episodeHits = objects(found['tv_episode_results']);
      if (kind != MediaKind.movie && episodeHits.isNotEmpty) {
        if (hits.isNotEmpty || episodeHits.length != 1) {
          _fail(MatchIssue.ambiguous);
        }
        final row = episodeHits.single;
        final series = _positive(row['show_id']);
        final sn = row['season_number'];
        final ep = row['episode_number'];
        if (series == null || sn is! int || ep is! int) {
          _fail(MatchIssue.malformed);
        }
        if ((!media.inferredSeason &&
                media.season != null &&
                media.season != sn) ||
            (media.episodes.isNotEmpty &&
                (media.episodes.length != 1 || media.episodes.single != ep))) {
          _fail(MatchIssue.ambiguous);
        }
        final hit = await details(
          series,
          MediaKind.tv,
          language,
          scope,
          season: sn,
          episodes: [ep],
        );
        if (object(hit.episodes.single['ProviderIds'])['Tmdb'] !=
            row['id'].toString()) {
          _fail(MatchIssue.ambiguous);
        }
        return hit;
      }
      if (hits.isEmpty) _fail(MatchIssue.noMatch);
      if (hits.length > 1) _fail(MatchIssue.ambiguous);
      (kind, id) = hits.single;
    }
    final byTitle = id == null;
    if (id == null) {
      final best = await _select(media, language, scope);
      kind = best.kind;
      id = best.id;
    }
    final result = await details(
      id,
      kind,
      language,
      scope,
      season: media.season,
      episodes: media.episodes,
    );
    // A later season's filename can carry the season year or series debut.
    // Only accept the unique title hit if the dates support that reading.
    final year = media.seasonYear;
    if (byTitle &&
        year != null &&
        result.work['ProductionYear'] != year &&
        result.season?['ProductionYear'] != year) {
      _fail(MatchIssue.ambiguous);
    }
    return result;
  }

  int? _year(Object? date) => DateTime.tryParse(_text(date))?.year;

  Future<Json> _localized(
    String path,
    String language,
    RequestScope scope, {
    bool movie = false,
    bool season = false,
  }) async {
    final lang = _language(language);
    Future<Json> fetch(String locale) => _get(path, scope, {
      'language': locale,
      'append_to_response': season ? 'external_ids' : 'external_ids,credits',
    });
    final first = await fetch(lang);
    final title = movie ? 'title' : 'name';
    bool incomplete(Json row) =>
        _text(row[title]).isEmpty || _text(row['overview']).isEmpty;
    if (lang == 'en-US' ||
        (!incomplete(first) &&
            (!season || !objects(first['episodes']).any(incomplete)))) {
      return first;
    }
    Json fallback;
    try {
      fallback = await fetch('en-US');
    } on MetadataFailure catch (e) {
      if (e.issue == MatchIssue.credentials) rethrow;
      return first;
    }
    Json merge(Json a, Json? b) {
      if (b == null || a['id'] != b['id']) return a;
      return {
        ...a,
        for (final k in [
          title,
          'overview',
          'poster_path',
          'backdrop_path',
          'still_path',
        ])
          if (_text(a[k]).isEmpty && _text(b[k]).isNotEmpty) k: b[k],
      };
    }

    final result = merge(first, fallback);
    if (!season || fallback['id'] != first['id']) return result;
    final byId = {
      for (final row in objects(fallback['episodes'])) row['id']: row,
    };
    return {
      ...result,
      'episodes': [
        for (final row in objects(first['episodes']))
          merge(row, byId[row['id']]),
      ],
    };
  }

  List<Json> _people(Json row) {
    final credits = object(row['credits']);
    final people = <Json>[];
    void add(Json person, String type, String role) {
      final id = _positive(person['id']);
      final name = _text(person['name']);
      if (id == null || name.isEmpty) return;
      final image = _url(person['profile_path'], 'profile_sizes');
      people.add({
        'Id': 'person:$id',
        'Name': name,
        'Type': type,
        'Role': role,
        'PrimaryImageTag': ?image,
      });
    }

    for (final p in objects(
      credits['crew'],
    ).where((p) => p['job'] == 'Director').take(5)) {
      add(p, 'Director', '');
    }
    for (final p in objects(row['created_by']).take(4)) {
      add(p, 'Writer', '');
    }
    for (final p in [
      ...objects(credits['cast']),
      ...objects(row['guest_stars']),
    ].take(30)) {
      add(p, 'Actor', _text(p['character']));
    }
    return people;
  }

  Json _project(
    Json row,
    String type, {
    String fallback = '',
    int? sn,
    int? ep,
  }) {
    final id = _positive(row['id']);
    if (id == null) _fail(MatchIssue.malformed);
    final movie = type == 'Movie';
    final name = _text(row[movie ? 'title' : 'name']);
    final original = _text(row[movie ? 'original_title' : 'original_name']);
    final title = name.isNotEmpty
        ? name
        : original.isNotEmpty
        ? original
        : fallback;
    if (title.isEmpty) _fail(MatchIssue.malformed);
    final date = _text(
      row[movie
          ? 'release_date'
          : type == 'Series'
          ? 'first_air_date'
          : 'air_date'],
    );
    final year = _year(date);
    final imdb = _text(
      object(row['external_ids'])['imdb_id'] ?? row['imdb_id'],
    );
    final rating = row['vote_average'];
    final runtime = _positive(row['runtime']);
    final primary = ep == null
        ? _url(row['poster_path'])
        : _url(row['still_path'], 'still_sizes');
    final backdrop = _url(row['backdrop_path'], 'backdrop_sizes');
    return _immutable({
      'Name': title,
      'Type': type,
      'OriginalTitle': original,
      'Overview': _text(row['overview']),
      'ProviderIds': {'Tmdb': '$id', if (_imdb.hasMatch(imdb)) 'Imdb': imdb},
      if (year != null) ...{'PremiereDate': date, 'ProductionYear': year},
      if (sn != null) 'IndexNumber': ep ?? sn,
      if (ep != null) 'ParentIndexNumber': sn,
      if (rating is num && rating.isFinite && rating >= 0 && rating <= 10)
        'CommunityRating': rating,
      if (runtime != null && runtime <= 14400)
        'RunTimeTicks': runtime * Duration.microsecondsPerMinute * 10,
      'Genres': [
        for (final g in objects(row['genres']))
          if (_text(g['name']).isNotEmpty) _text(g['name']),
      ],
      'People': _people(row),
      if (primary != null) 'ImageTags': {'Primary': primary},
      if (backdrop != null) 'BackdropImageTags': [backdrop],
    });
  }

  Future<MediaMatch> details(
    int id,
    MediaKind kind,
    String language,
    RequestScope scope, {
    int? season,
    List<int> episodes = const [],
  }) async {
    _check(scope);
    if (id <= 0) _fail(MatchIssue.noMatch);
    if (kind == MediaKind.auto) _fail(MatchIssue.ambiguous);
    final movie = kind == MediaKind.movie;
    final numbers = episodes.toSet();
    if (!movie &&
        (season == null ||
            season < 0 ||
            numbers.isEmpty ||
            numbers.any((e) => e < 0))) {
      _fail(MatchIssue.missingEpisode);
    }
    final type = kind.name;
    final path = '$type/$id';
    final row = await _localized(path, language, scope, movie: movie);
    _check(scope);
    if (row['id'] != id) _fail(MatchIssue.malformed);
    final work = _project(row, movie ? 'Movie' : 'Series');
    if (movie) return MediaMatch(work: work);
    final sn = season!;
    Json part;
    try {
      part = await _localized(
        '$path/season/$sn',
        language,
        scope,
        season: true,
      );
    } on MetadataFailure catch (e) {
      if (e.issue == MatchIssue.noMatch) _fail(MatchIssue.missingEpisode);
      rethrow;
    }
    _check(scope);
    if (part['season_number'] != sn || part['episodes'] is! List) {
      _fail(MatchIssue.malformed);
    }
    final selected = <int, Json>{};
    for (final episode in objects(part['episodes'])) {
      final ep = episode['episode_number'];
      if (ep is! int || !numbers.contains(ep)) continue;
      if (episode['season_number'] != sn ||
          selected.containsKey(ep) ||
          (episode['show_id'] != null && episode['show_id'] != id)) {
        _fail(MatchIssue.malformed);
      }
      selected[ep] = _project(
        episode,
        'Episode',
        sn: sn,
        ep: ep,
        fallback: 'S$sn E$ep',
      );
    }
    if (selected.length != numbers.length) _fail(MatchIssue.missingEpisode);
    return MediaMatch(
      work: work,
      season: _project(part, 'Season', sn: sn, fallback: 'S$sn'),
      episodes: List.unmodifiable(numbers.map((e) => selected[e]!)),
    );
  }
}
