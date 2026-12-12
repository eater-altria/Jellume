import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/search_history.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

void main() {
  for (final appleTv in [false, true]) {
    testWidgets(
      'TV history pages through four-column posters and restores focus (appleTv=$appleTv)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1280, 720);
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});
        final episodes = List.generate(
          38,
          (i) => MediaItem({
            'Id': 'episode-$i',
            'Name': 'Episode $i',
            'Type': 'Episode',
            'SeriesId': 'series',
            'SeriesName': 'Test Series',
            'ParentIndexNumber': 1,
            'IndexNumber': i + 1,
          }),
        );
        final records = [
          for (int i = 0; i < 40; i++) media('Movie $i'),
          ...episodes,
        ];
        final api = FixtureApi()
          ..onQuery = (params, _) async {
            if (params.containsKey('Ids')) return MediaPage([], 0);
            final source = params['ParentId'] == 'series' ? episodes : records;
            final start = params['StartIndex'] as int;
            final limit = params['Limit'] as int;
            return MediaPage(
              source.skip(start).take(limit).toList(),
              source.length,
            );
          };
        final app = FixtureApp(await SharedPreferences.getInstance(), api);
        addTearDown(app.dispose);
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: TvMode(
              enabled: true,
              appleTv: appleTv,
              lightweightRendering: !appleTv,
              child: MaterialApp(
                theme: tvTheme(ThemeData(), lightweightRendering: !appleTv),
                scrollBehavior: const TvScrollBehavior(),
                home: const Scaffold(
                  body: Row(
                    children: [
                      SizedBox(width: 220),
                      Expanded(
                        child: SearchHistoryPage(
                          server: fixtureServer,
                          history: true,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        Finder card(String id) => find.byKey(ValueKey(id));
        bool focused(Finder target) => find
            .ancestor(
              of: find.byElementPredicate(
                (e) => e == FocusManager.instance.primaryFocus?.context,
              ),
              matching: target,
            )
            .evaluate()
            .isNotEmpty;

        final first = tester.getTopLeft(card('Movie 0'));
        expect(tester.getTopLeft(card('Movie 3')).dy, closeTo(first.dy, .1));
        expect(tester.getTopLeft(card('Movie 4')).dx, closeTo(first.dx, .1));
        expect(tester.getTopLeft(card('Movie 4')).dy, greaterThan(first.dy));
        await key(LogicalKeyboardKey.arrowRight);
        expect(focused(card('Movie 0')), isTrue);
        records.insert(0, records.removeAt(1));
        app.updateUserData(fixtureServer, records.first, {'Played': true});
        await tester.pumpAndSettle();
        expect(focused(card('Movie 0')), isTrue);
        await key(LogicalKeyboardKey.arrowUp);
        final refresh = find.byTooltip('刷新');
        expect(focused(refresh), isTrue);
        final count = api.calls.length;
        await key(LogicalKeyboardKey.select);
        expect(api.calls.length, count + 1);
        expect(focused(refresh), isTrue);
        await key(LogicalKeyboardKey.arrowDown);
        for (var i = 0; i < 3; i++) {
          await key(LogicalKeyboardKey.arrowLeft);
        }
        for (int i = 0; i < 14 && !focused(card('series')); i++) {
          await key(LogicalKeyboardKey.arrowDown);
        }
        expect(focused(card('series')), isTrue);
        expect(card('series').hitTestable(), findsOneWidget);
        expect(
          api.calls.any((call) => call.params['StartIndex'] == 36),
          isTrue,
        );
        await key(LogicalKeyboardKey.select);
        expect(find.byType(GlassBackButton), findsNothing);
        expect(focused(card('episode-0')), isTrue);
        final image = find
            .descendant(
              of: card('episode-0'),
              matching: find.byType(AspectRatio),
            )
            .first;
        final imageRect = tester.getRect(image);
        expect(imageRect.left, lessThan(100));
        expect(imageRect.width, greaterThan(185));
        expect(imageRect.width / imageRect.height, closeTo(16 / 9, .01));
        expect(
          tester.getTopLeft(find.text('Episode 0')).dx,
          greaterThan(imageRect.right),
        );
        for (int i = 0; i < 42 && !focused(card('episode-37')); i++) {
          await key(LogicalKeyboardKey.arrowDown);
        }
        expect(focused(card('episode-37')), isTrue);
        expect(card('episode-37').hitTestable(), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(focused(card('series')), isTrue);
        expect(card('series').hitTestable(), findsOneWidget);
      },
    );
  }
}
