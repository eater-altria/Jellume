import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/connect/connect.dart';

import 'support/connect_fixture.dart';

void main() {
  connectTestBinding();
  for (final engine in ['node', 'chrome', 'webkit']) {
    test(
      'real encrypted Dart / $engine session with IME and state patches',
      () async {
        var approvals = 0;
        final tv = await connectFixture(
          host: true,
          approve: (request) async {
            expect(request.device.type, 'browser');
            expect(request.code, matches(r'^\d{6}$'));
            approvals++;
            return ConnectDecision.once;
          },
        );
        final received = <String>[];
        final input = <String, dynamic>{
          'inputSessionId': 'search1',
          'fieldType': 'search',
          'submitAction': 'search',
          'label': '输入片名',
          'currentText': '',
          'selection': {'base': 0, 'extent': 0},
          'revision': 0,
          'maxLength': 1024,
          'isSensitive': false,
        };
        final playback = <String, dynamic>{
          'playbackId': 'film1',
          'title': '岛屿',
          'playing': true,
          'rate': 1,
          'actions': [
            'playback.setPlaying',
            'playback.subtitle',
            'playback.seek',
          ],
          'positionMs': 360000,
          'durationMs': 7200000,
          'seekable': true,
          'subtitleTracks': [
            {'id': 'zh', 'label': '中文'},
          ],
          'subtitleId': 'off',
        };
        tv.publish('navigation', {
          'page': 'search',
          'actions': ['select', 'right', 'back'],
          'revision': 3,
        });
        tv.bind('navigation', (c) {
          expect(c.payload, {'key': 'right', 'revision': 3});
          tv.publish('input', input);
          return {};
        });
        tv.bind('input', (c) {
          final p = c.payload;
          received.add(c.action);
          expect(p['inputSessionId'], 'search1');
          expect(p['revision'], input['revision']);
          expect(p['text'], '紫罗兰🌸かな한국어');
          input['revision']++;
          input['owner'] = c.deviceId;
          input['currentText'] = p['text'];
          input['selection'] = p['selection'];
          if (c.action == 'input.edit') {
            tv.publish('input', input);
          } else {
            tv.publish('input', null);
            tv.publish('playback', playback);
          }
          return {'revision': input['revision']};
        });
        tv.bind('playback', (c) {
          received.add(c.action);
          expect(c.payload['playbackId'], 'film1');
          if (c.action == 'playback.setPlaying') {
            playback['playing'] = c.payload['playing'];
          } else {
            playback['subtitleId'] = c.payload['id'];
          }
          tv.publish('playback', playback);
          return {};
        });
        await tv.host.showPairing();
        final child = await Process.start('node', [
          engine == 'node'
              ? 'test/support/connect_channel.mjs'
              : 'test/support/connect_browser.mjs',
          engine,
        ]);
        addTearDown(() => child.kill());
        child.stdin.writeln(tv.host.link);
        await child.stdin.close();
        final errors = child.stderr.transform(utf8.decoder).join();
        final output = child.stdout.drain<void>();
        final code = await child.exitCode.timeout(const Duration(seconds: 25));
        await output;
        expect(code, 0, reason: await errors);
        expect(approvals, 1);
        expect(received, [
          'input.edit',
          'input.submit',
          'playback.setPlaying',
          if (engine != 'node') 'playback.subtitle',
        ]);
        expect(playback['playing'], false);
        if (engine != 'node') expect(playback['subtitleId'], 'zh');
        await tv.host.disable();
      },
      skip:
          engine != 'node' &&
              !Platform.environment.containsKey('JELLUME_PLAYWRIGHT')
          ? 'Set JELLUME_PLAYWRIGHT to run Chrome and WebKit'
          : false,
    );
  }
}
