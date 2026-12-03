import 'dart:async';
import 'dart:io';

import 'package:uuid/uuid.dart';

import '../core/api.dart';
import '../core/models.dart';
import 'dlna.dart';

/// Serves only the selected media source to the selected renderer. The TV
/// receives a temporary capability URL, never the media server credentials.
class DlnaRelay {
  final MediaApi api;
  final Uri source;
  final String mime, extension;
  final DlnaRenderer renderer;
  final _path = const Uuid().v4();
  final _clients = <HttpClient>{};
  final firstRead = Completer<void>();
  HttpServer? _server;
  bool _closed = false;

  DlnaRelay(this.api, this.renderer, String itemId, Json media)
    : source = api.url('/Videos/${Uri.encodeComponent(itemId)}/stream', {
        'Static': true,
        'MediaSourceId': media['Id'],
      }),
      extension = string(media['Container']).split(',').first.toLowerCase(),
      mime = switch (string(media['Container'])
          .split(',')
          .first
          .toLowerCase()) {
        'mp4' || 'm4v' => 'video/mp4',
        'mkv' => 'video/x-matroska',
        'ts' || 'm2ts' => 'video/mp2t',
        'avi' => 'video/x-msvideo',
        'mov' => 'video/quicktime',
        'webm' => 'video/webm',
        'wmv' => 'video/x-ms-wmv',
        'mpeg' || 'mpg' => 'video/mpeg',
        _ => 'application/octet-stream',
      };

  String get path =>
      '/$_path/video.${RegExp(r'^[a-z0-9]{1,5}$').hasMatch(extension) ? extension : 'bin'}';

  Future<Uri> open() async {
    final server = await HttpServer.bind(renderer.localAddress, 0);
    if (_closed) {
      await server.close(force: true);
      throw const Cancelled();
    }
    _server = server;
    server.listen(_serve, onError: (Object _) {});
    return Uri(
      scheme: 'http',
      host: server.address.address,
      port: server.port,
      path: path,
    );
  }

  Future<void> _serve(HttpRequest incoming) async {
    final out = incoming.response;
    HttpClient? upstream;
    try {
      if (_closed ||
          incoming.connectionInfo?.remoteAddress.address !=
              renderer.control.host ||
          incoming.uri.path != path ||
          incoming.uri.hasQuery ||
          !{'GET', 'HEAD'}.contains(incoming.method)) {
        out.statusCode = HttpStatus.notFound;
        return;
      }
      if (_clients.length >= 8) {
        out.statusCode = HttpStatus.serviceUnavailable;
        return;
      }
      final client = upstream = HttpClient()
        ..autoUncompress = false
        ..connectionTimeout = const Duration(seconds: 10);
      _clients.add(client);
      unawaited(
        out.done
            .then<void>((_) {}, onError: (Object _) {})
            .whenComplete(() => client.close(force: true)),
      );
      final request = await client.openUrl(incoming.method, source);
      request.followRedirects = false;
      api.resourceHeaders(source).forEach(request.headers.set);
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final range = incoming.headers.value('range');
      if (range != null) request.headers.set('Range', range);
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      if (!{200, 206, 416}.contains(response.statusCode)) {
        out.statusCode = HttpStatus.badGateway;
        return;
      }
      out.statusCode = response.statusCode;
      if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
        final bounds = response.headers.value('content-range');
        if (bounds != null) out.headers.set('content-range', bounds);
        return;
      }
      for (final key in [
        'content-type',
        'content-length',
        'content-range',
        'accept-ranges',
      ]) {
        final value = response.headers.value(key);
        if (value != null) out.headers.set(key, value);
      }
      if (out.headers.contentType == null ||
          out.headers.contentType?.mimeType == 'application/octet-stream') {
        out.headers.set('Content-Type', mime);
      }
      out.headers.set('transferMode.dlna.org', 'Streaming');
      if (incoming.headers.value('getcontentfeatures.dlna.org') == '1') {
        out.headers.set(
          'contentFeatures.dlna.org',
          'DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000',
        );
      }
      if (incoming.method == 'GET') {
        await out.addStream(
          response.timeout(const Duration(seconds: 30)).map((chunk) {
            if (chunk.isNotEmpty && !firstRead.isCompleted) {
              firstRead.complete();
            }
            return chunk;
          }),
        );
      }
    } catch (_) {
      try {
        out.statusCode = HttpStatus.badGateway;
      } catch (_) {
        // The renderer may already have received the headers.
      }
    } finally {
      try {
        await out.close();
      } catch (_) {
        /* renderer disconnected */
      }
      upstream?.close(force: true);
      _clients.remove(upstream);
    }
  }

  void close() {
    _closed = true;
    for (final client in _clients) {
      client.close(force: true);
    }
    unawaited(_server?.close(force: true));
  }
}
