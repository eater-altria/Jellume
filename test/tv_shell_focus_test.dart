import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/servers.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

Future<void> openShell(WidgetTester tester, {required bool apple}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(960, 540);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final app = AppState(await SharedPreferences.getInstance())
    ..settings = {...AppState.defaults, 'language': 'zh-Hans'};
  addTearDown(app.dispose);
  await tester.pumpWidget(
    JellumeApp(app: app, television: !apple, appleTv: apple),
  );
  await tester.pumpAndSettle();
}

Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

bool focused(WidgetTester tester, String label) => tester
    .widget<TextButton>(find.widgetWithText(TextButton, label))
    .focusNode!
    .hasPrimaryFocus;

void main() {
  for (final apple in [false, true]) {
    final platform = apple ? 'Apple TV' : 'Android TV';
    testWidgets('$platform reveals the saved tab on a narrow display', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(480, 540);
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      app.settings['defaultModule'] = 4;
      addTearDown(app.dispose);
      await tester.pumpWidget(
        JellumeApp(app: app, television: !apple, appleTv: apple),
      );
      await tester.pumpAndSettle();
      expect(focused(tester, '设置'), isTrue);
      expect(
        find.widgetWithText(TextButton, '设置').hitTestable(),
        findsOneWidget,
      );
    });

    testWidgets(
      '$platform returns to the content trigger, then to the active destination',
      (tester) async {
        await openShell(tester, apple: apple);
        expect(focused(tester, '服务器'), isTrue);
        await press(tester, LogicalKeyboardKey.arrowDown);
        final trigger = FocusManager.instance.primaryFocus;
        expect(focused(tester, '服务器'), isFalse);
        await press(tester, LogicalKeyboardKey.select);
        expect(find.byType(ServerTypeChooser), findsOneWidget);
        expect(find.byType(ServerForm), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus, same(trigger));
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(focused(tester, '服务器'), isTrue);
        await press(tester, LogicalKeyboardKey.arrowDown);
        expect(FocusManager.instance.primaryFocus, same(trigger));
        await press(tester, LogicalKeyboardKey.arrowUp);
        expect(focused(tester, '服务器'), isTrue);
      },
    );

    testWidgets(
      '$platform keeps the brand fixed and scrolls the focused destination into view',
      (tester) async {
        await openShell(tester, apple: apple);
        tester.view.physicalSize = const Size(480, 540);
        tester.platformDispatcher.textScaleFactorTestValue = 1.8;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpAndSettle();
        final brand = find.text('Jellume').first;
        final before = tester.getRect(brand);
        final scroll = Scrollable.of(
          tester.element(find.text('首页').first),
          axis: Axis.horizontal,
        ).position;
        expect(scroll.maxScrollExtent, greaterThan(0));
        for (final label in ['搜索', '观看记录', '设置']) {
          await press(tester, LogicalKeyboardKey.arrowRight);
          expect(focused(tester, label), isTrue);
          expect(
            find.widgetWithText(TextButton, label).hitTestable(),
            findsOneWidget,
          );
        }
        expect(scroll.pixels, greaterThan(0));
        expect(tester.getRect(brand), before);
        expect(
          tester.widget<IndexedStack>(find.byType(IndexedStack).first).index,
          1,
        );
        await press(tester, LogicalKeyboardKey.select);
        expect(
          tester.widget<IndexedStack>(find.byType(IndexedStack).first).index,
          4,
        );
        final bar = find.ancestor(
          of: find.widgetWithText(TextButton, '设置'),
          matching: find.byType(Glass),
        );
        expect(
          find.descendant(of: bar, matching: find.byType(BackdropFilter)),
          apple ? findsWidgets : findsNothing,
        );
        for (final label in ['观看记录', '搜索', '服务器', '首页']) {
          await press(tester, LogicalKeyboardKey.arrowLeft);
          expect(focused(tester, label), isTrue);
          expect(
            find.widgetWithText(TextButton, label).hitTestable(),
            findsOneWidget,
          );
        }
        expect(tester.getRect(brand), before);
        await press(tester, LogicalKeyboardKey.arrowDown);
        expect(focused(tester, '首页'), isFalse);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(focused(tester, '设置'), isTrue);
      },
    );
  }
}
