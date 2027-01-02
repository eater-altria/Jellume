import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models.dart';
import 'media.dart';
import 'protocol.dart';

const int connectQueueBatch = 128;

typedef _Identity = ({String origin, String account});
final _identities = Expando<({String id, _Identity value})>();
final _key = RegExp(r'^[0-9a-f]{64}$');
final _itemId = RegExp(r'^[a-zA-Z0-9_-]{1,192}$');

_Identity? _identity(Server server, String? stableId) {
  if (server.needsHttpConsent ||
      !const {'jellyfin', 'emby', 'webdav', 'smb'}.contains(server.protocol)) {
    return null;
  }
  final id = server.isFileSource ? '' : stableId ?? server.remoteServerId;
  if (!server.isFileSource &&
      (id.trim().isEmpty ||
          server.userId.trim().isEmpty ||
          server.remoteServerId.isNotEmpty && server.remoteServerId != id)) {
    return null;
  }
  final previous = _identities[server];
  if (previous != null && previous.id == id) return previous.value;
  final value = (
    origin: ConnectMediaReference.origin(server, stableId: id),
    account: ConnectMediaReference.accountIdentity(server),
  );
  _identities[server] = (id: id, value: value);
  return value;
}

String _digest(_Identity scope, String resource, [int? season, int? episode]) =>
    sha256
        .convert(
          utf8.encode(
            jsonEncode([
              'connect.queue.v1',
              scope.origin,
              scope.account,
              resource,
              season,
              episode,
            ]),
          ),
        )
        .toString();

/// Shared by the controller and the TV. Server row IDs, URLs, titles and
/// tokens are never used as substitutes for a missing upstream identity.
Iterable<String> connectQueueKeys(
  Server server,
  MediaItem item, {
  String? sourceId,
  String? stableId,
}) sync* {
  if (item.id.isEmpty || item.isContainer || item.isSeries) return;
  final scope = _identity(server, stableId);
  if (scope == null) return;
  if (!server.isFileSource) {
    // PlaybackQueue admits only one row per server item, across all cuts.
    if (_itemId.hasMatch(item.id)) yield _digest(scope, item.id);
    return;
  }
  final seen = <String>{};
  for (final source in item.sources) {
    if (sourceId != null && source['Id'] != sourceId) continue;
    final path = source['Path'];
    if (path is! String ||
        !ConnectMediaReference.validVideo(path) ||
        server.protocol == 'smb' &&
            path.split('/').any((s) => s.endsWith(' ') || s.endsWith('.')) ||
        !seen.add(path)) {
      continue;
    }
    yield _digest(scope, path, item.seasonNumber, item.episodeNumber);
  }
}

// A manual mapping may change the share, login, root, file name and catalog
// identity. Keep just the original digest, attached to this resolved row,
// outside MediaItem.data and therefore out of history, backups and snapshots.
final _aliases = Expando<({_Identity local, String key})>();

void rememberConnectQueueAlias(
  Server server,
  MediaItem resolved,
  ConnectMediaReference original,
) {
  if (!original.file) return;
  final local = _identity(server, null);
  if (local == null) return;
  final origin = (
    origin: original.data['origin'] as String,
    account: original.data['account'] as String,
  );
  final key = _digest(
    origin,
    original.path,
    original.data['season'] as int?,
    original.data['episode'] as int?,
  );
  _aliases[resolved] = (local: local, key: key);
}

void inheritConnectQueueAlias(MediaItem previous, MediaItem next) {
  if (previous.id == next.id && !identical(previous, next)) {
    _aliases[next] = _aliases[previous];
  }
}

Iterable<String> connectQueueRowKeys(
  Server server,
  MediaItem item, {
  String? sourceId,
  String? stableId,
}) sync* {
  yield* connectQueueKeys(server, item, sourceId: sourceId, stableId: stableId);
  final alias = _aliases[item];
  if (alias != null && alias.local == _identity(server, stableId)) {
    yield alias.key;
  }
}

List<String> connectQueueRequestKeys(Json request) {
  final values = request['keys'];
  if (request.length != 2 ||
      request['revision'] is! int ||
      values is! List ||
      values.isEmpty ||
      values.length > connectQueueBatch) {
    throw const ConnectFailure('invalid');
  }
  final keys = <String>{};
  for (final value in values) {
    if (value is! String ||
        value.length != 64 ||
        !_key.hasMatch(value) ||
        !keys.add(value)) {
      throw const ConnectFailure('invalid');
    }
  }
  return keys.toList(growable: false);
}
