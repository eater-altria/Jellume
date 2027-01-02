import 'dart:async';

import 'package:flutter/foundation.dart';

import '../http_transport.dart';
import '../models.dart';
import '../state.dart';

export '../http_transport.dart' show RequestScope;
export '../models.dart' show Json, object;
export 'protocol.dart';

import 'protocol.dart';

enum ConnectStatus {
  disconnected,
  discovering,
  pairing,
  awaitingApproval,
  connecting,
  connected,
  reconnecting,
  suspended,
  unauthorized,
  incompatible,
  error,
}

class ConnectDevice {
  const ConnectDevice({
    required this.id,
    required this.name,
    required this.type,
    this.online = false,
    this.remembered = false,
    this.inputOnly = false,
    this.lastSeen,
    this.permissions = const {},
  });

  final String id, name, type;
  final bool online, remembered, inputOnly;
  final DateTime? lastSeen;
  final Set<ConnectPermission> permissions;
}

class ConnectApproval {
  const ConnectApproval(
    this.device,
    this.code,
    this.scope, {
    this.inputOnly = false,
  });
  final ConnectDevice device;
  final String code;
  final RequestScope scope;
  final bool inputOnly;
}

enum ConnectDecision { deny, once, always, inputOnly }

/// Only set when the native discovery operation reports a policy denial.
/// An empty nearby list or a network timeout is not evidence of denial.
abstract interface class ConnectDiscoveryStatus {
  bool get localNetworkDenied;
}

/// A pairing route temporarily takes focus from the requesting search field.
/// Its caller must resolve the grant with that field's restored session, or
/// null if it could not return. No widget or controller enters the transport.
abstract interface class ConnectSearchPairing {
  void Function(String? sessionId)? reserveSearch(String fieldType);
}

abstract interface class ConnectTelevision implements Listenable {
  String get name;
  bool get enabled;
  bool get accepting;
  bool get listening;
  String? get errorCode;
  List<String> get addresses;
  String? get address;
  Uri? get link;
  DateTime? get expiresAt;
  List<ConnectDevice> get devices;
  int get onlineCount;
  int get pairingRevision;
  Future<void> enable({String? address});
  Future<void> disable();
  Future<void> setAccepting(bool value);
  Future<void> setName(String name);
  Future<void> showPairing({bool inputOnly = false});
  void hidePairing();
  Future<void> refreshPairing();
  Future<void> rename(String id, String name);
  Future<void> grant(String id, Set<ConnectPermission> permissions);
  void disconnect(String id);
  Future<void> revoke(String id);
  Future<void> revokeAll();
}

abstract interface class ConnectController implements Listenable {
  ConnectStatus get status;
  String? get errorCode;
  String? get code;
  ConnectDevice? get device;
  List<ConnectDevice> get devices;
  bool get connected;
  Json get state;
  Set<ConnectPermission> get permissions;
  Future<void> discover();
  Future<void> stopDiscovery();
  Future<void> pair(String link);
  Future<void> reconnect(String id);
  Future<void> forget(String id);
  Future<void> rename(String id, String name);
  Future<void> disconnect();
  Future<Json> send(String action, [Json payload = const {}]);
  Future<Json> sendScoped(String action, Json payload, RequestScope scope);
}

class ConnectCommand {
  const ConnectCommand(
    this.deviceId,
    this.action,
    this.payload,
    this.scope,
    this.permissions, {
    this.browser = false,
  });
  final String deviceId, action;
  final bool browser;
  final Json payload;
  final RequestScope scope;
  final Set<ConnectPermission> permissions;
  bool get canActivateMedia =>
      connectCanActivateMedia(permissions, browser: browser);
  void check() => scope.check();
}

typedef ConnectHandler = FutureOr<Json> Function(ConnectCommand command);

/// Shared application-scoped interfaces. Publishing a section replaces that
/// section. The network layer computes a delta for each authorized recipient.
abstract interface class ConnectBus {
  AppState get app;
  bool get television;
  ConnectTelevision get host;
  ConnectController get client;
  Json get state;
  ValueListenable<bool> get observing;
  ValueListenable<bool> get technical;
  ValueListenable<bool> get localPlayback;
  void setLocalPlayback(bool active);
  void publish(String section, Json? value);
  VoidCallback bind(
    String namespace,
    ConnectHandler handler, {
    void Function(String deviceId)? disconnected,
  });

  /// Blocks every remote action while a physical-only prompt owns the TV.
  VoidCallback blockRemote();
  bool get blocked;
  ConnectPlayer? get player;
  VoidCallback attachPlayer(ConnectPlayer player);
}

abstract interface class ConnectPlayer {
  Server get server;
  MediaItem get item;
  String? get sourceId;
  String get playbackId;
  Duration get position;
  bool get playing;
  Future<void> pauseForHandoff(String expectedPlaybackId);
  Future<void> enqueue(
    MediaItem item, {
    required String? sourceId,
    required bool next,
    required int revision,
  });
  Future<void> play(
    MediaItem item, {
    required String? sourceId,
    required Duration? position,
    required bool restart,
    RequestScope? scope,
  });
  Future<void> close();
}

/// A first-motion acknowledgement and the final pause may be separated by a
/// slow source selection. Never force an unguarded seek on an older player.
const connectHandoffTolerance = Duration(seconds: 4);

abstract interface class ConnectHandoffPlayer implements ConnectPlayer {
  int get seekRevision;
  bool get handoffSeekable;
  Future<void> alignForHandoff({
    required String expectedPlaybackId,
    required int expectedSeekRevision,
    required Duration expectedPosition,
    required Duration target,
    required RequestScope scope,
  });
}
