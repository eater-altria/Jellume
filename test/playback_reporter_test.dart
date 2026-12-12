import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/playback_reporter.dart';

import 'support/fixture_api.dart';

class _Api extends FixtureApi {
  final events = <String>[];
  final scopes = <RequestScope>[];
  final gate = Completer<void>();
  bool stallAll = false;

  @override
  Future<String> request(
    String method,
    String path, {
    Json params = const {},
    Object? body,
    RequestScope? scope,
    bool redirects = true,
    int maxBytes = 32 * 1024 * 1024,
  }) async {
    scopes.add(scope!);
    events.add(
      method == 'DELETE'
          ? '$path/${params['DeviceId']}/${params['PlaySessionId']}'
          : '$path/${object(body)['PositionTicks']}',
    );
    if (stallAll || events.length == 1) await gate.future;
    return '';
  }
}

void main() {
  Json at(int tick) => {'PositionTicks': tick, 'PlaySessionId': 'route'};
  const expected = [
    '/Sessions/Playing/0',
    '/Sessions/Playing/Progress/1000',
    '/Sessions/Playing/Stopped/1001',
    '/Videos/ActiveEncodings/device/route',
  ];

  for (final stalled in [false, true]) {
    testWidgets(
      'serial latest progress and idempotent finish, stalled=$stalled',
      (tester) async {
        final api = _Api()..stallAll = stalled;
        final reporter = PlaybackReporter(api)..start(() => at(0));
        for (var i = 1; i <= 1000; i++) {
          reporter.progress(at(i));
        }
        expect(api.events, [expected.first]);
        final done = reporter.finish(at(1001), encoded: true);
        expect(reporter.finish(at(2000), encoded: false), same(done));
        reporter.progress(at(2001));
        if (!stalled) api.gate.complete();
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        await done;
        expect(api.events, expected);
        if (stalled) {
          expect(api.scopes.every((scope) => scope.cancelled), isTrue);
          api.gate.complete();
        }
        await tester.pump(const Duration(seconds: 30));
        expect(api.events, expected);
      },
    );
  }

  testWidgets(
    'periodic progress uses fresh positions and stops on retirement',
    (tester) async {
      final api = _Api()..gate.complete();
      var position = 0;
      final reporter = PlaybackReporter(api)..start(() => at(position));
      await tester.pump();
      position = 1000;
      await tester.pump(const Duration(seconds: 10));
      await reporter.finish(at(1001), encoded: false);
      await tester.pump(const Duration(seconds: 10));
      expect(api.events, expected.take(3));
    },
  );

  testWidgets('a late start cannot block or replay subsequent progress', (
    tester,
  ) async {
    final api = _Api();
    final reporter = PlaybackReporter(api)..start(() => at(0));
    reporter.progress(at(1000));
    await tester.pump(const Duration(seconds: 8));
    expect(api.scopes.first.cancelled, isTrue);
    expect(api.events, expected.take(2));
    api.gate.completeError(const Cancelled());
    await tester.pump();
    await reporter.finish(at(1001), encoded: true);
    expect(api.events, expected);
  });

  test('unstarted transcode is cleaned without reporting playback', () async {
    final api = _Api()..gate.complete();
    await PlaybackReporter(api).finish(at(0), encoded: true);
    expect(api.events, [expected.last]);
  });
}
