import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../network_policy.dart';
import '../remote/resources.dart';
import 'protocol.dart';
import 'transport.dart';

/// The HTTP listener knows the local origin and serves the offline bundle.
/// It has no access to the pairing secret, media, app settings or navigation.
final class ConnectListener {
  ConnectListener._(this._http, this._resources, this._accept, this._failed) {
    _http.idleTimeout = const Duration(seconds: 10);
    _http.listen(_request, onError: (Object _) => _failed());
  }

  final HttpServer _http;
  final RemoteResources _resources;
  final void Function(WebSocket) _accept;
  final void Function() _failed;
  final _upgrades = ConnectBudget(4, 16);
  final _gets = ConnectBudget(48, 96);
  bool closed = false, accepting = true;
  int _requests = 0;
  late final address = Uri(
    scheme: 'http',
    host: _http.address.address,
    port: _http.port,
  );

  static Future<ConnectListener> bind(
    InternetAddress local, {
    required void Function(WebSocket) accept,
    required void Function() failed,
    AssetBundle? assets,
    int port = 0,
  }) async {
    if (!isAllowedHttpHost(local.address) || local.isLinkLocal) {
      throw const ConnectFailure('noNetwork');
    }
    final http = await HttpServer.bind(
      local,
      port,
      backlog: 12,
      v6Only: local.type == InternetAddressType.IPv6,
    );
    final resources = RemoteResources(
      (assets ?? rootBundle).load,
      const {
        '/connect.css': 'connect.css',
        '/connected.webp': 'connected.webp',
        '/connect.mjs': 'connect.mjs',
        '/connect-channel.mjs': 'connect-channel.mjs',
        '/connect-crypto.mjs': 'connect-crypto.mjs',
        '/cipher.mjs': 'cipher.mjs',
      },
      entry: '/connect',
      index: 'connect.html',
    );
    return ConnectListener._(http, resources, accept, failed);
  }

  Future<void> _request(HttpRequest request) async {
    final response = request.response;
    var upgraded = false;
    _requests++;
    try {
      final source = request.connectionInfo?.remoteAddress;
      final origin = request.headers.value('origin');
      final socket = 'ws://${address.authority}';
      RemoteResources.headers(response, socket: socket);
      if (closed ||
          !accepting ||
          source == null ||
          !isAllowedHttpHost(source.address) ||
          request.headers.value('host') != address.authority ||
          request.uri.hasQuery ||
          request.uri.hasAuthority ||
          request.method != 'GET' ||
          request.contentLength > 0 ||
          request.headers[HttpHeaders.transferEncodingHeader] != null ||
          (origin != null && origin != address.origin)) {
        response.statusCode = HttpStatus.forbidden;
      } else if (_requests > 16 || !_gets.take()) {
        response.statusCode = HttpStatus.tooManyRequests;
      } else if (request.uri.path == connectSocketPath) {
        if (origin != address.origin ||
            !WebSocketTransformer.isUpgradeRequest(request)) {
          response.statusCode = HttpStatus.forbidden;
        } else if (!_upgrades.take()) {
          response.statusCode = HttpStatus.tooManyRequests;
        } else {
          upgraded = true;
          final connection = await WebSocketTransformer.upgrade(
            request,
            compression: CompressionOptions.compressionOff,
            maxPayloadLength: connectCommandLimit,
          );
          if (closed || !accepting) {
            await connection.close(WebSocketStatus.goingAway);
          } else {
            _accept(connection);
          }
        }
      } else {
        await _resources.serve(request, errors: connectErrors);
      }
    } catch (_) {
      if (!upgraded) {
        try {
          response.statusCode = HttpStatus.badRequest;
        } catch (_) {}
      }
    } finally {
      _requests--;
      if (!upgraded) {
        try {
          await response.close();
        } catch (_) {}
      }
    }
  }

  Future<void> close() async {
    if (closed) return;
    closed = true;
    await _http.close(force: true);
  }
}
