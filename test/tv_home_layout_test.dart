import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/tv_mode.dart';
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
  testWidgets(
    'TV carousel fills the frame with landscape art and overlays bottom captions',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final api = _HomeApi();
      final app = FixtureApp(await SharedPreferences.getInstance(), api)
        ..settings['showPreviewImage'] = true;
      addTearDown(app.dispose);
      final title = 'A long feature title ' * 6;

      Future<void> show(
        Json art, {
        required Size screen,
        double scale = 1,
        bool previews = true,
      }) async {
        await app.setSetting('showPreviewImage', previews);
        tester.view.physicalSize = screen;
        final item = MediaItem({
          ...media('feature').data,
          'Name': title,
          ...art,
        });
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: TvMode(
              enabled: true,
              child: MaterialApp(
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: Scaffold(
                  body: ListView(
                    children: [
                      HeroCarousel(
                        server: fixtureServer,
                        items: [
                          item,
                          for (var i = 1; i < 10; i++) media('Other $i'),
                        ],
                        active: false,
                        onChanged: (_) {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final imageArea = tester.getRect(find.byType(PageView));
        final panel = tester.getRect(find.byType(HeroCarousel));
        expect(panel.height, greaterThanOrEqualTo(screen.height * .58));
        expect(imageArea, panel);
        final heading = find.text(title);
        final metadata = find.textContaining('2026');
        final dots = tester.getRect(find.bySemanticsLabel('Tab 1 of 10'));
        final caption = tester.getRect(heading);
        final info = tester.getRect(metadata);
        expect(tester.widget<Text>(heading).textAlign, TextAlign.left);
        expect(tester.widget<Text>(metadata).textAlign, TextAlign.left);
        expect(caption.left, closeTo(info.left, .1));
        expect(caption.bottom, lessThan(info.top));
        expect(info.left, lessThan(panel.left + panel.width * .1));
        expect(info.bottom, greaterThan(panel.bottom - panel.height * .15));
        expect(dots.right, greaterThan(panel.right - panel.width * .1));
        expect(dots.bottom, closeTo(info.bottom, .1));
        expect(dots.left, greaterThan(caption.right));
        expect(dots.left, greaterThan(info.right));
        for (final rect in [caption, info, dots]) {
          expect(panel.contains(rect.topLeft), isTrue);
          expect(panel.contains(rect.bottomRight), isTrue);
        }
        expect(tester.takeException(), isNull);
      }

      final art = find.descendant(
        of: find.byType(PageView),
        matching: find.byType(Artwork),
      );
      void expectImage(String path) {
        final poster = tester.widget<Artwork>(art.first);
        expect(Uri.parse(poster.url!).path, endsWith(path));
        expect(poster.api, same(api));
        final rendered = find.descendant(
          of: art.first,
          matching: find.byType(Image),
        );
        expect(rendered, findsWidgets);
        for (final image in tester.widgetList<Image>(rendered)) {
          expect(image.fit, BoxFit.cover);
          expect(
            tester.getRect(find.byWidget(image)),
            tester.getRect(find.byType(HeroCarousel)),
          );
        }
      }

      const full = Size(1920, 1080);
      const small = Size(640, 360);
      await show({
        'ImageTags': {'Primary': 'p', 'Thumb': 't'},
        'BackdropImageTags': ['b'],
      }, screen: full);
      expectImage('/feature/Images/Backdrop/0');
      final thumb = tester.widget<Artwork>(art.first).fallback as Artwork;
      final primary = thumb.fallback as Artwork;
      expect(Uri.parse(thumb.url!).path, endsWith('/feature/Images/Thumb'));
      expect(Uri.parse(primary.url!).path, endsWith('/feature/Images/Primary'));
      expect(primary.fallback, isNull);
      await show(
        {
          'ImageTags': {'Primary': 'p', 'Thumb': 't'},
        },
        screen: small,
        scale: 2,
      );
      expectImage('/feature/Images/Thumb');
      await show({
        'ImageTags': {'Primary': 'p'},
      }, screen: small);
      expectImage('/feature/Images/Primary');
      await show({
        'ParentBackdropItemId': 'series',
        'SeriesPrimaryImageTag': 'series-p',
        'SeriesId': 'series',
      }, screen: small);
      expectImage('/series/Images/Backdrop/0');
      await show({}, screen: small, scale: 2);
      expect(tester.widget<Artwork>(art).url, isNull);
      await show(
        {
          'BackdropImageTags': ['b'],
        },
        screen: small,
        previews: false,
      );
      expect(tester.widget<Artwork>(art).url, isNull);
      expect(
        find.descendant(of: art, matching: find.byType(Image)),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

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
      final homeScroll = Scrollable.of(
        tester.element(resumeCard(0)),
        axis: Axis.vertical,
      ).position;
      expect(hero.height / 720, inInclusiveRange(.58, .62));
      expect(first.left, closeTo(hero.left, .1));
      expect(tester.getRect(resumeCard(3)).right, closeTo(hero.right, .1));
      expect(shelf.pixels, 0);

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      await press(LogicalKeyboardKey.arrowDown);
      expect(find.byIcon(CupertinoIcons.square_stack_3d_up), findsNothing);
      expect(find.byIcon(CupertinoIcons.search), findsNothing);
      final heroFocus = FocusManager.instance.primaryFocus!;
      expect(hero.contains(heroFocus.rect.center), isTrue);
      final pages = tester.widget<PageView>(find.byType(PageView)).controller!;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(pages.page, inExclusiveRange(0, 1));
      await press(LogicalKeyboardKey.arrowLeft);
      expect(pages.page, 0);

      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(pages.page, 1);
      await press(LogicalKeyboardKey.arrowLeft);
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      await tester.pumpAndSettle();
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
      final header = find.widgetWithText(TextButton, '继续观看');
      expect(
        tester
            .getRect(header)
            .contains(FocusManager.instance.primaryFocus!.rect.center),
        isTrue,
      );
      final buttonStyle = Theme.of(tester.element(header))
          .textButtonTheme
          .style!;
      expect(buttonStyle.side?.resolve({WidgetState.focused}), BorderSide.none);
      expect(
        buttonStyle.backgroundColor?.resolve({WidgetState.focused})?.a,
        greaterThan(0),
      );
      expect(
        buttonStyle.overlayColor?.resolve({WidgetState.focused})?.a,
        greaterThan(0),
      );
      await press(LogicalKeyboardKey.select);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        tester
            .getRect(header)
            .contains(FocusManager.instance.primaryFocus!.rect.center),
        isTrue,
      );
      final homeStart = homeScroll.pixels;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 35));
      final homeInMotion = homeScroll.pixels;
      await tester.pumpAndSettle();
      expect(homeInMotion, inExclusiveRange(homeStart, homeScroll.pixels));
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
      Finder artworkScale(int index) => find.descendant(
        of: resumeCard(index),
        matching: find.byType(AnimatedScale),
      );
      expect(
        tester.widget<AnimatedScale>(artworkScale(0)).scale,
        greaterThan(1),
      );
      expect(tester.widget<AnimatedScale>(artworkScale(1)).scale, 1);
      expect(tester.getRect(resumeCard(0)).size, first.size);
      for (var i = 1; i <= 4; i++) {
        final shelfStart = shelf.pixels;
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 35));
        final shelfInMotion = shelf.pixels;
        await tester.pumpAndSettle();
        if (i == 4) {
          expect(shelfInMotion, inExclusiveRange(shelfStart, shelf.pixels));
        }
        expect(
          tester
              .getRect(resumeCard(i))
              .contains(FocusManager.instance.primaryFocus!.rect.center),
          isTrue,
        );
      }
      expect(
        tester.widget<AnimatedScale>(artworkScale(4)).scale,
        greaterThan(1),
      );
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
