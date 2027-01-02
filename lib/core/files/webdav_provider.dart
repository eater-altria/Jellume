import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:xml/xml_events.dart';

import '../http_transport.dart';
import '../network_proxy.dart';
import '../strm_playback.dart';
import 'file_source.dart';

part 'webdav_auth.dart';
part 'webdav_listing.dart';

Never _fail(FileError code) => throw FileFailure(code);

Never _status(int status) => _fail(switch (status) {
  401 => FileError.authentication,
  403 => FileError.permission,
  404 || 410 => FileError.notFound,
  412 => FileError.changed,
  416 => FileError.invalidRange,
  408 || 504 => FileError.timeout,
  >= 500 || 429 => FileError.unavailable,
  _ => FileError.malformed,
});

const _properties = '''<?xml version="1.0" encoding="utf-8"?>
<propfind xmlns="DAV:"><prop><resourcetype/><getcontentlength/>
<getlastmodified/><getetag/><resource-id/></prop></propfind>''';

class WebDavProvider extends FileSystemProvider {
  WebDavProvider(super.connection);

  final _lifetime = RequestScope();
  final _pool = _DavPool();
  static const _maxSequentialSkip = 1024 * 1024;

  @visibleForTesting
  static ({int active, int waiting, int parsing}) get listingWork => (
    active: _LargeListings.slots.length,
    waiting: _LargeListings.waiting,
    parsing: _LargeListings.parsing,
  );

  @override
  Future<void> disconnect() async {
    _lifetime.cancel();
    _pool.close();
  }

  Uri _uri(String path, {bool directory = false}) {
    final base = connection.endpoint;
    if (connection.protocol != FileProtocol.webdav ||
        !{'http', 'https'}.contains(base.scheme) ||
        base.host.isEmpty ||
        base.userInfo.isNotEmpty ||
        base.hasQuery ||
        base.hasFragment) {
      _fail(FileError.invalidAddress);
    }
    final parts = [
      ..._segments(base.path),
      ...RemotePath.segments(connection.root),
      ...RemotePath.segments(path),
    ];
    return base.replace(
      pathSegments: [...parts, if (directory || path.isEmpty) ''],
    );
  }

  @override
  Future<void> connect(RequestScope scope) async {
    if (!(await stat('', scope)).isDirectory) _fail(FileError.notFound);
  }

  Future<T> _run<T>(
    RequestScope scope,
    Future<T> Function(_Exchange) action,
  ) async {
    final op = _Exchange(
      connection,
      RequestScope.linked([scope, _lifetime]),
      _pool,
    );
    try {
      op.scope.check();
      final result = await Future.any<T>([
        action(op),
        op.scope.whenCancelled.then<T>((_) => throw const Cancelled()),
      ]);
      op.scope.check();
      return result;
    } catch (e) {
      op.scope.check();
      if (e is Cancelled || e is FileFailure) rethrow;
      if (e is TimeoutException) _fail(FileError.timeout);
      if (e is TlsException) _fail(FileError.certificate);
      if (e is SocketException || e is HttpException) {
        _fail(FileError.disconnected);
      }
      _fail(FileError.malformed);
    } finally {
      op.close();
    }
  }

  @override
  Future<List<RemoteFile>> listDirectory(String path, RequestScope scope) =>
      _run(scope, (op) => _propertiesFor(op, path, true));

