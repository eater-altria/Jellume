import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/servers.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

void main() {
  testWidgets('Server accounts, actions and add are reachable by remote', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    final second = Server.fromJson({
      ...fixtureServer.toJson(),
      'id': 'second',
      'name': 'Living room',
      'protocol': 'emby',
    });
    app.servers = [fixtureServer, second];
    addTearDown(app.dispose);
    final opened = <String>[];
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: TvMode(
          enabled: true,
          child: MaterialApp(
            theme: tvTheme(ThemeData()),
            scrollBehavior: const TvScrollBehavior(),
            home: Scaffold(
              body: ServersPage(open: (server) => opened.add(server.id)),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key, platform: 'android');
      await tester.pumpAndSettle();
    }

    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    final firstTile = find.widgetWithText(ListTile, fixtureServer.name);
    final secondTile = find.widgetWithText(ListTile, second.name);
    final add = find.widgetWithText(OutlinedButton, '添加服务器');
    expect(
      tester.getRect(find.text('服务器')).right,
      lessThan(tester.getRect(firstTile).left),
    );
    expect(
      tester.getRect(secondTile).bottom,
      lessThan(tester.getRect(add).top),
    );

    await press(LogicalKeyboardKey.select);
    expect(opened, [fixtureServer.id]);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.select);
    expect(opened.last, second.id);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select);
    expect(find.text('编辑服务器'), findsOneWidget);
    await press(LogicalKeyboardKey.select);
    expect(
      tester.widget<ServerForm>(find.byType(ServerForm)).existing?.id,
      second.id,
    );
    await back();
    await press(LogicalKeyboardKey.select);
    expect(find.text('删除连接'), findsOneWidget);

    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.select);
    expect(app.servers.map((server) => server.id), [
      second.id,
      fixtureServer.id,
    ]);
    await press(LogicalKeyboardKey.select);
    expect(find.text('Move down'), findsOneWidget);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.select);
    expect(find.text('删除服务器连接？'), findsOneWidget);
    await back();
    expect(app.servers, hasLength(2));
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.select);
    expect(find.byType(ServerForm), findsOneWidget);
    expect(tester.widget<ServerForm>(find.byType(ServerForm)).existing, isNull);
    await back();
    await press(LogicalKeyboardKey.select);
    expect(find.byType(ServerForm), findsOneWidget);
  });
}
