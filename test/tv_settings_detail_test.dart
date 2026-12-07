import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

bool hasFocus(Finder widget) => find
    .ancestor(
      of: find.byElementPredicate(
        (e) => e == FocusManager.instance.primaryFocus?.context,
      ),
      matching: widget,
    )
    .evaluate()
    .isNotEmpty;

void main() {
  for (final appleTv in [false, true]) {
    final platform = appleTv ? 'Apple TV' : 'Android TV';
    testWidgets(
      '$platform settings detail opens on the first control and restores focus on return',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = appleTv
            ? const Size(1920, 1080)
            : const Size(960, 540);
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});
        final app = FixtureApp(
          await SharedPreferences.getInstance(),
          FixtureApi(),
        );
        addTearDown(app.dispose);
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: TvMode(
              enabled: true,
              appleTv: appleTv,
              lightweightRendering: !appleTv,
              child: MaterialApp(
                scrollBehavior: const TvScrollBehavior(),
                builder: (_, child) => MediaQuery.withClampedTextScaling(
                  minScaleFactor: appleTv ? 1.42 : 1.12,
                  child: child!,
                ),
                home: Scaffold(
                  body: Builder(
                    builder: (context) => FilledButton(
                      autofocus: true,
                      child: const Text('设置'),
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => const SettingsDetail(group: 'audio'),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await press(tester, LogicalKeyboardKey.select);

        final title = find.text('音频');
        final first = find.ancestor(
          of: find.text('记住选择的音轨'),
          matching: find.byType(SettingsDetail),
        );
        final toggle = find
            .byWidgetPredicate(
              (widget) =>
                  widget is SwitchListTile ||
                  widget is ListTile &&
                      widget.title is Text &&
                      (widget.title as Text).data == '记住选择的音轨',
            )
            .first;
        final picker = find.byKey(
          const ValueKey('setting/preferredAudioLanguage'),
        );
        expect(first, findsOneWidget);
        expect(
          tester.getRect(title).right,
          lessThan(tester.getRect(picker).left),
        );
        expect(tester.getSize(picker).width, lessThan(700));
        expect(hasFocus(toggle), isTrue);
        final previous = app.flag('rememberAudioTrack');
        await press(tester, LogicalKeyboardKey.select);
        expect(app.flag('rememberAudioTrack'), !previous);
        await press(tester, LogicalKeyboardKey.arrowDown);
        expect(hasFocus(picker), isTrue);
        await press(tester, LogicalKeyboardKey.select);
        expect(find.text('日语'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(hasFocus(picker), isTrue);
        await press(tester, LogicalKeyboardKey.arrowUp);
        expect(hasFocus(toggle), isTrue);
        await press(tester, LogicalKeyboardKey.arrowLeft);
        expect(hasFocus(find.byType(GlassBackButton)), isTrue);
        await press(tester, LogicalKeyboardKey.arrowRight);
        expect(hasFocus(toggle), isTrue);
        await press(tester, LogicalKeyboardKey.arrowLeft);
        await press(tester, LogicalKeyboardKey.select);
        expect(find.byType(SettingsDetail), findsNothing);
        expect(hasFocus(find.byType(FilledButton)), isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
