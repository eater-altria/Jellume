import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/home.dart';

// Interactive soak harness for a personal Android device: loads the synthetic
// server, then hands the real touch screen to an external driver (adb input)
// for HARNESS_SECONDS. Run only through tool/run_android_test.py.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  testWidgets('interactive harness', (tester) async {
    final previousInput = binding.shouldPropagateDevicePointerEvents;
    binding.shouldPropagateDevicePointerEvents = true;
    addTearDown(
      () => binding.shouldPropagateDevicePointerEvents = previousInput,
    );
    Glass.program = await ui.FragmentProgram.fromAsset(
      'shaders/liquid_glass.frag',
    );
    const base = String.fromEnvironment(
      'TEST_SERVER_URL',
      defaultValue: 'http://127.0.0.1:5277',
    );
    final app = AppState(await SharedPreferences.getInstance());
    const server = Server(
      id: 'interactive-harness',
      name: '合成性能测试',
      address: '$base/proxy',
      protocol: 'jellyfin',
      userId: 'fixture-user',
      userName: 'fixture',
      token: 'synthetic-token',
      deviceId: 'interactive-harness',
    );
    app.servers = [server];
    app.activeId = server.id;
    app.settings = {...AppState.defaults, 'language': 'zh-Hans'};
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    });
    await tester.pumpWidget(JellumeApp(app: app));
    for (var i = 0; i < 200 && find.byType(LibraryTile).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    debugPrintSynchronously('HARNESS_READY');
    const seconds = int.fromEnvironment('HARNESS_SECONDS', defaultValue: 1800);
    final end = DateTime.now().add(const Duration(seconds: seconds));
    while (DateTime.now().isBefore(end)) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    debugPrintSynchronously('HARNESS_DONE');
  }, timeout: const Timeout(Duration(hours: 2)));
}
