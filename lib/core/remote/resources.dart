import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../l10n/catalog.dart';

/// Shared trusted-LAN bootstrap. Only explicitly named, bundled resources
/// are served, even when another local service is running alongside this one.
class RemoteResources {
  const RemoteResources(
    this.load,
    this.files, {
    this.entry = '/',
    this.index = 'index.html',
  });
  final Future<ByteData> Function(String) load;
  final Map<String, String> files;
  final String entry, index;

  static void headers(HttpResponse response, {String socket = ''}) {
    response.headers
      ..set('Cache-Control', 'no-store')
      // WebKit sends Origin: null on POST under no-referrer. Keep the strict
      // origin check and allow referrers only within the TV origin.
      ..set('Referrer-Policy', 'same-origin')
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('X-Frame-Options', 'DENY')
      ..set('Cross-Origin-Resource-Policy', 'same-origin')
      ..set(
        'Content-Security-Policy',
        "default-src 'none'; script-src 'self'; connect-src 'self' $socket; style-src 'self' 'unsafe-inline'; img-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
      );
  }

  Future<void> serve(HttpRequest request, {Map<String, String>? errors}) async {
    final path = request.uri.path == entry ? '/' : request.uri.path;
    final response = request.response;
    if (path == '/strings.json' || path == '/') {
      final preferred = (request.headers.value('accept-language') ?? 'zh')
          .split(',')
          .first
          .toLowerCase();
      final column = preferred.startsWith('ja')
          ? 2
          : preferred.startsWith('zh')
          ? (RegExp('hant|tw|hk|mo').hasMatch(preferred) ? 1 : -1)
          : 0;
      final lang = const ['zh-Hans', 'en', 'zh-Hant', 'ja'][column + 1];
      if (path == '/') {
        // The recovery hint must work even if the entry script never loads.
        final bytes = await load('assets/remote/$index');
        const hint = '请重新扫描电视上的二维码';
        response.headers.contentType = ContentType.html;
        response.write(
          utf8
              .decode(Uint8List.sublistView(bytes))
              .replaceFirst('lang="zh-Hans"', 'lang="$lang"')
              .replaceFirst(
                hint,
                column < 0
                    ? hint
                    : htmlEscape.convert(messageCatalog[hint]![column]),
              ),
        );
        return;
      }
      response.headers.contentType = ContentType.json;
      response.write(
        jsonEncode({
          'lang': lang,
          'errors': ?errors,
          'text': {
            if (column >= 0)
              for (final e in messageCatalog.entries) e.key: e.value[column],
          },
        }),
      );
      return;
    }
    final file = files[path];
    if (file == null) {
      response.statusCode = HttpStatus.notFound;
      return;
    }
    final bytes = await load('assets/remote/$file');
    response.headers.contentType = file.endsWith('.webp')
        ? ContentType('image', 'webp')
        : ContentType(
            'text',
            file.endsWith('.css') ? 'css' : 'javascript',
            charset: 'utf-8',
          );
    response.contentLength = bytes.lengthInBytes;
    response.add(Uint8List.sublistView(bytes));
  }
}
