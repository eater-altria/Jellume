import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/brightness.dart';
import 'package:jellume/player/gesture_surface.dart';
import 'package:jellume/player/swipe_seek.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';

import 'player_controls_test.dart' show FakeBrightness;

void main() {
  test(
    'normalized distance and sensitivity are independent of orientation',
    () {
      for (final width in [320.0, 900.0]) {
        for (final sensitivity in [30.0, 120.0, 300.0]) {
          final drag = SwipeSeekDrag(
            position: const Duration(seconds: 300),
            duration: const Duration(hours: 2),
            width: width,
            sensitivity: sensitivity,
          );
          drag.move(width / 2);
          expect(drag.delta.inSeconds, (sensitivity / 2).round());
          drag.move(-width);
          expect(drag.delta.inSeconds, (-sensitivity / 2).round());
          drag.move(width / 2);
          expect(drag.delta, Duration.zero);
        }
      }
    },
  );

  test(
    'bounds report actual offsets including a fractional start near an edge',
    () {
      final drag = SwipeSeekDrag(
        position: const Duration(milliseconds: 1500),
        duration: const Duration(seconds: 10),
        width: 320,
        sensitivity: 120,
      );
      drag.move(-1000);
      expect(drag.target, Duration.zero);
      expect(drag.delta, const Duration(milliseconds: -1500));
      drag.move(2000);
      expect(drag.target, const Duration(seconds: 10));
      expect(drag.delta, const Duration(milliseconds: 8500));
    },
  );

  testWidgets(
    'live seek coalesces slow native calls and flushes the final target',
    (tester) async {
      final calls = <Duration>[];
      final gates = <Completer<void>>[];
      var active = 0, maximum = 0;
      final work = LiveSeekDispatcher(
        seek: (target) async {
          calls.add(target);
          active++;
          if (active > maximum) maximum = active;
          final gate = Completer<void>();
          gates.add(gate);
          await gate.future;
          active--;
        },
        onError: (e) => fail('$e'),
      );
      addTearDown(work.cancel);
      work.update(const Duration(seconds: 1));
      for (var i = 2; i <= 20; i++) {
        work.update(Duration(seconds: i));
      }
      expect(calls, [const Duration(seconds: 1)]);
      gates[0].complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(calls.last, const Duration(seconds: 20));
      final done = work.finish(const Duration(seconds: 25));
      gates[1].complete();
      await tester.pump();
      expect(calls, [
        const Duration(seconds: 1),
        const Duration(seconds: 20),
        const Duration(seconds: 25),
      ]);
      gates[2].complete();
      await tester.pump();
      await done;
      expect(maximum, 1);
      expect(work.closed, true);
    },
  );

  testWidgets(
    'seek updates are throttled but releasing flushes without waiting',
    (tester) async {
      final calls = <Duration>[];
      final work = LiveSeekDispatcher(
        seek: (v) async => calls.add(v),
        onError: (e) => fail('$e'),
      );
      addTearDown(work.cancel);
      work.update(const Duration(seconds: 1));
      await tester.pump();
      work.update(const Duration(seconds: 2));
      work.update(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 79));
      expect(calls.length, 1);
      await tester.pump(const Duration(milliseconds: 1));
      expect(calls.last, const Duration(seconds: 3));
      final done = work.finish(const Duration(seconds: 4));
      await tester.pump();
      await done;
      expect(calls.last, const Duration(seconds: 4));
    },
  );

  testWidgets('cancel drops queued seeks and ignores a late native failure', (
    tester,
  ) async {
    final gate = Completer<void>();
    final calls = <Duration>[];
    var failures = 0;
    final work = LiveSeekDispatcher(
      seek: (v) {
        calls.add(v);
        return gate.future;
      },
      onError: (_) => failures++,
    );
    work.update(const Duration(seconds: 1));
    work.update(const Duration(seconds: 2));
    work.cancel();
    gate.completeError(StateError('old session'));
    await tester.pump(const Duration(seconds: 1));
    expect(calls, [const Duration(seconds: 1)]);
    expect(failures, 0);
  });

  testWidgets(
    'native seek failure reports once and does not continue a queue',
    (tester) async {
      var failures = 0, calls = 0;
      final work = LiveSeekDispatcher(
        seek: (_) async {
          calls++;
          throw StateError('failed');
        },
        onError: (_) => failures++,
      );
      work.update(const Duration(seconds: 1));
      work.update(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 1));
      await work.finish(const Duration(seconds: 3));
      expect(calls, 1);
      expect(failures, 1);
      expect(work.closed, true);
    },
  );

  registerSwipeSeekWidgetTests();

  testWidgets('sensitivity setting persists, restores and resets', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final app = AppState(preferences);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: SettingsDetail(group: 'gesture')),
      ),
    );
    expect(app.value('swipeSeekSecondsPerScreen'), 120);
    final slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChanged!(240);
    expect(app.value('swipeSeekSecondsPerScreen'), 120);
    slider.onChangeEnd!(240);
    await tester.pumpAndSettle();
    expect(app.value('swipeSeekSecondsPerScreen'), 240);
    // Loading settings should retain the chosen value without reading accounts.
    final restored = AppState(preferences);
    await restored.load();
    expect(restored.value('swipeSeekSecondsPerScreen'), 240);
    expect(
      preferences.getString('settings'),
      contains('"swipeSeekSecondsPerScreen":240'),
    );
    await app.resetSettings();
    await tester.pumpAndSettle();
    expect(app.value('swipeSeekSecondsPerScreen'), 120);
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
    restored.dispose();
  });
}

