import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/pagination.dart';
import 'package:jellume/l10n/strings.dart';

import 'support/fixture_api.dart';

void main() {
  test(
    'history groups across pages and queries watched episodes for both servers',
    () async {
      final fixture = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => fixture.close(force: true));
      Json episode(String id, {int season = 5, int number = 8}) => {
        'Id': id,
        'Type': 'Episode',
        'SeriesId': 'series',
        'SeriesName': 'Test Series',
        'SeriesPrimaryImageTag': 'series-poster',
        'ProductionYear': 2026,
        'ParentIndexNumber': season,
        'IndexNumber': number,
        'ImageTags': {'Primary': 'episode-still'},
        'UserData': {'Played': true},
      };
      final catalog = [
        episode('recent-episode', season: 2, number: 3),
        media('recent-movie').data,
        episode('episode-2'),
        episode('episode-3'),
        media('older-movie').data,
        episode('episode-4'),
      ];
      final requests = <Uri>[];
      final retriedPaths = <String>{};
      fixture.listen((request) async {
        final uri = request.uri;
        requests.add(uri);
        final params = uri.queryParameters;
        if (params['Ids'] == 'series') {
          request.response.write(
            jsonEncode({
              'Items': [
                {
                  'Id': 'series',
                  'Type': 'Series',
                  'Name': 'Test Series',
                  if (uri.path.contains('/emby/'))
                    'PremiereDate': '2020-01-01T00:00:00Z'
                  else
                    'ProductionYear': 2020,
                },
              ],
            }),
          );
          await request.response.close();
          return;
        }
        final offset = int.parse(params['StartIndex']!);
        if (offset == 2 &&
            params['ParentId'] == null &&
            retriedPaths.add(uri.path)) {
          request.response.statusCode = 503;
        } else {
          final items = params['ParentId'] == 'series'
              ? catalog.where((item) => item['SeriesId'] == 'series').toList()
              : catalog;
          request.response.write(
            jsonEncode({
              'Items': items
                  .skip(offset)
                  .take(int.parse(params['Limit']!))
                  .toList(),
              'TotalRecordCount': items.length,
            }),
          );
        }
        await request.response.close();
      });

      for (final protocol in ['jellyfin', 'emby']) {
        final prefix = protocol == 'emby' ? '/proxy/emby' : '/proxy';
        final api = MediaApi(
          Server.fromJson({
            ...fixtureServer.toJson(),
            'protocol': protocol,
            'address': 'http://127.0.0.1:${fixture.port}$prefix',
          }),
        );
        addTearDown(api.close);
        final pager = MediaPager(
          (offset, scope) => api.watchHistory(offset, 2, scope),
          batchSize: 2,
        );
        addTearDown(pager.dispose);

        await pager.load();
        expect(pager.items.map((item) => item.id), ['series', 'recent-movie']);
        final series = pager.items.first;
        expect(series.isSeries, isTrue);
        expect(series.name, 'Test Series');
        expect(series.year, 2020);
        expect(
          series.localizedWatchHistoryProgress(AppStrings.source),
          '观看到第2季第3集',
        );
        final artwork = Uri.parse(api.artwork(series)!);
        expect(artwork.path, '$prefix/Items/series/Images/Primary');
        expect(artwork.queryParameters['tag'], 'series-poster');

        await pager.load();
        expect(pager.error, isA<ApiException>());
        expect(pager.offset, 2);
        await pager.load();
        expect(pager.items, hasLength(2));
        expect(pager.offset, 4);
        expect(pager.complete, isFalse);
        await pager.load();
        expect(pager.items.map((item) => item.id), [
          'series',
          'recent-movie',
          'older-movie',
        ]);
        expect(pager.complete, isTrue);
        expect(pager.items.first.latestWatchedEpisode, (season: 2, episode: 3));
        await pager.load(refresh: true);
        expect(pager.items.map((item) => item.id), ['series', 'recent-movie']);

        final scope = RequestScope();
        addTearDown(scope.cancel);
        final page = await api.watchHistory(2, 2, scope, seriesId: 'series');
        expect(page.items.map((item) => item.id), ['episode-3', 'episode-4']);
        expect(
          page.items.every((item) => item.isEpisode && item.played),
          isTrue,
        );
        expect(
          requests.every((uri) => uri.path == '$prefix/Users/u/Items'),
          isTrue,
        );
        final historyRequests = requests
            .where((uri) => !uri.queryParameters.containsKey('Ids'))
            .toList();
        final seriesRequests = requests.where(
          (uri) => uri.queryParameters.containsKey('Ids'),
        );
        expect(seriesRequests, hasLength(4));
        for (final request in seriesRequests) {
          expect(request.queryParameters['Ids'], 'series');
          expect(request.queryParameters['IncludeItemTypes'], 'Series');
        }
        expect(
          historyRequests.map((uri) => uri.queryParameters['StartIndex']),
          ['0', '2', '2', '4', '0', '2'],
        );
        for (final request in historyRequests) {
          expect(request.queryParameters['Recursive'], 'true');
          expect(request.queryParameters['Filters'], 'IsPlayed');
          expect(request.queryParameters['SortBy'], 'DatePlayed');
          expect(request.queryParameters['SortOrder'], 'Descending');
        }
        expect(
          requests.first.queryParameters['IncludeItemTypes'],
          'Movie,Episode',
        );
        expect(requests.last.queryParameters['ParentId'], 'series');
        expect(requests.last.queryParameters['IncludeItemTypes'], 'Episode');
        expect(
          page.items.first.localizedEpisodeSummary(
            AppStrings.source,
            includeSeason: true,
          ),
          'Test Series · 第5季第8集',
        );
        requests.clear();
      }
    },
  );
}