  Future<List<RemoteFile>> _propertiesFor(
    _Exchange op,
    String path,
    bool list,
  ) async {
    final uri = _uri(path, directory: list);
    final response = await op.send('PROPFIND', uri, depth: list ? 1 : 0);
    if (!list && (response.statusCode == 405 || response.statusCode == 501)) {
      return [];
    }
    if (response.statusCode != 207) _status(response.statusCode);
    const limit = 16 * 1024 * 1024;
    if (response.contentLength > limit) _fail(FileError.tooLarge);
    final chunks = <Uint8List>[];
    final small = BytesBuilder();
    int received = 0;
    final timer = Stopwatch()..start();
    Completer<void>? slot;
    try {
      await for (final b in response.timeout(connection.timeout)) {
        op.scope.check();
        if (timer.elapsed > connection.timeout * 3) _fail(FileError.timeout);
        received += b.length;
        if (received > limit) _fail(FileError.tooLarge);
        if (slot == null && received >= 65536) {
          slot = await _LargeListings.acquire(op.scope);
          op.scope.check();
        }
        // Coalesce tiny fragments to keep the chunk table bounded even
        // when the peer sends a single byte per HTTP chunk.
        if (b is Uint8List && b.length >= 4096) {
          if (small.isNotEmpty) chunks.add(small.takeBytes());
          chunks.add(b);
        } else {
          small.add(b);
          if (small.length >= 4096) chunks.add(small.takeBytes());
        }
      }
      op.recycle();
      op.scope.check();
      if (small.isNotEmpty) chunks.add(small.takeBytes());
      final input = _Listing(uri, path, list);
      if (slot == null) {
        final bytes = BytesBuilder(copy: false);
        chunks.forEach(bytes.add);
        return input.parse(bytes.takeBytes());
      }
      // Assemble the document once, directly into transferable storage.
      final body = TransferableTypedData.fromList(chunks);
      chunks.clear();
      return await _LargeListings.parse(input, body, op.scope);
    } finally {
      if (slot != null) _LargeListings.release(slot);
    }
  }

  @override
  Future<RemoteFile> stat(String path, RequestScope scope) => _run(scope, (
    op,
  ) async {
    final entry = (await _propertiesFor(op, path, false)).firstOrNull;
    if (entry != null && (entry.isDirectory || entry.size != null)) {
      return entry;
    }
    final uri = _uri(path);
    final head = await op.send('HEAD', uri);
    if (!{200, 405, 501}.contains(head.statusCode)) _status(head.statusCode);
    var size = head.statusCode == 200 ? head.contentLength : -1;
    HttpHeaders? original = op.originalResource && head.statusCode == 200
        ? head.headers
        : null;
    await head.drain<void>().timeout(connection.timeout);
    op.recycle();
    if (size < 0) {
      final probe = await op.send('GET', uri, range: 'bytes=0-0');
      if (op.originalResource && probe.statusCode != 416) {
        original = probe.headers;
      }
      size = switch (probe.statusCode) {
        206 => _bounds(probe, 0, 1, null).total,
        200 => probe.contentLength,
        416 when probe.headers.value('content-range') == 'bytes */0' => 0,
        _ => _status(probe.statusCode),
      };
    }
    return RemoteFile(
      path: path,
      isDirectory: false,
      size: size < 0 ? null : size,
      modified: _modified(original?.value('last-modified')) ?? entry?.modified,
      etag: _tag(original?.value('etag')) ?? entry?.etag,
    );
  });

