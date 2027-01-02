import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/media_parser.dart';
import 'package:jellume/core/files/metadata_models.dart';

void main() {
  for (final (path, title, year) in <(String, String, int?)>[
    ('Interstellar.2014.2160p.BluRay.REMUX.mkv', 'Interstellar', 2014),
    ('星际穿越 (2014)', '星际穿越', 2014),
    ('流浪地球2.2023.4K.HDR', '流浪地球2', 2023),
    ('Dune.Part.Two.2024.2160p.WEB-DL.DV.HDR', 'Dune Part Two', 2024),
    ('Avatar (2009) [tmdbid-19995]', 'Avatar', 2009),
    ('1917', '1917', null),
    ('1917.2019.1080p.mkv', '1917', 2019),
    ('2012.mkv', '2012', null),
    ('2001: A Space Odyssey (1968).mp4', '2001: A Space Odyssey', 1968),
    ('Blade Runner 2049', 'Blade Runner 2049', null),
    ('Blade.Runner.2049.2017.mkv', 'Blade Runner 2049', 2017),
    ('3 Body Problem', '3 Body Problem', null),
    ('流浪地球2', '流浪地球2', null),
    ('Uncut.Gems.2019.mkv', 'Uncut Gems', 2019),
    ('Madame.Web.2024.mkv', 'Madame Web', 2024),
    ('Movies/300.mkv', '300', null),
    ('Arrival (2016)/CD1.mkv', 'Arrival', 2016),
    ('[发布组] 电影名（2020）导演剪辑版.4K.HDR10+.mkv', '电影名', 2020),
  ]) {
    test('movie $path', () {
      final media = parseMediaPath(path);
      expect(media.title, title);
      expect(media.year, year);
      expect(media.kind, MediaKind.movie);
      expect(media.season, isNull);
      expect(media.episodes, isEmpty);
    });
  }

  for (final (path, title, season, episodes) in [
    ('Breaking.Bad.S01E01.1080p', 'Breaking Bad', 1, [1]),
    ('Game.of.Thrones.S08E06', 'Game of Thrones', 8, [6]),
    ('三体.S01E01', '三体', 1, [1]),
    ('三体.第01集', '三体', 1, [1]),
    ('三体.第01集-第02集.mkv', '三体', 1, [1, 2]),
    ('三体.第01-03集.mkv', '三体', 1, [1, 2, 3]),
    ('海贼王.第一百零一集.mkv', '海贼王', 1, [101]),
    ('动画.第九十九至第一百零二話.mkv', '动画', 1, [99, 100, 101, 102]),
    ('Show.S01E01-S01E03.mkv', 'Show', 1, [1, 2, 3]),
    ('Show.S02E03.S02E05.mkv', 'Show', 2, [3, 5]),
    ('某电视剧/Season 01/01', '某电视剧', 1, [1]),
    ('某电视剧/第一季/第01集', '某电视剧', 1, [1]),
    ('某电视剧/第二季/第十二集.mkv', '某电视剧', 2, [12]),
    ('Show.S01E01E02', 'Show', 1, [1, 2]),
    ('Show.S01E01-E03', 'Show', 1, [1, 2, 3]),
    ('Show.S01E01-03.mkv', 'Show', 1, [1, 2, 3]),
    ('[字幕组] 动画名称 - 01 [1080p]', '动画名称', 1, [1]),
    ('动画名称 [01][BDRip]', '动画名称', 1, [1]),
    ('Anime.Name.S02E03', 'Anime Name', 2, [3]),
    ('动画名称 - 001', '动画名称', 1, [1]),
    ('Show/Specials/02.mkv', 'Show', 0, [2]),
    ('动画名称/特别篇/第03集', '动画名称', 0, [3]),
    ('Show.S00E04.mkv', 'Show', 0, [4]),
    ('Anime.SP02.1080p.mkv', 'Anime', 0, [2]),
    ('Show/Season 02/E03 - Pilot.mkv', 'Show', 2, [3]),
    ('Show.2x05.mkv', 'Show', 2, [5]),
    ('三体第二季第十集.mkv', '三体', 2, [10]),
    ('Anime/Season 3/04.mkv', 'Anime', 3, [4]),
    ('Old/Season 1/New.S02E04.mkv', 'New', 2, [4]),
    ('Show/01.mkv', 'Show', 1, [1]),
  ]) {
    test('series $path', () {
      final media = parseMediaPath(path);
      expect(media.title, title);
      expect(media.kind, MediaKind.tv);
      expect(media.season, season);
      expect(media.episodes, episodes);
    });
  }
  test('explicit ids and inherited release year', () {
    final media = parseMediaPath('Show (2011) [tmdb-123]/Season 2/S02E03.mkv');
    expect(media.tmdbId, 123);
    expect(media.year, 2011);
    expect(media.title, 'Show');
    final override = parseMediaPath(
      'Show [tmdb-123]/Season 2/S02E03 [imdbid-tt1234567].mkv',
    );
    expect(override.imdbId, 'tt1234567');
    expect(override.tmdbId, isNull);
    expect(parseMediaPath('Alien {tmdb=348}.mkv').tmdbId, 348);
    expect(parseMediaPath('Alien.tt0078748.mkv').imdbId, 'tt0078748');
    expect(parseMediaPath('Avatar (2009) [tmdbid-19995]').tmdbId, 19995);
  });
  test('disc and edition metadata survive title cleanup', () {
    final first = parseMediaPath(
      "Film.2020.Director's.Cut.CD1.2160p.DV.HDR-GROUP.mkv",
    );
    final second = parseMediaPath('Film.2020.CD2.1080p.BluRay.mkv');
    expect(first.title, second.title);
    expect(first.part, 1);
    expect(second.part, 2);
    expect(first.edition, contains("Director's Cut"));
    expect(first.edition, contains('DV HDR-GROUP'));
    expect(second.edition, contains('1080p'));
  });
  test('manual type and invalid ranges', () {
    expect(
      parseMediaPath('Show/01', kind: MediaKind.movie).kind,
      MediaKind.movie,
    );
    expect(parseMediaPath('Show/01', kind: MediaKind.tv).episodes, [1]);
    for (final path in [
      'Show.S01E05-E01',
      'Show.S01E01-E9999',
      'Show.S01E10-S02E01.mkv',
      'Show.S01E01-S01E102.mkv',
      '三体.第03集-第02集.mkv',
      '三体.第01-集.mkv',
      '三体.第01-102集.mkv',
      '动画.第一千零一集.mkv',
      '动画.第十集-第十一集-第十二集.mkv',
    ]) {
      final media = parseMediaPath(path);
      expect(media.kind, MediaKind.tv);
      expect(media.episodes, isEmpty);
      expect(media.invalidEpisodes, isTrue);
    }
  });
  test('inferred seasons and later-season dates keep their provenance', () {
    expect(parseMediaPath('Show.E03.mkv').inferredSeason, isTrue);
    expect(parseMediaPath('Show/Season 1/E03.mkv').inferredSeason, isFalse);
    final file = parseMediaPath('庆余年.2024.S02E01.mkv');
    expect(file.seasonYear, 2024);
    expect(file.year, isNull);
    final nested = parseMediaPath('庆余年 (2019)/Season 2/庆余年.2024.S02E01.mkv');
    expect(nested.seasonYear, 2024);
    expect(nested.year, 2019);
  });
  test('all scanned video extensions leave title and year intact', () {
    for (final extension in RemoteFile.videoExtensions) {
      final path = 'Movies/Alien.1979.${extension.toUpperCase()}';
      expect(RemoteFile(path: path, isDirectory: false).isVideo, isTrue);
      final parsed = parseMediaPath(path);
      expect(parsed.title, 'Alien');
      expect(parsed.year, 1979);
    }
  });
  TmdbCandidate candidate(
    int id,
    String title, {
    int? year,
    MediaKind kind = MediaKind.movie,
    String original = '',
    List<String> aliases = const [],
  }) => TmdbCandidate(
    id: id,
    title: title,
    year: year,
    kind: kind,
    originalTitle: original,
    aliases: aliases,
  );

  test('matching original titles, aliases and bilingual titles', () {
    final media = parseMediaPath('星际穿越.Interstellar.2014.mkv');
    expect(media.aliases, containsAll(['星际穿越', 'Interstellar']));
    for (final c in [
      candidate(2, '星际穿越', year: 2014),
      candidate(2, '星際效應', original: 'Interstellar', year: 2014),
      candidate(2, '星際效應', aliases: ['INTERSTELLAR'], year: 2014),
    ]) {
      final ranked = rankCandidates(media, [
        candidate(1, 'Interstellar', year: 1999),
        c,
        c,
      ]);
      expect(ranked.length, 2);
      expect(confidentMatch(ranked)?.id, 2);
      expect(ranked.map((c) => c.score), everyElement(inInclusiveRange(0, 1)));
    }
  });
  test('parent edition is retained without inheriting IDs from a remake', () {
    final disc = parseMediaPath('Film.2020.Extended.Cut/CD2.2160p.mkv');
    expect(disc.edition, 'Extended Cut 2160p');
    expect(disc.part, 2);
    final remake = parseMediaPath('Dune (1984) [tmdb-1]/Dune.2021.mkv');
    expect(remake.tmdbId, isNull);
    expect(remake.year, 2021);
  });
  test('mixed aliases preserve sequel numbers', () {
    expect(parseMediaPath('流浪地球2 - The Wandering Earth 2.2023.mkv').aliases, [
      '流浪地球2',
      'The Wandering Earth 2',
    ]);
  });
  test('IMDb needs external verification even for an exact title match', () {
    expect(
      confidentMatch(
        rankCandidates(parseMediaPath('Alien.tt0078748.mkv'), [
          candidate(1, 'Alien'),
        ]),
      ),
      isNull,
    );
  });
  test('explicit ID outranks exact title and cannot cross media types', () {
    final media = parseMediaPath('Avatar (2009) [tmdbid-19995]');
    final wrong = [
      candidate(1, 'Avatar', year: 2009),
      candidate(19995, 'Avatar', kind: MediaKind.tv),
    ];
    expect(confidentMatch(rankCandidates(media, wrong)), isNull);
    expect(
      confidentMatch(rankCandidates(media, [...wrong, candidate(19995, '阿凡达')]))
          ?.id,
      19995,
    );
  });
  test('missing evidence, fuzzy names, conflicting years and ties require confirmation', () {
    final media = parseMediaPath('Dune.2021.mkv');
    for (final list in <List<TmdbCandidate>>[
      [],
      [candidate(1, 'Dune')],
      [candidate(1, 'Dune', year: 2020)],
      [candidate(1, 'Dunes', year: 2021)],
      [candidate(1, 'Dune', year: 2021), candidate(2, 'Dune', year: 2021)],
    ]) {
      expect(confidentMatch(rankCandidates(media, list)), isNull);
    }
    expect(
      confidentMatch(
        rankCandidates(parseMediaPath('Dune'), [
          candidate(1, 'Dune', year: 1984),
          candidate(2, 'Dune', year: 2021),
        ]),
      ),
      isNull,
    );
    expect(
      confidentMatch(
        rankCandidates(parseMediaPath('Dune'), [candidate(1, 'Dune')]),
      )?.id,
      1,
    );
    expect(
      confidentMatch([
        candidate(1, 'A').withScore(.94),
        candidate(2, 'B').withScore(.90),
      ]),
      isNull,
    );
  });
}
