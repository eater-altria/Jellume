import 'dart:convert';
import 'dart:typed_data';

import '../http_transport.dart';
import '../network_policy.dart';

enum FileProtocol { webdav, smb }

enum FileError {
  invalidAddress,
  unsafePath,
  authentication,
  permission,
  missingShare,
  notFound,
  unavailable,
  timeout,
  certificate,
  unsupportedAuth,
  malformed,
  tooLarge,
  rangeUnsupported,
  invalidRange,
  changed,
  disconnected,
  storage,
}

final class FileFailure implements Exception {
  const FileFailure(this.code);
  final FileError code;

  bool get retryable => switch (code) {
    FileError.unavailable ||
    FileError.timeout ||
    FileError.disconnected => true,
    _ => false,
  };

  String get message => switch (code) {
    FileError.invalidAddress => '请检查文件服务器地址、端口和共享名称',
    FileError.unsafePath => '文件路径无效或超出根目录',
    FileError.authentication => '认证失败，请检查账号和密码',
    FileError.permission => '没有权限读取此文件或目录',
    FileError.missingShare => '找不到共享，请检查共享名称',
    FileError.notFound => '文件或目录已不存在',
    FileError.unavailable => '无法连接文件服务器，请检查网络后重试',
    FileError.timeout => '连接超时，请检查网络后重试',
    FileError.certificate => '证书验证失败，请检查证书和服务器域名',
    FileError.unsupportedAuth => '服务器要求的认证方式暂不支持',
    FileError.malformed => '文件服务器返回的数据无效',
    FileError.tooLarge => '目录或文件请求超出安全限制',
    FileError.rangeUnsupported => '服务器不支持按位置读取，请从头播放',
    FileError.invalidRange => '文件服务器返回的字节范围无效',
    FileError.changed => '文件已更改，请刷新后重试',
    FileError.disconnected => '文件服务器连接已断开',
    FileError.storage => '无法访问本机媒体库，请检查可用空间',
  };
  @override
  String toString() => message;
}

/// Decoded, case-sensitive, relative names. Only the protocol boundary can
/// encode path components. Neither display names nor server URLs are paths.
abstract final class RemotePath {
  static final _unsafe = RegExp(r'[\x00-\x1f\x7f/\\]');
  static final _ambiguous = RegExp(
    r'%(?:25)*(?:2e|2f|5c|00)',
    caseSensitive: false,
  );
  static final _unicode = RegExp(r'[^\x00-\x7f]+');

  // Dart's component decoder requires ASCII. A pasted URL or a NAS href
  // may legitimately mix raw Unicode with percent-encoded octets.
  static String decodeSegment(String raw) => component(
    Uri.decodeComponent(
      raw.replaceAllMapped(_unicode, (match) => Uri.encodeComponent(match[0]!)),
    ),
  );

  static String component(String value) {
    if (value.isEmpty ||
        value == '.' ||
        value == '..' ||
        value.length > 1024 ||
        _unsafe.hasMatch(value)) {
      throw const FileFailure(FileError.unsafePath);
    }
    // Reject an escaped separator or traversal component which a server
    // performing an additional round of unescaping could interpret differently.
    if (value.contains('%') && _ambiguous.hasMatch(value)) {
      final decoded = value.replaceAllMapped(
        _ambiguous,
        (m) => String.fromCharCode(
          int.parse(m[0]!.substring(m[0]!.length - 2), radix: 16),
        ),
      );
      if (decoded == '.' || decoded == '..' || _unsafe.hasMatch(decoded)) {
        throw const FileFailure(FileError.unsafePath);
      }
    }
    return value;
  }

  static String validate(String path) {
    if (path.isEmpty) return path;
    if (path.length > 16384) throw const FileFailure(FileError.unsafePath);
    for (final piece in path.split('/')) {
      component(piece);
    }
    return path;
  }

  static List<String> segments(String path) =>
      path.isEmpty ? const [] : validate(path).split('/');

