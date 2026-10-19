import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'api.dart';
import 'models.dart';

String normalizeDeviceName(String value) {
  final text = value.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim();
  return text.isEmpty
      ? 'MyJellyfinClient Mobile'
      : String.fromCharCodes(text.runes.take(128));
}

class AppState extends ChangeNotifier {
  final SharedPreferences preferences;
  final FlutterSecureStorage secure;
  List<Server> servers = [];
  String? activeId;
  int revision = 0;
  final Map<String, Json> userData = {};
  Json settings = {...defaults};
  final Map<String, MediaApi> _apis = {};
  AppState(this.preferences, {FlutterSecureStorage? secure})
    : secure = secure ?? const FlutterSecureStorage();
  static const defaults = <String, dynamic>{
    'accentColor': 0xff0a84ff,
    'defaultModule': 0,
    'deviceName': 'MyJellyfinClient Mobile',
    'showItemCountInTitle': false,
    'showFolderTime': false,
    'previewTimePercent': 10,
    'preferEmbeddedCover': true,
    'sortFoldersSeparately': false,
    'thumbnailFill': true,
    'showPreviewImage': true,
    'showPlayProgress': true,
    'showMediaDuration': true,
    'showFileSize': true,
    'showNewBadge': true,
    'showHdrBadge': true,
    'showFrameRate': true,
    'showResolution': true,
    'simplifyResolution': true,
    'resumeFromLastPosition': true,
    'preciseSeek': false,
    'rewindSeconds': 15,
    'forwardSeconds': 15,
    'playerCacheSizeMB': 150,
    'autoHideControlsSeconds': 3,
    'autoFullscreenOnPlay': false,
    'showSkipButtons': false,
    'showSwitchMediaButton': true,
    'showScreenshotButton': true,
    'showPlayTitleToast': true,
    'longPressLeftRate': 0.5,
    'longPressRightRate': 2.0,
    'preferHwDecode': true,
    'screenshotFormat': 'jpg',
    'jpegQuality': 80,
    'rememberAudioTrack': true,
    'preferredAudioLanguage': '默认',
    'audioBoost': true,
    'rememberSubtitle': true,
    'preferredSubtitleLanguage': '默认',
    'externalSubtitleRule': 'sameFolderSameName',
    'danmakuEnabled': false,
    'danmakuSource': 'server',
    'danmakuApiUrl': '',
    'danmakuOpacity': 0.85,
    'danmakuFontSize': 24,
    'danmakuArea': 0.5,
    'danmakuDuration': 8.0,
    'danmakuOffset': 0.0,
  };
  bool flag(String key) => settings[key] == true;
  double value(String key) => number(settings[key], number(defaults[key]));
  String text(String key) => string(settings[key], string(defaults[key]));
  String deviceNameFor(String protocol) =>
      string(object(settings['deviceNames'])[protocol], text('deviceName'));
  Future<void> setDeviceName(String protocol, String value) => setSetting(
    'deviceNames',
    {...object(settings['deviceNames']), protocol: value},
  );
  Server? get active =>
      servers.where((s) => s.id == activeId).firstOrNull ?? servers.firstOrNull;
  MediaApi api(Server server) => _apis.putIfAbsent(
    server.id,
    () => MediaApi(server, deviceName: () => deviceNameFor(server.protocol)),
  );
  Future<void> load() async {
    final raw = preferences.getString('settings');
    if (raw != null) settings = {...defaults, ...object(jsonDecode(raw))};
    final saved = await secure.read(key: 'servers');
    if (saved != null) {
      servers = (jsonDecode(saved) as List)
          .map((s) => Server.fromJson(object(s)))
          .toList();
    }
    activeId = preferences.getString('activeServer');
  }

  Future<void> setSetting(String key, Object value) async {
    settings = {...settings, key: value};
    notifyListeners();
    await preferences.setString('settings', jsonEncode(settings));
  }

  Future<void> resetSettings() async {
    settings = {...defaults};
    notifyListeners();
    await preferences.setString('settings', jsonEncode(settings));
  }

  Future<void> select(Server server) async {
    activeId = server.id;
    notifyListeners();
    await preferences.setString('activeServer', server.id);
  }

  Future<void> saveServers(List<Server> next) async {
    await secure.write(
      key: 'servers',
      value: jsonEncode(next.map((s) => s.toJson()).toList()),
    );
    for (final old in servers) {
      if (!next.any((s) => identical(s, old))) _apis.remove(old.id);
    }
    servers = List.unmodifiable(next);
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
    final normalized = normalizeAddress(
      address,
      newProtocol:
          existing != null &&
              existing.address == normalizeAddress(address).toString() &&
              existing.protocol == protocol
          ? null
          : protocol,
    ).toString();
    final draft = Server(
      id: existing?.id ?? const Uuid().v4(),
      name: name,
      address: normalized,
      protocol: protocol,
      userId: '',
      userName: username,
      token: '',
      deviceId: registerDevice
          ? const Uuid().v4()
          : existing?.deviceId ?? const Uuid().v4(),
      clientName: existing?.clientName ?? '',
    );
    final api = MediaApi(draft, deviceName: () => deviceNameFor(protocol));
    final result = await api.login(username, password, scope);
    var info = <String, dynamic>{};
    try {
      info = object(await api.get('/System/Info/Public', scope: scope));
    } on Cancelled {
      rethrow;
    } catch (_) {
      /* Valid login survives unavailable public metadata. */
    }
    scope.check();
    final user = object(result['User']);
    final server = Server(
      id: draft.id,
      name: name.trim().isEmpty
          ? string(info['ServerName'], Uri.parse(normalized).host)
          : name.trim(),
      address: normalized,
      protocol: protocol,
      userId: string(user['Id']),
      userName: string(user['Name'], username),
      token: string(result['AccessToken']),
      deviceId: draft.deviceId,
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
    await saveServers(next);
    await select(server);
    return server;
  }

  String _userDataKey(Server server, String itemId) =>
      '${server.id}/${server.userId}/${server.deviceId}/${server.token.hashCode}/$itemId';
  MediaItem current(Server server, MediaItem item) =>
      userData.containsKey(_userDataKey(server, item.id))
      ? item.withUserData(userData[_userDataKey(server, item.id)]!)
      : item;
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
    userData[key] = {...?userData[key], ...patch};
    notifyListeners();
  }

  Json libraryPreference(Server server, String id) => object(
    jsonDecode(
      preferences.getString('library/${server.id}/${server.userId}/$id') ??
          '{}',
    ),
  );
  Future<void> saveLibraryPreference(Server server, String id, Json value) =>
      preferences.setString(
        'library/${server.id}/${server.userId}/$id',
        jsonEncode(value),
      );
}
