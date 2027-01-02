import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'connect.dart';
import 'connection.dart';
import 'device_store.dart';
import 'platform.dart';
import 'security.dart';
import 'transport.dart';

/// Mobile controller. Views may come and go without owning a socket. Only
/// explicitly remembered, authenticated identities participate in discovery
/// based reconnection. Transient credentials never leave this process.
class ConnectClient extends ChangeNotifier
    implements ConnectController, ConnectDiscoveryStatus {
  ConnectClient(
    this.bus,
    this.platform, {
    required this.type,
    this.loopback = false,
  }) : store = ConnectDeviceStore(bus.app.secure, host: false);

  final ConnectBus bus;
  final ConnectPlatform platform;
  final ConnectDeviceStore store;
  final String type;
  final bool loopback;
  final _nearby = <String, ConnectEndpoint>{};
  static const _last = 'connect.last';
  Future<void> _lastWrites = Future.value();
  bool _disposed = false, _foreground = true, _discovering = false;
  bool _userDiscovery = false;
  bool _watching = false;
  void _watch(bool active) {
    if (active == _watching) return;
    _watching = active;
    unawaited(platform.invoke(active ? 'watchNetwork' : 'stopWatchingNetwork'));
  }

  int _scanEpoch = 0;
  static const _candidateLimit = 5;
  List<Uri> _candidates(ConnectRecord record) {
    final seen = _nearby[record.hostId];
    final verified = record.endpoint;
    final discovered = <Uri>{if (seen != null) seen.uri, ...?seen?.alternates};
    final advertised = verified != null && discovered.remove(verified);
    return [
      if (advertised) verified,
      ...discovered.take(
        verified == null ? _candidateLimit : _candidateLimit - 1,
      ),
      if (verified != null && !advertised) verified,
    ];
  }

  static const _fastRetries = 7;
  int _epoch = 0, _retry = 0;
  bool _waitingForTv = false, _usedDiscoveryHint = false;
  @visibleForTesting
  Duration Function(Duration)? retryDelayForTesting;
  int? _restoring;
  bool _resumeRestore = false;
  Timer? _reconnectTimer, _scanTimer;
  ConnectConnection? _connection;
  ConnectRecord? _target;
  String? _name;
  bool get _auto =>
      bus.app.preferences.getBool('connect.autoReconnect') ?? true;
  bool get _scan => bus.app.preferences.getBool('connect.autoDiscover') ?? true;
  bool get _available => !bus.television && !_disposed && _foreground;
  bool get _mayRetry => _available && _auto && !localNetworkDenied;
  bool get _rememberedTarget {
    final peer = _target;
    return peer != null &&
        peer.remembered &&
        identical(store.records[peer.hostId], peer);
  }

  void _cancelRecovery() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _waitingForTv = false;
    _usedDiscoveryHint = false;
  }

  @override
  bool localNetworkDenied = false;
  @override
  String? code, errorCode;
  @override
  ConnectStatus status = ConnectStatus.disconnected;
  @override
  bool get connected =>
      status == ConnectStatus.connected && _connection?.connected == true;
  @override
  Json state = const {};
  @override
  Set<ConnectPermission> get permissions =>
      connected ? _target!.permissions : const {};
  @override
  ConnectDevice? get device =>
      _target?.describe(host: false, online: connected);
  @override
  List<ConnectDevice> get devices => [
    for (final record in store.records.values)
      record.describe(
        host: false,
        online:
            _nearby.containsKey(record.hostId) ||
            connected && _target == record,
      ),
    if (_target?.remembered == false) device!,
    for (final endpoint in _nearby.values)
      if (!store.records.containsKey(endpoint.id) &&
          endpoint.id != _target?.hostId)
        ConnectDevice(
          id: endpoint.id,
          type: 'tv',
          name: endpoint.name,
          online: true,
        ),
  ];

  void _publish(ConnectStatus value, [String? error]) {
    if (_disposed) return;
    _watch(
      _available &&
          _target != null &&
          (value == ConnectStatus.connected ||
              _mayRetry &&
                  (_waitingForTv ||
                      value == ConnectStatus.reconnecting ||
                      value == ConnectStatus.error && error == 'network')),
    );
    errorCode = error;
    status = value;
    notifyListeners();
  }

  /// Serialize selection, disconnect and unsolicited close writes. Check
  /// guards inside the queue so a delayed save cannot resurrect an old TV.
  Future<void> _persistLast(
    String? id, {
    String? keep,
    String? only,
    bool switching = false,
  }) {
    final preferences = bus.app.preferences;
    final job = _lastWrites.then((_) async {
      try {
        if (id == null) {
          final previous = preferences.getString(_last);
          if (previous == null ||
              previous == keep ||
              only != null && previous != only) {
            return;
          }
          if (!await preferences.remove(_last)) {
            throw const ConnectFailure('storage');
          }
        } else if (!await preferences.setString(_last, id)) {
          throw const ConnectFailure('storage');
        }
      } catch (_) {
        // SharedPreferences may already have changed its in-memory cache even
        // though the old value is still on disk. Record the failure separately.
        final suppressed = store.resumeBlocked;
        await store.setResumeBlocked(true);
        // A previous failed disconnect must not strand the picker after a
        // restart. A subsequent explicit switch is safe once the stale
        // preference is durably suppressed, even if removal still fails.
        if (switching && suppressed) return;
        throw const ConnectFailure('storage');
      }
      if (id != null && store.resumeBlocked) {
        await store.setResumeBlocked(false);
      }
    });
    _lastWrites = job.catchError((Object _) {});
    return job;
  }

  Future<void> restore() async {
    if (!_available) return;
    final epoch = _epoch;
    _restoring = epoch;
    try {
      await store.load();
      await _lastWrites;
      if (!_available || epoch != _epoch) return;
      notifyListeners();
      final id = bus.app.preferences.getString(_last);
      if (id == null ||
          store.resumeBlocked ||
          !_auto ||
          !store.records.containsKey(id)) {
        return;
      }
      _target = store.records[id];
      if (_scan) unawaited(_startDiscovery());
      unawaited(_resume());
    } catch (_) {
      if (epoch == _epoch) _publish(ConnectStatus.error, 'storage');
    } finally {
      if (_restoring == epoch) _restoring = null;
    }
  }

  @override
  Future<void> discover() async {
    if (!_available) return;
    final denied = localNetworkDenied;
    localNetworkDenied = false;
    _usedDiscoveryHint = false;
    if (denied && _auto && _rememberedTarget && _connection == null) {
      _waitingForTv = true;
    }
    if (denied) notifyListeners();
    if (_discovering) await stopDiscovery();
    if (!_available) return;
    _userDiscovery = true;
    if (!connected &&
        _connection == null &&
        status != ConnectStatus.reconnecting) {
      _publish(ConnectStatus.discovering);
    }
    try {
      await store.load();
      if (_userDiscovery && _available) await _startDiscovery();
    } catch (_) {
      if (!connected) _publish(ConnectStatus.error, 'storage');
    }
  }

  Future<void> _startDiscovery() async {
    if (!_available || _discovering || localNetworkDenied) return;
    final scan = ++_scanEpoch;
    _discovering = true;
    _scanTimer?.cancel();
    _scanTimer = Timer(const Duration(seconds: 15), () {
      if (!_userDiscovery) {
        unawaited(stopDiscovery());
      } else if (status == ConnectStatus.discovering) {
        _publish(ConnectStatus.disconnected);
      }
    });
    if (!await platform.invoke('discover') &&
        _discovering &&
        scan == _scanEpoch) {
      discoveryFailed();
    }
  }

  void found(ConnectEndpoint endpoint) {
    if (!_available || !_discovering) return;
    final old = _nearby[endpoint.id];
    if (_nearby.length >= 64 && old == null) {
      // Keep a slot for an authorized TV even on a crowded network.
      if (!store.records.containsKey(endpoint.id)) return;
      final evict = _nearby.keys
          .where((id) => !store.records.containsKey(id))
          .firstOrNull;
      if (evict == null) return;
      _nearby.remove(evict);
    }
    localNetworkDenied = false;
    final updated =
        old?.uri != endpoint.uri ||
        !listEquals(old?.alternates, endpoint.alternates);
    _nearby[endpoint.id] = endpoint;
    final wake = _waitingForTv && _rememberedTarget && !_usedDiscoveryHint;
    if (updated &&
        _target?.hostId == endpoint.id &&
        _mayRetry &&
        _connection == null &&
        (wake ||
            _retry < _fastRetries && status == ConnectStatus.reconnecting)) {
      if (wake) _usedDiscoveryHint = true;
      unawaited(_resume());
    }
    notifyListeners();
  }

  void lost(String id) {
    if (!_disposed && _nearby.remove(id) != null) notifyListeners();
  }

  void discoveryFailed({bool denied = false}) {
    if (!_available || !_discovering && !denied) return;
    if (denied) {
      localNetworkDenied = true;
      _cancelRecovery();
      if (status == ConnectStatus.reconnecting) {
        // Also invalidate a retry that is resolving the device name or
        // already dialing. Explicit QR pairing and active sessions survive.
        _epoch++;
        _connection?.close();
        _connection = null;
      }
      if (!connected) _watch(false);
      if (_connection == null) _dropTemporary();
    }
    _discovering = false;
    _nearby.clear();
    _scanTimer?.cancel();
    unawaited(platform.invoke('stopDiscovery'));
    if (status == ConnectStatus.discovering ||
        status == ConnectStatus.disconnected ||
        denied && status == ConnectStatus.reconnecting && _connection == null) {
      _publish(ConnectStatus.error, 'network');
    } else {
      notifyListeners();
    }
  }

  @override
  Future<void> stopDiscovery() async {
    _userDiscovery = false;
    _scanTimer?.cancel();
    if (!_discovering) return;
    _discovering = false;
    _nearby.clear();
    if (status == ConnectStatus.discovering) {
      _publish(ConnectStatus.disconnected);
    }
    await platform.invoke('stopDiscovery');
  }

  @override
  Future<void> pair(String link) async {
    if (!_available) throw const ConnectFailure('unavailable');
    late final ({Uri address, String secret}) parsed;
    try {
      parsed = connectLink(link, loopback: loopback);
    } on ConnectFailure catch (e) {
      if (_available &&
          !connected &&
          _connection == null &&
          status != ConnectStatus.reconnecting) {
        _failed(e.code);
      }
      rethrow;
    }
    await _select(
      parsed.address,
      ticket: decodeConnect(parsed.secret, length: 32),
    );
  }

  @override
  Future<void> reconnect(String id) async {
    if (!_available) throw const ConnectFailure('unavailable');
    final epoch = _epoch;
    await store.load();
    if (!_available || epoch != _epoch) throw const ConnectFailure('cancelled');
    final record = store.records[id];
    if (record == null) throw const ConnectFailure('unauthorized');
    final endpoint = _candidates(record).firstOrNull;
    if (endpoint == null) throw const ConnectFailure('network');
    await _select(endpoint, record: record);
  }

  Future<void> _select(
    Uri endpoint, {
    Uint8List? ticket,
    ConnectRecord? record,
  }) async {
    final epoch = ++_epoch;
    _resumeRestore = false;
    _cancelRecovery();
    _retry = 0;
    final old = _connection;
    _connection = null;
    _dropTemporary();
    _target = record;
    state = const {};
    code = null;
    _publish(record == null ? ConnectStatus.pairing : ConnectStatus.connecting);
    // A manually chosen TV supersedes any previous auto-reconnect target.
    // A one-time QR must never restore another room on the next launch.
    try {
      await Future.wait([
        if (old != null) old.disconnect(),
        _persistLast(null, keep: record?.hostId, switching: true),
      ]);
    } catch (_) {
      ticket?.fillRange(0, ticket.length, 0);
      if (_epoch == epoch) _failed('storage');
      throw const ConnectFailure('storage');
    }
    if (epoch != _epoch || !_available) {
      ticket?.fillRange(0, ticket.length, 0);
      throw const ConnectFailure('cancelled');
    }
    await _open(epoch, endpoint, ticket: ticket, record: record);
  }

  Future<void> _open(
    int epoch,
    Uri endpoint, {
    Uint8List? ticket,
    ConnectRecord? record,
    Set<Uri>? attempted,
  }) async {
    try {
      await store.load();
      _name ??= await platform.name(type == 'ios' ? 'iPhone' : 'Android');
    } catch (_) {
      ticket?.fillRange(0, ticket.length, 0);
      if (_epoch == epoch) _failed('storage');
      throw const ConnectFailure('storage');
    }
    if (!_available || epoch != _epoch) {
      ticket?.fillRange(0, ticket.length, 0);
      throw const ConnectFailure('cancelled');
    }
    bool current() => !_disposed && epoch == _epoch;
    final tried = (attempted ?? <Uri>{})..add(endpoint);
    Uri? alternate;
    var receivedSnapshot = false;
    late final ConnectConnection connection;
    String? savedName;
    Set<ConnectPermission>? savedPermissions;
    connection = ConnectConnection(
      address: endpoint,
      type: type,
      name: _name!,
      ticket: ticket,
      record: record,
      onCode: (value) {
        if (!current()) return;
        code = value;
        _publish(ConnectStatus.awaitingApproval);
      },
      onState: (peer, data, snapshot) async {
        if (!current() || connection != _connection) return;
        if (!receivedSnapshot) _cancelRecovery();
        receivedSnapshot = true;
        if (snapshot &&
            peer.remembered &&
            (savedName != peer.name ||
                !setEquals(savedPermissions, peer.permissions))) {
          savedName = peer.name;
          savedPermissions = Set.of(peer.permissions);
          final previous = store.records[peer.hostId];
          store.records[peer.hostId] = peer;
          try {
            await store.save();
          } catch (_) {
            if (identical(store.records[peer.hostId], peer)) {
              if (previous != null) {
                store.records[peer.hostId] = previous;
              } else {
                store.records.remove(peer.hostId);
              }
            }
            if (!identical(previous, peer)) peer.destroy();
            throw const ConnectFailure('storage');
          }
          if (!identical(previous, peer)) previous?.destroy();
          if (!current() || connection != _connection) return;
          await _persistLast(peer.hostId);
        }
        if (!current() || connection != _connection) return;
        code = null;
        _retry = 0;
        _target = peer;
        state = data;
        if (!_foreground && !_canKeepSession) {
          _suspend();
          return;
        }
        _publish(ConnectStatus.connected);
        if (_discovering && !_userDiscovery) unawaited(stopDiscovery());
      },
      onClosed: (reason) {
        if (!current() || _connection != connection) return;
        _connection = null;
        state = const {};
        code = null;
        // Discovery supplies possible addresses, never authority. An old
        // address can be offline or assigned to a different television.
        // Try each candidate at most once per attempt, without replaying
        // commands or persisting an endpoint before a validated snapshot.
        if (!receivedSnapshot &&
            record != null &&
            _available &&
            !localNetworkDenied &&
            tried.length < _candidateLimit &&
            (reason == null || reason == 'network' || reason == 'timeout')) {
          alternate = _candidates(record)
              .where((uri) => !tried.contains(uri))
              .firstOrNull;
          if (alternate != null) return;
        }
        if (reason == null ||
            const {'timeout', 'network', 'busy'}.contains(reason)) {
          if (_target != null && _mayRetry) {
            _scheduleRetry();
            return;
          }
        }
        if (reason == 'disconnected' ||
            reason == 'unauthorized' ||
            reason == 'denied' ||
            reason == 'expired') {
          _dropTemporary();
          _target = null;
          if (!_userDiscovery) unawaited(stopDiscovery());
          unawaited(
            _persistLast(null).catchError((Object _) {
              if (current() && _connection == null) _failed('storage');
            }),
          );
        } else if (!_foreground && _target != null && _auto) {
          _publish(ConnectStatus.suspended);
          return;
        } else {
          _dropTemporary();
        }
        _failed(reason ?? 'network');
      },
    );
    _connection = connection;
    try {
      await connection.open();
      // A delayed first snapshot may finish saving while disconnect() is
      // still sending its end frame. Never report that old attempt as ready.
      if (!current() || _connection != connection) {
        throw const ConnectFailure('disconnected');
      }
    } on ConnectFailure {
      final next = alternate;
      if (next == null || !_available || !current()) rethrow;
      await _open(epoch, next, record: record, attempted: tried);
    }
  }

  void _failed(String reason) {
    _publish(switch (reason) {
      'unauthorized' || 'denied' || 'expired' => ConnectStatus.unauthorized,
      'incompatible' => ConnectStatus.incompatible,
      'disconnected' => ConnectStatus.disconnected,
      _ => ConnectStatus.error,
    }, reason == 'disconnected' ? null : reason);
  }

  void _scheduleRetry() {
    _reconnectTimer?.cancel();
    final slow = _retry >= _fastRetries;
    if (slow && !_rememberedTarget) {
      // Never keep an ephemeral authorization alive for long-term recovery.
      _dropTemporary();
      _target = null;
      if (!_userDiscovery) unawaited(stopDiscovery());
      _failed('network');
      return;
    }
    final epoch = _epoch;
    _waitingForTv = slow;
    if (slow) {
      // A TV may wake much later without changing the phone's network. Leave
      // the device picker usable and limit background work to the foreground
      // app and its current, explicitly remembered target.
      _failed('network');
    } else {
      _publish(ConnectStatus.reconnecting);
    }
    if (!_mayRetry || epoch != _epoch) return;
    if (_scan) unawaited(_startDiscovery());
    if (!_mayRetry || epoch != _epoch) return;
    final base = slow ? 75000 : min(15000, 450 * (1 << _retry++));
    final delay = Duration(
      milliseconds: base * 4 ~/ 5 + Random().nextInt(base * 2 ~/ 5),
    );
    _reconnectTimer = Timer(retryDelayForTesting?.call(delay) ?? delay, () {
      if (epoch != _epoch || !_available || localNetworkDenied) return;
      // No more than one discovery-triggered early wake per slow interval.
      // A flapping advertisement cannot restart the short retry burst.
      _usedDiscoveryHint = false;
      unawaited(_resume());
    });
  }

  Future<void> _resume() async {
    final peer = _target;
    if (!_available ||
        localNetworkDenied ||
        peer == null ||
        _connection != null) {
      return;
    }
    if (!_auto) {
      if (_waitingForTv || status == ConnectStatus.reconnecting) {
        _cancelRecovery();
        _dropTemporary();
        _target = null;
        _publish(ConnectStatus.disconnected);
        if (!_userDiscovery) unawaited(stopDiscovery());
      }
      return;
    }
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _waitingForTv = false;
    final candidates = _candidates(peer);
    if (candidates.isEmpty) {
      _scheduleRetry();
      return;
    }
    final endpoint = candidates.first;
    final epoch = ++_epoch;
    _publish(ConnectStatus.reconnecting);
    if (!_mayRetry || epoch != _epoch) return;
    try {
      await _open(epoch, endpoint, record: peer);
    } catch (_) {
      // _open publishes errors and schedules only recoverable failures.
    }
  }

  void networkChanged() {
    if (!_available) return;
    if (_nearby.isNotEmpty) {
      _nearby.clear();
      notifyListeners();
    }
    if (!connected &&
        _connection == null &&
        _target != null &&
        _mayRetry &&
        (_waitingForTv ||
            status == ConnectStatus.reconnecting ||
            status == ConnectStatus.error && errorCode == 'network')) {
      _retry = 0;
      _usedDiscoveryHint = false;
      if (_scan) unawaited(_startDiscovery());
      unawaited(_resume());
    }
  }

  bool get _canKeepSession {
    final playback = state['playback'];
    final actions = playback is Json ? playback['actions'] : null;
    return connected &&
        platform.supportsMediaSession &&
        !bus.localPlayback.value &&
        permissions.contains(ConnectPermission.playbackControl) &&
        actions is List &&
        actions.contains('playback.setPlaying');
  }

  void checkBackground() {
    if (!_foreground && !_disposed && !_canKeepSession) _suspend();
  }

  void _suspend() {
    final active =
        _connection != null ||
        _reconnectTimer?.isActive == true ||
        (status == ConnectStatus.error &&
            errorCode == 'network' &&
            _target != null &&
            _auto) ||
        const {
          ConnectStatus.pairing,
          ConnectStatus.connecting,
          ConnectStatus.awaitingApproval,
          ConnectStatus.reconnecting,
        }.contains(status);
    _epoch++;
    _cancelRecovery();
    unawaited(stopDiscovery());
    _connection?.close();
    _connection = null;
    code = null;
    state = const {};
    if (active) _publish(ConnectStatus.suspended);
  }

  void setForeground(bool visible) {
    if (bus.television || _foreground == visible || _disposed) return;
    _foreground = visible;
    if (visible) {
      if (localNetworkDenied) {
        localNetworkDenied = false;
        notifyListeners();
      }
      if (_resumeRestore) {
        _resumeRestore = false;
        unawaited(restore());
        return;
      }
      if (connected) _watch(true);
      if (status == ConnectStatus.suspended) {
        if (_auto && _target != null) {
          _retry = 0;
          if (_scan) unawaited(_startDiscovery());
          unawaited(_resume());
        } else {
          _dropTemporary();
          _publish(ConnectStatus.disconnected);
        }
      }
    } else {
      _watch(false);
      _resumeRestore = _restoring == _epoch;
      // A public Android remote MediaSession can remain controllable while
      // this process is alive. No foreground audio service or fake playback.
      if (_canKeepSession) {
        unawaited(stopDiscovery());
        return;
      }
      // The native scanner is itself a foreground Activity on Android.
      _suspend();
    }
  }

  @override
  Future<Json> send(String action, [Json payload = const {}]) async {
    if (!connected) throw const ConnectFailure('disconnected');
    return _connection!.send(action, payload);
  }

  @override
  Future<Json> sendScoped(
    String action,
    Json payload,
    RequestScope scope,
  ) async {
    if (scope.cancelled) throw const ConnectFailure('cancelled');
    if (!connected) throw const ConnectFailure('disconnected');
    return _connection!.send(action, payload, scope);
  }

  @override
  Future<void> rename(String id, String name) async {
    final record = store.records[id];
    if (record == null) throw const ConnectFailure('unauthorized');
    final previous = record.alias;
    record.alias = connectName(name);
    try {
      await store.save();
    } catch (_) {
      record.alias = previous;
      rethrow;
    }
    if (!_disposed) notifyListeners();
  }

  @override
  Future<void> forget(String id) async {
    final record = store.records[id];
    try {
      if (_target?.hostId == id) {
        await disconnect();
      } else {
        await _persistLast(null, only: id);
      }
    } on ConnectFailure catch (error) {
      // Removing the credential is authoritative even when the stale
      // preference cannot be removed. Never let that error skip forgetting.
      if (error.code != 'storage') rethrow;
    }
    if (record == null || !identical(store.records[id], record)) return;
    if (_target?.hostId == id) throw const ConnectFailure('cancelled');
    store.records.remove(id);
    try {
      await store.save();
      record.destroy();
    } catch (_) {
      store.records.putIfAbsent(id, () => record);
      rethrow;
    }
    if (!_disposed) notifyListeners();
  }

  void _dropTemporary() {
    if (_target != null && !_target!.remembered) {
      _target!.destroy();
      _target = null;
    }
  }

  @override
  Future<void> disconnect() async {
    ++_epoch;
    _resumeRestore = false;
    _cancelRecovery();
    final connection = _connection;
    _connection = null;
    code = null;
    state = const {};
    _dropTemporary();
    _target = null;
    final clear = _persistLast(null);
    _publish(ConnectStatus.disconnected);
    await Future.wait([
      if (connection != null) connection.disconnect(),
      if (!_userDiscovery) stopDiscovery(),
      clear,
    ]);
  }

  @override
  void dispose() {
    _disposed = true;
    _watch(false);
    _epoch++;
    _cancelRecovery();
    _connection?.close();
    _dropTemporary();
    unawaited(stopDiscovery());
    unawaited(_lastWrites.then((_) => store.dispose()));
    super.dispose();
  }
}
