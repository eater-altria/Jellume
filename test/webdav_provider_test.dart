import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/webdav_provider.dart';
import 'package:jellume/core/http_transport.dart';

const _video = RemoteFile(
  path: 'a.mp4',
  size: 6,
  isDirectory: false,
  etag: '"v1"',
);
Matcher _failure(FileError code) =>
    throwsA(isA<FileFailure>().having((f) => f.code, 'code', code));

Future<String> _server(FutureOr<void> Function(HttpRequest r) handler) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((r) async {
    await r.drain<void>();
    await handler(r);
    await r.response.close();
  });
  return 'http://127.0.0.1:${server.port}';
}

WebDavProvider _provider(String origin, {bool auth = false, String root = ''}) {
  final p = WebDavProvider(
    FileConnection.webDav(
      address: '$origin/web/dav/',
      root: root,
      username: auth ? 'fixture' : '',
      password: auth ? 'fixture-pass' : '',
    ),
  );
  addTearDown(p.disconnect);
  return p;
}

String _entry(String href, {bool folder = false}) {
  final kind = folder ? '<d:collection/>' : '';
  return '''
<d:response><d:href>$href</d:href>
<d:propstat><d:status>HTTP/1.1 404 Missing</d:status><d:prop><d:getetag/></d:prop></d:propstat>
<d:propstat><d:prop>
<d:resourcetype>$kind</d:resourcetype>
<d:getcontentlength>6</d:getcontentlength>
<d:getetag>&quot;v1&quot;</d:getetag></d:prop>
<d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>''';
}

void _xml(HttpRequest r, String body) {
  r.response.statusCode = 207;
  r.response.add(
    utf8.encode('<d:multistatus xmlns:d="DAV:">$body</d:multistatus>'),
  );
}

void _challenge(HttpRequest r, [String challenge = 'Basic realm="media"']) {
  r.response.statusCode = 401;
  r.response.headers.set('WWW-Authenticate', challenge);
}

