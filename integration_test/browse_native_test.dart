import 'dart:convert';
import 'dart:io' show Platform;

import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/search_history.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tab_bar_glass.dart';

import '../test/browse_header_test.dart' as header_regression;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  header_regression.main();
  const protocol = String.fromEnvironment(
    'TEST_PROTOCOL',
    defaultValue: 'jellyfin',
  );
  testWidgets(
    'native browsing: $protocol lifecycle, fallback, facets and favorites',
    (tester) async {
      MediaKit.ensureInitialized();
      await Glass.initialize();
      final prefs = await SharedPreferences.getInstance();
      final app = AppState(prefs);
      await app.load();
      final originalServers = [...app.servers],
          originalSettings = {...app.settings};
      final originalActive = app.activeId;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await app.saveServers(originalServers);
        await prefs.setString('settings', jsonEncode(originalSettings));
        if (originalActive == null) {
          await prefs.remove('activeServer');
        } else {
          await prefs.setString('activeServer', originalActive);
        }
      });
      final base = Uri.parse('http://127.0.0.1:5277');
      Future<void> control(Map<String, int> value) =>
          http.post(base.resolve('/fixture/control'), body: jsonEncode(value));
      Future<List<dynamic>> events() async =>
          jsonDecode((await http.get(base.resolve('/fixture/events'))).body)
              as List;
      Future<void> frames([int count = 6]) async {
        for (var i = 0; i < count; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
      }

      Future<void> waitFor(Finder finder) async {
        for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
          await frames(1);
        }
        expect(finder, findsWidgets);
      }

      Future<void> waitEvent(bool Function(dynamic) predicate) async {
        for (var i = 0; i < 60; i++) {
          if ((await events()).any(predicate)) return;
          await frames(1);
        }
        fail('Expected native HTTP event missing');
      }

      await http.get(base.resolve('/fixture/reset'));
      app.servers = [];
      app.activeId = null;
      app.settings = {...AppState.defaults, 'language': 'zh-Hans'};
      final server = await app.connect(
        name: '本地合成影院',
        address: '$base/proxy',
        protocol: protocol,
        username: 'fixture',
        password: 'fixture',
        scope: RequestScope(),
      );
      await app.select(server);
      expect(server.protocol, protocol);
      expect(
        server.address.endsWith(protocol == 'emby' ? '/proxy/emby' : '/proxy'),
        true,
      );
      final login = (await events()).firstWhere(
        (e) => e['path'] == '/Users/AuthenticateByName',
      );
      expect(login['auth'], true);
      expect(login['standardAuth'], protocol != 'emby');
      await tester.pumpWidget(JellumeApp(app: app));
      await waitFor(find.byType(HeroCarousel));
      await frames(10);
      final width = MediaQuery.sizeOf(tester.element(find.byType(MobileShell)))
          .width;
      final tablet = width >= 700;
      final device = Platform.isAndroid
          ? (tablet ? 'android-tablet' : 'android-phone')
          : (tablet ? 'ipad' : 'iphone');
      final suffix = '$device-$protocol';
      if (Platform.isAndroid) {
        await binding.convertFlutterSurfaceToImage();
        await tester.pump();
      }

      Future<void> capture(String name) async {
        await frames();
        final bytes = await binding.takeScreenshot('$name-$suffix');
        await http.post(
          base.resolve('/fixture/screenshot/$name-$suffix'),
          body: bytes,
        );
        expect(tester.takeException(), isNull);
      }

      await capture('13-home');
      final oldImage = tester
          .widget<Ambient>(
            find
                .descendant(
                  of: find.byType(HomePage),
                  matching: find.byType(Ambient),
                )
                .first,
          )
          .image;
      final carousel = find.descendant(
        of: find.byType(HeroCarousel),
        matching: find.byType(PageView),
      );
      await tester.drag(
        carousel,
        Offset(-tester.getSize(carousel).width * .8, 0),
      );
      await frames();
      final nextImage = tester
          .widget<Ambient>(
            find
                .descendant(
                  of: find.byType(HomePage),
                  matching: find.byType(Ambient),
                )
                .first,
          )
          .image;
      expect(nextImage, isNot(oldImage));
      await control({'delayViews': 6000});
      final initialViews = (await events())
          .where(
            (e) =>
                e['kind'] == 'api' && e['path'] == '/Users/fixture-user/Views',
          )
          .length;
      await tester.drag(
        find.descendant(
          of: find.byType(HomePage),
          matching: find.byType(CustomScrollView),
        ),
        const Offset(0, 350),
      );
      await frames(2);
      expect(find.byType(HeroCarousel), findsOneWidget);
      expect(find.text('继续观看'), findsOneWidget);
      expect(
        (await events())
            .where(
              (e) =>
                  e['kind'] == 'api' &&
                  e['path'] == '/Users/fixture-user/Views',
            )
            .length,
        initialViews + 1,
      );
      Future<void> tapTab(String label) async {
        final bar = find.byType(TabBarGlass);
        if (bar.evaluate().isEmpty) {
          final vertical = find.byType(liquid.GlassTabBar);
          final rail = find.byType(NavigationRail);
          final Finder candidates;
          if (vertical.evaluate().isNotEmpty) {
            // The Duo's vertical strip exposes icons and semantic labels.
            candidates = find.descendant(
              of: vertical,
              matching: find.bySemanticsLabel(label),
            );
          } else if (rail.evaluate().isNotEmpty) {
            candidates = find.descendant(of: rail, matching: find.text(label));
          } else {
            candidates = find.byTooltip(label);
          }
          final destination = candidates.hitTestable();
          expect(destination, findsOneWidget);
          await tester.tap(destination);
          return;
        }
        // The lens paints a second label. The bar handles taps by slot.
        final index = switch (label) {
          '首页' => 0,
          '搜索' => 2,
          '设置' => 4,
          _ => throw ArgumentError.value(label),
        };
        final count = tester.widget<TabBarGlass>(bar).count;
        final center = Alignment((2 * index + 1) / count - 1, 0);
        expect(bar.hitTestable(at: center), findsOneWidget);
        await tester.tapAt(center.withinRect(tester.getRect(bar)));
      }

      await tapTab('搜索');
      await frames(2);
      await waitEvent(
        (e) =>
            e['kind'] == 'cancelled' &&
            e['path'] == '/Users/fixture-user/Views',
      );
      await control({'delayViews': 0});
      await tapTab('首页');
      await frames(10);
      expect(
        (await events())
            .where(
              (e) =>
                  e['kind'] == 'api' &&
                  e['path'] == '/Users/fixture-user/Views',
            )
            .length,
        initialViews + 2,
      );
      await tester.ensureVisible(
        find.byType(LibraryTile, skipOffstage: false).first,
      );
      await frames();
      await tester.drag(find.byType(LibraryTile).first, const Offset(-600, 0));
      await frames();
      final fallback = find.widgetWithText(LibraryTile, '无封面媒体库');
      await waitFor(fallback);
      await tester.ensureVisible(fallback);
      await capture('14-library-fallback');
      await tester.tap(fallback.hitTestable());
      await waitFor(find.byType(BrowsePage));
      await frames(10);
      await tester.tap(find.byTooltip('视图'));
      await frames(10);
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, '类型与风格'),
      );
      await waitFor(find.text('科幻'));
      await capture('15-genres');
      await tester.tap(find.widgetWithText(PressableCard, '科幻'));
      await frames(10);
      await waitFor(find.byType(MediaCard));
      await tester.longPress(find.byType(MediaCard).first);
      await frames();
      await tester.tap(find.widgetWithText(ListTile, '收藏'));
      await frames(10);
      await tester.tap(find.byTooltip('视图'));
      await frames(10);
      await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, '收藏'));
      await frames(10);
      expect(find.byType(MediaCard), findsOneWidget);
      await capture('16-favorites-filter');
      await tester.longPress(find.byType(MediaCard).first);
      await frames();
      await capture('19-favorite-actions');
      await waitFor(find.widgetWithText(ListTile, '取消收藏'));
      await tester.tap(find.widgetWithText(ListTile, '取消收藏'));
      await frames(10);
      expect(find.byType(MediaCard), findsNothing);
      await tester.tap(find.byTooltip('视图'));
      await frames(10);
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, '全部媒体'),
      );
      await frames(10);
      final filter = find.widgetWithText(ActionChip, '筛选').hitTestable();
      await tester.tap(filter);
      await frames(10);
      final year = find.descendant(
        of: find.byType(FilterSheet),
        matching: find.widgetWithText(FilterChip, '2025'),
      );
      await waitFor(year);
      await tester.ensureVisible(year);
      await tester.pump();
      await tester.tap(year.hitTestable());
      await tester.pump();
      expect(tester.widget<FilterChip>(year).selected, isTrue);
      await tester.tap(find.widgetWithText(FilledButton, '应用筛选'));
      await frames(10);
      await capture('17-combined-filters');
      final latestQuery = (await events()).lastWhere(
        (e) => e['kind'] == 'api' && e['path'] == '/Users/fixture-user/Items',
      );
      expect(latestQuery['params']['Genres'], '科幻');
      expect(latestQuery['params']['Years'], '2025');
      await tester.tap(find.byType(GlassBackButton).hitTestable());
      await frames();
      await tapTab('搜索');
      await frames();
      await control({'delayItems': 6000});
      await tester.enterText(find.byType(TextField), '远方');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await frames(3);
      await tapTab('设置');
      await frames(3);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.byType(SearchHistoryPage), findsNothing);
      await waitEvent(
        (e) => e['kind'] == 'cancelled' && e['params']?['SearchTerm'] == '远方',
      );
      await control({'delayItems': 0});
      await tapTab('搜索');
      await frames(10);
      expect(find.byType(SettingsPage), findsNothing);
      expect(find.byType(SearchHistoryPage), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        '远方',
      );
      await waitFor(find.byType(MediaCard));
      await capture('18-search-resumed');
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
