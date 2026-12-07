import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _DetailApi extends FixtureApi {
  _DetailApi(this.detail);
  final MediaItem detail;

  @override
  Future<MediaItem> item(String id, RequestScope scope) async => detail;

  @override
  Future<MediaPage> seasons(String id, RequestScope scope) async => MediaPage([
    for (final season in ['Autumn', 'Winter'])
      MediaItem({'Id': season, 'Name': season, 'Type': 'Season'}),
  ], 2);

  @override
  Future<MediaPage> episodes(
    String id,
    String? season,
    RequestScope scope,
  ) async => MediaPage([
    MediaItem({
      'Id': '$season-1',
      'Name': '$season episode',
      'Type': 'Episode',
    }),
  ], 1);

  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([media('Related film')], 1);
}

Future<void> _open(
  WidgetTester tester,
  _DetailApi api, {
  required bool appleTv,
  bool previews = true,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = appleTv
      ? const Size(1920, 1080)
      : const Size(960, 540);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final app = FixtureApp(await SharedPreferences.getInstance(), api)
    ..settings['showPreviewImage'] = previews;
  addTearDown(app.dispose);
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: true,
        appleTv: appleTv,
        child: MaterialApp(
          theme: tvTheme(
            ThemeData(
              platform: appleTv ? TargetPlatform.iOS : TargetPlatform.android,
            ),
          ),
          scrollBehavior: const TvScrollBehavior(),
          home: DetailPage(server: fixtureServer, initial: api.detail),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

bool _focused(Finder control) {
  final context = FocusManager.instance.primaryFocus?.context;
  return find
      .ancestor(
        of: find.byElementPredicate((element) => identical(element, context)),
        matching: control,
      )
      .evaluate()
      .isNotEmpty;
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  for (final appleTv in [false, true]) {
    testWidgets('TV film layout and remote actions (appleTv=$appleTv)', (
      tester,
    ) async {
      final api = _DetailApi(
        MediaItem({
          ...media('Fixture Film').data,
          'BackdropImageTags': ['fixture'],
          'Genres': ['Documentary'],
          'People': [
            {'Id': 'actor', 'Name': 'Fixture Actor'},
          ],
        }),
      );
      await _open(tester, api, appleTv: appleTv);
      final play = find.widgetWithText(FilledButton, '播放');
      final image = find.byWidgetPredicate(
        (w) => w is Artwork && (w.url?.contains('/Backdrop/') ?? false),
      );
      final visual = tester.getRect(image);
      expect(
        tester.getRect(find.text('Fixture Film')).right,
        lessThan(visual.left),
      );
      expect(
        tester.getCenter(play).dy,
        inInclusiveRange(visual.top, visual.bottom),
      );
      expect(
        tester.getTopLeft(find.text('演职人员')).dy,
        greaterThan(visual.bottom),
      );
      expect(find.text('Documentary'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(_focused(play), isTrue);

      await _press(tester, LogicalKeyboardKey.arrowRight);
      expect(_focused(find.widgetWithText(OutlinedButton, '收藏')), isTrue);
      await _press(tester, LogicalKeyboardKey.select);
      expect(_focused(find.widgetWithText(OutlinedButton, '取消收藏')), isTrue);
      expect(api.calls.where((call) => call.kind == 'favorite'), hasLength(1));
      final more = find.byWidgetPredicate(
        (w) => w is IconButton && w.tooltip == '更多操作',
      );
      await _press(tester, LogicalKeyboardKey.arrowRight);
      expect(_focused(more), isTrue);
      await _press(tester, LogicalKeyboardKey.select);
      expect(find.text('从头播放'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_focused(more), isTrue);
      await _press(tester, LogicalKeyboardKey.arrowLeft);
      expect(_focused(find.widgetWithText(OutlinedButton, '取消收藏')), isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'TV series without previews navigates seasons and episode shelf',
    (tester) async {
      final api = _DetailApi(
        MediaItem({
          'Id': 'series',
          'Name': 'Fixture Series',
          'Type': 'Series',
          'BackdropImageTags': ['fixture'],
        }),
      );
      await _open(tester, api, appleTv: false, previews: false);
      final picker = find.byType(GlassPicker<String>);
      expect(
        find.byWidgetPredicate((w) => w is Artwork && w.url != null),
        findsNothing,
      );
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expect(_focused(picker), isTrue);
      await _press(tester, LogicalKeyboardKey.select);
      final winter = find.widgetWithText(ListTile, 'Winter');
      for (var i = 0; i < 4 && !_focused(winter); i++) {
        await _press(tester, LogicalKeyboardKey.arrowDown);
      }
      expect(_focused(winter), isTrue);
      await _press(tester, LogicalKeyboardKey.select);
      expect(_focused(picker), isTrue);
      Finder episode(String id) => find.byWidgetPredicate(
        (widget) => widget is MediaCard && widget.item.id == id,
      );
      expect(episode('Winter-1'), findsOneWidget);
      expect(episode('Autumn-1'), findsNothing);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expect(_focused(episode('Winter-1')), isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
