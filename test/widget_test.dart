import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/main.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/settings_material.dart';
import 'package:jellume/ui/tab_bar_glass.dart';

void main() {
  testWidgets('settings groups and footer fit above the floating tabs', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(369, 822);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 26, bottom: 24);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance())
      ..settings['language'] = 'zh-Hans';
    addTearDown(app.dispose);
    await tester.pumpWidget(JellumeApp(app: app));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<SettingsGroup>(find.byType(SettingsGroup))
          .map((group) => group.children.length),
      [2, 3, 4],
    );
    expect(
      tester.getBottomLeft(find.text('Jellume')).dy,
      lessThan(tester.getTopLeft(find.byType(TabBarGlass)).dy),
    );
  });

  testWidgets('home and search empty states open the add server form', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance())
      ..settings['language'] = 'zh-Hans';
    addTearDown(app.dispose);
    await tester.pumpWidget(JellumeApp(app: app));
    await tester.pumpAndSettle();
    for (final tab in ['首页', '搜索']) {
      await tester.tap(find.text(tab).last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '添加服务器'));
      await tester.pumpAndSettle();
      expect(find.text('连接服务器'), findsOneWidget);
      Navigator.pop(tester.element(find.text('连接服务器')));
      await tester.pumpAndSettle();
    }
  });

  testWidgets(
    'narrow mobile shell and server form remain usable with keyboard',
    (tester) async {
      tester.binding.platformDispatcher.localesTestValue = const [
        Locale('zh', 'CN'),
      ];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final app = AppState(await SharedPreferences.getInstance());
      await tester.pumpWidget(JellumeApp(app: app));
      await tester.pumpAndSettle();
      expect(find.text('连接你的媒体世界'), findsOneWidget);
      await tester.tap(find.text('添加服务器').last);
      await tester.pumpAndSettle();
      expect(find.text('连接服务器'), findsOneWidget);
      await tester.enterText(
        find.byType(TextFormField).at(1),
        'https://example.invalid/proxy',
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 340);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('连接服务器'));
      expect(tester.takeException(), isNull);
      tester.view.resetViewInsets();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
