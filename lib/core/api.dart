import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'client_identity.dart';
import '../l10n/strings.dart';
import 'models.dart';
import 'subtitles.dart';

class Cancelled implements Exception {
  const Cancelled();
}

class RequestScope {
  bool cancelled = false;
  final Set<http.Client> _clients = {};
  void check() {
    if (cancelled) throw const Cancelled();
  }

  void cancel() {
    cancelled = true;
    for (final client in _clients.toList()) {
      client.close();
    }
    _clients.clear();
  }
}

class ApiException implements Exception {
  final int status;
  const ApiException(this.status);
  @override
  String toString() => status == 401 || status == 403
      ? '登录已失效或没有访问权限，请重新登录（HTTP $status）'
      : '服务器请求失败（HTTP $status），请重试';
}

String readableError(Object error, [AppStrings strings = AppStrings.source]) {
  if (error is ApiException) {
    return strings.text(
      error.status == 401 || error.status == 403
          ? '登录已失效或没有访问权限，请重新登录（HTTP {0}）'
          : '服务器请求失败（HTTP {0}），请重试',
      [error.status],
    );
  }
  return strings.text(switch (error) {
    TimeoutException() => '连接超时，请检查网络后重试',
    FormatException() => error.message,
    Cancelled() => '操作已取消',
    _ => '连接失败，请检查服务器地址和网络后重试',
  });
}

Uri normalizeAddress(
  String value, {
  String? newProtocol,
  bool stripWebPath = false,
}) {
  final raw = value.trim();
  var uri = Uri.tryParse(raw.contains('://') ? raw : 'http://$raw');
  if (uri == null ||
      !['http', 'https'].contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      uri.hasQuery) {
    throw const FormatException('请输入有效的 HTTP 或 HTTPS 服务器地址，不含账号、参数或片段');
  }
  // Only media login entries are copied from /web. WebDAV and custom danmaku
  // endpoints may legitimately contain that directory and must retain it.
  var path = stripWebPath
      ? uri.path.replaceFirst(
          RegExp(r'/web(?:/.*)?$', caseSensitive: false),
          '',
        )
      : uri.path;
  path = path.replaceAll(RegExp(r'/+$'), '');
  if (newProtocol == 'emby' &&
      !RegExp(r'/(emby|mediabrowser)$', caseSensitive: false).hasMatch(path)) {
    path += '/emby';
  }
  return uri.replace(path: path);
}

class MediaApi {
  final Server server;
  MediaApi(this.server);
  Uri get base => Uri.parse(server.address);
  String get uid => Uri.encodeComponent(server.userId);
  static const fields =
      'Overview,PrimaryImageAspectRatio,DateCreated,MediaSources,MediaStreams,Chapters,ChildCount,RecursiveItemCount,SeriesName,People,Genres,Tags,Studios';
  Json get authFields => {
    if (server.userId.isNotEmpty) 'UserId': server.userId,
    'Client': ClientIdentity.name,
    'Device': ClientIdentity.device,
    'DeviceId': server.deviceId,
    'Version': ClientIdentity.version,
    if (server.token.isNotEmpty) 'Token': server.token,
  };
  Map<String, String> get headers {
    final auth =
        'MediaBrowser ${authFields.entries.map((e) => '${e.key}="${Uri.encodeComponent(e.value.toString())}"').join(', ')}';
    return {
      'Accept': '*/*',
      'Content-Type': 'application/json',
      'User-Agent': ClientIdentity.userAgent,
      if (server.protocol != 'emby' || server.authorizationOnly)
        'Authorization': auth,
      if (!server.authorizationOnly) 'X-Emby-Authorization': auth,
      if (!server.authorizationOnly && server.token.isNotEmpty)
        'X-Emby-Token': server.token,
    };
  }

