import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import '../test/night_mode_test.dart' as regression;

Future<void> main() async {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  Glass.program = await ui.FragmentProgram.fromAsset(
    'shaders/liquid_glass.frag',
  );
  regression.registerNightModeLayoutTests(
    capture: (name) async {
      await binding.takeScreenshot(name);
    },
  );
  testWidgets('running app follows actual iOS appearance changes', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance());
    addTearDown(app.dispose);
    await tester.pumpWidget(JellumeApp(app: app));
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.byType(MobileShell))).brightness,
      Brightness.light,
    );
    for (final brightness in [Brightness.dark, Brightness.light]) {
      // tool/run_night_mode_test.py changes the simulator's actual appearance.
      debugPrint('NIGHT_MODE_REQUEST_${brightness.name.toUpperCase()}');
      final deadline = DateTime.now().add(const Duration(seconds: 40));
      while (ui.PlatformDispatcher.instance.platformBrightness != brightness &&
          DateTime.now().isBefore(deadline)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(ui.PlatformDispatcher.instance.platformBrightness, brightness);
      expect(
        Theme.of(tester.element(find.byType(MobileShell))).brightness,
        brightness,
      );
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(seconds: 1));
        await binding.takeScreenshot('night-system-${brightness.name}');
      });
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
