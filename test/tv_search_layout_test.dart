import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/search_history.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _SearchApi extends FixtureApi {
  @override
  Future<MediaItem> item(String id, RequestScope scope) async => media(id);

  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
}

bool _focused(Finder finder) {
  final element = FocusManager.instance.primaryFocus?.context;
  return find
      .ancestor(
        of: find.byElementPredicate((candidate) => candidate == element),
        matching: finder,
      )
      .evaluate()
      .isNotEmpty;
}

void main() {
  for (final appleTv in [false, true]) {
    testWidgets(
      'TV search remote navigation and pagination (appleTv=$appleTv)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1280, 720);
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});
        final items = List.generate(40, (i) => media('Movie $i'));
        final api = _SearchApi()
          ..onQuery = (params, _) async {
            if (params['IncludeItemTypes'] == 'Episode,MusicAlbum') {
              return MediaPage([], 0);
            }
            return MediaPage(
              items
                  .skip(params['StartIndex'] as int)
                  .take(params['Limit'] as int)
                  .toList(),
              items.length,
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
                home: Scaffold(
                  body: Row(
                    children: [
                      SizedBox(
                        width: 202,
                        child: TextButton(
                          autofocus: true,
                          onPressed: () {},
                          child: const Text('Rail'),
                        ),
                      ),
                      const Expanded(
                        child: SearchHistoryPage(server: fixtureServer),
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
          await tester.sendKeyEvent(key, platform: appleTv ? 'ios' : 'android');
          await tester.pumpAndSettle();
        }

        final field = find.byType(TvKeyboardTarget);
        final rail = find.widgetWithText(TextButton, 'Rail');
        expect(_focused(rail), isTrue);
        await key(LogicalKeyboardKey.arrowRight);
        expect(_focused(field), isTrue);
        expect(tester.testTextInput.isVisible, isFalse);
        await key(LogicalKeyboardKey.select);
        final dialog = find.byType(AlertDialog);
        expect(dialog, findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(_focused(field), isTrue);
        expect(api.calls, isEmpty);
        await key(LogicalKeyboardKey.select);
        await tester.enterText(find.byType(TextField), 'Movie');
        await key(LogicalKeyboardKey.arrowDown);
        await key(LogicalKeyboardKey.select);
        expect(dialog, findsNothing);
        expect(_focused(field), isTrue);
        expect(find.text('Movie'), findsOneWidget);
        Finder card(int i) => find.widgetWithText(MediaCard, 'Movie $i');
        final first = tester.getRect(card(0));
        expect(first.top, greaterThan(tester.getBottomLeft(field).dy));
        expect(first.left, closeTo(tester.getTopLeft(field).dx, 1));
        expect(tester.getTopLeft(card(3)).dy, first.top);
        expect(tester.getTopLeft(card(4)).dy, greaterThan(first.bottom));

        int focusedCard() => items.indexWhere(
          (item) => _focused(find.widgetWithText(MediaCard, item.id)),
        );
        await key(LogicalKeyboardKey.arrowDown);
        final column = focusedCard();
        expect(column, inInclusiveRange(0, 3));
        final delta = column == 3 ? -1 : 1;
        await key(
          delta == 1
              ? LogicalKeyboardKey.arrowRight
              : LogicalKeyboardKey.arrowLeft,
        );
        expect(focusedCard(), column + delta);
        await key(LogicalKeyboardKey.select);
        expect(find.byType(DetailPage), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(focusedCard(), column + delta);
        for (var row = 1; row < 10; row++) {
          await key(LogicalKeyboardKey.arrowDown);
          final i = row * 4 + column + delta;
          expect(focusedCard(), i);
          expect(card(i).hitTestable(), findsOneWidget);
        }
        expect(
          api.calls.any((call) => call.params['StartIndex'] == 36),
          isTrue,
        );
        for (var row = 0; row < 10; row++) {
          await key(LogicalKeyboardKey.arrowUp);
        }
        expect(_focused(field), isTrue);
        await key(LogicalKeyboardKey.arrowRight);
        expect(_focused(find.byTooltip('清空搜索')), isTrue);
        await key(LogicalKeyboardKey.select);
        expect(_focused(field), isTrue);
        expect(find.byType(MediaCard), findsNothing);
        await key(LogicalKeyboardKey.arrowLeft);
        expect(_focused(rail), isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