  @override
  Stream<List<int>> openRead(
    RemoteFile file,
    RequestScope scope, {
    int start = 0,
    int? endExclusive,
  }) {
    // Cancel an outstanding openUrl/close even before the first data event.
    late StreamController<List<int>> output;
    late final local = RequestScope.linked([scope, _lifetime]);
    Completer<void>? paused;
    void resume() {
      paused?.complete();
      paused = null;
    }

    Future<void> pump() async {
      try {
        await _run<void>(local, (op) async {
          op.scope.whenCancelled.then((_) => resume());
          final stop = endExclusive ?? file.size;
          if (file.isDirectory ||
              start < 0 ||
              (stop != null &&
                  (start > stop || (file.size != null && stop > file.size!)))) {
            _fail(FileError.invalidRange);
          }
          if (start == stop) return;
          final range = start == 0 && endExclusive == null
              ? null
              : 'bytes=$start-${stop == null ? '' : (stop - 1).toString()}';
          final response = await op.send(
            'GET',
            _uri(file.path),
            range: range,
            tag: _tag(file.etag),
          );
          final headers = response.headers;
          final current = _tag(headers.value('etag'));
          if (op.originalResource &&
              (response.statusCode == 200 || response.statusCode == 206) &&
              current != null &&
              _tag(file.etag) != null &&
              current != file.etag) {
            _fail(FileError.changed);
          }
          var skip = 0;
          var until = stop;
          if (response.statusCode == 206 && range != null) {
            until = _bounds(response, start, stop, file.size).end;
          } else if (response.statusCode == 200) {
            // Sequential-only NAS: discard the prefix under backpressure.
            if (response.contentLength >= 0) {
              if (file.size != null && file.size != response.contentLength) {
                _fail(FileError.changed);
              }
              if ((stop ?? start) > response.contentLength) {
                _fail(FileError.invalidRange);
              }
              until ??= response.contentLength;
            }
            if (start > _maxSequentialSkip) _fail(FileError.rangeUnsupported);
            skip = start;
          } else if (response.statusCode == 416) {
            final m = RegExp(r'^bytes \*/(\d+)$')
                .firstMatch(headers.value('content-range') ?? '');
            if (m == null) _fail(FileError.malformed);
            if (file.size != null && int.parse(m[1]!) != file.size) {
              _fail(FileError.changed);
            }
            _fail(FileError.invalidRange);
          } else {
            _status(response.statusCode);
          }
          final type = headers.contentType?.mimeType;
          if (type == 'text/html' || type == 'multipart/byteranges') {
            _fail(FileError.malformed);
          }
          int? remaining = until == null ? null : until - start;
          var complete = true;
          await for (final chunk in response.timeout(connection.timeout)) {
            op.scope.check();
            while (paused != null) {
              await paused!.future;
              op.scope.check();
            }
            if (skip >= chunk.length) {
              skip -= chunk.length;
              continue;
            }
            final count = min(chunk.length - skip, remaining ?? chunk.length);
            if (response.statusCode == 206 && count < chunk.length) {
              _fail(FileError.malformed);
            }
            output.add(
              skip == 0 && count == chunk.length
                  ? chunk
                  : chunk.sublist(skip, skip + count),
            );
            skip = 0;
            if (remaining != null) remaining -= count;
            while (paused != null) {
              await paused!.future;
            }
            op.scope.check();
            if (remaining == 0 &&
                response.statusCode == 200 &&
                response.contentLength != until) {
              complete = false;
              break;
            }
          }
          if (skip > 0 || (remaining ?? 0) > 0) _fail(FileError.disconnected);
          if (complete) op.recycle();
        });
      } catch (e, stack) {
        if (!output.isClosed) output.addError(e, stack);
      } finally {
        local.cancel();
        unawaited(output.close());
      }
    }

    output = StreamController<List<int>>(
      sync: true,
      onListen: pump,
      onPause: () => paused = Completer<void>(),
      onResume: resume,
      onCancel: () {
        local.cancel();
        resume();
      },
    );
    return output.stream;
  }
}

({int total, int end}) _bounds(
  HttpClientResponse response,
  int start,
  int? stop,
  int? known,
) {
  final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
      .firstMatch(response.headers.value('content-range') ?? '');
  if (match == null) _fail(FileError.malformed);
  final total = int.parse(match[3]!);
  final end = stop ?? total;
  if (known != null && total != known) _fail(FileError.changed);
  if (total < end ||
      start >= end ||
      int.parse(match[1]!) != start ||
      int.parse(match[2]!) != end - 1 ||
      (response.contentLength >= 0 && response.contentLength != end - start)) {
    _fail(FileError.invalidRange);
  }
  return (total: total, end: end);
}

// Lease clients exclusively. Closing one stalled seek must not close the
// sockets of a concurrent scan or playback request.
class _DavPool {
  final _idle = <HttpClient>[];
  int generation = 0;
  bool _registered = false;

  HttpClient take() {
    if (!_registered) {
      AppNetwork.registerMediaWorker(_invalidate);
      _registered = true;
    }
    return _idle.isEmpty ? AppNetwork.mediaClient() : _idle.removeLast();
  }

  void put(HttpClient client, int lease) {
    if (lease == generation && _idle.length < 4) {
      _idle.add(client);
    } else {
      AppNetwork.closeMedia(client);
    }
  }

  void _invalidate() {
    generation++;
    for (final client in _idle) {
      AppNetwork.closeMedia(client);
    }
    _idle.clear();
  }

  void close() {
    AppNetwork.unregisterMediaWorker(_invalidate);
    _registered = false;
    _invalidate();
  }
}

class _Exchange {
  _Exchange(this.connection, this.scope, this.pool) {
    scope.whenCancelled.then((_) {
      _release();
    });
  }
  final FileConnection connection;
  final RequestScope scope;
  final _DavPool pool;
  int? _lease;
  HttpClient? _client;
  // A temporary storage URL can have a validator unrelated to the DAV ETag.
  bool originalResource = true;

