import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/servers.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
    testWidgets(
      '$platform returns to the content trigger, then to the active destination',
      (tester) async {
        await openShell(tester, apple: apple);
        expect(focused(tester, '服务器'), isTrue);
        await press(tester, LogicalKeyboardKey.arrowRight);
        final trigger = FocusManager.instance.primaryFocus;
        expect(focused(tester, '服务器'), isFalse);
        await press(tester, LogicalKeyboardKey.select);
        expect(find.byType(ServerForm), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus, same(trigger));
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(focused(tester, '服务器'), isTrue);
        await press(tester, LogicalKeyboardKey.arrowRight);
        expect(FocusManager.instance.primaryFocus, same(trigger));
        await press(tester, LogicalKeyboardKey.arrowLeft);
        expect(focused(tester, '服务器'), isTrue);
      },
    );

    testWidgets(
      '$platform keeps the brand fixed and scrolls the focused destination into view',
      (tester) async {
        await openShell(tester, apple: apple);
        tester.view.physicalSize = const Size(800, 320);
        await tester.pumpAndSettle();
        final brand = find.text('Jellume').first;
        final before = tester.getRect(brand);
        for (final label in ['搜索', '观看记录', '设置']) {
          await press(tester, LogicalKeyboardKey.arrowDown);
          expect(focused(tester, label), isTrue);
          expect(
            find.widgetWithText(TextButton, label).hitTestable(),
            findsOneWidget,
          );
        }
        expect(tester.getRect(brand), before);
        await press(tester, LogicalKeyboardKey.select);
        expect(
          tester.widget<IndexedStack>(find.byType(IndexedStack).first).index,
          4,
        );
        final rail = find.ancestor(
          of: find.widgetWithText(TextButton, '设置'),
          matching: find.byType(Glass),
        );
        expect(
          find.descendant(of: rail, matching: find.byType(BackdropFilter)),
          apple ? findsWidgets : findsNothing,
        );
        await press(tester, LogicalKeyboardKey.arrowRight);
        expect(focused(tester, '设置'), isFalse);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(focused(tester, '设置'), isTrue);
      },
    );
  }
}
