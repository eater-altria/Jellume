import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/hardware_decoding.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('only the verified physical TV opts into direct MediaCodec', () async {
    const device = MethodChannel('app.altriayu.jellume/device');
    const video = MethodChannel('com.alexmercerind/media_kit_video');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var model = 'MiTV-MFZP0';
    var emulator = false;
    var modelChecks = 0, emulatorChecks = 0;
    messenger.setMockMethodCallHandler(device, (call) async {
      expect(call.method, 'getModel');
      modelChecks++;
      return model;
    });
    messenger.setMockMethodCallHandler(video, (call) async {
      expect(call.method, 'Utils.IsEmulator');
      emulatorChecks++;
      return emulator;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(device, null);
      messenger.setMockMethodCallHandler(video, null);
    });

    expect(await detectDirectMediaCodecSupport(androidTv: false), isFalse);
    expect(modelChecks, 0);
    model = 'MiTV-MFZP0 Pro';
    expect(await detectDirectMediaCodecSupport(androidTv: true), isFalse);
    expect(emulatorChecks, 0);
    model = 'MiTV-MFZP0';
    expect(await detectDirectMediaCodecSupport(androidTv: true), isTrue);
    emulator = true;
    expect(await detectDirectMediaCodecSupport(androidTv: true), isFalse);
    messenger.setMockMethodCallHandler(video, null);
    expect(await detectDirectMediaCodecSupport(androidTv: true), isFalse);
    messenger.setMockMethodCallHandler(
      device,
      (_) async => throw PlatformException(code: 'unavailable'),
    );
    expect(await detectDirectMediaCodecSupport(androidTv: true), isFalse);
  });

  testWidgets(
    'remote can opt out, persist and restore automatic hardware decoding',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'settings': '{"preferHwDecode":true}',
      });
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final app = AppState(prefs, supportsDirectMediaCodec: true);
      addTearDown(app.dispose);
      await app.load();
      Future<void> pumpSettings(AppState state) async {
        await tester.pumpWidget(
          AppScope(
            state: state,
            child: TvMode(
              enabled: true,
              child: MaterialApp(
                theme: tvTheme(ThemeData.dark()),
                home: const SettingsDetail(group: 'video'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      final option = find.text('优先使用 MediaCodec 直接解码');
      await pumpSettings(app);
      expect(option, findsOneWidget);
      expect(playbackVideoConfiguration(app).hwdec, 'mediacodec,auto-safe');
      expect(
        playbackVideoConfiguration(app).vo,
        isNull,
      ); // Keep the platform's output.
      await press(LogicalKeyboardKey.arrowDown);
      await press(LogicalKeyboardKey.select);
      expect(
        playbackVideoConfiguration(app).enableHardwareAcceleration,
        isTrue,
      );
      expect(playbackVideoConfiguration(app).hwdec, isNull);

      final reloaded = AppState(prefs, supportsDirectMediaCodec: true);
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.flag('preferDirectMediaCodec'), isFalse);

      await press(LogicalKeyboardKey.select);
      expect(playbackVideoConfiguration(app).hwdec, 'mediacodec,auto-safe');
      await press(LogicalKeyboardKey.arrowUp);
      await press(LogicalKeyboardKey.select);
      expect(option, findsNothing);
      expect(
        playbackVideoConfiguration(app).enableHardwareAcceleration,
        isFalse,
      );
      expect(playbackVideoConfiguration(app).hwdec, isNull);
      await press(LogicalKeyboardKey.select);
      expect(option, findsOneWidget);
      expect(playbackVideoConfiguration(app).hwdec, 'mediacodec,auto-safe');

      final otherDevice = AppState(prefs);
      addTearDown(otherDevice.dispose);
      await otherDevice.load();
      await pumpSettings(otherDevice);
      expect(option, findsNothing);
      expect(
        playbackVideoConfiguration(otherDevice).enableHardwareAcceleration,
        isTrue,
      );
      expect(playbackVideoConfiguration(otherDevice).hwdec, isNull);
    },
  );
}
