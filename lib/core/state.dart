import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'api.dart';
import 'models.dart';

class AppState extends ChangeNotifier {
  final SharedPreferences preferences;
  final bool supportsDirectMediaCodec;
  final FlutterSecureStorage secure;
  List<Server> servers = [];
  String? activeId;
  int revision = 0;
  int settingsRevision = 0;
  final Map<String, Json> userData = {};
  int cardSettingsRevision = 0, favoriteRevision = 0;
  Future<void> _settingWrites = Future.value();
  Future<void> _serverWrites = Future.value();
  static const cardSettings = {
    'showFolderTime',
    'showMediaDuration',
    'showResolution',
    'simplifyResolution',
    'showPreviewImage',
    'preferEmbeddedCover',
    'previewTimePercent',
    'showNewBadge',
    'showHdrBadge',
    'showPlayProgress',
    'thumbnailFill',
  };
  Object? _decode(Object? raw) {
    if (raw is! String) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }

  Json settings = {...defaults};
  final Map<Server, MediaApi> _apis = {};
  AppState(
    this.preferences, {
    FlutterSecureStorage? secure,
    this.supportsDirectMediaCodec = false,
  }) : secure = secure ?? const FlutterSecureStorage();
  static const defaults = defaultAppSettings;
  String get libraryCoverSource =>
      settings['libraryCoverSource'] == 'collage' ? 'collage' : 'server';
  bool flag(String key) => settings[key] == true;
  double value(String key) => number(settings[key], number(defaults[key]));
  String text(String key) => string(settings[key], string(defaults[key]));
  Server? get active =>
      servers.where((s) => s.id == activeId).firstOrNull ?? servers.firstOrNull;
  MediaApi api(Server server) =>
      _apis.putIfAbsent(server, () => MediaApi(server));
  @override
  void dispose() {
    for (final api in _apis.values) {
      api.close();
    }
    _apis.clear();
    super.dispose();
  }

  static const danmakuDurationScale = 1 / .7;
  static String _languageId(String value) => switch (value) {
    '默认' => 'auto',
    '关闭' => 'off',
    '简体中文' => 'zh-Hans',
    '繁体中文' => 'zh-Hant',
    _ => value,
  };
  Future<void> load() async {
    final raw = preferences.get('settings');
    if (raw != null) {
      settings = {...defaults, ...object(_decode(raw))};
      var migrated = settings.remove('audioBoost') != null;
      if (settings['accentColor'] == 0xffff9f0a) {
        settings['accentColor'] = defaults['accentColor'];
        migrated = true;
      }
      for (final key in [
        'preferredAudioLanguage',
        'preferredSubtitleLanguage',
      ]) {
        final old = settings[key];
        final next = _languageId(string(old, 'auto'));
        if (next != old) {
          settings[key] = next;
          migrated = true;
        }
      }
      if (migrated) {
        await preferences.setString('settings', jsonEncode(settings));
      }
    }
    final saved = await secure.read(key: 'servers');
    if (saved != null) {
      final list = _decode(saved);
      if (list is List) {
        servers = list
            .whereType<Map>()
            .map((s) => Server.fromJson(object(s)))
            .toList();
      }
    }
    final savedActive = preferences.get('activeServer');
    activeId = savedActive is String ? savedActive : null;
  }

  Future<void> setSetting(String key, Object value) async {
    if (settings[key] == value) return;
    if (cardSettings.contains(key)) cardSettingsRevision++;
    settingsRevision++;
    settings = {...settings, key: value};
    notifyListeners();
    await _persistSettings();
  }

  Future<void> resetSettings() async {
    cardSettingsRevision++;
    settingsRevision++;
    settings = {...defaults};
    notifyListeners();
    await _persistSettings();
  }

  Future<void> _persistSettings() {
    final snapshot = jsonEncode(settings);
    final written = _settingWrites.then((_) async {
      await preferences.setString('settings', snapshot);
    });
    _settingWrites = written.catchError((Object _) {});
    return written;
  }

