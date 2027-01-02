import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/artwork_cache.dart';
import 'package:jellume/core/http_transport.dart';

const _timeout = Duration(seconds: 5);
const _a = '71e08517-e5f1-4b6e-9442-e5e73918c4c1';
const _b = 'a12e2d05-dcf3-46d6-ad5e-6edbb22b1ec2';

class _Fixture {
  final Directory root;
  final HttpServer server;
  final paths = <String>[];
  final _gates = <String, Completer<void>>{};
  final _started = <String, Completer<void>>{};
  final caches = <ArtworkCache>[];

  _Fixture(this.root, this.server) {
    server.listen((request) async {
      final path = request.uri.path;
      paths.add(path);
      final signal = _started.putIfAbsent(path, Completer<void>.new);
      if (!signal.isCompleted) signal.complete();
      try {
        await _gates[path]?.future;
        request.response.add([1, 2, 3]);
        await request.response.close();
      } on IOException {
        // Aborted transfer.
      }
    });
  }

  static Future<_Fixture> open() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final root = await Directory.systemTemp.createTemp('file-images-');
    final fixture = _Fixture(root, server);
    addTearDown(fixture.close);
    return fixture;
  }

  ArtworkCache create() {
    final cache = ArtworkCache(
      directory: () async => root,
      clientFactory: http.Client.new,
    );
    caches.add(cache);
    return cache;
  }

  String url(String path) => 'http://127.0.0.1:${server.port}$path';
  void hold(String path) => _gates[path] = Completer<void>();
  void release(String path) => _gates[path]!.complete();
  Future<void> started(String path) =>
      _started.putIfAbsent(path, Completer<void>.new).future.timeout(_timeout);
  Future<List<int>> load(
    ArtworkCache cache,
    String path, {
    String account = 'file:$_a',
    RequestScope? scope,
  }) async {
    final address = url(path);
    return cache.load(
      address,
      await cache.keyFor(address, account),
      scope: scope,
    );
  }

  Future<void> close() async {
    for (final gate in _gates.values) {
      if (!gate.isCompleted) gate.complete();
    }
    await server.close(force: true);
    for (final cache in caches) {
      await cache.clear();
    }
    await root.delete(recursive: true);
  }
}

void main() {
  test('cancelling the only subscriber releases the HTTP slot and drops queued prefetch', () async {
    final f = await _Fixture.open();
    final cache = f.create();
    final first = RequestScope();
    final queued = RequestScope();
    for (var i = 0; i < 4; i++) {
      f.hold('/$i');
    }
    final stopped = expectLater(
      f.load(cache, '/0', scope: first),
      throwsA(isA<Cancelled>()),
    );
    final active = [for (var i = 1; i < 4; i++) f.load(cache, '/$i')];
    await Future.wait([for (var i = 0; i < 4; i++) f.started('/$i')]);
    final dropped = expectLater(
      f.load(cache, '/queued', scope: queued),
      throwsA(isA<Cancelled>()),
    );
    final next = f.load(cache, '/next');
    // Drain the serialized disk lookups before cancelling the waiting reader.
    await cache.flush();
    await cache.flush();
    queued.cancel();
    await dropped.timeout(_timeout);
    first.cancel();
    await stopped.timeout(_timeout);
    expect(await next.timeout(_timeout), [1, 2, 3]);
    for (var i = 0; i < 4; i++) {
      f.release('/$i');
    }
    await Future.wait(active);
    expect(f.paths.contains('/queued'), false);
    expect((await cache.stats()).count, 4);
  });

  test(
    'UI subscriber retains shared transfer after prefetch cancellation',
    () async {
      final f = await _Fixture.open();
      final cache = f.create();
      f.hold('/shared');
      final scope = RequestScope();
      final stopped = expectLater(
        f.load(cache, '/shared', scope: scope),
        throwsA(isA<Cancelled>()),
      );
      await f.started('/shared');
      final url = f.url('/shared');
      final ui = cache.load(url, await cache.keyFor(url, 'file:$_a'));
      scope.cancel();
      await stopped.timeout(_timeout);
      f.release('/shared');
      expect(await ui, [1, 2, 3]);
      expect(await f.load(cache, '/shared'), [1, 2, 3]);
      expect(f.paths, ['/shared']);
    },
  );

  test(
    'source invalidation cancels pending bytes and preserves other accounts',
    () async {
      final f = await _Fixture.open();
      final cache = f.create();
      await f.load(cache, '/cached');
      await f.load(cache, '/cached', account: 'file:$_b');
      f.hold('/late');
      final retired = expectLater(
        f.load(cache, '/late'),
        throwsFormatException,
      );
      await f.started('/late');
      final survivor = f.load(cache, '/late', account: 'file:$_b');
      await cache.invalidateFileSource(_a);
      await retired.timeout(_timeout);
      f.release('/late');
      expect(await survivor, [1, 2, 3]);
      expect((await cache.stats()).count, 2);
      final count = f.paths.length;
      await f.load(cache, '/cached', account: 'file:$_b');
      expect(f.paths.length, count);
    },
  );

  test(
    'retiring a source during initialization prevents late downloads',
    () async {
      final f = await _Fixture.open();
      final directory = Completer<Directory>();
      final started = Completer<void>();
      final cache = ArtworkCache(
        directory: () {
          started.complete();
          return directory.future;
        },
        clientFactory: http.Client.new,
      );
      f.caches.add(cache);
      final cancelled = expectLater(
        f.load(cache, '/retired'),
        throwsA(isA<Cancelled>()),
      );
      await started.future.timeout(_timeout);
      final retained = cache.retainFileSources({_b});
      directory.complete(f.root);
      await retained;
      await cancelled.timeout(_timeout);
      expect(f.paths, isEmpty);
      expect((await cache.stats()).count, 0);
    },
  );

  test('retention survives restart without leaking source identities or discarding v1 keys', () async {
    final f = await _Fixture.open();
    final cache = f.create();
    const path = '/poster?api_key=fixture-secret';
    for (final account in ['file:$_a', 'file:$_b', 'legacy-account']) {
      await f.load(cache, path, account: account);
    }
    await cache.flush();
    final index = File('${f.root.path}/index.json');
    final raw = await index.readAsString();
    expect(jsonDecode(raw)['version'], 1);
    for (final secret in [
      _a,
      _b,
      'legacy-account',
      '127.0.0.1',
      'fixture-secret',
    ]) {
      expect(raw.contains(secret), false);
    }
    final restarted = f.create();
    await restarted.retainFileSources({_b});
    final again = f.create();
    expect((await again.stats()).count, 2);
    await f.load(again, path, account: 'file:$_b');
    await f.load(again, path, account: 'legacy-account');
    expect(f.paths.length, 3);
    await again.retainFileSources({});
    expect((await again.stats()).count, 1);
    await f.load(again, path, account: 'legacy-account');
    expect(f.paths.length, 3);
  });
}
