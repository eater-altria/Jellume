import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';

import 'resources.dart';
import '../connect/interfaces.dart';
import '../network_policy.dart';
import '../models.dart';
import 'configuration.dart';

typedef RemoteHandler = Future<Json> Function(String action, Json data);

/// One listener on one LAN address, only while the TV's pairing route is open.
/// The QR fragment is a one-use key. The first authenticated request supplies
/// a new, per-browser key. The unencrypted HTTP bootstrap requires a trusted LAN.
class RemoteHost {
  RemoteHost._(
    this._http,
    this.handle,
    this.approve,
    this.onConnected,
    this.onClosed,
    this._idle,
    this._load,
  ) {
    _http.idleTimeout = const Duration(seconds: 10);
    _http.listen(_request, onError: (Object _) => close());
  }
  final HttpServer _http;
  final RemoteHandler handle;
  final Future<bool> Function(String code) approve;
  final void Function() onConnected, onClosed;
  final Duration _idle;
  final Future<ByteData> Function(String) _load;
  final _cipher = AesGcm.with256bits();
  final _qr = _randomBytes(32);
  late final Uri address = Uri(
    scheme: 'http',
    host: _http.address.address,
    port: _http.port,
  );
  Uri get link => address.replace(
    path: '/',
    fragment: base64Url.encode(_qr).replaceAll('=', ''),
  );
  Timer? _expiry;
  Uint8List? _key;
  String? _peer;
  bool _closed = false, _pairing = false;
  int _sequence = 0, _reading = 0;
  bool get connected => _key != null && !_closed;
  bool get closed => _closed;

  static final _random = Random.secure();
  static Uint8List _randomBytes(int length) =>
      Uint8List.fromList(List.generate(length, (_) => _random.nextInt(256)));

  static Future<List<InternetAddress>> addresses() =>
      ConnectInterfaces().list();

  static Future<RemoteHost> bind(
    InternetAddress local, {
    required RemoteHandler handle,
    required Future<bool> Function(String) approve,
    required void Function() onConnected,
    required void Function() onClosed,
    Duration pairing = const Duration(minutes: 3),
    Duration idle = const Duration(minutes: 10),
    AssetBundle? assets,
  }) async {
    if (!isAllowedHttpHost(local.address) || local.isLinkLocal) {
      throw const FormatException('无法连接局域网');
    }
    final http = await HttpServer.bind(local, 0, backlog: 8);
    return RemoteHost._(
      http,
      handle,
      approve,
      onConnected,
      onClosed,
      idle,
      (assets ?? rootBundle).load,
    ).._expireAfter(pairing);
  }

  void _expireAfter(Duration duration) {
    _expiry?.cancel();
    _expiry = Timer(duration, close);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _expiry?.cancel();
    _key?.fillRange(0, 32, 0);
    _key = null;
    _qr.fillRange(0, 32, 0);
    unawaited(_http.close(force: true));
    onClosed();
  }

  static const _files = {
    '/style.css': 'style.css',
    '/app.mjs': 'app.mjs',
    '/channel.mjs': 'channel.mjs',
    '/cipher.mjs': 'cipher.mjs',
    '/ui.mjs': 'ui.mjs',
    '/servers.mjs': 'servers.mjs',
    '/preferences.mjs': 'preferences.mjs',
    '/services.mjs': 'services.mjs',
  };

  Future<void> _request(HttpRequest request) async {
    final response = request.response;
    RemoteResources.headers(response);
    var finish = false;
    try {
      final peer = request.connectionInfo?.remoteAddress;
      if (_closed ||
          peer == null ||
          !isAllowedHttpHost(peer.address) ||
          request.headers.value('host') != address.authority ||
          request.uri.hasQuery ||
          request.uri.hasAuthority ||
          (_peer != null && peer.address != _peer)) {
        response.statusCode = HttpStatus.forbidden;
      } else if (request.method == 'GET') {
        await RemoteResources(_load, _files).serve(request);
      } else if (request.method == 'POST' &&
          request.uri.path == '/api' &&
          request.headers.value('origin') == address.origin &&
          request.headers.contentType?.mimeType == 'application/octet-stream' &&
          request.contentLength >=
              _cipher.nonceLength + _cipher.macAlgorithm.macLength &&
          request.contentLength <= (connected ? 256 * 1024 : 1024) &&
          _reading < 4) {
        _reading++;
        try {
          final buffer = BytesBuilder(copy: false);
          await request
              .forEach(buffer.add)
              .timeout(const Duration(seconds: 10));
          finish = await _command(peer.address, buffer.takeBytes(), response);
        } finally {
          _reading--;
        }
      } else {
        response.statusCode = HttpStatus.forbidden;
      }
    } catch (_) {
      // Neither transport errors nor exception strings are sent to the peer.
      if (!_closed) response.statusCode = HttpStatus.forbidden;
    } finally {
      try {
        await response.close();
      } catch (_) {
        /* The peer disconnected. */
      }
      if (finish) close();
    }
  }

  Future<bool> _command(
    String peer,
    Uint8List packet,
    HttpResponse response,
  ) async {
    if (_closed || _pairing || (_peer != null && peer != _peer)) {
      throw const FormatException();
    }
    final key = _key;
    final box = SecretBox.fromConcatenation(
      packet,
      nonceLength: _cipher.nonceLength,
      macLength: _cipher.macAlgorithm.macLength,
    );
    // The high bit is reserved for TV replies under the same session key.
    if (box.nonce.first >= 0x80) throw const FormatException();
    final clear = await _cipher.decrypt(
      box,
      secretKey: SecretKey(key ?? _qr),
      aad: const [2, 0],
    );
    final message = jsonDecode(utf8.decode(clear)) as Json;
    final action = message['action'] as String;
    final seq = message['seq'] as int;
    final data = message['data'] as Json;
    if (_closed || _pairing || !identical(key, _key)) {
      throw const FormatException();
    }
    late final Uint8List replyKey;
    Json result;
    var finish = false;
    if (key == null) {
      if (seq != 0 || action != 'pair') throw const FormatException();
      final code = data['code'] as String;
      final session = base64Url.decode(data['key'] as String);
      if (session.length != 32 || !RegExp(r'^\d{6}$').hasMatch(code)) {
        throw const FormatException();
      }
      _pairing = true;
      _peer = peer;
      _qr.fillRange(0, 32, 0);
      replyKey = session;
      final allowed = await approve(code);
      if (_closed) return false;
      if (allowed) {
        _key = session;
        _pairing = false;
        _expireAfter(_idle);
        onConnected();
      } else {
        finish = true;
      }
      result = {'allowed': allowed};
    } else {
      if (seq <= _sequence || _peer != peer) throw const FormatException();
      _sequence = seq;
      replyKey = key;
      if (action != 'ping' || data['interacted'] == true) _expireAfter(_idle);
      try {
        if (action == 'end' || action == 'ping') {
          finish = action == 'end';
          result = {};
        } else {
          result = await handle(action, data);
        }
      } catch (error) {
        result = {'error': remoteError(error)};
      }
    }
    if (_closed) return false;
    final sealed = await _cipher.encrypt(
      utf8.encode(jsonEncode(result)),
      secretKey: SecretKey(replyKey),
      nonce: _randomBytes(_cipher.nonceLength)..[0] |= 0x80,
      aad: [2, 1, ...box.nonce],
    );
    if (!_closed) {
      response.headers.contentType = ContentType.binary;
      response.add(sealed.concatenation());
    }
    return finish;
  }
}
