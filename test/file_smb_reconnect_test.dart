import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/smb_provider.dart';
import 'package:jellume/core/http_transport.dart';

const _enabled = String.fromEnvironment('FILE_TEST_HOST') == '127.0.0.1';
const _fixturePort = 5445;
const _edge = 'edge/中文 #100% + &.bin';
const _movie = '影片 中文/Film.2024.mp4';

// A private forwarding socket for this test only. Drop both ends of every
// worker connection together, including any still waiting for connect().
class _Relay {
  _Relay(this._listener) {
    _listener.listen((client) {
      final task = _forward(client, _generation);
      _tasks.add(task);
      unawaited(task.whenComplete(() => _tasks.remove(task)));
    });
  }

  static Future<_Relay> start() async {
    final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    if (listener.port == _fixturePort) {
      await listener.close();
      fail('Fixture port is unavailable');
    }
    return _Relay(listener);
  }

  final ServerSocket _listener;
  final _sockets = <Socket>{};
  final _tasks = <Future<void>>{};
  int _generation = 0;
  int connections = 0;
  int get port => _listener.port;

  Future<void> _forward(Socket client, int generation) async {
    _sockets.add(client);
    Socket? upstream;
    try {
      upstream = await Socket.connect(
        InternetAddress.loopbackIPv4,
        _fixturePort,
        timeout: const Duration(seconds: 3),
      );
      if (generation != _generation) return;
      connections++;
      _sockets.add(upstream);
      final closed = Completer<void>();
      void finish() {
        if (!closed.isCompleted) closed.complete();
      }

      _pipe(client, upstream, finish, generation);
      _pipe(upstream, client, finish, generation);
      await closed.future;
    } on SocketException {
      // The provider sees the failed connection and owns recovery.
    } finally {
      client.destroy();
      upstream?.destroy();
      _sockets.remove(client);
      _sockets.remove(upstream);
    }
  }

  // Socket.destroy can cancel the peer's addStream subscription without
  // completing its future. End the pair on either socket's read-side EOF.
  void _pipe(
    Socket source,
    Socket target,
    void Function() finish,
    int generation,
  ) {
    target.done.ignore();
    source.listen(
      (bytes) {
        if (generation != _generation) return;
        try {
          target.add(bytes);
        } on SocketException {
          finish();
        }
      },
      onDone: finish,
      onError: (Object _) => finish(),
      cancelOnError: true,
    );
  }

  void cut() {
    _generation++;
    for (final socket in _sockets.toList()) {
      socket.destroy();
    }
  }

  Future<void> close() async {
    await _listener.close();
    cut();
    await Future.wait(_tasks.toList()).timeout(const Duration(seconds: 5));
  }
}

SmbProvider _provider(
  int port, {
  bool signing = false,
  bool encryption = false,
}) {
  final provider = SmbProvider(
    FileConnection.smb(
      host: '127.0.0.1',
      port: port,
      share: 'Media',
      username: 'fixture',
      password: 'fixture-pass',
      signing: signing,
      encryption: encryption,
      timeoutSeconds: 6,
    ),
  );
  addTearDown(provider.retire);
  return provider;
}

Future<void> _checkEdge(SmbProvider provider, RequestScope scope) async {
  final edge = await provider.stat(_edge, scope);
  expect(edge.size, 65537);
  expect(await provider.readRange(edge, 65533, 4, scope), [253, 254, 255, 33]);
}

void main() {
  test(
    'same SMB pool reads exact bytes after losing all TCP connections',
    () async {
      final relay = await _Relay.start();
      addTearDown(relay.close);
      final provider = _provider(relay.port);
      final scope = RequestScope();
      addTearDown(scope.cancel);
      final video = await provider.resolvePlaybackSource(_movie, scope);
      const start = 257;
      final length = (video.size! - start).clamp(0, 2 * 1024 * 1024);
      expect(length, greaterThan(128 * 1024));
      final expected = await provider.readRange(video, start, length, scope);
      final actual = Uint8List(length);
      var received = 0;
      int? beforeCut;

      Future<void> recover() async {
        // Prefer transparent handle recovery. If a transport error escapes
        // the pool, reopen only the missing suffix once on the same provider.
        for (var attempt = 0; attempt < 2; attempt++) {
          try {
            await for (final chunk in provider.openRead(
              video,
              scope,
              start: start + received,
              endExclusive: start + length,
            )) {
              actual.setRange(received, received + chunk.length, chunk);
              received += chunk.length;
              if (beforeCut == null) {
                expect(received, lessThan(length));
                beforeCut = relay.connections;
                relay.cut();
              }
            }
            break;
          } on FileFailure catch (error) {
            if (attempt != 0 ||
                beforeCut == null ||
                !error.retryable ||
                received >= length) {
              rethrow;
            }
          }
        }
        expect(received, length);
        // Do not include media bytes in assertion failures.
        expect(
          Iterable<int>.generate(length).every((i) => actual[i] == expected[i]),
          isTrue,
        );
        // Even if read-ahead covered the suffix, this needs a fresh socket.
        await _checkEdge(provider, scope);
        expect(beforeCut, isNotNull);
        expect(relay.connections - beforeCut!, inInclusiveRange(1, 6));
      }

      await recover().timeout(
        const Duration(seconds: 20),
        onTimeout: () {
          scope.cancel();
          fail('SMB recovery exceeded its deadline');
        },
      );
    },
    skip: !_enabled,
    timeout: const Timeout(Duration(seconds: 45)),
  );

  for (final (signing, encryption) in [
    (true, false),
    (false, true),
    (true, true),
  ]) {
    test('Samba fixture signing=$signing encryption=$encryption', () async {
      final provider = _provider(
        _fixturePort,
        signing: signing,
        encryption: encryption,
      );
      final scope = RequestScope();
      addTearDown(scope.cancel);
      await _checkEdge(provider, scope);
      final movie = await provider.resolvePlaybackSource(_movie, scope);
      expect(await provider.readRange(movie, 4, 4, scope), 'ftyp'.codeUnits);
    }, skip: !_enabled);
  }
}
