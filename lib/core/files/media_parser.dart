import 'dart:math' as math;

import 'file_source.dart' show RemoteFile;
import 'metadata_models.dart';

RegExp _pattern(String source) => RegExp(source, caseSensitive: false);

String _stem(String name) {
  final dot = name.lastIndexOf('.');
  if (dot <= 0) return name;
  final suffix = name.substring(dot + 1).toLowerCase();
  return RemoteFile.videoExtensions.contains(suffix) ||
          suffix == 'iso' ||
          suffix == 'ogm'
      ? name.substring(0, dot)
      : name;
}

final _tmdb = _pattern(
  r'(?<![a-z0-9])tmdb(?:id)?[ ._:=#-]*(\d{1,10})(?![a-z0-9])',
);
final _imdb = _pattern(
  r'(?<![a-z0-9])(?:imdb(?:id)?[ ._:=#-]*)?(tt\d{7,10})(?![a-z0-9])',
);
final _season = _pattern(
  r'(?<![a-z0-9])s(?:eason)?[ ._-]*(\d{1,3})(?![a-z0-9])|第([零〇一二两三四五六七八九十\d]{1,4})季',
);
final _special = _pattern(
  r'(?<![a-z0-9])(?:specials|sp|ova|oad)(?![a-z])|特别篇|特別篇|番外篇',
);
final _episode = _pattern(
  r'(?<![a-z0-9])(?:(?:s(?:eason)?[ ._-]*(\d{1,3})[ ._-]*)?e(?:p(?:isode)?)?[ ._-]*|(\d{1,2})x)'
  r'(\d{1,4})(?!\d)',
);
final _more = _pattern(
  r'[ ._]*(?:(-)[ ._]*(?:(?:s(\d{1,3}))?e)?|(?:s(\d{1,3}))?e)(\d{1,4})(?!\d|x\d)',
);
const _numerals = r'[零〇一二两三四五六七八九十百千万\d]+';
final _chineseEpisode = RegExp(
  r'第\s*(' +
      _numerals +
      r')\s*(?:[集话話回]?\s*[-~～至—]\s*第?\s*(' +
      _numerals +
      r')\s*[集话話回]|[集话話回])',
);
final _brokenChineseRange = RegExp(r'^\s*[-~～至—]\s*第?' + _numerals);
final _incompleteChineseRange = RegExp(
  r'第\s*' + _numerals + r'\s*[-~～至—]\s*第?\s*[集话話回]',
);
final _anime = _pattern(r'(?:\s+-\s+|\[)(\d{1,3})(?:v\d+)?(?:\]|$|\s)');
final _number = _pattern(r'^(\d{1,3})(?:v\d+)?(?:$|\s+-\s+)');
final _disc = _pattern(
  r'(?<![a-z0-9])(?:cd|disc|disk)[ ._-]*(\d{1,2})(?![a-z0-9])',
);
final _year = RegExp(r'(?<![a-zA-Z0-9])((?:18[89]|19|20)\d\d)(?![a-zA-Z0-9])');
final _release = _pattern(
  r'(?<![a-z0-9])(?:(?:360|480|576|720|1080|1440|2160|4320)[pi]|[248]k|uhd|full[ .-]?hd|'
  r'blu[ .-]?ray|bd(?:rip|remux|25|50|66|100)|br[ .-]?rip|dvd(?:rip)?|remux|web[ .-]?(?:dl|rip)|hdtv|'
  r'hdr(?:10\+?)?|sdr|dv|dovi|dolby[ .-]?vision|[xh][ .-]?26[45]|hevc|avc|av1|10bit|'
  r'dts|truehd|atmos|aac|ddp?|eac3|ac3|flac|proper|repack|yify|yts|rarbg|ntb|framestor|'
  r'director[’\x27]?s[ .-]+cut|extended(?:[ .-]+(?:cut|edition))?|theatrical[ .-]+cut|final[ .-]+cut|'
  r'special[ .-]+edition|remastered|unrated|uncut)(?![a-z0-9])|'
  r'导演剪辑版|導演剪輯版|加长版|加長版|剧场版剪辑|院线版|修复版|国英双语|中英双字',
);
final _edge = RegExp(r'^[\s._\-\[\](){}【】（）]+|[\s._\-\[\](){}【】（）]+$');
final _spaces = RegExp(r'[\s._]+');
final _group = RegExp(r'^(?:\[[^\]]+\]\s*)+(?=[^\s\[])');
final _emptyTags = RegExp(r'\[\s*\]|\(\s*\)|\{\s*\}');
final _library = _pattern(
  r'^(?:movies?|films?|tv(?: shows?)?|series|anime|videos?|电影|电视剧|剧集|动漫|动画)$',
);
final _mixed = RegExp(
  r'(?<=[\u3400-\u9fff]\d*)[\s(\[-]+(?=[a-zA-Z])|(?<=[a-zA-Z])[\s(\[-]+(?=[\u3400-\u9fff])',
);

