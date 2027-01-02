import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/connect/connect.dart';

import 'support/connect_fixture.dart';

void main() {
  connectTestBinding();

  test('cancel one media request before or after transmission without closing either session', () async {
    final tv = await connectFixture(host: true);
    final client = (await connectFixture()).client;
    final other = (await connectFixture()).client;
    for (final phone in [client, other]) {
      await tv.host.showPairing();
      await phone.pair(tv.host.link.toString());
    }
    final started = Completer<void>();
    final released = Completer<void>();
    final calls = <int>[];
    tv.bind('media', (command) async {
      final index = command.payload['i'] as int;
      calls.add(index);
      if (index == 2) {
        started.complete();
        await command.scope.whenCancelled;
        released.complete();
      }
      return {'index': index};
    });
    final cancelled = RequestScope()..cancel();
    await expectLater(
      client.sendScoped('media.play', {'i': 0}, cancelled),
      failsWith('cancelled'),
    );
    final queued = RequestScope();
    final first = client.sendScoped('media.play', {'i': 1}, queued);
    queued.cancel();
    await expectLater(first, failsWith('cancelled'));
    final running = RequestScope();
    final result = client.sendScoped('media.play', {'i': 2}, running);
    await started.future.timeout(const Duration(seconds: 3));
    expect(await other.send('media.detail', {'i': 3}), {'index': 3});
    running.cancel();
    await expectLater(result, failsWith('cancelled'));
    await released.future.timeout(const Duration(seconds: 3));
    // A late result for request 2 cannot complete a newer request.
    final complete = RequestScope();
    expect(await client.sendScoped('media.play', {'i': 4}, complete), {
      'index': 4,
    });
    complete.cancel();
    // The two rapid launches consume the launch budget. Reading the
    // current item still works immediately after the cancellation.
    expect(await client.send('media.current', {'i': 5}), {'index': 5});
    expect(calls, [2, 3, 4, 5]);
    expect(tv.host.onlineCount, 2);
  });

  test(
    'two controllers share authenticated state after the pairing route closes',
    () async {
      final approvals = <String>[];
      final tv = await connectFixture(
        host: true,
        approve: (request) async {
          approvals.add(request.code);
          return ConnectDecision.once;
        },
      );
      final a = (await connectFixture()).client;
      final b = (await connectFixture()).client;
      final calls = <String>[];
      final current = <String, dynamic>{
        'playbackId': 'film-1',
        'title': '远海之光',
        'positionMs': 300,
        'playing': true,
        'actions': ['playback.setPlaying', 'playback.seek'],
        'token': 'private-token',
        'url': 'http://localhost/relay',
        'audioTracks': [
          {'id': 'audio1', 'label': '中文', 'password': 'secret'},
        ],
      };
      tv.publish('playback', current);
      tv.bind('playback', (command) {
        calls.add(command.action);
        current.addAll(command.payload);
        tv.publish('playback', current);
        return {};
      });
      await tv.host.showPairing();
      expect(tv.host.listening, isTrue, reason: tv.host.errorCode);
      final link = tv.host.link!;
      expect(link.query, isEmpty);
      expect(link.fragment, hasLength(43));
      await a.pair('$link');
      expect(tv.host.link, isNull);
      tv.host.hidePairing();
      expect(a.state['playback']['playing'], isTrue);
      expect(
        jsonEncode(a.state),
        isNot(matches('private-token|localhost|password')),
      );
      await tv.host.showPairing();
      await b.pair(tv.host.link.toString());
      tv.host.hidePairing();
      expect(tv.host.onlineCount, 2);
      expect(approvals, hasLength(2));
      expect(approvals, everyElement(matches(r'^\d{6}$')));
      await a.send('playback.setPlaying', {
        'playbackId': 'film-1',
        'playing': false,
      });
      await until(() => b.state['playback']['playing'] == false);
      expect(calls, ['playback.setPlaying']);
      await b.send('playback.seek', {
        'playbackId': 'film-1',
        'positionMs': 41920,
      });
      await until(() => a.state['playback']['positionMs'] == 41920);
      expect(b.state['playback']['title'], '远海之光');
      await a.send('info.subscribe', {'enabled': true});
      expect(tv.technical.value, isTrue);
      tv.publish('technical', {
        'playbackId': 'film-1',
        'source': {'分辨率': '2160p', 'Address': 'private'},
      });
      await until(() => a.state.containsKey('technical'));
      expect(b.state.containsKey('technical'), isFalse);
      expect(jsonEncode(a.state), isNot(contains('private')));
      await a.disconnect();
      await until(() => tv.host.onlineCount == 1);
      expect(tv.technical.value, isFalse);
      expect(tv.observing.value, isTrue);
      expect(tv.state['playback']['positionMs'], 41920);
      await tv.host.disable();
      expect(tv.observing.value, isFalse);
      await until(() => !b.connected);
      await expectLater(
        Socket.connect(link.host, link.port),
        throwsA(isA<SocketException>()),
      );
    },
  );

  test(
    'input-only lease refuses control, configuration and physical-only prompts',
    () async {
      final tv = await connectFixture(
        host: true,
        approve: (_) async => ConnectDecision.inputOnly,
      );
      final client = (await connectFixture()).client;
      var calls = 0;
      tv.bind('navigation', (_) {
        calls++;
        return {};
      });
      tv.bind('input', (_) {
        calls++;
        return {'revision': 1};
      });
      tv.publish('input', {
        'inputSessionId': 'a',
        'fieldType': 'search',
        'currentText': '日本語',
        'isSensitive': false,
      });
      tv.publish('playback', {'title': 'private'});
      await tv.host.showPairing(inputOnly: true);
      await client.pair(tv.host.link.toString());
      expect(client.state.keys, ['input']);
      expect(client.permissions, {ConnectPermission.textInput});
      await expectLater(client.send('navigation.key'), failsWith('forbidden'));
      await expectLater(client.send('config.open'), failsWith('forbidden'));
      await expectLater(client.send('config.save'), failsWith('unsupported'));
      expect(calls, 0);
      final unblock = tv.blockRemote();
      await expectLater(client.send('input.submit'), failsWith('busy'));
      unblock();
      await client.send('input.submit', {'inputSessionId': 'a'});
      await until(() => !client.connected);
      expect(calls, 1);
      expect(tv.host.devices, isEmpty);
      await tv.host.disable();
    },
  );

  test('one QR cannot be claimed concurrently or reused', () async {
    final accepted = Completer<ConnectDecision>();
    final waiting = Completer<ConnectApproval>();
    final tv = await connectFixture(
      host: true,
      approve: (request) {
        waiting.complete(request);
        return accepted.future;
      },
    );
    final a = (await connectFixture()).client;
    final b = (await connectFixture()).client;
    await tv.host.showPairing();
    final link = tv.host.link.toString();
    final attempt = a.pair(link);
    final approval = await waiting.future;
    await until(() => a.code != null);
    expect(a.code, approval.code);
    await expectLater(b.pair(link), failsWith('expired'));
    accepted.complete(ConnectDecision.once);
    await attempt;
    await expectLater(b.pair(link), failsWith('expired'));
    expect(tv.host.onlineCount, 1);
    await tv.host.disable();
  });

  test(
    'remembered controllers authenticate again and revocation is immediate',
    () async {
      final saved = ConnectVault();
      final tv = await connectFixture(
        host: true,
        approve: (_) async => ConnectDecision.always,
      );
      final controller = await connectFixture(vault: saved);
      final phone = controller.client;
      await tv.host.showPairing();
      await phone.pair(tv.host.link.toString());
      final tvId = phone.device!.id;
      final id = tv.host.devices.single.id;
      expect(saved.values.keys, ['connect.controller.v1']);
      expect(
        controller.app.preferences.getKeys(),
        isNot(contains('connect.controller.v1')),
      );
      await tv.host.rename(id, '测试手机');
      await phone.rename(tvId, '客厅');
      await tv.host.grant(id, {ConnectPermission.navigation});
      await until(() => phone.permissions.length == 1);
      expect(phone.state.containsKey('playback'), isFalse);
      await expectLater(phone.send('playback.stop'), failsWith('forbidden'));
      await phone.disconnect();
      await phone.reconnect(tvId);
      expect(phone.device!.name, '客厅');
      expect(tv.host.devices.single.name, '测试手机');
      await tv.host.revoke(id);
      await until(() => phone.status == ConnectStatus.unauthorized);
      await tv.host.showPairing();
      await expectLater(phone.reconnect(tvId), failsWith('unauthorized'));
      expect(tv.host.onlineCount, 0);
      await phone.forget(tvId);
      expect(phone.devices, isEmpty);
      await tv.host.disable();
    },
  );

  test('expiry rotates QR, rejection never creates a device', () async {
    final tv = await connectFixture(
      host: true,
      pairing: const Duration(milliseconds: 650),
      approve: (_) async => ConnectDecision.deny,
    );
    final client = (await connectFixture()).client;
    await tv.host.showPairing();
    final old = tv.host.link;
    await until(() => tv.host.link != old);
    await expectLater(client.pair('$old'), throwsA(isA<ConnectFailure>()));
    await expectLater(
      client.pair(tv.host.link.toString()),
      failsWith('denied'),
    );
    expect(tv.host.devices, isEmpty);
    await tv.host.disable();
  });

  test(
    'host validates Host and Origin and serves only bundled resources',
    () async {
      final tv = await connectFixture(host: true);
      await tv.host.showPairing();
      final uri = Uri.parse(tv.host.link!.origin);
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      Future<int> load(String path, {String? host, String? origin}) async {
        final request = await http.getUrl(uri.resolve(path));
        if (host != null) request.headers.set('Host', host);
        if (origin != null) request.headers.set('Origin', origin);
        final response = await request.close();
        if (path == '/connected.webp') {
          expect(response.headers.contentType?.mimeType, 'image/webp');
        }
        await response.drain<void>();
        return response.statusCode;
      }

      for (final path in [
        '/connect',
        '/connect.css',
        '/connected.webp',
        '/connect.mjs',
        '/connect-channel.mjs',
        '/cipher.mjs',
        '/connect-crypto.mjs',
        '/strings.json',
      ]) {
        expect(await load(path), 200, reason: path);
      }
      expect(await load('/connect?ticket=fake'), 403);
      expect(await load('/connect', host: 'attacker.invalid'), 403);
      expect(await load('/connect', origin: 'null'), 403);
      expect(await load('/api'), 404);
      expect(await load('/app.mjs'), 404);
      final ws = uri.replace(scheme: 'ws', path: connectSocketPath);
      for (final origin in [null, 'http://example.invalid', 'null']) {
        await expectLater(
          WebSocket.connect('$ws', headers: {'Origin': ?origin}),
          throwsA(isA<WebSocketException>()),
        );
      }
      await tv.host.disable();
    },
  );
}
