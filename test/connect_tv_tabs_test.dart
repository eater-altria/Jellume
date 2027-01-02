import 'dart:io';

import 'package:flutter/rendering.dart'
    show RenderParagraph, debugDisableShadows;
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart' show AppModule;
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/connect_screens.dart';
import 'support/fixture_api.dart';

// Ahem gives every Latin letter a full em and cannot draw the icons. Use the
// bundled proportional CJK font under the theme's normal family names, without
// substituting a test theme or bypassing the app's own TV text scaling.
Future<void> _fonts() async {
  final font = File(
    'tvos/Runner/SubtitleResources/Fonts/NotoSansSC-Regular.otf',
  ).readAsBytes().then(ByteData.sublistView);
  for (final family in [
    'Roboto',
    'CupertinoSystemText',
    'CupertinoSystemDisplay',
  ]) {
    await (FontLoader(family)..addFont(font)).load();
  }
  await (FontLoader(
    'MaterialIcons',
  )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  await (FontLoader('packages/cupertino_icons/CupertinoIcons')..addFont(
        rootBundle.load('packages/cupertino_icons/assets/CupertinoIcons.ttf'),
      ))
      .load();
}

Finder _tab(AppModule module) => find.byWidgetPredicate(
  (w) => w is TextButton && w.focusNode?.debugLabel == module.name,
  description: 'TV tab ${module.name}',
);

Finder get _connect => find.byWidgetPredicate(
  (w) => w is IconButton && w.tooltip == 'Jellume Connect',
  description: 'TV Connect button',
);

void _checkBar(WidgetTester tester, {required bool fullTitles}) {
  final glass = find.ancestor(of: _connect, matching: find.byType(Glass)).first;
  final area = tester.getRect(glass);
  final buttons = [for (final m in AppModule.values) _tab(m), _connect];
  final center = tester.getCenter(buttons.first).dy;
  var edge = area.left;
  for (final button in buttons) {
    final bounds = tester.getRect(button);
    expect(bounds.left, greaterThanOrEqualTo(edge - .01));
    expect(bounds.right, lessThanOrEqualTo(area.right + .01));
    expect(bounds.center.dy, closeTo(center, 1));
    expect(bounds.shortestSide, greaterThanOrEqualTo(36));
    edge = bounds.right;
    // On 1080p @ 320 dpi only 58/96 physical pixels of Connect used to
    // be visible. A center-only hit test would miss that regression.
    for (final x in [-.9, .9]) {
      expect(button.hitTestable(at: Alignment(x, 0)), findsOneWidget);
    }
    final scroll = Scrollable.maybeOf(
      tester.element(button),
      axis: Axis.horizontal,
    );
    if (scroll != null) {
      expect(scroll.position.maxScrollExtent, closeTo(0, .01));
    }
  }
  expect(tester.widget<IconButton>(_connect).onPressed, isNotNull);
  for (final m in AppModule.values) {
    final button = _tab(m);
    final text = find.descendant(of: button, matching: find.byType(Text));
    final label = tester.widget<Text>(text).data!;
    final strings = AppStrings.of(tester.element(button));
    expect(
      label,
      isIn([
        strings.text(m.title),
        if (!fullTitles && m == AppModule.history) strings.text('记录'),
      ]),
    );
    final render = tester.renderObject<RenderParagraph>(
      find.descendant(of: text, matching: find.byType(RichText)),
    );
    expect(render.didExceedMaxLines, isFalse, reason: label);
    final boxes = render.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: label.length),
    );
    expect(
      boxes.map((b) => b.top.round()).toSet(),
      hasLength(1),
      reason: label,
    );
    final hit = tester.getRect(button).inflate(.5);
    for (final box in boxes) {
      expect(
        hit.contains(render.localToGlobal(Offset(box.left, box.top))),
        isTrue,
        reason: label,
      );
      expect(
        hit.contains(render.localToGlobal(Offset(box.right, box.bottom))),
        isTrue,
        reason: label,
      );
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_fonts);
  for (final (name, size, language, apple, density, scale) in const [
    ('xiaomi-en', Size(960, 540), 'en', false, 2.0, 1.0),
    ('xiaomi-zh', Size(960, 540), 'zh-Hans', false, 2.0, 1.0),
    ('android-hant', Size(1280, 720), 'zh-Hant', false, 1.0, 1.0),
    ('apple-zh', Size(1920, 1080), 'zh-Hans', true, 1.0, 1.0),
    ('apple-en', Size(1920, 1080), 'en', true, 1.0, 1.0),
    ('android-compact', Size(800, 450), 'en', false, 1.0, 1.0),
    ('android-ja-large', Size(640, 360), 'ja', false, 1.0, 1.7),
  ]) {
    testWidgets(
      'TV tabs and Connect fit and retain remote focus on $name',
      (tester) async {
        addTearDown(tester.view.reset);
        tester.view.devicePixelRatio = density;
        tester.view.physicalSize = size * density;
        if (apple) {
          tester.view.padding = const FakeViewPadding(
            left: 90,
            right: 90,
            top: 60,
            bottom: 60,
          );
        }
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        if (captureConnectScreens) {
          final previous = debugDisableShadows;
          debugDisableShadows = false;
          addTearDown(() => debugDisableShadows = previous);
        }
        SharedPreferences.setMockInitialValues({});
        FlutterSecureStorage.setMockInitialValues({});
        final app =
            FixtureApp(await SharedPreferences.getInstance(), FixtureApi())
              ..settings['language'] = language
              ..settings['themeMode'] = apple ? 'dark' : 'light';
        addTearDown(app.dispose);
        final key = ValueKey('tv-tabs-$name');
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: JellumeApp(app: app, television: !apple, appleTv: apple),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> shot(String stage) async {
          if (captureConnectScreens) {
            await captureConnectScreen(tester, key, 'tv-tabs-$name-$stage');
          }
        }

        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key, platform: apple ? 'ios' : 'android');
          await tester.pumpAndSettle();
        }

        final nodes = [
          for (final m in AppModule.values)
            tester.widget<TextButton>(_tab(m)).focusNode!,
          tester.widget<IconButton>(_connect).focusNode!,
        ];
        void focused(int i) {
          expect(FocusManager.instance.primaryFocus, same(nodes[i]));
          expect(nodes[i].hasPrimaryFocus, isTrue);
        }

        int selected() =>
            tester.widget<IndexedStack>(find.byType(IndexedStack).first).index!;
        expect(find.byType(HomePage), findsOneWidget);
        expect(
          AppStrings.of(tester.element(_connect)).locale,
          appLocale(language),
        );
        expect(MediaQuery.sizeOf(tester.element(_connect)), size);
        focused(0);
        await shot('home');
        _checkBar(tester, fullTitles: size.width >= 960);
        for (var i = 1; i < nodes.length; i++) {
          await press(LogicalKeyboardKey.arrowRight);
          focused(i);
          expect(selected(), AppModule.home.index);
        }
        await shot('connect');
        _checkBar(tester, fullTitles: size.width >= 960);
        for (var i = nodes.length - 2; i >= 0; i--) {
          await press(LogicalKeyboardKey.arrowLeft);
          focused(i);
          expect(selected(), AppModule.home.index);
        }
        await press(LogicalKeyboardKey.arrowRight);
        await press(LogicalKeyboardKey.arrowRight);
        final confirm = apple
            ? LogicalKeyboardKey.enter
            : LogicalKeyboardKey.select;
        await press(confirm);
        focused(AppModule.search.index);
        expect(selected(), AppModule.search.index);
        await press(LogicalKeyboardKey.arrowDown);
        final field = tester
            .widget<TvKeyboardTarget>(find.byType(TvKeyboardTarget))
            .focusNode!;
        expect(field.hasPrimaryFocus, isTrue);
        final strings = AppStrings(appLocale(language)!);
        final guidance = find.text(strings.text('找一部想看的'));
        expect(guidance, findsOneWidget);
        final hint = tester.getRect(guidance);
        expect(hint.top, greaterThan(field.rect.bottom));
        expect(hint.bottom, lessThanOrEqualTo(size.height - 10));
        await shot('search');
        await press(confirm);
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(field.hasPrimaryFocus, isTrue);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        focused(AppModule.search.index);
        expect(selected(), AppModule.search.index);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant.only(
        apple ? TargetPlatform.iOS : TargetPlatform.android,
      ),
    );
  }
}