String _clean(String value) =>
    value.replaceAll(_edge, '').replaceAll(_spaces, ' ').trim();

final _units = RegExp(
  r'^(?:([一二三四五六七八九])百)?(?:([一二三四五六七八九]?)十|零)?([一二三四五六七八九])?$',
);

int? _ordinal(String text) {
  final value = text.replaceAll('两', '二').replaceAll('〇', '零');
  const digits = '零一二三四五六七八九';
  if (value.length <= 4) {
    final decimal = int.tryParse(
      value
          .split('')
          .map((ch) => digits.contains(ch) ? digits.indexOf(ch).toString() : ch)
          .join(),
    );
    if (decimal != null) return decimal;
  }
  final m = _units.firstMatch(value);
  if (m == null || value.endsWith('零')) return null;
  int digit(int i) => m[i] == null ? 0 : digits.indexOf(m[i]!);
  return digit(1) * 100 + (m[2] == '' ? 1 : digit(2)) * 10 + digit(3);
}

class _Name {
  String title = '';
  bool episodeMarker = false;
  int? season, year, part, tmdbId;
  String? imdbId, edition;
  final episodes = <int>[];

  bool _append(int? stop, {bool range = false}) {
    if (stop == null) return false;
    if (!range) {
      if (!episodes.contains(stop)) episodes.add(stop);
      return true;
    }
    if (episodes.isEmpty ||
        stop <= episodes.last ||
        stop - episodes.last > 100) {
      return false;
    }
    for (var i = episodes.last + 1; i <= stop; i++) {
      episodes.add(i);
    }
    return true;
  }