  static String join(String parent, String name) {
    component(name);
    return validate(parent.isEmpty ? name : '$parent/$name');
  }

  static String parent(String path) {
    validate(path);
    final i = path.lastIndexOf('/');
    return i < 0 ? '' : path.substring(0, i);
  }

  static String name(String path) => validate(path).split('/').last;

  static bool contains(String parent, String path, {bool recursive = true}) {
    validate(parent);
    validate(path);
    if (parent == path) return true;
    if (!recursive) return RemotePath.parent(path) == parent;
    return parent.isEmpty || path.startsWith('$parent/');
  }
}

/// Credentials belong exclusively to the secure server snapshot. There is no
/// toJson(), URL embedding, or diagnostic representation of this object.
final class FileConnection {
  FileConnection._(
    this.protocol,
    this.endpoint,
    this.root,
    this.username,
    this.password,
    this.timeoutSeconds, {
    this.share = '',
    this.domain = '',
    this.guest = false,
    this.signing = false,
    this.encryption = false,
  }) {
    if (endpoint.toString().length > 16384 ||
        timeoutSeconds < 1 ||
        timeoutSeconds > 300 ||
        [username, password, domain].any(
          (value) =>
              value.length > 8192 || value.contains(RegExp(r'[\x00\r\n]')),
        )) {
      throw const FileFailure(FileError.invalidAddress);
    }
  }

  final FileProtocol protocol;
  final Uri endpoint;
  final String root, username, password, share, domain;
  final int timeoutSeconds;
  final bool guest, signing, encryption;
  String get address => endpoint.toString();
  String get host => endpoint.host;
  int get port => endpoint.port;
  bool get isHttp => endpoint.scheme == 'http';
  Duration get timeout => Duration(seconds: timeoutSeconds);

  bool sameLocation(FileConnection other) =>
      protocol == other.protocol &&
      endpoint == other.endpoint &&
      share == other.share &&
      root == other.root &&
      domain == other.domain &&
      username == other.username &&
      guest == other.guest;

  static Uri _parse(String address, Set<String> schemes) {
    try {
      final raw = address.trim();
      final match = RegExp(r'^([a-zA-Z]+)://([^/?#]+)(/[^?#]*)?$')
          .firstMatch(raw);
      if (match == null ||
          raw.length > 16384 ||
          raw.contains(RegExp(r'[\x00-\x1f\x7f\\]')) ||
          match[2]!.contains(RegExp(r'[%@\s]')) ||
          match[2]!.endsWith(':')) {
        throw const FileFailure(FileError.invalidAddress);
      }
      // Uri.parse normalizes dot segments, so validate the raw components first.
      for (final part
          in (match[3] ?? '').split('/').where((s) => s.isNotEmpty)) {
        RemotePath.decodeSegment(part);
      }
      final uri = Uri.parse(raw);
      if (!schemes.contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasFragment ||
          uri.hasQuery ||
          (uri.hasPort && (uri.port < 1 || uri.port > 65535)) ||
          (uri.scheme == 'http' && !canConfirmMediaHttp(raw))) {
        throw const FileFailure(FileError.invalidAddress);
      }
      return uri;
    } on FileFailure {
      rethrow;
    } catch (_) {
      throw const FileFailure(FileError.invalidAddress);
    }
  }

  static List<String> _pieces(String root) => root
      .split('/')
      .where((s) => s.isNotEmpty)
      .map(RemotePath.component)
      .toList();

  static String _relative(List<String> base, String root) {
    final parts = _pieces(root);
    // A relative "dav" under /dav/ means /dav/dav/. Only an explicitly
    // absolute root can repeat the base prefix. Edits store relative roots.
    if (root.startsWith('/') &&
        base.isNotEmpty &&
        parts.length >= base.length &&
        base.asMap().entries.every((e) => e.value == parts[e.key])) {
      return RemotePath.validate(parts.skip(base.length).join('/'));
    }
    return RemotePath.validate(parts.join('/'));
  }

