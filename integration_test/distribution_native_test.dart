import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/distribution.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'distribution gate: native localized store screens and free shell',
    (tester) async {
      if (defaultTargetPlatform == TargetPlatform.android) {
        // Run Android native tests using the isolated direct performance APK.
        expect(appFlavor, 'direct');
        expect(DistributionPolicy.current.channel, DistributionChannel.direct);
      }
      Glass.program = await ui.FragmentProgram.fromAsset(
        'shaders/liquid_glass.frag',
      );
      final prefs = await SharedPreferences.getInstance();
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final play = DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: 'play',
        release: true,
      );
      final appStore = DistributionPolicy.resolve(
        platform: TargetPlatform.iOS,
        flavor: null,
        release: true,
      );
      final cases = [
        ('zh-Hans', '购买服务尚未开放'),
        ('zh-Hant', '購買服務尚未開放'),
        ('ja', '購入サービスはまだ利用できません'),
        ('en', 'Purchases are not available yet'),
      ];
      for (var i = 0; i < cases.length; i++) {
        final (language, title) = cases[i];
        final app = AppState(prefs)
          ..settings = {...AppState.defaults, 'language': language};
        // Only in-memory settings; do not load credentials or change preferences.
        await tester.pumpWidget(
          JellumeApp(
            key: UniqueKey(),
            app: app,
            distribution: i.isEven ? play : appStore,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget);
        final titleContext = tester.element(find.text(title));
        expect(MediaQuery.textScalerOf(titleContext).scale(10), 15);
        expect(find.byType(MobileShell), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 350)),
        );
        await tester.pump();
        await binding.takeScreenshot('distribution-store-$i-$language');
        await tester.pumpWidget(const SizedBox.shrink());
        app.dispose();
      }

      final directApp = AppState(prefs)
        ..settings = {...AppState.defaults, 'language': 'zh-Hans'};
      await tester.pumpWidget(
        JellumeApp(
          app: directApp,
          distribution: DistributionPolicy.resolve(
            platform: TargetPlatform.android,
            flavor: 'direct',
            release: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MobileShell), findsOneWidget);
      expect(find.text('连接你的媒体世界'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      directApp.dispose();
    },
  );
}