void main() {
  const deadline = Duration(seconds: 3);
  test('resource IDs identify directory aliases without persisting a URI', () async {
    const id = 'urn:uuid:a3bccdc8-7eb2-4a27-b107-11c9a4297c35';
    final p = _provider(
      await _server((r) {
        final entries = ['A', 'B'].map(
          (name) => _entry('/web/dav/$name/', folder: true).replaceFirst(
            '<d:getcontentlength>',
            '<d:resource-id><d:href>$id</d:href></d:resource-id><d:getcontentlength>',
          ),
        );
        _xml(r, _entry(r.uri.path, folder: true) + entries.join());
      }),
    );
    final entries = await p.listDirectory('', RequestScope());
    expect(entries.length, 2);
    expect(entries.first.remoteId, sha256.convert(utf8.encode(id)).toString());
    expect(entries.first.remoteId, entries.last.remoteId);
  });
  for (final digest in [false, true]) {
    test('reauthenticate a trailing slash redirect (digest=$digest)', () async {
      final codes = <int>[];
      final p = _provider(
        await _server((r) {
          expect(r.method, 'PROPFIND');
          expect(r.headers.value('depth'), '0');
          final header = r.headers.value('authorization');
          if (header == null) {
            _challenge(
              r,
              digest
                  ? 'Digest realm="media", nonce="n", qop="auth"'
                  : 'Basic realm="media"',
            );
          } else {
            if (digest) {
              expect(header, contains('uri="${r.uri.path}"'));
            } else {
              expect(header, startsWith('Basic '));
            }
            if (!r.uri.path.endsWith('/')) {
              r.response.statusCode = 301;
              r.response.headers.set('location', '/web/dav/dir/');
            } else {
              _xml(r, _entry(r.uri.path, folder: true));
            }
          }
          codes.add(r.response.statusCode);
        }),
        auth: true,
      );
      expect((await p.stat('dir', RequestScope())).isDirectory, isTrue);
      expect(codes, [401, 301, 401, 207]);
    });
  }

  test('range at 4 GiB keeps all offset bits on the wire', () async {
    final p = _provider(
      await _server((r) {
        expect(r.headers.value('range'), 'bytes=4294967296-4294967298');
        r.response.statusCode = 206;
        r.response.headers.set(
          'content-range',
          'bytes 4294967296-4294967298/4294967299',
        );
        r.response.add(ascii.encode('end'));
      }),
    );
    const file = RemoteFile(
      path: 'large.bin',
      size: (1 << 32) + 3,
      isDirectory: false,
    );
    expect(
      await p.readRange(file, 1 << 32, 3, RequestScope()),
      ascii.encode('end'),
    );
  });

  test('distant seek rejected on 200 before reading any body', () async {
    const size = (8 << 30) + 16;
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final closed = Completer<void>();
    server.listen((socket) {
      addTearDown(socket.destroy);
      var request = '';
      socket.listen((bytes) {
        request += ascii.decode(bytes);
        if (!request.contains('\r\n\r\n')) return;
        expect(
          request.toLowerCase(),
          contains('range: bytes=8589934592-8589934607'),
        );
        socket.write('HTTP/1.1 200 OK\r\nContent-Length: $size\r\n\r\n');
      }, onDone: closed.complete);
    });
    final p = _provider('http://127.0.0.1:${server.port}');
    const file = RemoteFile(path: 'large.bin', size: size, isDirectory: false);
    await expectLater(
      p.readRange(file, 8 << 30, 16, RequestScope()).timeout(deadline),
      _failure(FileError.rangeUnsupported),
    );
    await closed.future.timeout(deadline);
  });

  for (final probe in [false, true]) {
    test(
      'temporary ${probe ? "GET" : "HEAD"} metadata stays at storage origin',
      () async {
        final storage = await _server((r) {
          expect(r.method, probe ? 'GET' : 'HEAD');
          r.response.headers.set('etag', '"storage"');
          r.response.headers.set(
            'last-modified',
            HttpDate.format(DateTime.utc(2020)),
          );
          if (probe) {
            r.response.statusCode = 206;
            r.response.headers.set('content-range', 'bytes 0-0/6');
            r.response.add([0]);
          } else {
            r.response.contentLength = 6;
          }
        });
        final p = _provider(
          await _server((r) {
            if (r.method == 'PROPFIND') {
              _xml(
                r,
                _entry(r.uri.path).replaceFirst(
                  '<d:getcontentlength>6</d:getcontentlength>',
                  '',
                ),
              );
            } else if (r.method == 'HEAD' && probe) {
              r.response.statusCode = 405;
            } else if (r.method == 'HEAD' ||
                r.headers.value('range') == 'bytes=0-0') {
              r.response.statusCode = 307;
              r.response.headers.set(
                'location',
                '$storage/tmp?token=ephemeral',
              );
            } else {
              expect(r.headers.value('if-match'), '"v1"');
              r.response.add([0, 1, 2, 3, 4, 5]);
            }
          }),
        );
        final file = await p.stat('a.mp4', RequestScope());
        expect(file.etag, '"v1"');
        expect(file.modified, isNull);
        expect(file.size, 6);
        expect(await p.readRange(file, 1, 2, RequestScope()), [1, 2]);
      },
    );
  }

  for (final tag in [
    'href',
    'status',
    'getcontentlength',
    'getlastmodified',
    'getetag',
  ]) {
    test('mixed content in DAV $tag invalidates entire listing', () async {
      final p = _provider(
        await _server((r) {
          var child = _entry('/web/dav/other.mp4');
          if (tag == 'getlastmodified') {
            child = child.replaceFirst(
              '<d:prop>',
              '<d:prop><d:getlastmodified>date</d:getlastmodified>',
            );
          }
          child = child.replaceFirst('<d:$tag>', '<d:$tag>/web/dav/real<x/>');
          _xml(r, _entry(r.uri.path, folder: true) + child);
        }),
      );
      await expectLater(
        p.listDirectory('', RequestScope()),
        _failure(FileError.malformed),
      );
    });
  }

  test(
    'large listing slots bound downloads and cancel queued and parsing work',
    () async {
      Future<void> until(bool Function() ready) async {
        final timer = Stopwatch()..start();
        while (!ready()) {
          if (timer.elapsed > deadline) {
            fail('stalled listing work: ${WebDavProvider.listingWork}');
          }
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
      }

      final release = Completer<void>();
      final body = List.generate(
        8000,
        (i) => _entry('/web/dav/large/$i.mp4'),
      ).join();
      final p = _provider(
        await _server((r) async {
          final self = _entry(r.uri.path, folder: true);
          if (r.uri.path.endsWith('/large/')) {
            _xml(r, self + body);
          } else if (r.uri.path.endsWith('/fresh/')) {
            _xml(r, self + _entry('/web/dav/fresh/ok.mp4'));
          } else {
            r.response.statusCode = 207;
            r.response.bufferOutput = false;
            r.response.add(List.filled(80000, 32));
            await r.response.flush();
            await release.future;
          }
        }),
      );
      final blocked = RequestScope(),
          queued = RequestScope(),
          active = RequestScope();
      Future<void> cancelled(String path, RequestScope scope) =>
          expectLater(p.listDirectory(path, scope), throwsA(isA<Cancelled>()));
      try {
        final first = cancelled('a', blocked), second = cancelled('b', blocked);
        await until(() => WebDavProvider.listingWork.active == 2);
        final third = cancelled('c', queued);
        await until(() => WebDavProvider.listingWork.waiting == 1);
        expect(WebDavProvider.listingWork.active, 2);
        queued.cancel();
        await third.timeout(deadline);
        await until(() => WebDavProvider.listingWork.waiting == 0);
        blocked.cancel();
        await Future.wait([first, second]).timeout(deadline);
        await until(() => WebDavProvider.listingWork.active == 0);
        final parsing = cancelled('large', active);
        await until(() => WebDavProvider.listingWork.parsing == 1);
        active.cancel();
        await parsing.timeout(deadline);
        await until(() => WebDavProvider.listingWork.active == 0);
        expect(WebDavProvider.listingWork.parsing, 0);
        expect(
          (await p.listDirectory('fresh', RequestScope())).single.name,
          'ok.mp4',
        );
      } finally {
        queued.cancel();
        blocked.cancel();
        active.cancel();
        release.complete();
      }
    },
  );
  test('paused consumer can cancel before the next block', () async {
    final ready = Completer<List<int>>();
    final release = Completer<void>();
    final ports = <int>[];
    final p = _provider(
      await _server((r) async {
        ports.add(r.connectionInfo!.remotePort);
        if (r.headers.value('range') != null) {
          r.response.statusCode = 206;
          r.response.headers.set('content-range', 'bytes 2-3/6');
          r.response.add([2, 3]);
          return;
        }
        // flush() alone leaves tiny chunks inside dart:io's output buffer.
        r.response.bufferOutput = false;
        r.response.add([0, 1]);
        await r.response.flush();
        await release.future;
      }),
    );
    final scope = RequestScope();
    late StreamSubscription<List<int>> subscription;
    subscription = p.openRead(_video, scope).listen((bytes) {
      subscription.pause();
      ready.complete(bytes);
    }, onError: ready.completeError);
    try {
      expect(await ready.future.timeout(deadline), [0, 1]);
      expect(subscription.isPaused, isTrue);
      expect(await p.readRange(_video, 2, 2, scope).timeout(deadline), [2, 3]);
      await subscription.cancel().timeout(deadline);
      expect(scope.cancelled, isFalse);
      expect(await p.readRange(_video, 2, 2, scope).timeout(deadline), [2, 3]);
      expect(ports[0], isNot(ports[1]));
      expect(ports[2], ports[1]);
    } finally {
      release.complete();
      await subscription.cancel();
    }
  });

  test(
    'paused stream resumes at the next byte without dropping data',
    () async {
      final start = Completer<void>(), sent = Completer<void>();
      final p = _provider(
        await _server((r) async {
          r.response.bufferOutput = false;
          r.response.add([0, 1]);
          await r.response.flush();
          await start.future;
          r.response.add([2, 3, 4, 5]);
          await r.response.flush();
          sent.complete();
        }),
      );
      final bytes = <int>[];
      final done = Completer<void>();
      late StreamSubscription<List<int>> sub;
      sub = p
          .openRead(_video, RequestScope())
          .listen(
            (chunk) {
              bytes.addAll(chunk);
              if (!start.isCompleted) {
                sub.pause();
                start.complete();
              }
            },
            onError: done.completeError,
            onDone: done.complete,
          );
      try {
        await sent.future.timeout(deadline);
        expect(bytes, [0, 1]);
        expect(sub.isPaused, isTrue);
        sub.resume();
        await done.future.timeout(deadline);
        expect(bytes, [0, 1, 2, 3, 4, 5]);
      } finally {
        if (!start.isCompleted) start.complete();
        await sub.cancel();
      }
    },
  );

  test(
    'disconnect closes a stalled socket and rejects subsequent reads',
    () async {
      final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(listener.close);
      final closed = Completer<void>();
      listener.listen((socket) {
        addTearDown(socket.destroy);
        var sent = false;
        socket.listen((_) {
          if (sent) return;
          sent = true;
          socket.write('HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nab');
        }, onDone: closed.complete);
      });
      final p = _provider('http://127.0.0.1:${listener.port}');
      final scope = RequestScope();
      final iterator = StreamIterator(p.openRead(_video, scope));
      expect(await iterator.moveNext().timeout(deadline), isTrue);
      expect(iterator.current, [97, 98]);
      final check = expectLater(iterator.moveNext(), throwsA(isA<Cancelled>()));
      await p.disconnect();
      await check.timeout(deadline);
      await closed.future.timeout(deadline);
      expect(scope.cancelled, isFalse);
      await expectLater(
        p.readRange(_video, 0, 1, scope),
        throwsA(isA<Cancelled>()),
      );
    },
  );

  test(
    'truncated 206 fails and a retry starts on a fresh connection',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      var connections = 0;
      server.listen((socket) {
        final attempt = ++connections;
        addTearDown(socket.destroy);
        var request = '';
        socket.listen((data) async {
          request += ascii.decode(data);
          if (!request.contains('\r\n\r\n')) return;
          expect(request.toLowerCase(), contains('range: bytes=2-4'));
          socket.write(
            'HTTP/1.1 206 Partial Content\r\n'
            'Content-Range: bytes 2-4/6\r\nContent-Length: 3\r\n\r\n',
          );
          socket.add(attempt == 1 ? [2] : [2, 3, 4]);
          await socket.close();
        });
      });
      final p = _provider('http://127.0.0.1:${server.port}');
      final scope = RequestScope();
      await expectLater(
        p.readRange(_video, 2, 3, scope).timeout(deadline),
        _failure(FileError.disconnected),
      );
      expect(await p.readRange(_video, 2, 3, scope).timeout(deadline), [
        2,
        3,
        4,
      ]);
      expect(connections, 2);
    },
  );

  test('complete authenticated listings reuse a TCP connection', () async {
    final ports = <int>[];
    final p = _provider(
      await _server((r) {
        ports.add(r.connectionInfo!.remotePort);
        if (r.headers.value('authorization') == null) {
          r.response.contentLength = 0;
          _challenge(r);
          return;
        }
        _xml(r, _entry(r.uri.path, folder: true));
      }),
      auth: true,
    );
    await p.testConnection(RequestScope());
    expect(ports, hasLength(4));
    expect(ports.toSet(), hasLength(1));
  });

  test(
    'reject unsafe redirect destinations before sending a second request',
    () async {
      final targets = [
        '/web/dav/%2e%2e/out',
        'https://user@example.invalid/path',
        'http://other.invalid/path',
        'https://169.254.169.254/path',
      ];
      final p = _provider(
        await _server((r) {
          r.response.statusCode = 307;
          r.response.headers.set('location', targets.removeAt(0));
        }),
        auth: true,
      );
      for (var i = 0; i < 4; i++) {
        await expectLater(
          p.readRange(_video, 0, 2, RequestScope()),
          _failure(FileError.unsafePath),
        );
      }
    },
  );

  test('reject unsupported and repeated authentication challenges', () async {
    var calls = 0;
    final p = _provider(
      await _server((r) {
        _challenge(r, calls++ == 0 ? 'Negotiate' : 'Basic realm="dav"');
      }),
      auth: true,
    );
    await expectLater(
      p.stat('', RequestScope()),
      _failure(FileError.unsupportedAuth),
    );
    await expectLater(
      p.stat('', RequestScope()),
      _failure(FileError.authentication),
    );
    expect(calls, 3);
  });

  test(
    'anonymous Depth 0 and 1 retain prefix and decode exactly once',
    () async {
      final origin = await _server((r) {
        expect(r.method, 'PROPFIND');
        expect(r.headers.value('authorization'), isNull);
        expect(r.uri.pathSegments, ['web', 'dav', 'space +', '']);
        final depth = r.headers.value('depth');
        final self = _entry(r.uri.path, folder: true);
        final child = _entry('${r.uri.path}%E4%B8%AD%20%23%25%2B.mp4');
        _xml(r, depth == '0' ? self : '$child$self$child');
      });
      final p = _provider(origin, root: 'space +');
      final scope = RequestScope();
      await p.connect(scope);
      final f = (await p.listDirectory('', scope)).single;
      expect(f.name, '中 #%+.mp4');
      expect(f.etag, '"v1"');
      expect(f.size, 6);
    },
  );

  test('large multistatus parsed away from UI', () async {
    final p = _provider(
      await _server((r) {
        _xml(
          r,
          _entry(r.uri.path, folder: true) +
              List.generate(1200, (i) => _entry('/web/dav/$i.mp4')).join(),
        );
      }),
    );
    expect(await p.listDirectory('', RequestScope()), hasLength(1200));
  });

  for (final raw in [
    '/web/dav/../out',
    '/web/dav/%2E%2e/out',
    '/web/dav/a%252fb',
    '/web/dav2/x',
    '/web/dav/a/b',
    'http://other.invalid/web/dav/x',
    '/web/dav/x?q=1',
  ]) {
    test('reject unsafe href $raw', () async {
      final p = _provider(
        await _server(
          (r) => _xml(r, _entry(r.uri.path, folder: true) + _entry(raw)),
        ),
      );
      await expectLater(
        p.listDirectory('', RequestScope()),
        _failure(FileError.unsafePath),
      );
    });
  }

  test('malformed, deep and entity-bearing XML fail closed', () async {
    final bodies = ['<bad>', ('<x>' * 40) + ('</x>' * 40), '<!DOCTYPE x>'];
    final p = _provider(await _server((r) => _xml(r, bodies.removeAt(0))));
    for (final code in [
      FileError.malformed,
      FileError.tooLarge,
      FileError.malformed,
    ]) {
      await expectLater(p.listDirectory('', RequestScope()), _failure(code));
    }
  });

  test(
    'Basic signed redirect never forwards credentials or validator',
    () async {
      var calls = 0;
      final cdn = await _server((r) {
        calls++;
        expect(r.uri.query, 'signed=temporary');
        expect(r.headers.value('authorization'), isNull);
        expect(r.headers.value('if-match'), isNull);
        expect(r.headers.value('range'), 'bytes=2-4');
        r.response.statusCode = 206;
        r.response.headers.set('content-range', 'bytes 2-4/6');
        r.response.add([2, 3, 4]);
      });
      final p = _provider(
        await _server((r) {
          final auth = r.headers.value('authorization');
          if (auth == null) {
            _challenge(r);
            return;
          }
          expect(
            auth,
            'Basic ${base64Encode(utf8.encode('fixture:fixture-pass'))}',
          );
          expect(r.headers.value('if-match'), '"v1"');
          r.response.statusCode = 302;
          r.response.headers.set('Location', '$cdn/temporary?signed=temporary');
        }),
        auth: true,
      );
      expect(await p.readRange(_video, 2, 3, RequestScope()), [2, 3, 4]);
      expect(calls, 1);
    },
  );

  for (final algorithm in ['MD5', 'SHA-256']) {
    test('Digest $algorithm qop auth computes challenge response', () async {
      final p = _provider(
        await _server((r) {
          final auth = r.headers.value('authorization');
          if (auth == null) {
            _challenge(
              r,
              'Digest realm="a,b", nonce="n", algorithm=$algorithm, qop="auth,auth-int"',
            );
            return;
          }
          expect(auth, startsWith('Digest '));
          String h(String s) => (algorithm == 'MD5' ? md5 : sha256)
              .convert(utf8.encode(s))
              .toString();
          final cnonce = RegExp(r'cnonce="([^"]+)"').firstMatch(auth)![1]!;
          final a = h('fixture:a,b:fixture-pass');
          final b = h('GET:/web/dav/a.mp4');
          final expected = h('$a:n:00000001:$cnonce:auth:$b');
          expect(auth, contains('response="$expected"'));
          r.response.add([0, 1, 2, 3, 4, 5]);
        }),
        auth: true,
      );
      expect(await p.readRange(_video, 2, 3, RequestScope()), [2, 3, 4]);
    });
  }

  test(
    'HEAD fallback and sequential 200 return precisely requested bytes',
    () async {
      final p = _provider(
        await _server((r) {
          switch (r.method) {
            case 'PROPFIND':
              r.response.statusCode = 405;
            case 'HEAD':
              r.response.contentLength = 6;
            case 'GET':
              r.response.add([0, 1, 2, 3, 4, 5]);
            default:
              fail(r.method);
          }
        }),
      );
      final file = await p.stat('a.mp4', RequestScope());
      expect(file.size, 6);
      expect(await p.readRange(file, 4, 2, RequestScope()), [4, 5]);
    },
  );

  test('invalid ranges, changed file, encoding and denied response', () async {
    final cases = [
      (206, 'bytes 0-1/6', FileError.invalidRange),
      (206, 'bytes 1-2/9', FileError.changed),
      (416, 'bytes */6', FileError.invalidRange),
      (416, 'bytes */4', FileError.changed),
      (412, '', FileError.changed),
      (403, '', FileError.permission),
      (401, '', FileError.authentication),
      (404, '', FileError.notFound),
      (200, '', FileError.malformed),
    ];
    var i = 0;
    final p = _provider(
      await _server((r) {
        final (status, range, _) = cases[i++];
        r.response.statusCode = status;
        if (range.isNotEmpty) r.response.headers.set('Content-Range', range);
        if (status == 200) r.response.headers.set('Content-Encoding', 'gzip');
        r.response.add([0, 1]);
      }),
    );
    for (final c in cases) {
      await expectLater(
        p.readRange(_video, 1, 2, RequestScope()),
        _failure(c.$3),
      );
    }
  });

  test('cancel before headers and disconnect', () async {
    final waiting = Completer<void>();
    final released = Completer<void>();
    final p = _provider(
      await _server((r) async {
        waiting.complete();
        await released.future;
      }),
    );
    final scope = RequestScope();
    final check = expectLater(
      p.readRange(_video, 1, 2, scope),
      throwsA(isA<Cancelled>()),
    );
    await waiting.future;
    scope.cancel();
    await check.timeout(const Duration(seconds: 2));
    released.complete();
    await p.disconnect();
    await expectLater(p.stat('', RequestScope()), throwsA(isA<Cancelled>()));
  });
}
