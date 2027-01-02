import 'dart:async';
import 'dart:io';

import '../core/http_transport.dart';
import '../core/network_proxy.dart';
import 'hls_routes.dart';

/// A seek, a cache reset, and teardown all cancel the current upstream.
/// Fallback replaces only that upstream, keeping the player's request alive.
class MediaConnection {
  HttpClient? _client;
  RequestScope? _read;
  RequestScope beginRead() {
    if (_closed) throw const Cancelled();
    _read?.cancel();
    return _read = RequestScope();
  }

  bool _closed = false;
  bool get closed => _closed;

  HttpClient client({bool Function(Uri, InternetAddress)? allowAddress}) {
    if (_closed) throw const Cancelled();
    return _client ??= AppNetwork.mediaClient(allowAddress: allowAddress);
  }

  void reset() {
    _read?.cancel();
    _read = null;
    AppNetwork.closeMedia(_client);
    _client = null;
  }

  void close() {
    _closed = true;
    reset();
  }
}

/// Keep the original headers when the first media bytes have already been
/// checked. The disk cache and the streaming path consume the same body.
class MediaResponse extends StreamView<List<int>> {
  MediaResponse(
    HttpClientResponse response,
    this.uri, [
    Stream<List<int>>? body,
  ]) : _http = response,
       _fields = const {},
       statusCode = response.statusCode,
       contentLength = response.contentLength,
       super(body ?? response);

  MediaResponse.file(
    this.uri,
    this.statusCode,
    this.contentLength,
    this._fields,
    super.stream,
  ) : _http = null;

  final HttpClientResponse? _http;
  final Map<String, String> _fields;
  final Uri uri;
  final int statusCode, contentLength;
  // Only HTTP-specific paths (STRM and HLS) need a socket response.
  HttpClientResponse get raw => _http!;
  HttpHeaders get headers => raw.headers;
  String? header(String key) => _http?.headers.value(key) ?? _fields[key];
  bool get playlist => _http != null && hasPlaylistMime(headers);
}