  Future<void> select(Server server) async {
    activeId = server.id;
    notifyListeners();
    await preferences.setString('activeServer', server.id);
  }

  Future<void> saveServers(List<Server> next, {int? expectedRevision}) {
    final baseRevision = expectedRevision ?? revision;
    final snapshot = List<Server>.unmodifiable(next);
    final written = _serverWrites.then((_) async {
      if (revision != baseRevision) {
        throw const FormatException('本机服务器列表已改变，请重新预览');
      }
      await _persistServers(snapshot);
    });
    _serverWrites = written.catchError((Object _) {});
    return written;
  }

  Future<void> restoreBackup(
    List<Server> nextServers, {
    Json? nextSettings,
    int? expectedRevision,
    int? expectedSettingsRevision,
  }) {
    final baseRevision = expectedRevision ?? revision;
    final baseSettingsRevision = expectedSettingsRevision ?? settingsRevision;
    final serverSnapshot = List<Server>.unmodifiable(nextServers);
    final settingsSnapshot = nextSettings == null
        ? null
        : Map<String, dynamic>.unmodifiable({...defaults, ...nextSettings});
    final pending = Future.wait([_serverWrites, _settingWrites]);
    final written = pending.then((_) async {
      if (revision != baseRevision) {
        throw const FormatException('本机服务器列表已改变，请重新预览');
      }
      if (settingsSnapshot != null &&
          settingsRevision != baseSettingsRevision) {
        throw const FormatException('本机设置已改变，请重新预览');
      }
      final previousServers = servers;
      final previousEncodedServers = jsonEncode(
        previousServers.map((s) => s.toStorageJson()).toList(),
      );
      final nextEncodedServers = jsonEncode(
        serverSnapshot.map((s) => s.toStorageJson()).toList(),
      );
      await secure.write(key: 'servers', value: nextEncodedServers);
      if (settingsSnapshot != null) {
        try {
          final ok = await preferences.setString(
            'settings',
            jsonEncode(settingsSnapshot),
          );
          if (!ok) throw StateError('Failed to persist settings');
        } catch (_) {
          try {
            await secure.write(key: 'servers', value: previousEncodedServers);
          } catch (_) {}
          rethrow;
        }
      }
      for (final old in previousServers) {
        if (!serverSnapshot.any((s) => identical(s, old))) {
          _apis.remove(old)?.close();
        }
      }
      servers = serverSnapshot;
      revision++;
      if (settingsSnapshot != null) {
        if (cardSettings.any((key) => settings[key] != settingsSnapshot[key])) {
          cardSettingsRevision++;
        }
        settings = {...settingsSnapshot};
        settingsRevision++;
      }
      notifyListeners();
    });
    final settled = written.catchError((Object _) {});
    _serverWrites = settled;
    _settingWrites = settled;
    return written;
  }

  Future<void> _persistServers(List<Server> next) async {
    await secure.write(
      key: 'servers',
      value: jsonEncode(next.map((s) => s.toStorageJson()).toList()),
    );
    for (final old in servers) {
      if (!next.any((s) => identical(s, old))) _apis.remove(old)?.close();
    }
    servers = next;
    revision++;
    notifyListeners();
  }