  _Name(String raw, {required bool leaf, bool numbered = false}) {
    var name = raw
        .replaceAll('【', '[')
        .replaceAll('】', ']')
        .replaceAll('（', '(')
        .replaceAll('）', ')')
        .trim();
    tmdbId = int.tryParse(_tmdb.firstMatch(name)?[1] ?? '');
    if (tmdbId == 0) tmdbId = null;
    imdbId = _imdb.firstMatch(name)?[1]?.toLowerCase();
    name = name
        .replaceAll(_tmdb, ' ')
        .replaceAll(_imdb, ' ')
        .replaceAll(_emptyTags, ' ')
        .trim();
    if (leaf) name = name.replaceFirst(_group, '');
    part = int.tryParse(_disc.firstMatch(name)?[1] ?? '');
    name = name.replaceAll(_disc, ' ').replaceAll(_emptyTags, ' ').trim();
    // A tag at the start may be part of the title, as in Uncut Gems.
    final release = _release
        .allMatches(name)
        .where(
          (match) =>
              match.start > 0 ||
              part != null ||
              match.end == name.length ||
              !RegExp(r'^[ ._-]+[a-zA-Z]').hasMatch(name.substring(match.end)),
        )
        .firstOrNull;
    if (release != null) {
      edition = name
          .substring(release.start)
          .replaceAll(RegExp(r'[\[\](){}]+'), ' ')
          .replaceAll(_spaces, ' ')
          .trim();
      name = name.substring(0, release.start);
    }
    final ep = _episode.firstMatch(name);
    final cn = _chineseEpisode.firstMatch(name);
    final s = _season.firstMatch(name);
    final special = _special.firstMatch(name);
    if (s != null) season = _ordinal(s[1] ?? s[2]!);
    if (ep != null) {
      episodeMarker = true;
      season = int.tryParse(ep[1] ?? ep[2] ?? '') ?? season;
      episodes.add(int.parse(ep[3]!));
      var end = ep.end;
      while (true) {
        final next = _more.matchAsPrefix(name, end);
        if (next == null) break;
        final sn = int.tryParse(next[2] ?? next[3] ?? '');
        if ((sn != null && sn != season) ||
            !_append(int.parse(next[4]!), range: next[1] != null)) {
          episodes.clear();
          break;
        }
        end = next.end;
      }
      if (_episode.hasMatch(name.substring(end))) episodes.clear();
      name = name.substring(0, ep.start);
    } else if (cn != null) {
      episodeMarker = true;
      final tail = name.substring(cn.end);
      if (!_append(_ordinal(cn[1]!)) ||
          (cn[2] != null && !_append(_ordinal(cn[2]!), range: true)) ||
          _chineseEpisode.hasMatch(tail) ||
          _brokenChineseRange.hasMatch(tail)) {
        episodes.clear();
      }
      name = name.substring(0, cn.start);
    } else if (_incompleteChineseRange.firstMatch(name) case final marker?) {
      episodeMarker = true;
      name = name.substring(0, marker.start);
    }
    if (special != null &&
        special.end <= name.length &&
        (special.start > 0 ||
            !leaf ||
            RegExp(r'^[ ._-]*\d*$').hasMatch(name.substring(special.end)))) {
      season ??= 0;
      final n = _number.firstMatch(_clean(name.substring(special.end)));
      if (!episodeMarker && episodes.isEmpty && n != null) {
        episodes.add(int.parse(n[1]!));
      }
      name = name.substring(0, special.start);
    }
    if (s != null && s.start < name.length) name = name.substring(0, s.start);
    if (leaf && episodes.isEmpty && !episodeMarker) {
      name = name.replaceAll(_spaces, ' ').trim();
      final anime = _anime.firstMatch(name);
      if (anime != null) {
        episodes.add(int.parse(anime[1]!));
        name = name.substring(0, anime.start);
      } else if (numbered || season != null) {
        final n = _number.firstMatch(_clean(name));
        if (n != null) {
          episodes.add(int.parse(n[1]!));
          name = '';
        }
      }
    }
    // A leading year can itself be the title. Keep sequel numbers such as 2049.
    for (final match in _year.allMatches(name).toList().reversed) {
      final value = int.parse(match[1]!);
      if (_clean(name.substring(0, match.start)).isEmpty ||
          value > DateTime.now().year + 2 ||
          _clean(name.substring(match.end)).isNotEmpty) {
        continue;
      }
      year = value;
      name = name.substring(0, match.start);
      break;
    }
    title = _clean(name);
  }
}

/// Only inspect the immediate work folder and an optional season folder.
ParsedMedia parseMediaPath(String path, {MediaKind kind = MediaKind.auto}) {
  final pieces = path.split('/');
  final folder = _Name(
    pieces.length > 1 ? pieces[pieces.length - 2] : '',
    leaf: false,
  );
  final parent =
      folder.season != null && folder.title.isEmpty && pieces.length > 2
      ? _Name(pieces[pieces.length - 3], leaf: false)
      : folder;
  final file = _Name(
    _stem(pieces.last),
    leaf: true,
    numbered:
        folder.season != null ||
        kind == MediaKind.tv ||
        (folder.title.isNotEmpty &&
            !_library.hasMatch(folder.title) &&
            kind != MediaKind.movie),
  );
  final tv =
      kind == MediaKind.tv ||
      (kind == MediaKind.auto &&
          (file.episodes.isNotEmpty ||
              file.episodeMarker ||
              file.season != null ||
              folder.season != null));
  final season = file.season ?? folder.season;
  final laterSeason = tv && (season ?? 0) > 1;
  final sameYear =
      file.year == null || parent.year == null || file.year == parent.year;
  final useParent =
      (sameYear || (laterSeason && _key(file.title) == _key(parent.title))) &&
      (folder.season != null ||
          parent.year != null ||
          parent.tmdbId != null ||
          parent.imdbId != null ||
          !_library.hasMatch(parent.title)) &&
      (file.title.isEmpty ||
          _key(file.title) == _key(parent.title) ||
          (tv && folder.season != null && file.season == null));
  final title = useParent && parent.title.isNotEmpty
      ? parent.title
      : file.title;
  final editions = <String>{
    if (useParent && parent.edition != null) parent.edition!,
    if (file.edition != null) file.edition!,
  };
  final aliases = <String>{};

  final parts = title.split(_mixed);
  if (parts.length > 1) {
    aliases.addAll(parts.map(_clean).where((name) => name.isNotEmpty));
  }
  aliases.remove(title);
  return ParsedMedia(
    title: title,
    aliases: List.unmodifiable(aliases),
    kind: tv ? MediaKind.tv : MediaKind.movie,
    season: tv ? season ?? 1 : null,
    inferredSeason: tv && season == null,
    invalidEpisodes: tv && file.episodeMarker && file.episodes.isEmpty,
    seasonYear: laterSeason ? file.year : null,
    episodes: tv ? List.unmodifiable(file.episodes) : const [],
    year: laterSeason
        ? (useParent ? parent.year : null)
        : file.year ?? (useParent ? parent.year : null),
    tmdbId:
        file.tmdbId ??
        (useParent && file.imdbId == null ? parent.tmdbId : null),
    imdbId:
        file.imdbId ??
        (useParent && file.tmdbId == null ? parent.imdbId : null),
    part: file.part ?? (useParent ? parent.part : null),
    edition: editions.isEmpty ? null : editions.join(' '),
  );
}

