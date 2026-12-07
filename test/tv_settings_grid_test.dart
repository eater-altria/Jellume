import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

void main() {
  for (final appleTv in [false, true]) {
    testWidgets('TV settings grid navigation (Apple TV: $appleTv)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      addTearDown(app.dispose);
      final rail = FocusNode();
      addTearDown(rail.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: TvMode(
            enabled: true,
            appleTv: appleTv,
            lightweightRendering: !appleTv,
            child: MaterialApp(
              scrollBehavior: const TvScrollBehavior(),
              home: Scaffold(
                body: Row(
                  children: [
                    SizedBox(
                      width: 180,
                      child: Align(
                        alignment: const Alignment(0, -.5),
                        child: TextButton(
                          autofocus: true,
                          focusNode: rail,
                          onPressed: () {},
                          child: const Text('设置'),
                        ),
                      ),
                    ),
                    const Expanded(child: SettingsPage()),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(rail.hasPrimaryFocus, isTrue);
      expect(find.byType(TvAction), findsNWidgets(appleTv ? 7 : 9));
      for (final label in ['手势', '视频']) {
        expect(find.text(label), appleTv ? findsNothing : findsOneWidget);
      }

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      void expectFocus(String label) {
        expect(
          Focus.of(tester.element(find.text(label))).hasPrimaryFocus,
          isTrue,
          reason: label,
        );
      }

      await press(LogicalKeyboardKey.arrowRight);
      expectFocus('通用');
      await press(LogicalKeyboardKey.arrowRight);
      expectFocus('列表');
      await press(LogicalKeyboardKey.arrowDown);
      expectFocus(appleTv ? '音频' : '手势');
      await press(LogicalKeyboardKey.select);
      expect(
        tester.widget<SettingsDetail>(find.byType(SettingsDetail)).group,
        appleTv ? 'audio' : 'gesture',
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expectFocus(appleTv ? '音频' : '手势');
      await press(LogicalKeyboardKey.arrowUp);
      await press(LogicalKeyboardKey.arrowLeft);
      expectFocus('通用');
      await press(LogicalKeyboardKey.arrowLeft);
      expect(rail.hasPrimaryFocus, isTrue);
    });
  }
}
