import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/servers.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fixture_api.dart';

void main() {
  for (final appleTv in [false, true]) {
    testWidgets('TV server editor remote navigation (appleTv=$appleTv)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);
      final opener = FocusNode();
      addTearDown(opener.dispose);
      final platform = appleTv ? 'ios' : 'android';
      final activate = appleTv
          ? LogicalKeyboardKey.enter
          : LogicalKeyboardKey.select;
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key, platform: platform);
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(
        TvMode(
          enabled: true,
          appleTv: appleTv,
          lightweightRendering: !appleTv,
          child: MaterialApp(
            theme: tvTheme(ThemeData(), lightweightRendering: !appleTv),
            scrollBehavior: const TvScrollBehavior(),
            home: Scaffold(
              body: Builder(
                builder: (context) => FilledButton(
                  focusNode: opener,
                  autofocus: true,
                  onPressed: () =>
                      ServerForm.show(context, existing: fixtureServer),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await press(activate);
      final fields = find.byType(TvKeyboardTarget);
      expect(fields, findsNWidgets(4));
      expect(find.byType(BottomSheet), findsNothing);
      expect(
        tester.getTopRight(find.text('Emby')).dx,
        lessThan(tester.getTopLeft(fields.first).dx),
      );
      expect(tester.testTextInput.isVisible, isFalse);
      await press(LogicalKeyboardKey.arrowRight);
      await press(activate);
      expect(
        tester
            .widget<GlassOptionButton>(
              find.widgetWithText(GlassOptionButton, 'Emby'),
            )
            .selected,
        isTrue,
      );
      await press(LogicalKeyboardKey.arrowRight);
      final fieldFocus = FocusManager.instance.primaryFocus;
      final field = fieldFocus?.context
          ?.findAncestorWidgetOfExactType<TvKeyboardTarget>();
      expect(field, isNotNull);
      final original = field!.controller.text;
      await press(activate);
      final dialog = find.byType(AlertDialog);
      final input = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      await tester.enterText(input, 'discarded');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(field.controller.text, original);
      expect(FocusManager.instance.primaryFocus, same(fieldFocus));
      await press(activate);
      await tester.enterText(input, 'edited');
      await press(LogicalKeyboardKey.arrowDown);
      await press(activate);
      expect(dialog, findsNothing);
      expect(field.controller.text, 'edited');
      expect(FocusManager.instance.primaryFocus, same(fieldFocus));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(opener.hasFocus, isTrue);
    });
  }
}
