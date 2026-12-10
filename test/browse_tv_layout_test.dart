import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

void main() {
  for (final apple in [false, true]) {
    testWidgets('TV browse grid and season focus (appleTv=$apple)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final api = FixtureApi()
        ..onQuery = (params, _) async {
          final episodes = params['ParentId'] == 'Season 0';
          return MediaPage(
            List.generate(
              25,
              (i) => MediaItem({
                'Id': episodes ? 'Episode $i' : 'Season $i',
                'Name': episodes ? 'Episode $i' : 'Season $i',
                'Type': episodes ? 'Episode' : 'Season',
              }),
            ),
            25,
          );
        };
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: TvMode(
            enabled: true,
            appleTv: apple,
            lightweightRendering: !apple,
            child: MaterialApp(
              theme: tvTheme(ThemeData(), lightweightRendering: !apple),
              scrollBehavior: const TvScrollBehavior(),
              home: Builder(
                builder: (context) => TextButton(
                  autofocus: true,
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => BrowsePage(
                        server: fixtureServer,
                        title: 'Library',
                        container: library,
                      ),
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> key(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key, platform: 'android');
        await tester.pumpAndSettle();
      }

      bool focused(Finder target) => find
          .ancestor(
            of: find.byElementPredicate(
              (e) => identical(e, FocusManager.instance.primaryFocus?.context),
            ),
            matching: target,
          )
          .evaluate()
          .isNotEmpty;

      await key(LogicalKeyboardKey.select);
      expect(find.byType(BackButtonIcon), findsNothing);
      expect(focused(find.widgetWithText(OutlinedButton, '筛选')), isTrue);
      expect(find.byTooltip('更多操作'), apple ? findsNothing : findsOneWidget);
      final cards = find.byType(MediaCard);
      expect(
        tester.getTopLeft(cards.at(4)).dy,
        tester.getTopLeft(cards.first).dy,
      );
      expect(
        tester.getTopLeft(cards.at(5)).dy,
        greaterThan(tester.getTopLeft(cards.first).dy),
      );
      await key(LogicalKeyboardKey.arrowLeft);
      expect(
        focused(
          find.ancestor(
            of: find.text('全部媒体'),
            matching: find.byType(PopupMenuButton<String>),
          ),
        ),
        isTrue,
      );
      await key(LogicalKeyboardKey.arrowDown);
      expect(focused(cards.first), isTrue);
      await key(LogicalKeyboardKey.arrowRight);
      expect(focused(cards.at(1)), isTrue);
      await key(LogicalKeyboardKey.arrowLeft);
      await key(LogicalKeyboardKey.select);
      expect(tester.widget<MediaCard>(cards.first).horizontal, isTrue);
      expect(
        tester.getTopLeft(cards.first).dx,
        tester.getTopLeft(cards.at(1)).dx,
      );
      expect(find.byType(BackButtonIcon), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(focused(cards.first), isTrue);
      for (var i = 0; i < 3; i++) {
        await key(LogicalKeyboardKey.arrowDown);
      }
      expect(
        tester
            .widget<CustomScrollView>(find.byType(CustomScrollView))
            .controller!
            .offset,
        greaterThan(0),
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(BrowsePage), findsNothing);
      expect(focused(find.widgetWithText(TextButton, 'Open')), isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