void registerSwipeSeekWidgetTests({
  Future<void> Function(String)? capture,
  bool includeBackground = true,
}) {
  for (final width in [320.0, 900.0]) {
    testWidgets('horizontal drag previews live seeks and +/- time at $width', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 640));
      final device = FakeBrightness();
      final brightness = PlaybackBrightness(device: device);
      var volume = 50.0, taps = 0, starts = 0, ends = 0;
      final calls = <Duration>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 640),
                textScaler: const TextScaler.linear(1.5),
              ),
              child: PlaybackGestureSurface(
                brightness: brightness,

                readVolume: () => volume,
                setVolume: (v) async => volume = v,
                readPosition: () => const Duration(seconds: 60),
                readDuration: () => const Duration(minutes: 10),
                seekSecondsPerScreen: 120,
                seek: (v) async => calls.add(v),
                onTap: () => taps++,
                onDoubleTap: () {},
                onStart: () => starts++,
                onEnd: () => ends++,
                onError: (e) => fail('$e'),
                onLongPressStart: (_) {},
                onLongPressEnd: (_) {},
                onLongPressCancel: () {},
              ),
            ),
          ),
        ),
      );
      final pointer = await tester.startGesture(Offset(width * .25, 300));
      await pointer.moveBy(Offset(width * .25, 1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('+30 秒'), findsOneWidget);
      expect(calls.last, const Duration(seconds: 90)); // Before pointer up.
      if (capture != null) {
        await tester.runAsync(
          () => capture('swipe-seek-forward-${width.toInt()}'),
        );
      }
      await pointer.moveBy(Offset(-width * .5, 0));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('-30 秒'), findsOneWidget);
      expect(calls.last, const Duration(seconds: 30));
      if (capture != null) {
        await tester.runAsync(
          () => capture('swipe-seek-backward-${width.toInt()}'),
        );
      }
      await pointer.up();
      await tester.pump();
      expect(starts, 1);
      expect(ends, 1);
      expect(taps, 0);
      expect(volume, 50);
      expect(device.writes, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('swipe-seek-delta')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await brightness.close();
      await tester.binding.setSurfaceSize(null);
    });
  }

  for (final cancellation in [
    'pointer cancel',
    if (includeBackground) 'background',
    'resize',
    'second pointer',
    'new media',
  ]) {
    testWidgets('live seeking cancels pending work on $cancellation', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      final brightness = PlaybackBrightness(device: FakeBrightness());
      final gate = Completer<void>();
      final calls = <Duration>[];
      Widget scene(Key key) => MaterialApp(
        home: Scaffold(
          body: PlaybackGestureSurface(
            key: key,
            brightness: brightness,

            readVolume: () => 50,
            setVolume: (_) async {},
            readPosition: () => const Duration(seconds: 30),
            readDuration: () => const Duration(minutes: 2),
            seek: (v) {
              calls.add(v);
              return gate.future;
            },
            onTap: () {},
            onDoubleTap: () {},
            onStart: () {},
            onEnd: () {},
            onError: (e) => fail('$e'),
            onLongPressStart: (_) {},
            onLongPressEnd: (_) {},
            onLongPressCancel: () {},
          ),
        ),
      );
      await tester.pumpWidget(scene(const ValueKey('first')));
      final pointer = await tester.startGesture(const Offset(60, 250));
      await pointer.moveBy(const Offset(60, 0));
      await tester.pump();
      await pointer.moveBy(const Offset(40, 0));
      expect(calls.length, 1);
      switch (cancellation) {
        case 'pointer cancel':
          await pointer.cancel();
        case 'background':
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
        case 'resize':
          await tester.binding.setSurfaceSize(const Size(640, 320));
          await tester.pump();
        case 'second pointer':
          final second = await tester.startGesture(
            const Offset(260, 250),
            pointer: 2,
          );
          await second.up();
        case 'new media':
          await tester.pumpWidget(scene(const ValueKey('second')));
      }
      await tester.pump();
      expect(find.byKey(const ValueKey('swipe-seek-delta')), findsNothing);
      if (cancellation != 'pointer cancel') await pointer.up();
      gate.complete();
      await tester.pump(const Duration(seconds: 1));
      expect(calls.length, 1);
      expect(tester.takeException(), isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox.shrink());
      await brightness.close();
      await tester.binding.setSurfaceSize(null);
    });
  }

  testWidgets(
    'unknown duration, cancellation and disposal never enqueue later seeks',
    (tester) async {
      final brightness = PlaybackBrightness(device: FakeBrightness());
      final gate = Completer<void>();
      final calls = <Duration>[];
      var duration = Duration.zero;
      Widget scene({bool enabled = true, Key? key}) => MaterialApp(
        home: Scaffold(
          body: PlaybackGestureSurface(
            key: key,
            brightness: brightness,

            readVolume: () => 50,
            setVolume: (_) async {},
            readPosition: () => const Duration(seconds: 30),
            readDuration: () => duration,
            seek: (v) {
              calls.add(v);
              return gate.future;
            },
            seekEnabled: enabled,
            onTap: () {},
            onDoubleTap: () {},
            onStart: () {},
            onEnd: () {},
            onError: (e) => fail('$e'),
            onLongPressStart: (_) {},
            onLongPressEnd: (_) {},
            onLongPressCancel: () {},
          ),
        ),
      );
      await tester.pumpWidget(scene());
      await tester.dragFrom(const Offset(100, 200), const Offset(120, 0));
      expect(calls, isEmpty);
      duration = const Duration(minutes: 2);
      final pointer = await tester.startGesture(const Offset(100, 200));
      await pointer.moveBy(const Offset(100, 0));
      await tester.pump();
      expect(calls.length, 1);
      await pointer.moveBy(const Offset(100, 0));
      await tester.pumpWidget(scene(enabled: false));
      await pointer.up();
      await tester.pumpWidget(const SizedBox.shrink());
      gate.complete();
      await tester.pump(const Duration(seconds: 1));
      expect(calls.length, 1);
      expect(tester.takeException(), isNull);
      await brightness.close();
    },
  );
}
