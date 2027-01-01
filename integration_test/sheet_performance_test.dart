import 'dart:async';
import 'dart:developer' as developer;
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/servers.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/fixture_api.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  testWidgets('add-server sheet entrance and exit', (tester) async {
    await Glass.initialize();
    SharedPreferences.setMockInitialValues({});
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    app.settings['themeMode'] = 'dark';
    app.servers = [
      for (int i = 0; i < 5; i++)
        Server.fromJson({
          ...fixtureServer.toJson(),
          'id': 'sheet-$i',
          'name': '合成服务器 $i',
          'protocol': i.isEven ? 'jellyfin' : 'emby',
        }),
    ];
    app.activeId = app.servers.first.id;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    });
    await tester.pumpWidget(JellumeApp(app: app));
    await tester.pumpAndSettle();
    await tester.tap(find.text('服务器').last);
    await tester.pumpAndSettle();

    final form = find.byType(ServerTypeChooser);
    Future<void> open() async {
      await tester.tap(find.byTooltip('添加服务器'));
      await binding.endOfFrame;
      final animation = ModalRoute.of(tester.element(form))!.animation!;
      if (!animation.isCompleted) {
        final complete = Completer<void>();
        void status(AnimationStatus status) {
          if (status == AnimationStatus.completed) complete.complete();
        }

        animation.addStatusListener(status);
        try {
          await complete.future.timeout(const Duration(seconds: 5));
        } finally {
          animation.removeStatusListener(status);
        }
      }
      expect(form, findsOneWidget);
    }

    Future<void> close() async {
      final route = ModalRoute.of(tester.element(form))!;
      await tester.tap(find.byTooltip('关闭'));
      await route.completed.timeout(const Duration(seconds: 5));
      expect(form, findsNothing);
    }

    final timings = <FrameTiming>[];
    final windows = <String, ({int tap, int end})>{};
    binding.addTimingsCallback(timings.addAll);
    addTearDown(() => binding.removeTimingsCallback(timings.addAll));

    Future<void> measure(String name, Future<void> Function() action) async {
      // The host arms and drains its sampler outside the transition. Keep the
      // device's monotonic bounds so ambient frames can be removed from both
      // the SurfaceFlinger present timestamps and Flutter's batched timings.
      debugPrintSynchronously('BROWSE_BENCH_BEGIN $name');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final tap = developer.Timeline.now;
      await action();
      windows[name] = (tap: tap, end: developer.Timeline.now);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      debugPrintSynchronously('BROWSE_BENCH_END $name');
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }

    await measure('first_open/0', open);
    await measure('first_close/0', close);
    for (int i = 0; i < 5; i++) {
      await measure('open/$i', open);
      await measure('close/$i', close);
    }
    // Profile builds batch FrameTiming delivery for up to a second.
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    binding.reportData ??= {};
    for (final entry in windows.entries) {
      final window = entry.value;
      final frames = timings.where((frame) {
        final start = frame.timestampInMicroseconds(FramePhase.buildStart);
        return start >= window.tap && start <= window.end;
      }).toList();
      expect(frames, isNotEmpty, reason: entry.key);
      binding.reportData![entry.key] = {
        'tap_ns': window.tap * 1000,
        'route_end_ns': window.end * 1000,
        'frame_build_times': [
          for (final f in frames) f.buildDuration.inMicroseconds,
        ],
        'frame_rasterizer_times': [
          for (final f in frames) f.rasterDuration.inMicroseconds,
        ],
      };
    }
  });
}