  Uri url(String path, [Json params = const {}]) {
    final joined = base.replace(
      path:
          '${base.path.replaceAll(RegExp(r'/+$'), '')}/${path.replaceFirst(RegExp(r'^/+'), '')}',
    );
    return joined.replace(
      queryParameters: {
        ...joined.queryParameters,
        for (final e in params.entries)
          if (e.value != null && e.value != '') e.key: '${e.value}',
      },
    );
  }

  Future<String> request(
    String method,
    String path, {
    Json params = const {},
    Object? body,
    RequestScope? scope,
    bool redirects = true,
    int maxBytes = 32 * 1024 * 1024,
  }) async {
    scope?.check();
    final client = http.Client();
    scope?._clients.add(client);
    try {
      var target = url(path, params);
      for (var hop = 0; hop < 4; hop++) {
        scope?.check();
        final request = http.Request(method, target)..followRedirects = false;
        request.headers.addAll(headers);
        if (body != null) request.body = jsonEncode(body);
        final response = await client
            .send(request)
            .timeout(const Duration(seconds: 30));
        if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
          final location = response.headers['location'];
          if (!redirects || method != 'GET' || location == null || hop == 3) {
            throw ApiException(response.statusCode);
          }
          final next = target.resolve(location);
          if (next.origin != base.origin ||
              (target.scheme == 'https' && next.scheme != 'https')) {
            throw ApiException(response.statusCode);
          }
          await response.stream.drain<void>();
          target = next;
          continue;
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw ApiException(response.statusCode);
        }
        final bytes = <int>[];
        await for (final part in response.stream.timeout(
          const Duration(seconds: 30),
        )) {
          scope?.check();
          if (bytes.length + part.length > maxBytes) {
            throw const FormatException('服务器响应过大');
          }
          bytes.addAll(part);
        }
        scope?.check();
        return utf8.decode(bytes);
      }
      throw const FormatException('服务器重定向过多');
    } catch (_) {
      scope?.check();
      rethrow;
    } finally {
      scope?._clients.remove(client);
      client.close();
    }
  }

  Future<Object?> get(
    String path, {
    Json params = const {},
    RequestScope? scope,
  }) async {
    final text = await request('GET', path, params: params, scope: scope);
    return text.isEmpty ? null : jsonDecode(text);
  }

  Future<Object?> post(
    String path, {
    Object? body,
    Json params = const {},
    RequestScope? scope,
  }) async {
    final text = await request(
      'POST',
      path,
      body: body,
      params: params,
      scope: scope,
    );
    return text.isEmpty ? null : jsonDecode(text);
  }

  Future<Json> login(
    String username,
    String password,
    RequestScope scope,
  ) async {
    final result = object(
      await post(
        '/Users/AuthenticateByName',
        body: {'Username': username, 'Pw': password, 'Password': password},
        scope: scope,
      ),
    );
    if (string(object(result['User'])['Id']).trim().isEmpty ||
        string(result['AccessToken']).trim().isEmpty) {
      throw const FormatException('服务器登录响应无效');
    }
    return result;
  }

  Future<MediaPage> views(RequestScope scope) async => MediaPage.parse(
    await get(
      '/Users/$uid/Views',
      params: {'IncludeHidden': false, 'Fields': fields},
      scope: scope,
    ),
  );
  Future<MediaPage> query(Json params, RequestScope scope) async =>
      MediaPage.parse(
        await get(
          '/Users/$uid/Items',
          params: {
            'Recursive': true,
            'EnableTotalRecordCount': true,
            'ImageTypeLimit': 1,
            'Fields': fields,
            ...params,
          },
          scope: scope,
        ),
      );
  Future<MediaPage> resume(int start, RequestScope scope) async =>
      MediaPage.parse(
        await get(
          '/Users/$uid/Items/Resume',
          params: {
            'StartIndex': start,
            'Limit': 24,
            'Recursive': true,
            'MediaTypes': 'Video',
            'Fields': fields,
          },
          scope: scope,
        ),
      );
  Future<MediaPage> nextUp(int start, RequestScope scope) async =>
      MediaPage.parse(
        await get(
          '/Shows/NextUp',
          params: {
            'UserId': server.userId,
            'StartIndex': start,
            'Limit': 24,
            'Fields': fields,
          },
          scope: scope,
        ),
      );
  Future<MediaItem> item(String id, RequestScope scope) async =>
      MediaItem.fromJson(
        await get(
          '/Users/$uid/Items/${Uri.encodeComponent(id)}',
          params: {'Fields': fields},
          scope: scope,
        ),
      );
  Future<MediaPage> seasons(String id, RequestScope scope) async =>
      MediaPage.parse(
        await get(
          '/Shows/${Uri.encodeComponent(id)}/Seasons',
          params: {'UserId': server.userId, 'Fields': fields},
          scope: scope,
        ),
      );
  Future<MediaPage> episodes(
    String id,
    String? season,
    RequestScope scope,
  ) async => MediaPage.parse(
    await get(
      '/Shows/${Uri.encodeComponent(id)}/Episodes',
      params: {'UserId': server.userId, 'SeasonId': season, 'Fields': fields},
      scope: scope,
    ),
  );
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage.parse(
    await get(
      '/Items/${Uri.encodeComponent(id)}/Similar',
      params: {'UserId': server.userId, 'Fields': fields, 'Limit': limit},
      scope: scope,
    ),
  );
  Future<void> favorite(String id, bool value, RequestScope scope) async {
    await request(
      value ? 'POST' : 'DELETE',
      '/Users/$uid/FavoriteItems/${Uri.encodeComponent(id)}',
      scope: scope,
    );
  }

  Future<void> played(String id, bool value, RequestScope scope) async {
    await request(
      value ? 'POST' : 'DELETE',
      '/Users/$uid/PlayedItems/${Uri.encodeComponent(id)}',
      scope: scope,
    );
  }

  Future<Json> filters(String parent, String types, RequestScope scope) async {
    final params = {
      'UserId': server.userId,
      'ParentId': parent,
      'IncludeItemTypes': types,
    };
    if (server.protocol != 'emby') {
      return object(await get('/Items/Filters', params: params, scope: scope));
    }
    Future<List<String>> names(String path) async {
      final values = <String>{};
      var offset = 0;
      while (true) {
        final result = await get(
          path,
          params: {
            ...params,
            'Recursive': true,
            'EnableImages': false,
            'Limit': 100,
            'StartIndex': offset,
          },
          scope: scope,
        );
        final rows = result is List ? result : object(result)['Items'];
        if (rows is! List) throw const FormatException('服务器筛选信息无效');
        final before = values.length;
        for (final row in rows) {
          final name = row is Map ? row['Name'] : row;
          if (name is String || name is num) values.add('$name');
        }
        offset += rows.length;
        if (values.length == before ||
            rows.length < 100 ||
            (object(result)['TotalRecordCount'] is num &&
                offset >= number(object(result)['TotalRecordCount']))) {
          break;
        }
      }
      return values.toList();
    }

    final paths = [
      types == 'MusicAlbum' ? '/MusicGenres' : '/Genres',
      '/Tags',
      '/Years',
    ];
    final results = await Future.wait(
      paths.map((p) async {
        try {
          return (await names(p), null);
        } catch (e) {
          return (<String>[], e);
        }
      }),
    );
    final errors = results.map((r) => r.$2).whereType<Object>();
    for (final error in errors) {
      if (error is! ApiException || ![404, 405, 501].contains(error.status)) {
        throw error;
      }
    }
    if (errors.isNotEmpty) {
      return object(await get('/Items/Filters', params: params, scope: scope));
    }
    return {
      'Genres': results[0].$1,
      'Tags': results[1].$1,
      'Years': results[2].$1,
    };
  }

  String image(
    String id,
    String type, {
    String? tag,
    int width = 600,
    int? index,
  }) => url(
    '/Items/${Uri.encodeComponent(id)}/Images/$type${index == null ? '' : '/$index'}',
    {
      'maxWidth': width,
      'quality': 90,
      'tag': tag,
      if (server.token.isNotEmpty) 'api_key': server.token,
    },
  ).toString();
  String? artwork(MediaItem item, [String type = 'Primary', int width = 600]) {
    final tags = object(item.data['ImageTags']);
    if (type == 'Backdrop') {
      if (item.data['BackdropImageTags'] is List &&
          (item.data['BackdropImageTags'] as List).isNotEmpty) {
        return image(
          item.id,
          type,
          tag: '${(item.data['BackdropImageTags'] as List).first}',
          width: width,
          index: 0,
        );
      }
      final parent = string(item.data['ParentBackdropItemId']);
      if (parent.isNotEmpty) return image(parent, type, width: width, index: 0);
    }
    if (tags[type] is String) {
      return image(item.id, type, tag: tags[type], width: width);
    }
    if (type == 'Thumb') {
      return artwork(item, 'Backdrop', width) ??
          artwork(item, 'Primary', width);
    }
    if (type == 'Primary' &&
        string(item.data['SeriesPrimaryImageTag']).isNotEmpty &&
        item.seriesId.isNotEmpty) {
      return image(
        item.seriesId,
        'Primary',
        tag: item.data['SeriesPrimaryImageTag'],
        width: width,
      );
    }
    return null;
  }

  /// Export bytes bypass the thumbnail cache. Only artwork's own URL is used;
  /// no API headers are attached and credentials cannot cross an origin.
  Future<Uint8List?> posterBytes(MediaItem item, RequestScope scope) async {
    final address = artwork(item, 'Primary', 720);
    if (address == null) return null;
    scope.check();
    final client = http.Client();
    scope._clients.add(client);
    try {
      var target = Uri.parse(address);
      for (var hop = 0; hop < 4; hop++) {
        scope.check();
        if (!['http', 'https'].contains(target.scheme) ||
            target.userInfo.isNotEmpty) {
          throw const FormatException('海报下载失败');
        }
        final response = await client
            .send(http.Request('GET', target)..followRedirects = false)
            .timeout(const Duration(seconds: 20));
        if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
          final location = response.headers['location'];
          final next = location == null ? null : target.resolve(location);
          if (next == null || next.origin != target.origin || hop == 3) {
            throw const FormatException('海报下载失败');
          }
          await response.stream.drain<void>().timeout(
            const Duration(seconds: 20),
          );
          target = next;
          continue;
        }
        if (response.statusCode != 200) throw ApiException(response.statusCode);
        const limit = 20 * 1024 * 1024;
        if ((response.contentLength ?? 0) > limit) {
          throw const FormatException('海报下载失败');
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response.stream.timeout(
          const Duration(seconds: 20),
        )) {
          scope.check();
          if (bytes.length + chunk.length > limit) {
            throw const FormatException('海报下载失败');
          }
          bytes.add(chunk);
        }
        scope.check();
        return bytes.takeBytes();
      }
      throw const FormatException('海报下载失败');
    } finally {
      scope._clients.remove(client);
      client.close();
    }
  }

  List<ServerSubtitle> externalSubtitles(
    String itemId,
    Json source, {
    String rule = 'sameFolderSameName',
  }) {
    const formats = {
      'subrip': 'srt',
      'srt': 'srt',
      'webvtt': 'vtt',
      'vtt': 'vtt',
      'ass': 'ass',
      'ssa': 'ssa',
      'mov_text': 'srt',
    };
    final result = <ServerSubtitle>[];
    for (final stream in objects(source['MediaStreams'])) {
      final delivery = string(stream['DeliveryUrl']);
      if (stream['Type'] != 'Subtitle' ||
          (stream['IsExternal'] != true && delivery.isEmpty) ||
          (stream['IsExternal'] == true &&
              !matchesExternalSubtitleRule(
                string(source['Path']),
                string(stream['Path']),
                rule,
              ))) {
        continue;
      }
      final rawIndex = stream['Index'];
      final index = rawIndex is int && rawIndex >= 0 ? rawIndex : null;
      final format = formats[string(stream['Codec']).toLowerCase()];
      final sourceId = string(source['Id']);
      if (delivery.isEmpty &&
          (index == null || format == null || sourceId.isEmpty)) {
        continue;
      }
      final address = delivery.isNotEmpty
          ? delivery
          : '/Videos/${Uri.encodeComponent(itemId)}/${Uri.encodeComponent(sourceId)}/Subtitles/$index/0/Stream.$format';
      result.add(
        ServerSubtitle(
          index: index,
          title: string(
            stream['DisplayTitle'],
            string(stream['Title'], string(stream['Language'])),
          ),
          language: string(stream['Language']),
          uri: resolveMedia(address, authenticate: false),
        ),
      );
    }
    return result;
  }

  /// Fetch subtitles through our cancellable HTTP client, rather than mpv's
  /// media connection (which may carry unrelated RequiredHttpHeaders).
  Future<Uint8List> subtitleBytes(Uri address, RequestScope scope) async {
    scope.check();
    final client = http.Client();
    scope._clients.add(client);
    try {
      var target = address;
      for (var hop = 0; hop < 4; hop++) {
        scope.check();
        if (!['http', 'https'].contains(target.scheme) ||
            target.userInfo.isNotEmpty) {
          throw const FormatException('字幕加载失败，请重试');
        }
        final request = http.Request('GET', target)..followRedirects = false;
        if (target.origin == base.origin) request.headers.addAll(headers);
        final response = await client
            .send(request)
            .timeout(const Duration(seconds: 30));
        if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
          final location = response.headers['location'];
          final next = location == null ? null : target.resolve(location);
          if (next == null || next.origin != target.origin || hop == 3) {
            throw const FormatException('字幕加载失败，请重试');
          }
          await response.stream.drain<void>().timeout(
            const Duration(seconds: 30),
          );
          target = next;
          continue;
        }
        if (response.statusCode != 200) throw ApiException(response.statusCode);
        const limit = 16 * 1024 * 1024;
        if ((response.contentLength ?? 0) > limit) {
          throw const FormatException('字幕文件过大');
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response.stream.timeout(
          const Duration(seconds: 30),
        )) {
          scope.check();
          if (bytes.length + chunk.length > limit) {
            throw const FormatException('字幕文件过大');
          }
          bytes.add(chunk);
        }
        scope.check();
        return bytes.takeBytes();
      }
      throw const FormatException('字幕加载失败，请重试');
    } catch (_) {
      scope.check();
      rethrow;
    } finally {
      scope._clients.remove(client);
      client.close();
    }
  }

  /// Only same-server URLs may receive this server's token. External URLs retain
  /// their own query and are never granted our account credentials.
  Uri resolveMedia(String input, {bool authenticate = true}) {
    final parsed = Uri.parse(input);
    Uri resolved;
    if (parsed.hasScheme || input.startsWith('//')) {
      resolved = base.resolve(input);
    } else if (base.path.isNotEmpty &&
        (parsed.path == base.path || parsed.path.startsWith('${base.path}/'))) {
      resolved = base.replace(path: parsed.path, query: parsed.query);
    } else {
      var path = parsed.path;
      if (RegExp(
        r'/(emby|mediabrowser)$',
        caseSensitive: false,
      ).hasMatch(base.path)) {
        path = path.replaceFirst(
          RegExp(r'^/(emby|mediabrowser)(?=/|$)', caseSensitive: false),
          '',
        );
      }
      resolved = url(path, parsed.queryParameters);
    }
    if (!['http', 'https'].contains(resolved.scheme)) {
      throw const FormatException('媒体地址协议无效');
    }
    if (authenticate &&
        resolved.origin == base.origin &&
        server.token.isNotEmpty &&
        !resolved.queryParameters.keys.any(
          (k) => ['api_key', 'x-emby-token'].contains(k.toLowerCase()),
        )) {
      resolved = resolved.replace(
        queryParameters: {...resolved.queryParameters, 'api_key': server.token},
      );
    }
    return resolved;
  }
}
