import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../network_policy.dart';
import 'connect.dart';
import 'security.dart';

const controllerTypes = {'android', 'ios', 'browser'};
const televisionTypes = {'androidTv', 'appleTv'};

class ConnectRecord {
  ConnectRecord({
    required this.hostId,
    required this.deviceId,
    required this.name,
    required this.type,
    required this.key,
    required this.permissions,
    required this.lastSeen,
    this.endpoint,
    this.remembered = false,
    this.alias,
    this.inputOnly = false,
  });

  final String hostId, deviceId, type;
  final Uint8List key;
  String name;
  String? alias;
  Uri? endpoint;
  DateTime lastSeen;
  Set<ConnectPermission> permissions;
  final bool remembered, inputOnly;

  ConnectDevice describe({required bool host, required bool online}) =>
      ConnectDevice(
        id: host ? deviceId : hostId,
        name: alias ?? name,
        type: type,
        online: online,
        lastSeen: lastSeen,
        remembered: remembered,
        inputOnly: host && inputOnly,
        permissions: Set.unmodifiable(permissions),
      );

  void destroy() => key.fillRange(0, key.length, 0);

  Json _serialize() => {
    'hostId': hostId,
    'deviceId': deviceId,
    'name': name,
    'type': type,
    'key': encodeConnect(key),
    'permissions': [for (final p in permissions) p.name],
    'lastSeen': lastSeen.millisecondsSinceEpoch,
    'alias': ?alias,
    'endpoint': ?endpoint?.origin,
  };

  factory ConnectRecord._restore(Json data, String? host) {
    final hostId = data['hostId'] as String;
    final deviceId = data['deviceId'] as String;
    decodeConnect(hostId, length: 16);
    decodeConnect(deviceId, length: 16);
    final type = data['type'] as String;
    if (host != null
        ? host != hostId || !const {'android', 'ios'}.contains(type)
        : !televisionTypes.contains(type)) {
      throw const ConnectFailure('storage');
    }
    final endpoint = data['endpoint'] == null
        ? null
        : Uri.parse(data['endpoint'] as String);
    if (endpoint != null &&
        (endpoint.scheme != 'http' ||
            endpoint.userInfo.isNotEmpty ||
            endpoint.hasQuery ||
            endpoint.hasFragment ||
            endpoint.path.isNotEmpty ||
            !isAllowedHttpHost(endpoint.host) ||
            endpoint.port < 1 ||
            endpoint.port > 65535)) {
      throw const ConnectFailure('storage');
    }
    final grants = (data['permissions'] as List).cast<String>();
    return ConnectRecord(
      hostId: hostId,
      deviceId: deviceId,
      type: type,
      remembered: true,
      name: connectName(data['name']),
      alias: data['alias'] == null ? null : connectName(data['alias']),
      key: decodeConnect(data['key'], length: 32),
      permissions: connectPermissions
          .where((p) => grants.contains(p.name))
          .toSet(),
      lastSeen: DateTime.fromMillisecondsSinceEpoch(data['lastSeen'] as int),
      endpoint: endpoint,
    );
  }
}

/// This key never passes through AppState settings, backup or remote editing.
/// Writes are serialized so an earlier last-seen write cannot undo revocation.
class ConnectDeviceStore {
  ConnectDeviceStore(this.secure, {required this.host});

  final FlutterSecureStorage secure;
  final bool host;
  final records = <String, ConnectRecord>{};
  String get _storageKey => host ? 'connect.host.v1' : 'connect.controller.v1';
  String id = randomId();
  bool _loaded = false, _disposed = false;
  bool _resumeBlocked = false;
  bool get resumeBlocked => _resumeBlocked;
  Future<void>? _loading;
  Future<void> _tail = Future.value();

  Future<void> load() => _loaded ? Future.value() : _loading ??= _load();

  Future<void> _load() async {
    try {
      final text = await secure.read(key: _storageKey);
      if (_disposed) throw const ConnectFailure('cancelled');
      if (text != null) {
        final data = jsonDecode(text) as Json;
        final identity = data['id'] as String;
        decodeConnect(identity, length: 16);
        final entries = (data['records'] as List).cast<Json>();
        if (entries.length > connectDeviceLimit) {
          throw const ConnectFailure('storage');
        }
        final restored = <String, ConnectRecord>{};
        for (final item in entries) {
          final record = ConnectRecord._restore(item, host ? identity : null);
          restored[host ? record.deviceId : record.hostId] = record;
        }
        records.addAll(restored);
        id = identity;
        // Earlier controller records have no suppression marker.
        _resumeBlocked = !host && data['resumeBlocked'] == true;
      }
      _loaded = true;
    } catch (_) {
      throw const ConnectFailure('storage');
    } finally {
      _loading = null;
    }
  }

  /// If a device preference could not be committed, retain the manual
  /// pairing but prevent an older last-TV value from reactivating it.
  Future<void> setResumeBlocked(bool blocked) async {
    if (host) throw const ConnectFailure('unsupported');
    await load();
    if (!blocked && !_resumeBlocked) return;
    _resumeBlocked = blocked;
    try {
      await save();
    } catch (_) {
      _resumeBlocked = true;
      rethrow;
    }
  }

  Future<void> save() {
    if (!_loaded || _disposed) throw const ConnectFailure('storage');
    final job = _tail.then((_) async {
      try {
        final persistent = records.values.where((record) => record.remembered);
        if (persistent.length > connectDeviceLimit) {
          throw const ConnectFailure('storage');
        }
        await secure.write(
          key: _storageKey,
          value: jsonEncode({
            'id': id,
            if (!host && _resumeBlocked) 'resumeBlocked': true,
            'records': [for (final record in persistent) record._serialize()],
          }),
        );
      } catch (_) {
        throw const ConnectFailure('storage');
      }
    });
    _tail = job.catchError((Object _) {});
    return job;
  }

  Future<void> dispose() async {
    _disposed = true;
    await _tail;
    for (final record in records.values) {
      record.destroy();
    }
    records.clear();
  }
}
