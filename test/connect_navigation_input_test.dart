import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/ui/connect/input.dart';
import 'package:jellume/ui/connect/scope.dart';
import 'package:material_ui/material_ui.dart';

class _Bus implements ConnectBus {
  @override
  bool blocked = false;
  Json? input;
  late ConnectHandler handle;
  late void Function(String) disconnect;

  @override
  VoidCallback bind(
    String namespace,
    ConnectHandler handler, {
    void Function(String)? disconnected,
  }) {
    expect(namespace, 'input');
    handle = handler;
    disconnect = disconnected!;
    return () {};
  }

  @override
  void publish(String section, Json? value) {
    expect(section, 'input');
    input = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  Json get session => {
    'inputSessionId': input!['inputSessionId'],
    'revision': input!['revision'],
  };

  Future<Json> send(String action, Json data, {String device = 'one'}) async =>
      handle(
        ConnectCommand(
          device,
          'input.$action',
          data,
          RequestScope(),
          connectPermissions,
        ),
      );
}

Matcher fails(String code) =>
    throwsA(isA<ConnectFailure>().having((e) => e.code, 'code', code));

void main() {
  testWidgets('Input draft, local IME, two controllers and stale edits', (
    tester,
  ) async {
    final bus = _Bus();
    final controller = TextEditingController(text: '初始');
    final bridge = ConnectInputs(bus, (_) => true);
    final focus = FocusNode();
    final sent = <TextEditingValue>[];
    addTearDown(() {
      bridge.dispose();
      focus.dispose();
      controller.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConnectInputTarget(
            label: 'Search',
            type: ConnectField.files,
            controller: controller,
            submit: sent.add,
            child: TextButton(
              focusNode: focus,
              autofocus: true,
              onPressed: () {},
              child: const Text('Search'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    bridge.refresh();
    expect(bus.input!['currentText'], '初始');
    expect(bus.input!['fieldType'], 'files');
    Json edit(int pos) => {
      ...bus.session,
      'text': '一🎬二',
      'selection': {'base': pos, 'extent': 1},
    };
    await expectLater(bus.send('edit', edit(2)), fails('invalid'));
    await expectLater(
      bus.send('edit', {...edit(1), 'composing': true}),
      fails('invalid'),
    );
    final old = edit(3);
    await bus.send('edit', old);
    await tester.pump();
    expect(find.text('一🎬二'), findsOneWidget);
    expect(controller.text, '初始');
    expect(sent, isEmpty);
    await expectLater(bus.send('submit', old), fails('stale'));
    await expectLater(
      bus.send('edit', edit(3), device: 'two'),
      fails('inputBusy'),
    );
    bus.disconnect('one');
    expect(bus.input!['currentText'], '初始');
    await expectLater(bus.send('edit', old), fails('stale'));
    await bus.send('edit', edit(3), device: 'two');
    controller.value = const TextEditingValue(
      text: 'pin',
      composing: TextRange(start: 0, end: 3),
    );
    expect(bus.input, isNull);
    await expectLater(bus.send('submit', old), fails('noInput'));
    controller.text = '拼';
    expect(bus.input!['currentText'], '拼');
    await bus.send('cancel', bus.session);
    expect(bus.input, isNull);
    await bus.send('request', {});
    await bus.send('submit', edit(3));
    expect(
      sent.single.selection,
      const TextSelection(baseOffset: 3, extentOffset: 1),
    );
    expect(sent.single.text, '一🎬二');
    expect(bus.input, isNull);
    controller.text = 'https://example.invalid/sensitive';
    await expectLater(bus.send('request', {}), fails('noInput'));
    expect(bus.input, isNull);
    controller.text = 'safe';
    focus.unfocus();
    await tester.pump();
    bridge.refresh();
    expect(bus.input, isNull);
  });
}
