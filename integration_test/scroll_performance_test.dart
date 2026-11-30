import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/detail.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  testWidgets('synthetic home and library scrolling frame timings', (
    tester,
  ) async {
    const base = String.fromEnvironment(
      'TEST_SERVER_URL',
      defaultValue: 'http://127.0.0.1:5277',
    );
    await Glass.initialize();
    // Use only in-memory synthetic connections; do not load or overwrite the
    // device's saved servers, device identity or preferences.
    final app = AppState(await SharedPreferences.getInstance());
    final server = Server(
      id: 'rendering-fixture',
      name: '合成性能测试',
      address: '$base/proxy',
      protocol: 'jellyfin',
      userId: 'fixture-user',
      userName: 'fixture',
      token: 'synthetic-token',
      deviceId: 'rendering-fixture',
    );
    app.servers = [server];
    app.activeId = server.id;
    app.settings['language'] = 'zh-Hans';
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    });
    await tester.pumpWidget(JellumeApp(app: app));
    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(finder, findsWidgets);
    }

    await waitFor(find.byType(HeroCarousel));
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    binding.reportData ??= {};
    binding.reportData!['environment'] = {
      'refresh_rate_hz': tester.view.display.refreshRate,
      'device_pixel_ratio': tester.view.devicePixelRatio,
      'physical_width': tester.view.physicalSize.width,
      'physical_height': tester.view.physicalSize.height,
    };
    final home = find.descendant(
      of: find.byType(HomePage),
      matching: find.byType(CustomScrollView),
    );
    if (const bool.fromEnvironment('FLING_BENCHMARK')) {
      Future<void> measureFlings(String name, Finder view) async {
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(of: view, matching: find.byType(Scrollable))
                  .first,
            )
            .position;
        var gesture = 0;
        Future<void> roundTrip({bool sampleSurface = false}) async {
          for (final direction in [-1.0, 1.0]) {
            final before = position.pixels;
            final marker = '$name/${gesture++}';
            if (sampleSurface) debugPrint('BROWSE_BENCH_BEGIN $marker');
            await tester.fling(view, Offset(0, 320 * direction), 3200);
            await tester.pumpAndSettle(const Duration(milliseconds: 8));
            if (sampleSurface) debugPrint('BROWSE_BENCH_END $marker');
            expect((position.pixels - before).abs(), greaterThan(20));
          }
        }

        await roundTrip();
        await binding.watchPerformance(() async {
          for (var i = 0; i < 4; i++) {
            await roundTrip(sampleSurface: true);
          }
        }, reportKey: name);
      }

      await measureFlings('home_fling', home);
      await tester.ensureVisible(find.byType(LibraryTile, skipOffstage: false).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(LibraryTile).first);
      await waitFor(find.byType(BrowsePage));
      final grid = find.descendant(
        of: find.byType(BrowsePage),
        matching: find.byType(CustomScrollView),
      );
      await waitFor(
        find.descendant(of: grid, matching: find.byType(MediaCard)),
      );
      await measureFlings('library_fling', grid);
      await tester.tap(
        find
            .descendant(of: grid, matching: find.byType(MediaCard))
            .hitTestable()
            .first,
      );
      await waitFor(find.byType(DetailPage));
      await tester.pumpAndSettle();
      final details = find.descendant(
        of: find.byType(DetailPage),
        matching: find.bySubtype<CustomScrollView>(),
      );
      await measureFlings('detail_fling', details);
      return;
    }
    Future<void> scroll(Finder finder) async {
      for (final distance in [-500.0, -500.0, 500.0, 500.0]) {
        await tester.timedDrag(
          finder,
          Offset(0, distance),
          const Duration(milliseconds: 450),
          frequency: tester.view.display.refreshRate,
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 16));
      }
    }

    // Warm decoding and shader/pipeline creation before the measured gestures.
    await scroll(home);
    await binding.watchPerformance(() async {
      for (var i = 0; i < 3; i++) {
        await scroll(home);
      }
    }, reportKey: 'home_scroll');
    if (const bool.fromEnvironment('PERF_GLASS_DIAGNOSTICS')) {
      final shadersReady = Glass.shadersReady;
      Glass.shadersReady = false;
      app.updateUserData(server, MediaItem({'Id': 'diagnostic'}), {});
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
      await scroll(home);
      await binding.watchPerformance(() async {
        for (var i = 0; i < 3; i++) {
          await scroll(home);
        }
      }, reportKey: 'home_without_refraction');
      Glass.shadersReady = shadersReady;
      app.updateUserData(server, MediaItem({'Id': 'diagnostic'}), {});
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
    }
    if (const bool.fromEnvironment('TRACE_SCROLL')) {
      await binding.traceAction(() => scroll(home), reportKey: 'home_timeline');
    }
    await tester.ensureVisible(find.byType(LibraryTile, skipOffstage: false).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(LibraryTile).first);
    await waitFor(find.byType(BrowsePage));
    await waitFor(find.byType(MediaCard));
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    final grid = find.descendant(
      of: find.byType(BrowsePage),
      matching: find.byType(CustomScrollView),
    );
    await scroll(grid);
    await binding.watchPerformance(() async {
      for (var i = 0; i < 3; i++) {
        await scroll(grid);
      }
    }, reportKey: 'library_scroll');
    // Capture only after measurements: Android's screenshot surface conversion
    // changes rendering and must not contaminate the timing samples.
    if (const bool.fromEnvironment('CAPTURE_RENDERING')) {
      const prefix = String.fromEnvironment(
        'CAPTURE_PREFIX',
        defaultValue: 'rendering',
      );
      if (defaultTargetPlatform == TargetPlatform.android) {
        await binding.convertFlutterSurfaceToImage();
        await tester.pump();
      }
      await binding.takeScreenshot('$prefix-library');
      await tester.tap(find.byType(BackButton).last);
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
      await tester.timedDrag(
        home,
        const Offset(0, -650),
        const Duration(milliseconds: 600),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
      await binding.takeScreenshot('$prefix-home-rows');
    }
    expect(tester.takeException(), isNull);
  });
}
