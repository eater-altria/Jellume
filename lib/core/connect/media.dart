import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../files/file_source.dart';
import '../models.dart';
import 'protocol.dart';

String _digest(List<Object?> values) =>
    sha256.convert(utf8.encode(jsonEncode(values))).toString();

final _hash = RegExp(r'^[0-9a-f]{64}$');
final _identifier = RegExp(r'^[a-zA-Z0-9_\-]{1,192}$');

Never _invalid() => throw const ConnectFailure('invalid');

/// Protocol values never act as local database IDs or network locations.
/// A new provider must define its own locator and resolver before opt-in.
final class ConnectMediaReference {
  const ConnectMediaReference._(this.data);
  final Json data;
  String get kind => data['kind'];
  bool get file => kind == 'smb' || kind == 'webdav';
  String get path => data['path'];
  String get itemId => data['item'];
  String? get version => data['version'];

  static String origin(Server server, {String? stableId}) {
    final file = server.fileSource;
    if (file != null) {
      return _digest([
        file.protocol.name,
        file.endpoint.toString(),
        file.share,
        file.root,
      ]);
    }
    final id = stableId ?? server.remoteServerId;
    if (id.trim().isEmpty) throw const ConnectFailure('sourceMissing');
    return _digest([server.protocol, id]);
  }

  static String accountIdentity(Server server) {
    final file = server.fileSource;
    if (file != null) return _digest([file.domain, file.username, file.guest]);
    if (server.userId.isEmpty) throw const ConnectFailure('wrongAccount');
    return _digest([server.protocol, server.userId]);
  }

  bool sameAccount(Server server) =>
      server.protocol == kind && data['account'] == accountIdentity(server);
  bool matches(Server server, {String? stableId}) =>
      sameAccount(server) &&
      data['origin'] == origin(server, stableId: stableId);

  factory ConnectMediaReference.create(
    Server server,
    MediaItem item,
    String? sourceId, {
    RemoteFile? snapshot,
    String? stableId,
    String? audio,
    String? subtitle,
  }) {
    final sources = item.sources;
    final source = sourceId == null
        ? sources.firstOrNull
        : sources.where((s) => s['Id'] == sourceId).firstOrNull;
    if (sourceId != null &&
        source == null &&
        (server.isFileSource || sources.isNotEmpty)) {
      throw const ConnectFailure('notFound');
    }
    if (server.isFileSource && sourceId == null && sources.length > 1) {
      throw const ConnectFailure('ambiguous');
    }
    final id = sourceId ?? sources.singleOrNull?['Id'];
    if (server.isFileSource &&
        (source == null ||
            snapshot != null && snapshot.path != source['Path'])) {
      throw const ConnectFailure('notFound');
    }
    return ConnectMediaReference.parse(<String, dynamic>{
      'kind': server.protocol,
      'origin': origin(server, stableId: stableId),
      'account': accountIdentity(server),
      'audio': ?audio,
      'subtitle': ?subtitle,
      'season': ?item.seasonNumber,
      'episode': ?item.episodeNumber,
      if (server.isFileSource) ...{
        'path': source!['Path'],
        'direct': item.data['FileDirect'] == true,
        'size': ?snapshot?.size ?? source['Size'],
        if (snapshot != null &&
            (snapshot.etag != null ||
                snapshot.modified != null ||
                snapshot.remoteId != null))
          'fingerprint': _digest([snapshot.fingerprint]),
      } else ...{
        'item': item.id,
        if (item.seriesId.isNotEmpty) 'series': _digest([item.seriesId]),
        if (id is String && id.isNotEmpty) 'version': _digest([id]),
      },
    });
  }

  factory ConnectMediaReference.parse(Object? raw) {
    if (raw is! Map<String, dynamic>) _invalid();
    final value = Map<String, dynamic>.unmodifiable(raw);
    final ref = ConnectMediaReference._(value);
    if (!const {'smb', 'webdav', 'jellyfin', 'emby'}.contains(value['kind'])) {
      _invalid();
    }
    final allowed = {
      'kind',
      'origin',
      'account',
      'season',
      'episode',
      'audio',
      'subtitle',
      if (ref.file) ...{
        'path',
        'direct',
        'size',
        'fingerprint',
      } else ...{
        'item',
        'version',
        'series',
      },
    };
    if (value.keys.any((k) => !allowed.contains(k))) _invalid();
    if (value.containsKey('audio') &&
            !const {'eng', 'chi', 'jpn'}.contains(value['audio']) ||
        value.containsKey('subtitle') &&
            !const {
              'eng',
              'zh-Hans',
              'zh-Hant',
              'off',
            }.contains(value['subtitle'])) {
      _invalid();
    }
    for (final key in [
      'origin',
      'account',
      'version',
      'series',
      'fingerprint',
    ]) {
      if (!value.containsKey(key) && key != 'origin' && key != 'account') {
        continue;
      }
      final v = value[key];
      if (v is! String || !_hash.hasMatch(v)) _invalid();
    }
    for (final key in ['size', 'season', 'episode']) {
      if (!value.containsKey(key)) continue;
      final v = value[key];
      if (v is! int || v < 0 || v > 9007199254740991) _invalid();
    }
    if (ref.file) {
      if (value.containsKey('direct') && value['direct'] is! bool ||
          value['direct'] == true &&
              (value.containsKey('season') || value.containsKey('episode'))) {
        _invalid();
      }
      final path = value['path'];
      if (path is! String ||
          !validVideo(path) ||
          ref.kind == 'smb' &&
              path.split('/').any((s) => s.endsWith(' ') || s.endsWith('.'))) {
        _invalid();
      }
    } else if (value['item'] is! String || !_identifier.hasMatch(ref.itemId)) {
      _invalid();
    }
    return ref;
  }

  static bool validVideo(String path) {
    try {
      RemotePath.validate(path);
      if (path.contains(':') ||
          path.contains('\uFFFD') ||
          RegExp(r'[\u202a-\u202e\u2066-\u2069]').hasMatch(path)) {
        return false;
      }
      return RemoteFile(path: path, isDirectory: false).isVideo;
    } on FileFailure {
      return false;
    }
  }

  bool sameFile(RemoteFile candidate) =>
      candidate.isVideo &&
      candidate.path == path &&
      (data['size'] == null || data['size'] == candidate.size) &&
      (data['fingerprint'] == null ||
          data['fingerprint'] == _digest([candidate.fingerprint]));

  void verifyItem(MediaItem item) {
    if (!file &&
            (item.id != itemId ||
                data['series'] != null &&
                    data['series'] != _digest([item.seriesId])) ||
        item.isContainer ||
        item.isSeries ||
        item.isEpisode && !item.isAvailableEpisode ||
        data['season'] != null && data['season'] != item.seasonNumber ||
        data['episode'] != null && data['episode'] != item.episodeNumber) {
      throw const ConnectFailure('notFound');
    }
  }

  List<Json> versions(MediaItem item) {
    verifyItem(item);
    return item.sources
        .where(
          (s) =>
              s['Id'] is String &&
              (version == null || version == _digest([s['Id']])),
        )
        .toList();
  }
}