  void _release() {
    AppNetwork.closeMedia(_client);
    _client = null;
    _lease = null;
  }

  // Call only after consuming the complete original response.
  void recycle() {
    final client = _client;
    final lease = _lease;
    if (client == null || lease == null || scope.cancelled) return;
    _client = null;
    _lease = null;
    pool.put(client, lease);
  }

  Future<void> _finishChallenge(HttpClientResponse response) async {
    if (_lease == null ||
        response.contentLength < 0 ||
        response.contentLength > 8192) {
      return;
    }
    await response.drain<void>().timeout(connection.timeout);
    recycle();
  }

  void close() {
    _release();
    scope.cancel();
  }

  Future<HttpClientResponse> send(
    String method,
    Uri initial, {
    int? depth,
    String? range,
    String? tag,
  }) async {
    var uri = initial;
    String? authorization;
    var trusted = true;
    var retries = 0;
    for (var hop = 0; hop <= 6; hop++) {
      scope.check();
      _release();
      final external = uri.origin != initial.origin;
      _lease = trusted ? pool.generation : null;
      final client = _client = trusted
          ? pool.take()
          : AppNetwork.mediaClient(
              allowAddress: external && uri.host != initial.host
                  ? (target, address) => StrmPlayback.allowedAddress(
                      initial,
                      target,
                      address,
                      resolved: true,
                    )
                  : null,
            );
      final request = await client
          .openUrl(method, uri)
          .timeout(connection.timeout);
      scope.check();
      request.followRedirects = false;
      final h = request.headers..set('Accept-Encoding', 'identity');
      if (authorization != null) h.set('Authorization', authorization);
      if (range != null) h.set('Range', range);
      if (trusted && tag != null && tag.startsWith('"')) h.set('If-Match', tag);
      if (depth != null) {
        h.set('Depth', depth);
        h.set('Content-Type', 'application/xml; charset=utf-8');
        request.contentLength = _properties.length;
        request.write(_properties);
      }
      final response = await request.close().timeout(connection.timeout);
      scope.check();
      final status = response.statusCode;
      if (status == 401 && trusted && connection.username.isNotEmpty) {
        final challenge =
            response.headers['www-authenticate']?.join(', ') ?? '';
        if (retries++ > 0 &&
            (retries > 2 ||
                !RegExp(
                  r'stale\s*=\s*"?true',
                  caseSensitive: false,
                ).hasMatch(challenge))) {
          _fail(FileError.authentication);
        }
        authorization = _authorize(connection, method, uri, challenge);
        await _finishChallenge(response);
        continue;
      }
      if ({301, 302, 303, 307, 308}.contains(status)) {
        final raw = response.headers.value('location') ?? '';
        final next = _resolve(uri, raw, allowQuery: true);
        final sameResource =
            next.origin == initial.origin &&
            !next.hasQuery &&
            _segments(next.path).join('/') == _segments(initial.path).join('/');
        if (method == 'PROPFIND' && !sameResource) _fail(FileError.unsafePath);
        if (next.scheme != 'https' &&
            !(uri.scheme == 'http' &&
                next.scheme == 'http' &&
                next.host == initial.host)) {
          _fail(FileError.unsafePath);
        }
        if (next.host != initial.host) {
          final address = InternetAddress.tryParse(next.host);
          if (next.host == 'localhost' ||
              next.host.endsWith('.localhost') ||
              (address != null &&
                  !StrmPlayback.allowedAddress(initial, next, address))) {
            _fail(FileError.unsafePath);
          }
        }
        trusted = trusted && sameResource;
        if (trusted && next != uri) retries = 0;
        if (response.contentLength == 0) await _finishChallenge(response);
        authorization = null;
        uri = next;
        continue;
      }
      final encoding = response.headers.value('content-encoding');
      if (status >= 200 &&
          status < 300 &&
          encoding != null &&
          encoding.toLowerCase() != 'identity') {
        _fail(FileError.malformed);
      }
      originalResource = trusted;
      return response;
    }
    _fail(FileError.unsafePath);
  }
}
