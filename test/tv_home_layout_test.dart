import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/main.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _HomeApi extends FixtureApi {
  @override
  Future<MediaPage> resume(int start, RequestScope scope) async =>
      MediaPage(List.generate(7, (i) => media('Resume $i')), 7);

  @override
  Future<MediaPage> nextUp(int start, RequestScope scope) async =>
      MediaPage([media('Next')], 1);

  @override
  Future<MediaItem> item(String id, RequestScope scope) async => media(id);

  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
}

void main() {
  for (final apple in [false, true]) {
    testWidgets('TV home shelves and remote navigation (appleTv=$apple)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(await SharedPreferences.getInstance(), _HomeApi());
      addTearDown(app.dispose);
      await tester.pumpWidget(
        JellumeApp(app: app, appleTv: apple, television: !apple),
      );
      await tester.pumpAndSettle();
      final tab = tester
          .widget<TextButton>(find.widgetWithText(TextButton, '首页'))
          .focusNode!;
      expect(tab.hasPrimaryFocus, isTrue);
      final hero = tester.getRect(find.byType(HeroCarousel));
      Finder resumeCard(int index) =>
          find.widgetWithText(MediaCard, 'Resume $index');
      final first = tester.getRect(resumeCard(0));
      final shelf = Scrollable.of(
        tester.element(resumeCard(0)),
        axis: Axis.horizontal,
      ).position;
      expect(hero.width / hero.height, greaterThan(3));
      expect(first.left, closeTo(hero.left, .1));
      expect(tester.getRect(resumeCard(3)).right, closeTo(hero.right, .1));
      expect(shelf.pixels, 0);

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      await press(LogicalKeyboardKey.arrowDown);
      expect(
        Focus.of(tester.element(find.byIcon(CupertinoIcons.square_stack_3d_up)))
            .hasPrimaryFocus,
        isTrue,
      );
      await press(LogicalKeyboardKey.arrowDown);
      final heroFocus = FocusManager.instance.primaryFocus!;
      expect(hero.contains(heroFocus.rect.center), isTrue);
      await press(LogicalKeyboardKey.arrowRight);
      expect(
        find.bySemanticsLabel(
          MaterialLocalizations.of(tester.element(find.byType(HeroCarousel)))
              .tabLabel(tabIndex: 2, tabCount: 2),
        ),
        findsOneWidget,
      );
      expect(FocusManager.instance.primaryFocus, same(heroFocus));
      await press(LogicalKeyboardKey.select);
      expect(
        tester.widget<DetailPage>(find.byType(DetailPage)).initial.id,
        'Beta',
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(heroFocus));

      await press(LogicalKeyboardKey.arrowDown);
      // The row header's trailing "view all" can be first on the way down.
      if (FocusManager.instance.primaryFocus!.rect.center.dy <
          tester.getRect(resumeCard(0)).top) {
        await press(LogicalKeyboardKey.arrowDown);
      }
      for (
        var i = 0;
        i < 3 &&
            !tester
                .getRect(resumeCard(0))
                .contains(FocusManager.instance.primaryFocus!.rect.center);
        i++
      ) {
        await press(LogicalKeyboardKey.arrowLeft);
      }
      expect(
        tester
            .getRect(resumeCard(0))
            .contains(FocusManager.instance.primaryFocus!.rect.center),
        isTrue,
      );
      for (var i = 1; i <= 4; i++) {
        await press(LogicalKeyboardKey.arrowRight);
        expect(
          tester
              .getRect(resumeCard(i))
              .contains(FocusManager.instance.primaryFocus!.rect.center),
          isTrue,
        );
      }
      final fifthFocus = FocusManager.instance.primaryFocus;
      expect(shelf.pixels, greaterThan(0));
      expect(tester.getRect(resumeCard(4)).right, lessThanOrEqualTo(1280));
      await press(LogicalKeyboardKey.select);
      expect(
        tester.widget<DetailPage>(find.byType(DetailPage)).initial.id,
        'Resume 4',
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(fifthFocus));
      // The fixture has a single library in the first column.
      for (var i = 0; i < 4; i++) {
        await press(LogicalKeyboardKey.arrowLeft);
      }
      await press(LogicalKeyboardKey.arrowDown);
      expect(
        tester
            .getRect(find.byType(LibraryTile).first)
            .contains(FocusManager.instance.primaryFocus!.rect.center),
        isTrue,
      );
      expect(
        tester.getTopLeft(find.byType(LibraryTile).first).dy,
        greaterThan(tester.getRect(resumeCard(0)).bottom),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
