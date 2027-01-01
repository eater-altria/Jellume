import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/files/media_parser.dart';
import 'package:jellume/core/files/metadata_models.dart';
import 'package:jellume/core/files/tmdb_client.dart';
import 'package:jellume/core/http_transport.dart';

http.Response json(Object data) => http.Response.bytes(
  utf8.encode(jsonEncode(data)),
  200,
  headers: {'content-type': 'application/json;charset=utf-8'},
);
Matcher issue(MatchIssue expected) =>
    throwsA(isA<MetadataFailure>().having((e) => e.issue, 'issue', expected));
const movie = {
  'id': 42,
  'title': 'Film',
  'original_title': 'Original',
  'overview': 'Story',
  'vote_average': 7.6,
  'release_date': '2024-02-01',
  'poster_path': '/poster.jpg',
  'backdrop_path': '/background.jpg',
  'runtime': 98,
  'genres': [
    {'id': 18, 'name': 'Drama'},
  ],
  'credits': {
    'cast': [
      {
        'id': 21,
        'name': 'Example',
        'character': 'Pilot',
        'profile_path': '/actor.jpg',
      },
    ],
    'crew': [
      {'id': 5, 'name': 'Director', 'job': 'Director'},
    ],
  },
  'external_ids': {'imdb_id': 'tt0000042'},
};
const config = {
  'images': {
    'secure_base_url': 'https://image.tmdb.org/t/p/',
    'poster_sizes': ['w342', 'w500', 'original'],
  },
};
http.Response results(List rows) => json({
  'page': 1,
  'total_pages': 1,
  'total_results': rows.length,
  'results': rows,
});
TmdbClient mock(
  FutureOr<http.Response> Function(Uri) respond, {
  Duration timeout = const Duration(seconds: 2),
}) {
  final client = TmdbClient(
    token: 'fixture.jwt',
    timeout: timeout,
    client: MockClient((request) async {
      expect(request.url.origin, 'https://api.themoviedb.org');
      expect(request.headers['authorization'], 'Bearer fixture.jwt');
      expect(request.url.toString(), isNot(contains('fixture.jwt')));
      expect(request.followRedirects, isFalse);
      return respond(request.url);
    }),
  );
  addTearDown(client.close);
  return client;
}

