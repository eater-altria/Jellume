import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/volume.dart';

class FakeVolume implements VolumeDevice {
  final events = StreamController<double>.broadcast(sync: true);
  double current = 40;
  final writes = <double>[];
  Future<double> Function()? onRead;
  Future<void> Function(double)? onSet;
  @override
  Future<double> read() async => onRead == null ? current : await onRead!();
  @override
  Future<void> set(double percent) async {
    writes.add(percent);
    await onSet?.call(percent);
    current = percent;
    events.add(current);
  }

  @override
  StreamSubscription<double> listen(
    void Function(double) changed,
    void Function(Object) error,
  ) => events.stream.listen(changed, onError: error);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'system adapter uses normalized media volume without player gain or system overlay',
    () async {
      const channel = MethodChannel('com.kurenai7968.volume_controller.method');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return call.method == 'getVolume' ? .4 : null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final device = SystemVolumeDevice();
      expect(await device.read(), 40);
      await device.set(75);
      expect(calls.last.method, 'setVolume');
      expect(calls.last.arguments, {'volume': .75, 'showSystemUI': false});
    },
  );

  test(
    'latest native volume event wins over a delayed read and remains after exit',
    () async {
      final device = FakeVolume();
      final pending = Completer<double>();
      device.onRead = () => pending.future;
      final volume = PlaybackVolume(device: device);
      final start = volume.start();
      device.events.add(70);
      pending.complete(40);
      await start;
      expect(volume.value, 70);
      volume.dispose();
      device.events.add(20);
      expect(volume.value, 70);
      expect(device.writes, isEmpty);
      await device.events.close();
    },
  );

  test(
    'writes coalesce and clamp to 0..100, without restoring the entry volume',
    () async {
      final device = FakeVolume();
      final volume = PlaybackVolume(device: device);
      await volume.start();
      final gate = Completer<void>();
      device.onSet = (_) => gate.future;
      final first = volume.set(150);
      final second = volume.set(90);
      final third = volume.set(-10);
      expect(device.writes, [100]);
      gate.complete();
      await Future.wait([first, second, third]);
      expect(device.writes, [100, 0]);
      expect(volume.value, 0);
      volume.dispose();
      await volume.set(80);
      expect(device.writes, [100, 0]);
      await device.events.close();
    },
  );

  test(
    'opening system UI discards queued writes and resumes from actual volume',
    () async {
      final device = FakeVolume();
      final volume = PlaybackVolume(device: device);
      await volume.start();
      final gate = Completer<void>();
      device.onSet = (_) => gate.future;
      final first = volume.set(50);
      volume.set(90);
      volume.didChangeAppLifecycleState(AppLifecycleState.inactive);
      gate.complete();
      await first;
      expect(device.writes, [50]);
      await volume.set(75);
      expect(device.writes, [50]);
      device.current = 30;
      volume.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(volume.value, 30);
      volume.dispose();
      await device.events.close();
    },
  );

  test('native failures do not permanently block retries', () async {
    final device = FakeVolume()
      ..onSet = (_) async => throw StateError('fixed policy');
    final volume = PlaybackVolume(device: device);
    await volume.start();
    await expectLater(volume.set(80), throwsStateError);
    device.onSet = null;
    await volume.set(60);
    expect(volume.value, 60);
    volume.dispose();
    await device.events.close();
  });
}
