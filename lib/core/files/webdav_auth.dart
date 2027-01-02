part of 'webdav_provider.dart';

// Parse challenge boundaries only outside quoted strings (qop lists, realms).
String _authorize(
  FileConnection connection,
  String method,
  Uri uri,
  String challenge,
) {
  final user = connection.username;
  final password = connection.password;
  if (user.contains(':') ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(user + password)) {
    _fail(FileError.authentication);
  }
  final schemes = <String, Map<String, String>>{};
  final token = RegExp(
    r'''([a-zA-Z0-9_-]+)(?:\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^,\s]+)))?''',
  );
  Map<String, String>? params;
  for (final match in token.allMatches(challenge)) {
    final name = match[1]!.toLowerCase();
    final value = match[2] ?? match[3];
    if (value == null) {
      params = schemes[name] = {};
    } else {
      params?[name] = value.replaceAllMapped(RegExp(r'\\(.)'), (m) => m[1]!);
    }
  }
  final d = schemes['digest'];
  if (d == null) {
    if (!schemes.containsKey('basic')) {
      _fail(
        challenge.isEmpty
            ? FileError.authentication
            : FileError.unsupportedAuth,
      );
    }
    return 'Basic ${base64Encode(utf8.encode('$user:$password'))}';
  }
  final realm = d['realm'], nonce = d['nonce'];
  final algorithm = (d['algorithm'] ?? 'MD5').toUpperCase();
  final hash = switch (algorithm) {
    'MD5' || 'MD5-SESS' => md5,
    'SHA-256' || 'SHA-256-SESS' => sha256,
    _ => _fail(FileError.unsupportedAuth),
  };
  final qop = d['qop']?.toLowerCase().split(',').map((s) => s.trim());
  if (realm == null ||
      nonce == null ||
      nonce.isEmpty ||
      (qop != null && !qop.contains('auth')) ||
      d['userhash'] == 'true') {
    _fail(FileError.unsupportedAuth);
  }
  String h(String input) => hash.convert(utf8.encode(input)).toString();
  String quoted(String value) =>
      '"${value.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';
  final random = Random.secure();
  final cnonce = base64Url.encode(
    List.generate(18, (_) => random.nextInt(256)),
  );
  const nc = '00000001';
  final path = uri.path.isEmpty ? '/' : uri.path;
  final session = algorithm.endsWith('-SESS');
  var ha1 = h('$user:$realm:$password');
  if (session) ha1 = h('$ha1:$nonce:$cnonce');
  final ha2 = h('$method:$path');
  final response = qop == null
      ? h('$ha1:$nonce:$ha2')
      : h('$ha1:$nonce:$nc:$cnonce:auth:$ha2');
  return 'Digest ${['username=${quoted(latin1.decode(utf8.encode(user)))}', 'realm=${quoted(realm)}', 'nonce=${quoted(nonce)}', 'uri=${quoted(path)}', 'response=${quoted(response)}', 'algorithm=$algorithm', if (d.containsKey('opaque')) 'opaque=${quoted(d['opaque']!)}', if (qop != null) 'qop=auth', if (qop != null) 'nc=$nc', if (session || qop != null) 'cnonce=${quoted(cnonce)}'].join(', ')}';
}
