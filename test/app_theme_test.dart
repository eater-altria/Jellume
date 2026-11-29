import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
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
      expect(updatedApp.theme!.colorScheme.primary, accent);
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
        accent,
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
      expect(replacementTheme.colorScheme.primary, const Color(0xffff9f0a));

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
            .primary,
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
