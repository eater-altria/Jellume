import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/home.dart';
import 'support/fixture_api.dart';

MediaItem episode(Object? index, {Object? season = 2}) => MediaItem({
  'Id': 'episode-$index',
  'Name': '启航',
  'Type': 'Episode',
  'SeriesName': '合成剧集',
  'IndexNumber': index,
  'ParentIndexNumber': season,
});

class EpisodeFixtureApi extends FixtureApi {
  @override
  Future<MediaPage> views(RequestScope scope) async => MediaPage([], 0);
  @override
  Future<MediaPage> resume(int start, RequestScope scope) async =>
      MediaPage([episode('7')], 1);
  @override
  Future<MediaPage> nextUp(int start, RequestScope scope) async =>
      MediaPage([episode(12)], 1);
}

void main() {
  test(
    'episode titles accept numeric and string indexes without inventing zero',
    () {
      for (final index in [7, 7.0, '7', ' 07 ']) {
        final item = episode(index, season: '2');
        expect(item.episodeNumber, 7);
        expect(item.seasonNumber, 2);
        expect(item.episodeSummary, '合成剧集 · 第7集');
        expect(item.displayTitle, '合成剧集 · S02E07 启航');
        expect(item.subtitle, '第 7 集');
      }
      for (final index in [
        null,
        '',
        'unknown',
        -1,
        '-1',
        1.5,
        '1.5',
        double.nan,
        double.infinity,
        true,
      ]) {
        final item = episode(index, season: index);
        expect(item.episodeNumber, isNull);
        expect(item.seasonNumber, isNull);
        expect(item.episodeSummary, '合成剧集');
        expect(item.displayTitle, '合成剧集 · 启航');
        expect(item.subtitle, isEmpty);
      }
      final absent = MediaItem({'Type': 'Episode', 'Name': '未编号特别篇'});
      expect(absent.episodeSummary, '未编号特别篇');
      expect(absent.displayTitle, '未编号特别篇');
      expect(episode(0, season: 0).displayTitle, '合成剧集 · S00E00 启航');
      expect(episode('0').episodeSummary, '合成剧集 · 第0集');
      expect(episode(7, season: null).displayTitle, '合成剧集 · E07 启航');
      expect(episode(null).displayTitle, '合成剧集 · S02 启航');
      expect(
        episode(
          7,
          season: null,
        ).localizedEpisodeSummary(AppStrings.source, includeSeason: true),
        '合成剧集 · 第7集',
      );
      expect(
        episode(null)
            .localizedEpisodeSummary(AppStrings.source, includeSeason: true),
        '合成剧集 · 第2季',
      );
      final movie = media('电影');
      expect(movie.displayTitle, '电影');
      expect(movie.subtitle, '2026 · 1 分钟');
    },
  );

  registerEpisodeCardTests();
}

void registerEpisodeCardTests({Future<void> Function(String)? capture}) {
  for (final (width, scale) in [(390.0, 1.0), (390.0, 1.5), (900.0, 1.0)]) {
    testWidgets(
      'home episode rows show real indexes at $width and text scale $scale',
      (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        SharedPreferences.setMockInitialValues({});
        final app = FixtureApp(
          await SharedPreferences.getInstance(),
          EpisodeFixtureApi(),
        );
        addTearDown(app.dispose);
        Widget frame(Widget child) => AppScope(
          state: app,
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(body: child),
          ),
        );
        await tester.pumpWidget(
          frame(HomePage(server: fixtureServer, search: () {})),
        );
        await tester.pumpAndSettle();
        expect(find.text('继续观看'), findsOneWidget);
        expect(find.text('接下来'), findsOneWidget);
        expect(find.text('合成剧集 · 第7集'), findsOneWidget);
        expect(find.text('合成剧集 · 第12集'), findsOneWidget);
        expect(find.textContaining('第0集'), findsNothing);
        expect(tester.takeException(), isNull);
        if (capture != null) {
          // Let the simulator present the rasterized frame before the native
          // screenshot, rather than capturing the test runner's startup view.
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(seconds: 1));
            await capture('episode-home-${width.toInt()}-$scale');
          });
        }
        // Missing metadata must not become zero; explicitly supplied zero remains valid.
        for (final index in [null, '', 'invalid', 0, '0']) {
          await tester.pumpWidget(
            frame(
              Center(
                child: SizedBox(
                  width: 250,
                  child: MediaCard(
                    server: fixtureServer,
                    item: episode(index),
                    landscape: true,
                    onTap: () {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.text('合成剧集 · 第0集'),
            index == 0 || index == '0' ? findsOneWidget : findsNothing,
          );
          expect(
            find.text('合成剧集'),
            index == 0 || index == '0' ? findsOneWidget : findsNWidgets(2),
          );
          expect(tester.takeException(), isNull);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
