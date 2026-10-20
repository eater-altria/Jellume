import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/player/danmaku.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/home.dart';

// Only synthetic media and in-memory connections. On a personal Android
// device use tool/run_android_test.py to verify the APK and disable cleanup.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  testWidgets('startup, navigation, search, playback and dense danmaku', (
    tester,
  ) async {
    const base = String.fromEnvironment(
      'TEST_SERVER_URL',
      defaultValue: 'http://127.0.0.1:5277',
    );
    final startup = Stopwatch()..start();
    MediaKit.ensureInitialized();
    Glass.program = await ui.FragmentProgram.fromAsset(
      'shaders/liquid_glass.frag',
    );
    final app = AppState(await SharedPreferences.getInstance());
    const server = Server(
      id: 'performance-fixture',
      name: '合成性能测试',
      address: '$base/proxy',
      protocol: 'jellyfin',
      userId: 'fixture-user',
      userName: 'fixture',
      token: 'synthetic-token',
      deviceId: 'performance-fixture',
    );
    app.servers = [server];
    app.activeId = server.id;
    app.settings = {
      ...AppState.defaults,
      'language': 'zh-Hans',
      'autoHideControlsSeconds': 0,
    };
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    });
    await tester.pumpWidget(JellumeApp(app: app));
    Future<void> waitFor(bool Function() ready) async {
      for (var i = 0; i < 200 && !ready(); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(ready(), isTrue);
    }

    await waitFor(() => find.byType(LibraryTile).evaluate().isNotEmpty);
    binding.reportData ??= {};
    binding.reportData!['environment'] = {
      'refresh_rate_hz': tester.view.display.refreshRate,
      'device_pixel_ratio': tester.view.devicePixelRatio,
      'physical_width': tester.view.physicalSize.width,
      'physical_height': tester.view.physicalSize.height,
      // Starts inside the test process, not Android process launch time.
      'initialization_to_library_ms': startup.elapsedMilliseconds,
    };
    await tester.pumpAndSettle(const Duration(milliseconds: 16));

    Map<String, Object> resources() => {
      'rss_bytes': ProcessInfo.currentRss,
      'image_cache_bytes': PaintingBinding.instance.imageCache.currentSizeBytes,
      'image_cache_count': PaintingBinding.instance.imageCache.currentSize,
      'live_image_count': PaintingBinding.instance.imageCache.liveImageCount,
    };
    Future<void> measure(String name, Future<void> Function() action) async {
      debugPrint('PERF begin $name');
      final before = resources();
      await binding.watchPerformance(action, reportKey: name);
      binding.reportData!['${name}_resources'] = {
        'before': before,
        'after': resources(),
        'refresh_rate_hz': tester.view.display.refreshRate,
      };
      debugPrint('PERF end $name');
    }

    Future<void> elapse(Duration duration) async {
      await Future<void>.delayed(duration);
      await tester.pump();
    }

    Future<void> select(String title) async {
      await tester.tap(find.text(title).last);
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
    }

    await measure('tab_navigation', () async {
      for (var i = 0; i < 3; i++) {
        for (final title in ['设置', '搜索', '记录', '首页']) {
          await select(title);
        }
      }
    });
    await select('搜索');
    await measure('search_input', () async {
      await tester.tap(find.byType(TextField));
      await tester.pump(const Duration(milliseconds: 400));
      final editable = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      for (final query in ['远', '远方', '远方的', '远方的故事']) {
        // Drive the actual TextInputClient. The profile build's native IME can
        // overwrite the debug-only TestTextInput channel used by enterText.
        editable.updateEditingValue(
          TextEditingValue(
            text: query,
            selection: TextSelection.collapsed(offset: query.length),
          ),
        );
        await tester.pump(const Duration(milliseconds: 120));
      }
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump(const Duration(milliseconds: 700));
      await waitFor(() => find.byType(MediaCard).evaluate().isNotEmpty);
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
    });

    await select('首页');
    final home = find.descendant(
      of: find.byType(HomePage),
      matching: find.byType(CustomScrollView),
    );
    await tester.timedDrag(
      home,
      const Offset(0, -650),
      const Duration(milliseconds: 600),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    await measure('detail_navigation', () async {
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byType(MediaCard).first);
        await waitFor(() => find.byType(DetailPage).evaluate().isNotEmpty);
        await tester.pumpAndSettle(const Duration(milliseconds: 16));
        await tester.tap(find.byType(BackButton).last);
        await tester.pumpAndSettle(const Duration(milliseconds: 16));
      }
    });

    final initial = MediaItem({
      'Id': 'movie-0',
      'Name': '合成播放性能测试',
      'Type': 'Movie',
    });
    final launch = Stopwatch()..start();
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) =>
            PlayerPage(server: server, item: initial, restart: true),
      ),
    );
    await waitFor(() => find.byType(PlayerPage).evaluate().isNotEmpty);
    dynamic page() => tester.state(find.byType(PlayerPage));
    PlaybackSession session() => page().session as PlaybackSession;
    await waitFor(() => page().session != null && session().hasValidPosition);
    await session().player.setVolume(0);
    await session().video.waitUntilFirstFrameRendered;
    binding.reportData!['playback_start_to_first_frame_ms'] =
        launch.elapsedMilliseconds;
    Future<Map<String, String>> decoderStats() async {
      final platform = session().player.platform as NativePlayer;
      return {
        for (final property in [
          'hwdec-current',
          'video-codec',
          'frame-drop-count',
          'decoder-frame-drop-count',
          'estimated-vf-fps',
        ])
          property: await platform.getProperty(property),
      };
    }

    binding.reportData!['decoder_before'] = await decoderStats();
    await measure(
      'playback_controls',
      () => elapse(const Duration(seconds: 8)),
    );
    page().setState(() => page().controls = false);
    await tester.pump();
    await measure('playback_hidden', () => elapse(const Duration(seconds: 8)));
    binding.reportData!['decoder_after'] = await decoderStats();

    // 30 comments/second stresses layout, including long mixed-script text.
    // Keep this separate from ordinary playback; it is not a server fixture.
    final comments = List.generate(
      1800,
      (i) => DanmakuComment(
        i / 30,
        i % 11 == 0 ? 5 : 1,
        0xffffff,
        '合成弹幕 $i · Flutter 性能测试：长文本与滚动排版',
      ),
    );
    await session().player.seek(const Duration(seconds: 20));
    app.settings['danmakuEnabled'] = true;
    page().setState(() => page().comments = comments);
    await elapse(const Duration(seconds: 2));
    await measure('dense_danmaku', () => elapse(const Duration(seconds: 8)));
    binding.reportData!['decoder_dense'] = await decoderStats();
    await session().stop();
    navigator.pop();
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    await elapse(const Duration(seconds: 3));
    binding.reportData!['after_player_exit'] = resources();
    expect(tester.takeException(), isNull);
  });
}