  Future<Server> connect({
    required String name,
    required String address,
    required String protocol,
    required String username,
    required String password,
    required RequestScope scope,
    Server? existing,
    bool registerDevice = false,
  }) async {
    final baseRevision = revision;
    final entry = normalizeAddress(address).toString();
    final mediaEntry = normalizeAddress(address, stripWebPath: true).toString();
    final sameEntry =
        existing != null &&
        (existing.address == entry || existing.address == mediaEntry) &&
        existing.protocol == protocol;
    final normalized = sameEntry
        ? existing.address
        : normalizeAddress(
            address,
            newProtocol: protocol,
            stripWebPath: true,
          ).toString();
    final draft = Server(
      id: existing?.id ?? const Uuid().v4(),
      name: name,
      address: normalized,
      protocol: protocol,
      userId: '',
      userName: username,
      token: '',
      authorizationOnly: sameEntry && existing.authorizationOnly,
      deviceId: registerDevice || existing?.importedSession == true
          ? const Uuid().v4()
          : existing?.deviceId ?? const Uuid().v4(),
      clientName: existing?.clientName ?? '',
    );
    final api = MediaApi(draft);
    final result = await api
        .login(username, password, scope)
        .whenComplete(api.close);
    scope.check();
    final user = object(result['User']);
    final authenticated = Server.fromJson({
      ...draft.toJson(),
      'userId': user['Id'],
      'userName': string(user['Name']).trim().isEmpty ? username : user['Name'],
      'token': result['AccessToken'],
    });
    final metadata = MediaApi(authenticated);
    var info = <String, dynamic>{};
    try {
      info = object(await metadata.get('/System/Info/Public', scope: scope));
    } on Cancelled {
      rethrow;
    } catch (_) {
      /* Valid login survives unavailable public metadata. */
    } finally {
      metadata.close();
    }
    scope.check();
    final server = Server(
      id: draft.id,
      name: name.trim().isEmpty
          ? string(info['ServerName'], Uri.parse(normalized).host)
          : name.trim(),
      address: normalized,
      protocol: protocol,
      userId: string(user['Id']),
      userName: authenticated.userName,
      token: string(result['AccessToken']),
      deviceId: draft.deviceId,
      authorizationOnly: draft.authorizationOnly,
      clientName: draft.clientName,
      version: string(info['Version']),
      remoteServerId: string(info['Id'], string(result['ServerId'])),
    );
    final next = [...servers];
    final index = next.indexWhere((s) => s.id == server.id);
    if (index < 0) {
      next.add(server);
    } else {
      next[index] = server;
    }
    await saveServers(
      next,
      expectedRevision: existing != null ? baseRevision : null,
    );
    await select(server);
    return server;
  }

  String _userDataKey(Server server, String itemId) =>
      '${server.id}/${server.userId}/${server.deviceId}/${server.token.hashCode}/$itemId';
  Json? itemPatch(Server server, MediaItem item) =>
      userData[_userDataKey(server, item.id)];
  MediaItem current(Server server, MediaItem item) =>
      userData.containsKey(_userDataKey(server, item.id))
      ? item.withUserData(userData[_userDataKey(server, item.id)]!)
      : item;
  Future<void> toggleMediaStatus(
    Server server,
    MediaItem media,
    RequestScope scope, {
    required bool favorite,
  }) async {
    final item = current(server, media);
    final next = favorite ? !item.favorite : !item.played;
    if (favorite) {
      await api(server).favorite(item.id, next, scope);
    } else {
      await api(server).played(item.id, next, scope);
    }
    scope.check();
    final field = favorite ? 'IsFavorite' : 'Played';
    updateUserData(server, item, {field: next});
  }

  final Map<String, int> _historyRevisions = {};

  int historyRevision(Server server) =>
      _historyRevisions[_userDataKey(server, '')] ?? 0;

  void updateUserData(Server server, MediaItem item, Json patch) {
    if (!servers.any(
      (s) =>
          s.id == server.id &&
          s.userId == server.userId &&
          s.token == server.token &&
          s.deviceId == server.deviceId,
    )) {
      return;
    }
    final key = _userDataKey(server, item.id);
    if (patch.containsKey('IsFavorite')) favoriteRevision++;
    if (patch.containsKey('Played') ||
        patch.containsKey('PlaybackPositionTicks')) {
      _historyRevisions[_userDataKey(server, '')] = historyRevision(server) + 1;
    }
    userData[key] = {...?userData.remove(key), ...patch};
    if (userData.length > 4096) userData.remove(userData.keys.first);
    notifyListeners();
  }

  Json libraryPreference(Server server, String id) => object(
    _decode(
      preferences.get('library/${server.id}/${server.userId}/$id') ?? '{}',
    ),
  );
  Future<void> saveLibraryPreference(Server server, String id, Json value) =>
      preferences.setString(
        'library/${server.id}/${server.userId}/$id',
        jsonEncode(value),
      );
}
