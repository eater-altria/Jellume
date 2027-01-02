import '../models.dart';

enum MediaKind { auto, movie, tv }

enum ScrapeMode { unmatched, incremental, all }

final class ScrapeOptions {
  const ScrapeOptions({
    this.kind = MediaKind.auto,
    this.language = 'zh-CN',
    this.mode = ScrapeMode.unmatched,
    this.recursive = true,
    this.posters = true,
    this.backdrops = true,
  });
  final MediaKind kind;
  final String language;
  final ScrapeMode mode;
  final bool recursive, posters, backdrops;

  Json toJson() => {
    'kind': kind.name,
    'language': language,
    'mode': mode.name,
    'recursive': recursive,
    'posters': posters,
    'backdrops': backdrops,
  };
  factory ScrapeOptions.fromJson(Json data) => ScrapeOptions(
    kind: MediaKind.values.byName(data['kind'] as String),
    language: data['language'] as String,
    mode: ScrapeMode.values.byName(data['mode'] as String),
    recursive: data['recursive'] == true,
    posters: data['posters'] == true,
    backdrops: data['backdrops'] == true,
  );
}

final class ParsedMedia {
  const ParsedMedia({
    required this.title,
    required this.kind,
    this.year,
    this.season,
    this.inferredSeason = false,
    this.invalidEpisodes = false,
    this.seasonYear,
    this.episodes = const [],
    this.tmdbId,
    this.imdbId,
    this.edition,
    this.part,
    this.aliases = const [],
  });
  final String title;
  final MediaKind kind;
  final int? year, season, tmdbId, part;
  final bool inferredSeason, invalidEpisodes;
  final int? seasonYear;
  final List<int> episodes;
  final String? imdbId, edition;
  final List<String> aliases;
}

final class TmdbCandidate {
  const TmdbCandidate({
    required this.id,
    required this.kind,
    required this.title,
    this.originalTitle = '',
    this.year,
    this.overview = '',
    this.poster,
    this.aliases = const [],
    this.score = 0,
  });
  final int id;
  final MediaKind kind;
  final String title, originalTitle, overview;
  final int? year;
  final String? poster;
  final List<String> aliases;
  final double score;

  TmdbCandidate withScore(double score) => TmdbCandidate(
    id: id,
    kind: kind,
    title: title,
    originalTitle: originalTitle,
    year: year,
    overview: overview,
    poster: poster,
    aliases: aliases,
    score: score,
  );
}

enum MatchIssue {
  noMatch,
  ambiguous,
  missingEpisode,
  invalidTitle,
  credentials,
  rateLimit,
  network,
  server,
  malformed,
}

final class MetadataFailure implements Exception {
  const MetadataFailure(this.issue);
  final MatchIssue issue;
  bool get pending => switch (issue) {
    MatchIssue.noMatch ||
    MatchIssue.ambiguous ||
    MatchIssue.missingEpisode ||
    MatchIssue.invalidTitle => true,
    _ => false,
  };
  String get message => switch (issue) {
    MatchIssue.noMatch => '未找到匹配作品',
    MatchIssue.ambiguous => '有多个相近结果，请确认作品',
    MatchIssue.missingEpisode => '无法确认季或集，请检查集号',
    MatchIssue.invalidTitle => '无法从文件名识别片名',
    MatchIssue.credentials => '请检查 TMDB 访问令牌',
    MatchIssue.rateLimit => 'TMDB 请求过于频繁，请稍后重试',
    MatchIssue.network => '无法连接 TMDB，请检查网络',
    MatchIssue.server => 'TMDB 服务暂时不可用',
    MatchIssue.malformed => 'TMDB 返回的数据无效',
  };
  @override
  String toString() => message;
}

/// TMDB responses projected into the fields consumed by MediaItem. The
/// catalog assigns local identifiers independently of the external IDs.
final class MediaMatch {
  const MediaMatch({required this.work, this.season, this.episodes = const []});
  final Json work;
  final Json? season;
  final List<Json> episodes;
  int get tmdbId => int.parse('${object(work['ProviderIds'])['Tmdb']}');
  MediaKind get kind =>
      work['Type'] == 'Series' ? MediaKind.tv : MediaKind.movie;
  Json toJson() => {'work': work, 'season': ?season, 'episodes': episodes};
  factory MediaMatch.fromJson(Json data) => MediaMatch(
    work: object(data['work']),
    season: data['season'] == null ? null : object(data['season']),
    episodes: objects(data['episodes']),
  );
}
