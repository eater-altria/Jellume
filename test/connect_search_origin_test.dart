import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/ui/connect/input.dart';
import 'package:jellume/ui/connect/navigation.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

import 'support/connect_fixture.dart';

void main() {
  for (final type in [ConnectField.search, ConnectField.files]) {
    testWidgets('one-time ${type.name} resolves only the restored TV field', (
      tester,
    ) async {
      final bus = await connectFixture(host: true);
      final nav = ConnectNavigation(bus);
      final controller = TextEditingController(text: '星际');
      final other = TextEditingController();
      final focus = FocusNode();
      final button = FocusNode();
      addTearDown(() {
        nav.dispose();
        focus.dispose();
        button.dispose();
        controller.dispose();
        other.dispose();
      });
      String? restored;
      await tester.pumpWidget(
        ConnectScope(
          bus: bus,
          child: TvMode(
            enabled: true,
            child: MaterialApp(
              navigatorObservers: [nav],
              home: Builder(
                builder: (context) => Scaffold(
                  body: Column(
                    children: [
                      TvKeyboardTarget(
                        label: 'Search',
                        controller: controller,
                        focusNode: focus,
                        connectField: type,
                        child: const Text('Field'),
                      ),
                      TextButton(
                        focusNode: button,
                        autofocus: true,
                        onPressed: () async {
                          final release = bus.blockRemote();
                          final page = MaterialPageRoute<void>(
                            settings: const RouteSettings(name: '/connect'),
                            builder: (context) => Scaffold(
                              body: TextButton(
                                autofocus: true,
                                onPressed: () => Navigator.pop(context),
                                child: const Text('Approved'),
                              ),
                            ),
                          );
                          await Navigator.of(context).push(page);
                          await page.completed;
                          release();
                          tvRequestFocus(button);
                          tvRequestFocus(focus);
                          await WidgetsBinding.instance.endOfFrame;
                          restored = ConnectInputs.sessionAt(focus, controller);
                        },
                        child: const Text('Scan'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(ConnectInputs.sessionAt(focus, controller), isNull);
      await tester.tap(find.text('Scan'));
      await tester.pumpAndSettle();
      expect(ConnectInputs.sessionAt(focus, controller), isNull);
      await tester.tap(find.text('Approved'));
      await tester.pumpAndSettle();
      expect(restored, isNotNull);
      expect(restored, object(bus.state['input'])['inputSessionId']);
      expect(ConnectInputs.sessionAt(focus, other), isNull);
      controller.text = 'https://example.invalid';
      expect(ConnectInputs.sessionAt(focus, controller), isNull);
      expect(bus.state['input'], isNull);
      controller.text = 'x' * 513;
      expect(ConnectInputs.sessionAt(focus, controller), isNull);
      controller.value = const TextEditingValue(
        text: 'xing',
        composing: TextRange(start: 0, end: 4),
      );
      expect(ConnectInputs.sessionAt(focus, controller), isNull);
      controller.text = '星';
      expect(ConnectInputs.sessionAt(focus, controller), isNotNull);
      expect(ConnectInputs.sessionAt(focus, controller), isNot(restored));
      button.requestFocus();
      await tester.pumpAndSettle();
      expect(ConnectInputs.sessionAt(focus, controller), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
