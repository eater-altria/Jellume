import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/theme.dart';
import 'package:jellume/ui/components.dart';

class _TrackedAppState extends AppState {
  final listeners = <VoidCallback>{};
  _TrackedAppState(super.preferences);

  @override
  void addListener(VoidCallback listener) {
    listeners.add(listener);
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    listeners.remove(listener);
    super.removeListener(listener);
  }
}

class _SettingsProbe extends StatelessWidget {
  const _SettingsProbe();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Text(
      'rewind: ${AppScope.of(context).value('rewindSeconds').toInt()}',
      key: const ValueKey('settings-probe'),
      style: TextStyle(color: Theme.of(context).colorScheme.primary),
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('interactive colors meet 4.5:1 over plain and selected surfaces', () {
    for (final preset in accentPresets) {
      for (final brightness in Brightness.values) {
        final colors = createAppTheme(Color(preset), brightness).colorScheme;
        expect(colors.surfaceTint, Color(preset));
        for (final background in [
          colors.surface,
          Color.alphaBlend(
            colors.surfaceTint.withValues(alpha: .24),
            colors.surface,
          ),
        ]) {
          final fg = colors.primary.computeLuminance() + .05;
          final bg = background.computeLuminance() + .05;
          expect(
            fg > bg ? fg / bg : bg / fg,
            greaterThanOrEqualTo(4.5),
            reason: '$brightness ${preset.toRadixString(16)}',
          );
        }
      }
    }
  });

  testWidgets(
    'ordinary state updates keep the app and theme while updating consumers',
    (tester) async {
      final app = AppState(await SharedPreferences.getInstance());
      await tester.pumpWidget(JellumeApp(app: app));
      await tester.pumpAndSettle();
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const _SettingsProbe()),
        ),
      );
      await tester.pumpAndSettle();
      final originalApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
      final originalTheme = originalApp.theme;

      await app.setSetting('rewindSeconds', 25);
      await tester.pump();
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)),
        same(originalApp),
      );
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).theme,
        same(originalTheme),
      );
      expect(find.text('rewind: 25'), findsOneWidget);

      const accent = Color(0xffbf5af2);
      await app.setSetting('accentColor', accent.toARGB32());
      await tester.pump();
      final updatedApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(updatedApp.theme, isNot(same(originalTheme)));
      expect(updatedApp.theme!.colorScheme.surfaceTint, accent);
      await tester.pumpAndSettle();
      expect(
        tester.state<NavigatorState>(find.byType(Navigator)),
        same(navigator),
      );
      expect(find.text('rewind: 25'), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('settings-probe')))
            .style!
            .color,
        updatedApp.theme!.colorScheme.primary,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    },
  );

  testWidgets(
    'replacing AppState transfers subscriptions and keeps navigation',
    (tester) async {
      final preferences = await SharedPreferences.getInstance();
      final original = _TrackedAppState(preferences);
      final replacement = _TrackedAppState(preferences)
        ..settings = {
          ...AppState.defaults,
          'rewindSeconds': 40,
          'accentColor': 0xffff9f0a,
        };
      await tester.pumpWidget(JellumeApp(app: original));
      await tester.pumpAndSettle();
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const _SettingsProbe()),
        ),
      );
      await tester.pumpAndSettle();
      final theme = tester.widget<MaterialApp>(find.byType(MaterialApp)).theme;
      expect(original.listeners, isNotEmpty);

      await tester.pumpWidget(JellumeApp(app: replacement));
      await tester.pumpAndSettle();
      expect(original.listeners, isEmpty);
      expect(replacement.listeners, isNotEmpty);
      expect(
        tester.state<NavigatorState>(find.byType(Navigator)),
        same(navigator),
      );
      expect(find.text('rewind: 40'), findsOneWidget);
      final replacementTheme = tester
          .widget<MaterialApp>(find.byType(MaterialApp))
          .theme!;
      expect(replacementTheme, isNot(same(theme)));
      expect(replacementTheme.colorScheme.surfaceTint, const Color(0xffff9f0a));

      await original.setSetting('accentColor', 0xffff453a);
      await tester.pump();
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).theme,
        same(replacementTheme),
      );
      await replacement.setSetting('accentColor', 0xff30d158);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<MaterialApp>(find.byType(MaterialApp))
            .theme!
            .colorScheme
            .surfaceTint,
        const Color(0xff30d158),
      );

      await tester.pumpWidget(const SizedBox.shrink());
      expect(replacement.listeners, isEmpty);
      await replacement.setSetting('accentColor', 0xffff9f0a);
      await tester.pump();
      expect(tester.takeException(), isNull);
      original.dispose();
      replacement.dispose();
    },
  );
}
