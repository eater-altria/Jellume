import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/tab_bar_glass.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final (size, scale) in [
    (const Size(390, 856), 1.0),
    (const Size(350, 570), 1.8),
    (const Size(900, 760), 1.0),
  ]) {
    testWidgets(
      'disconnected cards keep server bounds at ${size.width} / $scale',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        tester.view.padding = const FakeViewPadding(top: 28, bottom: 24);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await checkDisconnectedTabs(tester);
      },
    );
  }
}

Future<void> checkDisconnectedTabs(
  WidgetTester tester, {
  Future<void> Function(String)? capture,
}) async {
  SharedPreferences.setMockInitialValues({});
  final app = AppState(await SharedPreferences.getInstance())
    ..settings['language'] = 'zh-Hans';
  addTearDown(app.dispose);
  await tester.pumpWidget(JellumeApp(app: app));
  await tester.pumpAndSettle();

  Rect? serverBounds, serverButton;
  for (final (tab, title) in [
    ('服务器', '连接你的媒体世界'),
    ('首页', '故事，从连接开始'),
    ('搜索', '还没有连接服务器'),
  ]) {
    final navigation =
        MediaQuery.sizeOf(tester.element(find.byType(MobileShell))).width >= 700
        ? find.byType(NavigationRail)
        : find.byType(TabBarGlass);
    await tester.tapAt(
      tester.getCenter(
        find.descendant(of: navigation, matching: find.text(tab)).first,
      ),
    );
    await tester.pumpAndSettle();
    final background = tester.widget<Ambient>(find.byType(Ambient).first);
    expect(background.contentBackground, isFalse);
    expect(background.settingsBackground, isFalse);
    final card = find.ancestor(
      of: find.text(title),
      matching: find.byType(Glass),
    );
    final rect = tester.getRect(card);
    serverBounds ??= rect;
    expect(rect, serverBounds);
    final button = tester.getRect(
      find.descendant(of: card, matching: find.byType(FilledButton)),
    );
    serverButton ??= button;
    expect(button, serverButton);
    expect(tester.takeException(), isNull);
    if (capture != null) await capture(tab);
  }
  await tester.pumpWidget(const SizedBox.shrink());
}
