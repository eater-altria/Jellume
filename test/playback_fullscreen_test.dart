import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/player/playback_fullscreen.dart';
import 'package:jellume/ui/components.dart' show AppScope;
import 'package:jellume/ui/settings.dart';
import 'package:material_ui/material_ui.dart' show MaterialApp, SizedBox;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('app.altriayu.jellume/duo_playback');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const orientations = 'SystemChrome.setPreferredOrientations';
  const systemUi = 'SystemChrome.setEnabledSystemUIMode';
  const immersive = 'SystemUiMode.immersiveSticky';
  const edgeToEdge = 'SystemUiMode.edgeToEdge';
  const landscape = [
    'DeviceOrientation.landscapeLeft',
    'DeviceOrientation.landscapeRight',
  ];
  const portrait = ['DeviceOrientation.portraitUp'];
  final allOrientations = DeviceOrientation.values
      .map((value) => '$value')
      .toList();

  late List<List<Object?>> calls;
  late bool isDuo, inner, fullscreen;
  late int nativeReads;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    calls = [];
    nativeReads = 0;
    isDuo = false;
    inner = false;
    fullscreen = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      nativeReads++;
      if (call.method == 'isDuo') return isDuo;
      return isDuo ? {'inner': inner, 'fullscreen': fullscreen} : null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add([call.method, call.arguments]);
      if (call.method == systemUi) fullscreen = call.arguments == immersive;
      return null;
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test(
    'Duo inner action follows native chrome and keeps orientation automatic',
    () async {
      isDuo = true;
      inner = true;
      final control = PlaybackFullscreen(television: false);
      addTearDown(control.dispose);

      await control.refresh();
      expect(control.tooltipKey, '全屏');
      expect(control.showExitIcon, isFalse);
      await control.toggle();
      expect(control.tooltipKey, '退出全屏');
      expect(control.showExitIcon, isTrue);
      expect(calls, [
        [systemUi, immersive],
      ]);

      const english = AppStrings(Locale('en'));
      expect(english.text(control.tooltipKey), 'Exit full screen');
      await control.toggle();
      expect(english.text(control.tooltipKey), 'Full screen');
      expect(calls, [
        [systemUi, immersive],
        [systemUi, edgeToEdge],
      ]);

      // Read an externally changed native state and keep automatic entry idempotent.
      fullscreen = true;
      await control.refresh();
      expect(control.showExitIcon, isTrue);
      await control.toggle(enter: true);
      expect(calls, hasLength(2));
      await control.restore();
      await control.restore();
      expect(calls, [
        [systemUi, immersive],
        [systemUi, edgeToEdge],
        [systemUi, edgeToEdge],
      ]);
    },
  );

  test(
    'Duo inner automatic entry hides system chrome without rotating',
    () async {
      isDuo = true;
      inner = true;
      final control = PlaybackFullscreen(television: false);
      addTearDown(control.dispose);

      await control.toggle(enter: true);
      expect(control.showExitIcon, isTrue);
      expect(calls, [
        [systemUi, immersive],
      ]);
    },
  );

  test(
    'folding from inner fullscreen restores outer rotation controls',
    () async {
      isDuo = true;
      inner = true;
      final control = PlaybackFullscreen(television: false);
      addTearDown(control.dispose);
      await control.toggle();

      inner = false;
      await control.refresh();
      expect(control.tooltipKey, '横竖屏切换');
      expect(control.showExitIcon, isFalse);
      expect(calls, [
        [systemUi, immersive],
        [systemUi, edgeToEdge],
      ]);

      calls.clear();
      await control.toggle(enter: true);
      expect(calls, [
        [orientations, landscape],
        [systemUi, immersive],
      ]);
      inner = true;
      await control.refresh();
      expect(control.tooltipKey, '退出全屏');
      await control.restore();
      expect(calls, [
        [orientations, landscape],
        [systemUi, immersive],
        [orientations, allOrientations],
        [systemUi, edgeToEdge],
      ]);
    },
  );

  for (final (label, platform, size) in [
    ('iPhone', TargetPlatform.iOS, const Size(466, 678)),
    ('iPad', TargetPlatform.iOS, const Size(951, 669)),
    ('foldable Android', TargetPlatform.android, const Size(951, 669)),
  ]) {
    testWidgets('$label retains the existing rotation action', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final control = PlaybackFullscreen(television: false);
      addTearDown(control.dispose);

      await tester.runAsync(() async {
        await control.refresh();
        expect(control.tooltipKey, '横竖屏切换');
        await control.toggle();
        await control.toggle();
        await control.restore();
      });

      expect(control.showExitIcon, isFalse);
      expect(calls, [
        [orientations, landscape],
        [systemUi, immersive],
        [orientations, portrait],
        [systemUi, edgeToEdge],
        [orientations, allOrientations],
        [systemUi, edgeToEdge],
      ]);
      if (platform == TargetPlatform.android) expect(nativeReads, 0);
    });
  }

  testWidgets('only Duo uses the full-screen autoplay setting label', (
    tester,
  ) async {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance());
    addTearDown(app.dispose);

    for (final device in [false, true]) {
      isDuo = device;
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const MaterialApp(home: SettingsDetail(group: 'interface')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('开始播放时全屏'), device ? findsOneWidget : findsNothing);
      expect(find.text('开始播放时横屏'), device ? findsNothing : findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  test('TV never reads Duo state or changes system chrome', () async {
    final control = PlaybackFullscreen(television: true);
    addTearDown(control.dispose);
    await control.refresh();
    await control.toggle(enter: true);
    await control.restore();
    expect(nativeReads, 0);
    expect(calls, isEmpty);
  });

  test(
    'closing playback cancels automatic entry waiting for native state',
    () async {
      final reply = Completer<Map<String, bool>>();
      final read = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) {
        read.complete();
        return reply.future;
      });
      final control = PlaybackFullscreen(television: false);
      addTearDown(control.dispose);

      final entry = control.toggle(enter: true);
      await read.future;
      final restoration = control.restore();
      reply.complete({'inner': true, 'fullscreen': false});
      await entry;
      await restoration;
      expect(calls, [
        [systemUi, edgeToEdge],
      ]);
    },
  );
}
