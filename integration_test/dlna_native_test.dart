import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/transport_controls.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dlna_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('landscape DLNA discovery, retry, playback handoff and stop', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    await Glass.initialize();
    final tv = await FixtureRenderer.start();
    addTearDown(tv.close);
    final app = AppState(await SharedPreferences.getInstance());
    const server = Server(
      id: 'dlna-fixture',
      name: 'Fixture',
      address: 'http://127.0.0.1:5277/proxy',
      protocol: 'jellyfin',
      userId: 'fixture-user',
      userName: 'fixture',
      token: 'synthetic-token',
      deviceId: 'dlna-test',
    );
    app.servers = [server];
    app.activeId = server.id;
    app.settings = {
      ...AppState.defaults,
      'autoHideControlsSeconds': 0,
      'autoFullscreenOnPlay': false,
    };
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    });
    final item = await app.api(server).item('episode-0', RequestScope());
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          theme: createAppTheme(const Color(0xff007aff), Brightness.light),
          home: PlayerPage(
            server: server,
            item: item,
            discoverRenderers: tv.discover,
          ),
        ),
      ),
    );
    final dynamic page = tester.state(find.byType(PlayerPage));
    final session = page.session as PlaybackSession;
    Future<void> wait(bool Function() ready) async {
      for (int i = 0; i < 200 && !ready(); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(ready(), true);
    }

    var converted = false;
    Future<void> capture(String name) async {
      if (defaultTargetPlatform == TargetPlatform.android && !converted) {
        await binding.convertFlutterSurfaceToImage();
        converted = true;
      }
      await tester.pump();
      const prefix = String.fromEnvironment(
        'CAPTURE_PREFIX',
        defaultValue: 'dlna',
      );
      await binding.takeScreenshot('$prefix-$name');
    }

    Finder button(String label) =>
        find.byWidgetPredicate((w) => w is IconButton && w.tooltip == label);
    bool visible(String text) => find.text(text).evaluate().isNotEmpty;
    await wait(
      () => session.ready && session.player.state.position.inSeconds > 0,
    );
    expect(button('DLNA 投屏'), findsNothing);
    await tester.tap(button('横竖屏切换'));
    await wait(() => button('DLNA 投屏').evaluate().isNotEmpty);
    final buttons = find.descendant(
      of: find.byType(PlaybackTransportControls),
      matching: find.byType(IconButton),
    );
    expect(
      tester
          .widgetList<IconButton>(buttons)
          .map((w) => w.tooltip)
          .toList()
          .reversed
          .take(3),
      ['横竖屏切换', 'DLNA 投屏', '更多播放设置'],
    );
    await capture('toolbar');

    tv.advertise = false;
    await tester.tap(button('DLNA 投屏'));
    await wait(() => visible('未找到电视。请连接同一 Wi-Fi，并在电视上开启 DLNA。'));
    tv.advertise = true;
    tv.rejectPlay = true;
    await tester.tap(find.text('重新搜索'));
    await wait(() => visible('Fixture TV'));
    expect(find.text('Fixture TV'), findsOneWidget);
    await tester.tap(find.text('Fixture TV'));
    await wait(() => visible('返回播放器'));
    expect(session.player.state.playing, true);
    await tester.tap(find.text('返回播放器'));
    await tester.pump(const Duration(milliseconds: 450));

    tv.rejectPlay = false;
    await tester.tap(button('DLNA 投屏'));
    await wait(() => visible('Fixture TV') && visible('重新搜索'));
    await capture('devices');
    await tester.tap(find.text('Fixture TV'));
    await wait(() => visible('正在投屏到 Fixture TV') && !visible('Fixture TV'));
    await capture('connected');
    expect(tv.rangeStatus, 206);
    expect(tv.media!.query, isEmpty);
    expect(session.player.state.playing, false);
    await wait(() => tv.commands.contains('Seek'));
    await tester.tap(find.text('结束投屏'));
    await wait(() => tv.commands.last == 'Stop');
    expect(button('DLNA 投屏'), findsOneWidget);
    await session.stop();
  });
}