  factory FileConnection.webDav({
    required String address,
    String root = '',
    String username = '',
    String password = '',
    int timeoutSeconds = 20,
  }) {
    final uri = _parse(address, {'https', 'http'});
    final base = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (username.contains(':') || (username.isEmpty && password.isNotEmpty)) {
      throw const FileFailure(FileError.invalidAddress);
    }
    return FileConnection._(
      FileProtocol.webdav,
      uri.replace(pathSegments: [...base, '']),
      _relative(base, root),
      username,
      password,
      timeoutSeconds,
      guest: username.isEmpty,
    );
  }

  factory FileConnection.smb({
    required String host,
    int port = 445,
    String share = '',
    String root = '',
    String username = '',
    String password = '',
    String domain = '',
    bool guest = false,
    bool signing = false,
    bool encryption = false,
    int timeoutSeconds = 20,
  }) {
    var value = host.trim();
    if (!value.contains('://')) {
      if (!value.startsWith('[') &&
          ':'.allMatches(value).length > 1 &&
          !value.contains('/')) {
        value = '[$value]';
      }
      value = 'smb://$value';
    }
    final uri = _parse(value, {'smb'});
    final parts = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final requested = share.isEmpty ? (parts.firstOrNull ?? '') : share;
    if (requested.isNotEmpty) RemotePath.component(requested);
    if (port < 1 ||
        port > 65535 ||
        (parts.isNotEmpty && requested != parts.first) ||
        (uri.hasPort && port != 445 && uri.port != port) ||
        (guest && (signing || encryption))) {
      throw const FileFailure(FileError.invalidAddress);
    }
    final prefix = parts.skip(1).toList();
    final extra = _relative(
      parts.isEmpty && requested.isNotEmpty ? [requested] : parts,
      root,
    );
    final folder = [...prefix, if (extra.isNotEmpty) extra].join('/');
    return FileConnection._(
      FileProtocol.smb,
      Uri(scheme: 'smb', host: uri.host, port: uri.hasPort ? uri.port : port),
      RemotePath.validate(folder),
      guest ? '' : username,
      guest ? '' : password,
      timeoutSeconds,
      share: requested,
      domain: guest ? '' : domain,
      guest: guest,
      signing: signing,
      encryption: encryption,
    );
  }

  Map<String, dynamic> toSecureStorage() => {
    'protocol': protocol.name,
    'endpoint': address,
    'root': root,
    'username': username,
    'password': password,
    'domain': domain,
    'share': share,
    'guest': guest,
    'signing': signing,
    'encryption': encryption,
    'timeout': timeoutSeconds,
  };

  factory FileConnection.fromSecureStorage(Map<String, dynamic> data) {
    final protocol = FileProtocol.values.byName(data['protocol'] as String);
    final uri = _parse(
      data['endpoint'] as String,
      protocol == FileProtocol.webdav ? {'https', 'http'} : {'smb'},
    );
    final root = RemotePath.validate(data['root'] as String);
    final share = data['share'] as String;
    if (protocol == FileProtocol.smb) RemotePath.component(share);
    return FileConnection._(
      protocol,
      uri,
      root,
      data['username'] as String,
      data['password'] as String,
      data['timeout'] as int,
      share: share,
      domain: data['domain'] as String,
      guest: data['guest'] == true,
      signing: data['signing'] == true,
      encryption: data['encryption'] == true,
    );
  }
}

final class RemoteFile {
  const RemoteFile({
    required this.path,
    required this.isDirectory,
    this.size,
    this.modified,
    this.etag,
    this.remoteId,
  });
  final String path;
  final bool isDirectory;
  final int? size;
  final DateTime? modified;
  final String? etag, remoteId;
  String get name => RemotePath.name(path);
  String get parent => RemotePath.parent(path);
  String get extension {
    final value = name;
    final dot = value.lastIndexOf('.');
    return dot <= 0 ? '' : value.substring(dot + 1).toLowerCase();
  }

