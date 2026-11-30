import 'dart:async';
import 'dart:io';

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
  Future<MediaPage> resume(int start, RequestScope scope) async =>
      MediaPage([media('Continue fixture')], 1);

  @override
  Future<MediaItem> item(String id, RequestScope scope) async => id == 'series'
      ? MediaItem({'Id': id, 'Type': 'Series', 'Name': '合成剧集'})
      : media(id);

  @override
  Future<MediaPage> seasons(String id, RequestScope scope) async => MediaPage([
    for (final n in [1, 2])
      MediaItem({'Id': 's$n', 'Name': '第 $n 季', 'Type': 'Season'}),
  ], 2);

  @override
  Future<MediaPage> episodes(
    String id,
    String? season,
    RequestScope scope,
  ) async => MediaPage([media('Episode $season')], 1);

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
    if (Platform.isAndroid) {
      await binding.convertFlutterSurfaceToImage();
      await tester.pumpAndSettle();
    }
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));

    Future<void> capture(String name) async {
      await tester.pumpAndSettle();
      // Allow the platform compositor to present the settled route before
      // reading its surface (the sheet's entrance animation may still be visible).
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      await binding.takeScreenshot('liquid-$name');
    }

    Future<void> route(Widget page, String name) async {
      unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => page)));
      await capture(name);
      navigator.pop();
      await tester.pumpAndSettle();
    }

    final resume = find.text('继续观看');
    expect(resume.hitTestable(), findsOneWidget);
    expect(
      tester.getTopLeft(resume).dy,
      lessThan(tester.getTopLeft(find.text('我的媒体', skipOffstage: false)).dy),
    );
    await capture('home-resume');
    final tabBar = find.byType(liquid.GlassTabBar);
    expect(tester.widget<liquid.GlassTabBar>(tabBar).selectedIndex, 0);
    final bar = tester.getRect(tabBar);
    expect(
      tester.getBottomLeft(find.text('Continue fixture')).dy,
      lessThan(bar.top),
    );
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
    await tester.tap(find.byTooltip('收藏'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('取消收藏'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    expect(app.fixture.calls.where((c) => c.kind == 'favorite').single.params['value'], isTrue);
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
    final view = tester.view;
    expect(
      tester.getBottomLeft(find.text('连接服务器')).dy,
      lessThan(
        (view.physicalSize.height - view.viewPadding.bottom) /
            view.devicePixelRatio,
      ),
    );
    await tester.tap(find.text('Emby'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<GlassOptionButton>(
            find.widgetWithText(GlassOptionButton, 'Emby'),
          )
          .selected,
      isTrue,
    );
    await tester.tap(find.text('连接服务器'));
    await tester.pumpAndSettle();
    expect(find.text('请输入有效的服务器地址'), findsOneWidget);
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

    final series = await app.fixture.item('series', RequestScope());
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(server: fixtureServer, initial: series),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final picker = find.byType(GlassPicker<String>);
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await capture('season-picker');
    await tester.tap(find.text('第 2 季'));
    await tester.pumpAndSettle();
    expect(find.text('Episode s2'), findsWidgets);
    navigator.pop();
    await tester.pumpAndSettle();

    await app.setSetting('themeMode', 'dark');
    await tester.pumpAndSettle();
    for (final key in settingGroups.keys) {
      await route(SettingsDetail(group: key), 'settings-$key-dark');
    }
    await app.setSetting('themeMode', 'light');
    await tester.pumpAndSettle();
    await route(const SyncPage(), 'sync');
    await route(
      LibraryPosterExportPage(server: fixtureServer, library: library),
      'export',
    );
    expect(find.text('IPTV'), findsNothing);
    expect(find.text('文件'), findsNothing);

    final store = controller(FixtureBillingGateway(snapshot()));
    addTearDown(store.dispose);
    await store.start();
    await route(SubscriptionPage(controller: store), 'purchase');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