void main() {
  test(
    'IMDb episode lookup checks season, episode number and episode ID',
    () async {
      final c = mock(
        (u) => switch (u.path) {
          '/3/find/tt0000043' => json({
            'tv_results': [],
            'movie_results': [],
            'tv_episode_results': [
              {'id': 43, 'show_id': 7, 'season_number': 2, 'episode_number': 5},
            ],
          }),
          '/3/tv/7' => json({'id': 7, 'name': 'Series'}),
          '/3/tv/7/season/2' => json({
            'id': 10,
            'season_number': 2,
            'episodes': [
              {
                'id': 43,
                'season_number': 2,
                'episode_number': 5,
                'name': 'Pilot',
              },
            ],
          }),
          _ => throw StateError(u.path),
        },
      );
      Future<MediaMatch> resolve(int ep) => c.identify(
        ParsedMedia(
          title: 'Pilot',
          kind: MediaKind.tv,
          season: 2,
          episodes: [ep],
          imdbId: 'tt0000043',
        ),
        'en-US',
        RequestScope(),
      );
      await expectLater(resolve(6), issue(MatchIssue.ambiguous));
      final hit = await resolve(5);
      expect(hit.tmdbId, 7);
      expect(hit.episodes.single['ProviderIds'], {'Tmdb': '43'});
      Future<MediaMatch> fromPath(String path) =>
          c.identify(parseMediaPath(path), 'en-US', RequestScope());
      expect(
        (await fromPath('Show.E05.tt0000043.mkv')).season!['IndexNumber'],
        2,
      );
      await expectLater(
        fromPath('Show.S01E05.tt0000043.mkv'),
        issue(MatchIssue.ambiguous),
      );
      await expectLater(
        fromPath('Show/Season 1/E05.tt0000043.mkv'),
        issue(MatchIssue.ambiguous),
      );
    },
  );
  test('incomplete episode ranges cannot become a partial match even with external IDs', () async {
    final c = mock((url) => throw StateError(url.path));
    for (final path in [
      'Show.S01E10-S02E01.tt0000043.mkv',
      '三体.第05-01集.tmdb-7.mkv',
    ]) {
      await expectLater(
        c.identify(parseMediaPath(path), 'en', RequestScope()),
        issue(MatchIssue.missingEpisode),
      );
    }
  });
  test('later season requires unique title and matching air date', () async {
    for (final (date, remake) in [
      ('2024-05-16', false),
      ('2023-05-16', false),
      (null, false),
      ('2024-05-16', true),
    ]) {
      final c = mock((url) {
        switch (url.path) {
          case '/3/search/tv':
            expect(
              url.queryParameters.containsKey('first_air_date_year'),
              isFalse,
            );
            return results([
              {'id': 7, 'name': '庆余年', 'first_air_date': '2019-11-26'},
              if (remake)
                {'id': 8, 'name': '庆余年', 'first_air_date': '2024-01-03'},
            ]);
          case '/3/tv/7':
            return json({
              'id': 7,
              'name': '庆余年',
              'first_air_date': '2019-11-26',
            });
          case '/3/tv/7/season/2':
            return json({
              'id': 12,
              'season_number': 2,
              'air_date': date,
              'episodes': [
                for (final n in [1, 2])
                  {
                    'id': 40 + n,
                    'season_number': 2,
                    'episode_number': n,
                    'name': 'E$n',
                  },
              ],
            });
          default:
            throw StateError(url.path);
        }
      });
      final result = c.identify(
        parseMediaPath('庆余年.2024.S02E01-S02E02.mkv'),
        'en-US',
        RequestScope(),
      );
      if (!remake && date == '2024-05-16') {
        expect((await result).episodes.map((e) => e['IndexNumber']), [1, 2]);
      } else {
        await expectLater(result, issue(MatchIssue.ambiguous));
      }
    }
  });
  test('malformed result is not cached', () async {
    int n = 0;
    final c = mock(
      (u) => n++ == 0
          ? json({
              'results': [false],
            })
          : results([movie]),
    );
    Future<List<TmdbCandidate>> search() =>
        c.search('Film', MediaKind.movie, 'en', RequestScope());
    await expectLater(search(), issue(MatchIssue.malformed));
    expect((await search()).single.id, 42);
  });
  test('ID-only search results do not poison movie or TV retries', () async {
    for (final kind in [MediaKind.movie, MediaKind.tv]) {
      var calls = 0;
      final c = mock(
        (url) => results([
          {
            'id': 42,
            if (++calls > 1)
              (kind == MediaKind.movie ? 'original_title' : 'original_name'):
                  'Film',
          },
        ]),
      );
      Future<List<TmdbCandidate>> search() =>
          c.search('Film', kind, 'en', RequestScope());
      await expectLater(search(), issue(MatchIssue.malformed));
      expect((await search()).single.title, 'Film');
      expect(calls, 2);
    }
  });
  test(
    'equally exact hits across aliases require confirmation in either order',
    () async {
      for (final aliases in [
        ['片名', 'Film'],
        ['Film', '片名'],
      ]) {
        final queried = <String>[];
        final c = mock((url) {
          expect(url.path, '/3/search/movie');
          final term = url.queryParameters['query']!;
          queried.add(term);
          return results(switch (term) {
            'Film' => [movie],
            '片名' => [
              {'title': '片名', 'id': 52, 'release_date': '2024-03-01'},
            ],
            _ => [],
          });
        });
        final parsed = ParsedMedia(
          title: '片名 Film',
          kind: MediaKind.movie,
          aliases: aliases,
          year: 2024,
        );
        await expectLater(
          c.identify(parsed, 'zh-CN', RequestScope()),
          issue(MatchIssue.ambiguous),
        );
        expect(queried, ['片名 Film', '片名 Film', ...aliases]);
      }
    },
  );
  test(
    'pagination reports once across types, including cached pages and the cap',
    () async {
      final c = mock((url) {
        final page = int.parse(url.queryParameters['page']!);
        final isMovie = url.path.endsWith('/movie');
        return json({
          'page': page,
          'total_pages': page == 500
              ? 600
              : isMovie
              ? 1
              : 2,
          'results': isMovie
              ? (page == 1 ? [movie] : [])
              : [
                  {'id': 2, 'name': 'Film'},
                ],
        });
      });
      final more = <bool>[];
      for (final (kind, page) in [
        (MediaKind.movie, 1),
        (MediaKind.auto, 1),
        (MediaKind.auto, 2),
        (MediaKind.auto, 500),
        (MediaKind.auto, 1),
      ]) {
        await c.search(
          'Film',
          kind,
          'en',
          RequestScope(),
          page: page,
          onMore: more.add,
        );
      }
      expect(more, [false, true, false, false, true]);
    },
  );
  test('parsed film sends only normalized search fields, projects immutable metadata', () async {
    final calls = <Uri>[];
    final c = mock((url) {
      calls.add(url);
      if (url.path == '/3/search/movie') {
        expect(url.queryParameters, {
          'query': 'Film',
          'language': 'zh-CN',
          'include_adult': 'false',
          'page': '1',
          'primary_release_year': '2024',
        });
        return results([movie]);
      }
      expect(url.path, '/3/movie/42');
      return json(movie);
    });
    final media = parseMediaPath('private/Film.2024.mp4');
    final first = await c.identify(media, 'zh-Hans', RequestScope());
    expect(first.tmdbId, 42);
    expect(first.work['ProviderIds'], {'Tmdb': '42', 'Imdb': 'tt0000042'});
    expect(
      first.work['People'].last['PrimaryImageTag'],
      'https://image.tmdb.org/t/p/w185/actor.jpg',
    );
    expect(first.work['RunTimeTicks'], 98 * 600000000);
    expect(
      () => first.work['ImageTags']['Primary'] = 'wrong',
      throwsUnsupportedError,
    );
    expect(() => first.work['People'].clear(), throwsUnsupportedError);
    await c.identify(media, 'zh-CN', RequestScope());
    expect(calls, hasLength(2));
  });
  test('TMDB then IMDb outrank title. language fallback preserves translated title', () async {
    final c = mock((url) {
      if (url.path == '/3/find/tt0000042') {
        expect(url.queryParameters['external_source'], 'imdb_id');
        return json({
          'movie_results': [movie],
          'tv_results': [],
        });
      }
      expect(url.path, '/3/movie/42');
      return json(
        url.queryParameters['language'] == 'zh-TW'
            ? {...movie, 'title': '片名', 'overview': '  '}
            : movie,
      );
    });
    for (final id in [42, null]) {
      final hit = await c.identify(
        ParsedMedia(
          title: 'Wrong',
          kind: MediaKind.movie,
          tmdbId: id,
          imdbId: id == null ? 'tt0000042' : 'tt0000001',
        ),
        'zh-Hant',
        RequestScope(),
      );
      expect(hit.work['Name'], '片名');
      expect(hit.work['Overview'], 'Story');
    }
  });
  test(
    'alternative title can establish confidence, ties stay unresolved',
    () async {
      final c = mock(
        (u) => switch (u.path) {
          '/3/search/movie' => results(
            u.queryParameters['query'] == 'Film'
                ? [
                    movie,
                    {...movie, 'id': 52},
                  ]
                : [movie],
          ),
          '/3/movie/42/alternative_titles' => json({
            'id': 42,
            'titles': [
              {'iso_3166_1': 'JP', 'title': 'Alias'},
            ],
          }),
          '/3/movie/42' => json(movie),
          _ => throw StateError(u.path),
        },
      );
      expect(
        (await c.identify(
          parseMediaPath('Alias.2024.mkv'),
          'ja',
          RequestScope(),
        )).tmdbId,
        42,
      );
      await expectLater(
        c.identify(parseMediaPath('Film.2024.mkv'), 'ja', RequestScope()),
        issue(MatchIssue.ambiguous),
      );
    },
  );
  test('season zero, independent episode IDs, order, fallback by ID, missing episode', () async {
    final requests = <Uri>[];
    final c = mock((url) {
      requests.add(url);
      if (url.path == '/3/tv/8') {
        return json({
          'id': 8,
          'name': 'Series',
          'overview': 'Info',
          'first_air_date': '2020-01-01',
        });
      }
      expect(url.path, '/3/tv/8/season/0');
      final en = url.queryParameters['language'] == 'en-US';
      return json({
        'id': 15,
        'season_number': 0,
        'name': 'Specials',
        'overview': 'Story',
        'episodes': [
          for (final n in en ? [1, 2] : [2, 1])
            {
              'show_id': 8,
              'id': 100 + n,
              'episode_number': n,
              'season_number': 0,
              'name': 'E$n',
              'overview': en ? 'Story $n' : '',
              'still_path': '/frame.jpg',
              'runtime': 22,
            },
        ],
      });
    });
    Future<MediaMatch> get(List<int> numbers) => c.details(
      8,
      MediaKind.tv,
      'ja',
      RequestScope(),
      season: 0,
      episodes: numbers,
    );
    final hit = await get([1, 2]);
    expect(hit.season!['IndexNumber'], 0);
    expect(hit.episodes.first['ProviderIds'], {'Tmdb': '101'});
    expect(hit.episodes.first['Overview'], 'Story 1');
    expect(
      hit.episodes.last['ImageTags']['Primary'],
      'https://image.tmdb.org/t/p/w300/frame.jpg',
    );
    await expectLater(get([1, 3]), issue(MatchIssue.missingEpisode));
    await expectLater(get([]), issue(MatchIssue.missingEpisode));
    expect(requests, hasLength(3));
  });
  test('manual TV query and artwork origin', () async {
    final c = mock((url) {
      expect(url.queryParameters['first_air_date_year'], '2022');
      expect(url.queryParameters['query'], 'A & B 中文');
      expect(url.queryParameters['page'], '2');
      return results([
        {'id': 3, 'name': '剧', 'poster_path': '//external/path.jpg'},
      ]);
    });
    final hits = await c.search(
      'A & B 中文',
      MediaKind.tv,
      'zh-CN',
      RequestScope(),
      year: 2022,
      page: 2,
    );
    expect(hits.single.poster, isNull);
    await expectLater(
      c.search('smb://host/private', MediaKind.tv, 'zh-CN', RequestScope()),
      issue(MatchIssue.invalidTitle),
    );
  });
  test(
    'coalesced readers cancel independently and close aborts pending waiters',
    () async {
      final responses = Completer<http.Response>();
      var calls = 0;
      final c = mock((url) {
        calls++;
        return responses.future;
      });
      final first = RequestScope();
      final cancelled = expectLater(
        c.testConnection(first),
        throwsA(isA<Cancelled>()),
      );
      final second = c.testConnection(RequestScope());
      first.cancel();
      await cancelled;
      responses.complete(json(config));
      await second;
      expect(calls, 1);
      final pending = expectLater(
        c.search('Film', MediaKind.movie, 'en', RequestScope()),
        throwsA(isA<Cancelled>()),
      );
      c.close();
      await pending;
    },
  );
  test(
    'retry 429 and transient server error, recover without caching failures',
    () async {
      var n = 0;
      final c = mock(
        (url) => switch (n++) {
          0 => http.Response('', 429, headers: {'retry-after': '0'}),
          1 => http.Response('', 503),
          _ => json(config),
        },
      );
      await c.testConnection(RequestScope());
      expect(n, 3);
      expect(c.retryAfter, Duration.zero);
    },
  );
  test(
    'scheduler sees remaining shared cooldown without issuing another request',
    () async {
      var calls = 0;
      final c = mock((url) {
        calls++;
        return http.Response('', 429, headers: {'retry-after': '60'});
      });
      expect(c.retryAfter, Duration.zero);
      await expectLater(
        c.testConnection(RequestScope()),
        issue(MatchIssue.rateLimit),
      );
      final remaining = c.retryAfter;
      expect(
        remaining > Duration.zero && remaining <= const Duration(seconds: 60),
        isTrue,
      );
      await expectLater(
        c.search('Film', MediaKind.movie, 'en', RequestScope()),
        issue(MatchIssue.rateLimit),
      );
      expect(c.retryAfter <= remaining, isTrue);
      expect(calls, 1);
    },
  );
  test('connection failures are bounded and redacted', () async {
    for (final pair in [
      (http.Response('', 401), MatchIssue.credentials),
      (http.Response('', 404), MatchIssue.noMatch),
      (
        http.Response('', 302, headers: {'location': 'https://other.invalid/'}),
        MatchIssue.server,
      ),
      (
        http.Response('', 429, headers: {'retry-after': '60'}),
        MatchIssue.rateLimit,
      ),
      (http.Response('{', 200), MatchIssue.malformed),
      (
        json({
          'images': {
            'secure_base_url': 'https://other.invalid/',
            'poster_sizes': ['w500'],
          },
        }),
        MatchIssue.malformed,
      ),
    ]) {
      var n = 0;
      final c = mock((url) {
        n++;
        return pair.$1;
      });
      await expectLater(c.testConnection(RequestScope()), issue(pair.$2));
      expect(n, 1);
    }
  });
  test('timeout retries are bounded', () async {
    var n = 0;
    final c = mock((url) {
      n++;
      return Completer<http.Response>().future;
    }, timeout: const Duration(milliseconds: 10));
    await expectLater(
      c.testConnection(RequestScope()),
      issue(MatchIssue.network),
    );
    expect(n, 3);
  });
}
