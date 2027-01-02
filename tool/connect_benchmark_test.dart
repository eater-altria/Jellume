// Run explicitly with flutter test tool/connect_benchmark_test.dart.
// Real encrypted WebSockets, synthetic UI/media state, no decoder. The
// separate native integration benchmark measures player and frame effects.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/connect/connect.dart';

import '../test/support/connect_fixture.dart';
import '../test/support/connect_wire.dart';

Future<int?> _cpuMs() async {
  if (!Platform.isMacOS && !Platform.isLinux) return null;
  final sampled = await Process.run('ps', ['-p', '$pid', '-o', 'time=']);
  if (sampled.exitCode != 0) return null;
  final fields = (sampled.stdout as String).trim().split(':');
  if (fields.isEmpty) return null;
  var seconds = 0.0;
  for (final field in fields) {
    final value = double.tryParse(field);
    if (value == null) return null;
    seconds = seconds * 60 + value;
  }
  return (seconds * 1000).round();
}

void main() {
  connectTestBinding();
  test('Connect loopback latency and encrypted application payloads', () async {
    final tv = await connectFixture(host: true);
    final peers = <WireController>[];
    final report = <String, dynamic>{
      'platform': Platform.operatingSystem,
      'dart': Platform.version.split(' ').first,
      'cores': Platform.numberOfProcessors,
      'transport': 'IPv4 loopback / WebSocket / AES-GCM',
    };
    final phases = <Json>[];
    final playback = <String, dynamic>{
      'playbackId': 'synthetic',
      'title': 'Fixture',
      'positionMs': 0,
      'durationMs': 7200000,
      'rate': 1.0,
      'playing': true,
      'audioTracks': [
        for (var i = 0; i < 4; i++) {'id': '$i', 'label': 'Audio $i'},
      ],
      'subtitleTracks': [
        for (var i = 0; i < 12; i++) {'id': '$i', 'label': 'Subtitle $i'},
      ],
      'actions': ['playback.seek', 'playback.setPlaying'],
    };
    tv.bind('navigation', (command) => {'revision': 3});
    tv.bind('playback', (command) {
      playback['positionMs'] = command.payload['positionMs'];
      tv.publish('playback', playback);
      return {};
    });
    tv.publish('playback', playback);
    tv.publish('navigation', {
      'revision': 3,
      'page': 'home',
      'actions': ['left', 'right'],
    });

    Future<void> add() async {
      await tv.host.showPairing();
      final uri = tv.host.link!;
      final controller = await WireController.connect(uri);
      await controller.open(uri);
      tv.host.hidePairing();
      controller.events.clear();
      peers.add(controller);
      addTearDown(controller.close);
    }

    int sent() => peers.fold(0, (n, c) => n + c.sent);
    int received() => peers.fold(0, (n, c) => n + c.received);

    Future<void> phase(
      String name,
      Future<void> Function(List<int>) run,
    ) async {
      final a = sent(), b = received();
      final cpu = await _cpuMs(), rss = ProcessInfo.currentRss;
      final elapsed = Stopwatch()..start();
      final times = <int>[];
      await run(times);
      elapsed.stop();
      final cpuEnd = await _cpuMs();
      times.sort();
      double percentile(int p) =>
          times[((times.length - 1) * p / 100).round()] / 1000;
      final result = <String, dynamic>{
        'phase': name,
        'clients': peers.length,
        'elapsedMs': elapsed.elapsedMilliseconds,
        'sentByControllers': sent() - a,
        'receivedByControllers': received() - b,
        'rssStart': rss,
        'rssEnd': ProcessInfo.currentRss,
        if (cpu != null && cpuEnd != null) 'cpuMs': cpuEnd - cpu,
        if (times.isNotEmpty) ...{
          'samples': times.length,
          'p50Ms': percentile(50),
          'p95Ms': percentile(95),
        },
      };
      phases.add(result);
      for (final peer in peers) {
        peer.events.clear();
      }
    }

    Future<void> idle(List<int> _) =>
        Future<void>.delayed(const Duration(milliseconds: 1500));
    await phase('disabled', idle);
    await tv.host.enable();
    await phase('listening', idle);
    await add();
    await phase('one', idle);
    await add();
    await phase('two', idle);
    final a = peers.first, b = peers.last;
    await phase('navigation', (times) async {
      for (var i = 0; i < 80; i++) {
        final timer = Stopwatch()..start();
        final result = await a.request('navigation.key', {
          'key': i.isOdd ? 'left' : 'right',
          'revision': 3,
        });
        times.add(timer.elapsedMicroseconds);
        expect(result['errorCode'], isNull);
        await Future<void>.delayed(const Duration(milliseconds: 85));
      }
    });
    await phase('seekToSecondController', (times) async {
      for (var i = 0; i < 40; i++) {
        final position = 1000 * (i + 1);
        final timer = Stopwatch()..start();
        final reply = await a.request('playback.seek', {
          'playbackId': 'synthetic',
          'positionMs': position,
        });
        final event = await b.receive('event');
        times.add(timer.elapsedMicroseconds);
        expect(reply['errorCode'], isNull);
        expect(event['payload'], {
          'playback': {'positionMs': position},
        });
        await Future<void>.delayed(const Duration(milliseconds: 105));
      }
    });
    await phase('playback1Hz', (times) async {
      for (var i = 0; i < 4; i++) {
        playback['positionMs'] += 1000;
        tv.publish('playback', playback);
        await Future.wait(peers.map((c) => c.receive('event')));
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    });
    await phase('technicalSingleSubscriber', (times) async {
      await a.request('info.subscribe', {'enabled': true});
      expect(tv.technical.value, isTrue);
      for (var i = 0; i < 4; i++) {
        tv.publish('technical', {
          'playbackId': 'synthetic',
          'source': {'分辨率': '3840×2160'},
          'decoder': {'视频编码': 'HEVC'},
          'network': {'缓冲 (ms)': '${1000 + i}'},
        });
        await a.receive('event');
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      await a.request('info.subscribe', {'enabled': false});
      expect(tv.technical.value, isFalse);
      await b.request('navigation.key', {'key': 'left', 'revision': 3});
      expect(b.events, isEmpty);
    });
    for (final peer in peers) {
      await peer.close();
    }
    await tv.host.disable();
    expect(tv.host.onlineCount, 0);
    expect(tv.host.listening, isFalse);
    report['phases'] = phases;
    final out = File('.tmp/connect/benchmark.json');
    await out.parent.create(recursive: true);
    await out.writeAsString(const JsonEncoder.withIndent('  ').convert(report));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
