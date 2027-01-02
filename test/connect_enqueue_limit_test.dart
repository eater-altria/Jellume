import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/connect/connect.dart';
import 'package:jellume/core/connect/service.dart';

import 'support/connect_fixture.dart';
import 'support/connect_wire.dart';

Future<WireController> _pair(ConnectService tv) async {
  await tv.host.showPairing();
  final link = tv.host.link!;
  final controller = await WireController.connect(link);
  addTearDown(controller.close);
  await controller.open(link);
  return controller;
}

Json _append(int revision) => {
  'reference': {'itemId': 'fixture-$revision'},
  'revision': revision,
  'next': false,
};

/// Seal before the timed burst so test-side encoding cannot pace requests.
/// Match responses by ID since a rejection can overtake a running command.
Future<List<String?>> _burst(
  WireController controller,
  List<String> actions,
) async {
  final packets = [
    for (var i = 0; i < actions.length; i++)
      controller.command(
        actions[i],
        actions[i] == 'media.enqueue' ? _append(i) : const {},
      ),
  ];
  final frames = [
    for (final packet in packets) await controller.cipher.seal(packet),
  ];
  for (final frame in frames) {
    controller.socket.add(frame);
  }
  final replies = <String, String?>{};
  for (var i = 0; i < packets.length; i++) {
    final result = await controller.receive('result');
    replies[result['requestId'] as String] = result['errorCode'] as String?;
  }
  expect(replies.keys, unorderedEquals(packets.map((p) => p['requestId'])));
  return [for (final packet in packets) replies[packet['requestId']]];
}

void main() {
  connectTestBinding();

  test(
    'enqueue allows a bounded burst per controller and refills independently',
    () async {
      final tv = await connectFixture(host: true);
      final first = await _pair(tv);
      final second = await _pair(tv);
      final accepted = <String>[];
      // This exercises the real service and WebSockets. No library or player
      // access is needed to count which commands reach the business handler.
      tv.bind('media', (command) {
        accepted.add(command.deviceId);
        return {};
      });

      final elapsed = Stopwatch()..start();
      final results = await _burst(first, List.filled(11, 'media.enqueue'));
      expect(results.take(8), everyElement(isNull));
      expect(results, contains('rateLimited'));
      expect(results, everyElement(anyOf(isNull, 'rateLimited')));
      final count = results.where((error) => error == null).length;
      // Do not assume a busy runner always services the entire burst in 250 ms.
      expect(count, lessThanOrEqualTo(8 + elapsed.elapsedMilliseconds ~/ 250));
      expect(accepted, List.filled(count, first.deviceId));
      expect(
        (await second.request('media.enqueue', _append(0)))['errorCode'],
        isNull,
      );
      expect(accepted.last, second.deviceId);

      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(
        (await first.request('media.enqueue', _append(count)))['errorCode'],
        isNull,
      );
      expect(accepted.last, first.deviceId);
    },
  );

  test(
    'play, detail and config still share their original two-command burst',
    () async {
      final tv = await connectFixture(host: true);
      final controller = await _pair(tv);
      final calls = <String>[];
      Json accept(ConnectCommand command) {
        calls.add(command.action);
        return {};
      }

      tv.bind('media', accept);
      tv.bind('config', accept);
      final results = await _burst(controller, [
        'media.enqueue',
        'media.play',
        'config.open',
        'media.detail',
        'media.play',
        'config.open',
        'media.enqueue',
        'media.current',
      ]);
      expect(results, [
        null,
        null,
        null,
        'rateLimited',
        'rateLimited',
        'rateLimited',
        null,
        null,
      ]);
      expect(calls, [
        'media.enqueue',
        'media.play',
        'config.open',
        'media.enqueue',
        'media.current',
      ]);
    },
  );

  test(
    'enqueue keeps all three grants, deduplication and conflict resync',
    () async {
      final tv = await connectFixture(host: true);
      final controller = await _pair(tv);
      var revision = 0;
      tv.bind('media', (command) {
        if (command.payload['revision'] != revision) {
          throw const ConnectFailure('conflict');
        }
        return {'revision': ++revision};
      });
      for (final grant in [
        ConnectPermission.mediaLaunch,
        ConnectPermission.playbackInfo,
        ConnectPermission.queueManagement,
      ]) {
        await tv.host.grant(
          controller.deviceId!,
          connectPermissions.difference({grant}),
        );
        await controller.receive('snapshot');
        expect(
          (await controller.request('media.enqueue', _append(0)))['errorCode'],
          'forbidden',
        );
      }
      expect(revision, 0);
      await tv.host.grant(controller.deviceId!, connectPermissions);
      await controller.receive('snapshot');
      final first = await controller.request('media.enqueue', _append(0));
      expect(first['errorCode'], isNull);
      final duplicate = await controller.request(
        'media.enqueue',
        _append(0),
        id: first['requestId'],
      );
      expect(duplicate['errorCode'], 'duplicate');
      final before = controller.revision;
      expect(
        (await controller.request('media.enqueue', _append(0)))['errorCode'],
        'conflict',
      );
      expect(controller.revision, greaterThan(before));
      expect(revision, 1);
    },
  );

  test('an enqueue cannot bypass the shared in-flight limit', () async {
    final tv = await connectFixture(host: true);
    final controller = await _pair(tv);
    final release = Completer<void>();
    var running = 0, enqueued = 0;
    tv.bind('playback', (command) async {
      running++;
      await release.future;
      return {};
    });
    tv.bind('media', (command) {
      enqueued++;
      return {};
    });
    try {
      for (var i = 0; i < connectPendingLimit; i++) {
        await controller.send(
          controller.command('playback.setPlaying', {
            'playbackId': 'fixture',
            'playing': true,
          }),
        );
      }
      await until(() => running == connectPendingLimit);
      expect(
        (await controller.request('media.enqueue', _append(0)))['errorCode'],
        'busy',
      );
      expect(enqueued, 0);
    } finally {
      release.complete();
    }
    for (var i = 0; i < connectPendingLimit; i++) {
      expect((await controller.receive('result'))['errorCode'], isNull);
    }
    expect(
      (await controller.request('media.enqueue', _append(0)))['errorCode'],
      isNull,
    );
    expect(enqueued, 1);
  });
}
