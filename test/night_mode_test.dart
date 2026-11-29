import 'dart:async';
import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/theme.dart';
import 'episode_number_test.dart' show EpisodeFixtureApi;
import 'support/fixture_api.dart';

void main() {
  testWidgets(
    'system changes update open routes, manual mode persists and reset follows system',
    (tester) async {
      tester.binding.platformDispatcher.localesTestValue = const [
        Locale('zh', 'CN'),
      ];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final app = AppState(preferences);
      addTearDown(app.dispose);
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.platformBrightnessTestValue = Brightness.light;
      addTearDown(dispatcher.clearPlatformBrightnessTestValue);
      await tester.pumpWidget(JellumeApp(app: app));
      await tester.pumpAndSettle();
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const SettingsDetail(group: 'general'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Brightness brightness() =>
          Theme.of(tester.element(find.text('外观'))).brightness;
      expect(brightness(), Brightness.light);
      dispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(brightness(), Brightness.dark);
      expect(
        tester.state<NavigatorState>(find.byType(Navigator)),
        same(navigator),
      );
      final overlay = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
      );
      expect(overlay.value.statusBarIconBrightness, Brightness.light);
      final appearance = find.descendant(
        of: find.byKey(const ValueKey('setting/themeMode')),
        matching: find.byType(DropdownButton<Object>),
      );
      await tester.tap(appearance);
      await tester.pumpAndSettle();
      await tester.tap(find.text('浅色').last);
      await tester.pumpAndSettle();
      expect(brightness(), Brightness.light);
      expect(
        jsonDecode(preferences.getString('settings')!)['themeMode'],
        'light',
      );
      dispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      dispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(brightness(), Brightness.light);
      await tester.tap(appearance);
      await tester.pumpAndSettle();
      await tester.tap(find.text('深色').last);
      await tester.pumpAndSettle();
      dispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expect(brightness(), Brightness.dark);
      final restored = AppState(preferences);
      await restored.load();
      expect(restored.text('themeMode'), 'dark');
      restored.dispose();
      dispatcher.platformBrightnessTestValue = Brightness.dark;
      await app.resetSettings();
      await tester.pumpAndSettle();
      expect(brightness(), Brightness.dark);
      expect(app.text('themeMode'), 'system');
      dispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expect(brightness(), Brightness.light);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  registerNightModeLayoutTests();
}

void registerNightModeLayoutTests({Future<void> Function(String)? capture}) {
  for (final (width, scale, contrast) in [
    (390.0, 1.0, false),
    (390.0, 1.5, true),
    (900.0, 1.0, false),
  ]) {
    testWidgets(
      'night glass and settings at $width scale $scale contrast $contrast',
      (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        SharedPreferences.setMockInitialValues({});
        final app = FixtureApp(
          await SharedPreferences.getInstance(),
          EpisodeFixtureApi(),
        );
        app.settings['themeMode'] = 'dark';
        app.settings['language'] = 'zh-Hans';
        addTearDown(app.dispose);
        await tester.pumpWidget(JellumeApp(app: app));
        await tester.pumpAndSettle();
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        // Use real home media rows with synthetic data.
        Future<void> screenshot(String name) async {
          expect(tester.takeException(), isNull);
          if (capture != null) {
            await tester.runAsync(() async {
              await Future<void>.delayed(const Duration(seconds: 1));
              await capture('night-$name-${width.toInt()}-$scale');
            });
          }
        }

        await screenshot('home');
        unawaited(
          navigator.push(
            MaterialPageRoute<void>(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(scale),
                  highContrast: contrast,
                ),
                child: const SettingsDetail(group: 'general'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final context = tester.element(find.text('外观'));
        expect(Theme.of(context).brightness, Brightness.dark);
        final decoration = glassDecoration(context);
        if (contrast) {
          expect(decoration.gradient, isNull);
          expect(decoration.color!.computeLuminance(), lessThan(.05));
          expect(
            find.descendant(
              of: find.byType(SettingsDetail),
              matching: find.byType(BackdropFilter),
            ),
            findsNothing,
          );
        } else {
          // Even over an all-white image/video, both ends stay readable.
          for (final tint in decoration.gradient!.colors) {
            final background = Color.alphaBlend(tint, Colors.white);
            final ratio =
                (secondaryText(context).computeLuminance() + .05) /
                (background.computeLuminance() + .05);
            expect(ratio, greaterThan(4.5));
          }
        }
        await screenshot('settings');
        // A modal must inherit the dark theme as well.
        unawaited(
          sheet(
            context,
            const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SheetHeader('夜间弹层'),
                TextField(decoration: InputDecoration(labelText: '合成输入')),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          Theme.of(tester.element(find.text('夜间弹层'))).brightness,
          Brightness.dark,
        );
        await screenshot('sheet');
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
