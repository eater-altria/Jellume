import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/playback_window.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const codec = StandardMethodCodec();
  final calls = <MethodCall>[];
  late Map<String, Object> native;
  Future<void> state(Map<String, Object> values) async {
    native = {...native, ...values};
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      PlaybackWindow.channel.name,
      codec.encodeMethodCall(MethodCall('state', native)),
      (_) {},
    );
  }

  setUp(() {
    calls.clear();
    native = {
      'sequence': 0,
      'supported': true,
      'pip': false,
      'transitioning': false,
      'stopped': false,
    };
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      PlaybackWindow.channel,
      (call) async {
        calls.add(call);
        if (call.method == 'state') return native;
        if (call.method == 'enter') return true;
        return null;
      },
    );
  });
  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      PlaybackWindow.channel,
      null,
    );
  });

  test(
    'notification focus loss does not pause; hidden iOS playback does',
    () async {
      final window = PlaybackWindow(
        platform: TargetPlatform.iOS,
        onTogglePlayback: () {},
      );
      addTearDown(window.dispose);
      await window.start();
      window.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(window.shouldPause, false);
      window.didChangeAppLifecycleState(AppLifecycleState.hidden);
      expect(window.shouldPause, true);
      window.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(window.shouldPause, false);
      expect(window.supported, false);
    },
  );

  test(
    'Android pauses onStop, keeps PiP playing and rejects stale state',
    () async {
      final window = PlaybackWindow(
        onTogglePlayback: () {},
        platform: TargetPlatform.android,
      );
      addTearDown(window.dispose);
      await window.start();
      window.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(window.shouldPause, false);
      await state({'sequence': 1, 'transitioning': true});
      expect(window.compact, true);
      await state({'sequence': 2, 'transitioning': false, 'pip': true});
      window.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(window.shouldPause, false);
      expect(window.compact, true);
      await state({'sequence': 3, 'stopped': true});
      expect(window.shouldPause, true);
      await state({'sequence': 2, 'stopped': false});
      expect(window.shouldPause, true);
      await state({'sequence': 4, 'pip': false, 'stopped': false});
      expect(window.compact, false);
      expect(window.shouldPause, false);
      window.didChangeAppLifecycleState(AppLifecycleState.detached);
      expect(window.shouldPause, true);
    },
  );

  test(
    'late initialization cannot overwrite newer stopped state or disposed owner',
    () async {
      final pending = Completer<Object?>();
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlaybackWindow.channel,
        (call) async => call.method == 'state' ? pending.future : null,
      );
      final window = PlaybackWindow(
        onTogglePlayback: () {},
        platform: TargetPlatform.android,
      );
      final starting = window.start();
      await state({'sequence': 5, 'stopped': true});
      pending.complete({'sequence': 0, 'supported': true, 'stopped': false});
      await starting;
      expect(window.shouldPause, true);
      window.dispose();
      await state({'sequence': 6, 'stopped': false});
      expect(window.shouldPause, true);
    },
  );

  testWidgets(
    'PiP is entered only explicitly; failure restores controls and dispose disables actions',
    (tester) async {
      final window = PlaybackWindow(
        onTogglePlayback: () {},
        platform: TargetPlatform.android,
      );
      await window.start();
      await window.configure(
        active: true,
        playing: true,
        width: 1920,
        height: 1080,
      );
      expect(calls.where((c) => c.method == 'enter'), isEmpty);
      final entering = window.enter();
      expect(window.compact, true);
      await tester.pump();
      expect(await entering, true);
      await state({'sequence': 1, 'pip': true});
      expect(window.compact, true);
      await state({'sequence': 2, 'pip': false});
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlaybackWindow.channel,
        (call) async {
          if (call.method == 'enter') throw PlatformException(code: 'denied');
          calls.add(call);
          return null;
        },
      );
      final denied = window.enter();
      await tester.pump();
      expect(await denied, false);
      expect(window.compact, false);
      window.dispose();
      await tester.pump();
      expect(calls.last.arguments['active'], false);
    },
  );

  test('missing Android bridge retains background pause fallback', () async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      PlaybackWindow.channel,
      (_) async => throw MissingPluginException(),
    );
    final window = PlaybackWindow(
      onTogglePlayback: () {},
      platform: TargetPlatform.android,
    );
    addTearDown(window.dispose);
    await window.start();
    window.didChangeAppLifecycleState(AppLifecycleState.inactive);
    expect(window.shouldPause, false);
    window.didChangeAppLifecycleState(AppLifecycleState.paused);
    expect(window.shouldPause, true);
    expect(await window.enter(), false);
  });
}