  static const videoExtensions = {
    'mkv',
    'mp4',
    'm4v',
    'avi',
    'mov',
    'wmv',
    'webm',
    'flv',
    'ts',
    'm2ts',
    'mts',
    'mpg',
    'mpeg',
    'vob',
    '3gp',
    'ogv',
    'asf',
    'rm',
    'rmvb',
    'divx',
    'mxf',
    'f4v',
  };
  bool get isVideo => !isDirectory && videoExtensions.contains(extension);
  bool get isSubtitle =>
      !isDirectory &&
      const {
        'srt',
        'vtt',
        'ass',
        'ssa',
        'sub',
        'idx',
        'sup',
        'ttml',
        'smi',
        'sami',
        'lrc',
      }.contains(extension);
  String get fingerprint =>
      jsonEncode([remoteId, size, modified?.microsecondsSinceEpoch, etag]);
  Map<String, dynamic> toJson() => {
    'path': path,
    'directory': isDirectory,
    'size': ?size,
    'modified': ?modified?.microsecondsSinceEpoch,
    'etag': ?etag,
    'id': ?remoteId,
  };
  factory RemoteFile.fromJson(Map<String, dynamic> data) => RemoteFile(
    path: RemotePath.validate(data['path'] as String),
    isDirectory: data['directory'] == true,
    size: data['size'] as int?,
    modified: data['modified'] == null
        ? null
        : DateTime.fromMicrosecondsSinceEpoch(
            data['modified'] as int,
            isUtc: true,
          ),
    etag: data['etag'] as String?,
    remoteId: data['id'] as String?,
  );
}

abstract class FileSystemProvider {
  FileSystemProvider(this.connection);
  final FileConnection connection;
  Future<void> connect(RequestScope scope);
  Future<void> authenticate(RequestScope scope) => connect(scope);
  Future<void> testConnection(RequestScope scope) async {
    await authenticate(scope);
    scope.check();
    await listDirectory('', scope);
    scope.check();
  }

  Future<List<String>> listShares(RequestScope scope) =>
      throw const FileFailure(FileError.missingShare);
  Future<List<RemoteFile>> listDirectory(String path, RequestScope scope);
  Future<RemoteFile> stat(String path, RequestScope scope);

  /// Every read has its own cursor, cancellation and backpressure. The end
  /// offset is exclusive and an omitted end reads to EOF.
  Stream<List<int>> openRead(
    RemoteFile file,
    RequestScope scope, {
    int start = 0,
    int? endExclusive,
  });
  Future<Uint8List> readRange(
    RemoteFile file,
    int start,
    int length,
    RequestScope scope,
  ) async {
    scope.check();
    if (length < 0 ||
        start < 0 ||
        length > 16 * 1024 * 1024 ||
        start + length < start ||
        (file.size != null && start + length > file.size!)) {
      throw const FileFailure(FileError.invalidRange);
    }
    if (length == 0) return Uint8List(0);
    final result = Uint8List(length);
    int offset = 0;
    await for (final bytes in openRead(
      file,
      scope,
      start: start,
      endExclusive: start + length,
    )) {
      scope.check();
      if (offset + bytes.length > length) {
        throw const FileFailure(FileError.invalidRange);
      }
      result.setRange(offset, offset + bytes.length, bytes);
      offset += bytes.length;
    }
    scope.check();
    if (offset != length) throw const FileFailure(FileError.invalidRange);
    return result;
  }

  Future<RemoteFile> resolvePlaybackSource(
    String path,
    RequestScope scope,
  ) async {
    final file = await stat(RemotePath.validate(path), scope);
    scope.check();
    if (file.path != path ||
        file.isDirectory ||
        file.size == null ||
        file.size! < 0) {
      throw const FileFailure(FileError.malformed);
    }
    return file;
  }

  Future<void> disconnect();

  /// Permanent account revocation also invalidates previously retained handles.
  Future<void> retire() => disconnect();
}
