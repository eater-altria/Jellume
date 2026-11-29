import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/library_poster_export_page.dart';
import 'package:jellume/ui/servers.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/subscription_page.dart';
import 'package:jellume/ui/sync_page.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
import 'package:shared_preferences/shared_preferences.dart';

import '../test/subscription_test.dart' show controller, snapshot;
import '../test/support/fixture_api.dart';
import '../test/support/subscription_fixture.dart';

class _GlassFixtureApi extends FixtureApi {
  @override
  Future<MediaItem> item(String id, RequestScope scope) async => media(id);

  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('glass routes, tabs, modal forms and settings controls', (
    tester,
  ) async {
    await Glass.initialize();
    expect(Glass.shadersReady, isTrue);
    SharedPreferences.setMockInitialValues({});
    final app = FixtureApp(
      await SharedPreferences.getInstance(),
      _GlassFixtureApi(),
    );
    app.settings['themeMode'] = 'dark';
    addTearDown(app.dispose);
    await tester.pumpWidget(JellumeApp(app: app));
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));

    Future<void> capture(String name) async {
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await binding.takeScreenshot('liquid-$name');
    }

    Future<void> route(Widget page, String name) async {
      unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => page)));
      await capture(name);
      navigator.pop();
      await tester.pumpAndSettle();
    }

    final tabBar = find.byType(liquid.GlassTabBar);
    expect(tester.widget<liquid.GlassTabBar>(tabBar).selectedIndex, 0);
    final bar = tester.getRect(tabBar);
    final gesture = await tester.startGesture(
      Offset(bar.left + bar.width * .1, bar.center.dy),
    );
    await tester.pump(const Duration(milliseconds: 150));
    await gesture.moveTo(Offset(bar.center.dx, bar.center.dy));
    await capture('navigation-drag-dark');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.widget<liquid.GlassTabBar>(tabBar).selectedIndex, 2);
    await app.setSetting('themeMode', 'light');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Alpha');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(MediaCard, 'Alpha'), findsOneWidget);
    await capture('search');
    await tester.tap(find.widgetWithText(MediaCard, 'Alpha'));
    await capture('detail-back');
    expect(find.byType(DetailPage), findsOneWidget);
    await tester.tap(find.byType(GlassBackButton));
    await tester.pumpAndSettle();
    expect(find.byType(DetailPage), findsNothing);
    expect(tester.widget<liquid.GlassTabBar>(tabBar).selectedIndex, 2);
    await tester.tap(find.text('记录').last);
    await capture('history');
    await tester.tap(find.text('服务器').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('添加服务器'));
    await capture('server-form');
    expect(find.byType(ServerForm), findsOneWidget);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.byType(ServerForm), findsNothing);
    await tester.tap(find.byTooltip('服务器操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除连接'));
    await capture('confirm');
    expect(find.byType(GlassConfirmation), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(app.servers.single.id, fixtureServer.id);
    await tester.tap(find.text('设置').last);
    await capture('settings');
    await tester.tap(find.text('字幕').first);
    await tester.pumpAndSettle();
    final toggle = find.byType(liquid.GlassSwitch).first;
    final initial = app.flag('rememberSubtitle');
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(app.flag('rememberSubtitle'), !initial);
    await capture('settings-subtitles');
    await tester.tap(find.byType(GlassBackButton));
    await tester.pumpAndSettle();
    expect(find.byType(liquid.GlassSwitch), findsNothing);

    await route(const SyncPage(), 'sync');
    await route(
      LibraryPosterExportPage(server: fixtureServer, library: library),
      'export',
    );
    await route(const ComingSoonPage(iptv: true), 'iptv');
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(builder: (_) => const ComingSoonPage()),
      ),
    );
    await capture('files');
    await tester.tap(find.text('网络链接'));
    await capture('links');
    navigator.pop();
    await tester.pumpAndSettle();

    final store = controller(FixtureBillingGateway(snapshot()));
    addTearDown(store.dispose);
    await store.start();
    await route(SubscriptionPage(controller: store), 'purchase');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