final _punctuation = RegExp(r'[^\p{L}\p{N}]', unicode: true);
String _key(String title) => title.toLowerCase().replaceAll(_punctuation, '');

double _similarity(String a, String b) {
  if (a == b) return 1;
  if (a.length < 2 || b.length < 2) return 0;
  // Multiset Dice similarity keeps partial matches below the automatic threshold.
  final pairs = <String, int>{};
  for (var i = 1; i < a.length; i++) {
    pairs.update(a.substring(i - 1, i + 1), (n) => n + 1, ifAbsent: () => 1);
  }
  var shared = 0;
  for (var i = 1; i < b.length; i++) {
    final pair = b.substring(i - 1, i + 1);
    if ((pairs[pair] ?? 0) > 0) {
      shared++;
      pairs[pair] = pairs[pair]! - 1;
    }
  }
  return 1.6 * shared / (a.length + b.length - 2);
}

List<TmdbCandidate> rankCandidates(
  ParsedMedia media,
  Iterable<TmdbCandidate> candidates,
) {
  final names = [
    media.title,
    ...media.aliases,
  ].map(_key).where((s) => s.isNotEmpty).toSet();
  double score(TmdbCandidate c) {
    if (c.id <= 0 || c.kind == MediaKind.auto) return 0;
    if (media.kind != MediaKind.auto && media.kind != c.kind) return 0;
    if (media.tmdbId != null) return c.id == media.tmdbId ? 1 : 0;
    // Candidate records have no IMDb field. Only the client's /find lookup
    // can verify this external ID.
    if (media.imdbId != null) return 0;
    final titles = [
      c.title,
      c.originalTitle,
      ...c.aliases,
    ].map(_key).where((s) => s.isNotEmpty).toSet();
    var best = 0.0;
    for (final a in names) {
      for (final b in titles) {
        best = math.max(best, _similarity(a, b));
      }
    }
    if (media.year == null) return best * .92;
    if (c.year == null) return best * .81;
    final difference = (media.year! - c.year!).abs();
    return best *
        (difference == 0
            ? 1
            : difference == 1
            ? .84
            : .60);
  }

  final unique = <(MediaKind, int), TmdbCandidate>{};
  for (final c in candidates) {
    final key = (c.kind, c.id);
    final value = score(c);
    if ((unique[key]?.score ?? -1) < value) unique[key] = c.withScore(value);
  }
  return unique.values.toList()..sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    return byScore != 0 ? byScore : a.id.compareTo(b.id);
  });
}

TmdbCandidate? confidentMatch(List<TmdbCandidate> ranked) {
  if (ranked.isEmpty ||
      !ranked.first.score.isFinite ||
      ranked.first.score < .90) {
    return null;
  }
  if (ranked.length > 1 && ranked.first.score - ranked[1].score < .10) {
    return null;
  }
  return ranked.first;
}
