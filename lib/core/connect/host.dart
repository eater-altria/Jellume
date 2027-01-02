import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show AssetBundle;

import 'interfaces.dart';
import 'connect.dart';
import 'device_store.dart';
import 'listener.dart';
import 'platform.dart';
import 'security.dart';
import 'state.dart';
import 'transport.dart';

part 'peer.dart';

typedef ConnectApprover = Future<ConnectDecision> Function(
  ConnectApproval approval,
);

/// The route owns only the short-lived pairing window. The application owns
/// the selected interface, grants and established sockets independently.
class ConnectHost extends ChangeNotifier
    implements ConnectTelevision, ConnectDiscoveryStatus, ConnectSearchPairing {
  ConnectHost(
    this.bus,
    this.platform, {
    required this.type,
    required this.approve,
    required this.dispatch,
    required this.release,
    required this.observe,
    this.interfaces,
    this.assets,
    this.pairingLifetime = const Duration(minutes: 3),
    this.resumeWindow = const Duration(minutes: 2),
  }) : store = ConnectDeviceStore(bus.app.secure, host: true);

  final ConnectBus bus;
  final ConnectPlatform platform;
  final ConnectDeviceStore store;
  final String type;
  final ConnectApprover approve;
  final ConnectHandler dispatch;
  final void Function(String id) release;
  final void Function(bool observing, bool technical) observe;
  final Future<List<InternetAddress>> Function()? interfaces;
  final _lan = ConnectInterfaces();
  static const _selectionKey = 'connect.interface';
  static const _invalidatedKey = 'connect.invalidated';
  Timer? _retry, _advertisementRetry;
  int _advertisementAttempts = 0;
  Future<void> _policyWrites = Future.value();
  Future<void> _enabledWrites = Future.value();
  String? _selectedAddress;
  bool _forcedOff = false;
  final AssetBundle? assets;
  final Duration pairingLifetime, resumeWindow;
  final _peers = <_Peer>{};
  final _sessions = <String, _Peer>{};
  final _enrolling = <ConnectRecord, Completer<void>>{};
  final _cleanup = <String, Timer>{};
  final _history = <String, Set<String>>{};
  static const _enabledKey = 'connect.enabled';
  static const _acceptKey = 'connect.accepting';
  static const _nameKey = 'connect.name';
  static const _portKey = 'connect.port';

  ConnectListener? _listener;
  _PairingWindow? _window;
  _SingleInput? _reservation, _pairingInput;
  _Peer? _pending;
  bool _foreground = true, _disposed = false, _visible = false;
  bool _announced = false, _advertisementRequested = false, _watching = false;
  void _watch(bool active) {
    if (_watching == active) return;
    _watching = active;
    unawaited(platform.invoke(active ? 'watchNetwork' : 'stopWatchingNetwork'));
  }

  int _generation = 0, _enableRequest = 0;
  Future<void> _networkWork = Future.value();
  @override
  String get name => _name ?? (type == 'appleTv' ? 'Apple TV' : 'Android TV');
  String? _name;
  @override
  bool enabled = false;
  @override
  bool accepting = true;
  @override
  bool localNetworkDenied = false;
  @override
  String? errorCode;
  @override
  int pairingRevision = 0;
  @override
  bool get listening => _listener != null && !_listener!.closed;
  @override
  List<String> addresses = const [];
  @override
  String? get address => _listener?.address.host;
  @override
  DateTime? get expiresAt => _window?.expiresAt;
  @override
  Uri? get link => _window == null
      ? null
      : _listener?.address.replace(
          path: '/connect',
          fragment: encodeConnect(_window!.key),
        );
  @override
  int get onlineCount => _sessions.length;
  @override
  List<ConnectDevice> get devices =>
      [
        for (final entry in store.records.entries)
          if (!_enrolling.containsKey(entry.value))
            entry.value.describe(
              host: true,
              online: _sessions.containsKey(entry.key),
            ),
      ]..sort(
        (a, b) => a.online == b.online
            ? b.lastSeen!.compareTo(a.lastSeen!)
            : a.online
            ? -1
            : 1,
      );

  Json get _description => {'id': store.id, 'name': name, 'type': type};
  bool get _canServe => enabled && bus.television && !_disposed && _foreground;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> restore() async {
    if (!bus.television || _disposed) return;
    final prefs = bus.app.preferences;
    accepting = prefs.getBool(_acceptKey) ?? true;
    _name = prefs.getString(_nameKey);
    _forcedOff = prefs.getBool(_enabledKey) == false;
    if (prefs.getBool(_enabledKey) == true) {
      await _loadDevices();
      if (!_disposed && !_forcedOff && store.records.isNotEmpty) {
        enabled = true;
        await _start(null);
      }
    }
  }

  Future<void> _loadDevices() async {
    await store.load();
    await _policyWrites;
    if (_disposed) return;
    // If a permission reduction was interrupted we cannot tell which
    // credentials on disk are still valid. Require fresh pairing for all.
    if (bus.app.preferences.getBool(_invalidatedKey) == true) {
      for (final id in store.records.keys.toList()) {
        _forget(id);
      }
      await store.save();
      await _write(bus.app.preferences.remove(_invalidatedKey));
    }
  }

  Future<void> _savePolicy() {
    final job = _policyWrites.then((_) async {
      final prefs = bus.app.preferences;
      // The marker protects against a failed or interrupted vault write.
      // A preferences outage must not prevent the vault from dropping a
      // revoked key. Never clear a marker until the new grants are durable.
      try {
        await _write(prefs.setBool(_invalidatedKey, true));
      } catch (_) {
        // A failed write can still update SharedPreferences' local cache.
        // Commit to the independent vault, then reconcile any marker below.
      }
      await store.save();
      if (prefs.getBool(_invalidatedKey) == true) {
        await _write(prefs.remove(_invalidatedKey));
      }
    });
    _policyWrites = job.catchError((Object _) {});
    return job;
  }

  Future<void> _write(Future<bool> value) async {
    try {
      if (await value) return;
    } catch (_) {}
    throw const ConnectFailure('storage');
  }

  Future<void> _saveEnabled(bool value) {
    final job = _enabledWrites.then((_) {
      return _write(bus.app.preferences.setBool(_enabledKey, value));
    });
    _enabledWrites = job.catchError((Object _) {});
    return job;
  }

  @override
  Future<void> enable({String? address}) async {
    if (!bus.television || _disposed) throw const ConnectFailure('unsupported');
    final request = ++_enableRequest;
    _forcedOff = false;
    enabled = true;
    localNetworkDenied = false;
    _advertisementAttempts = 0;
    try {
      await _saveEnabled(true);
    } catch (_) {
      // An interface switch or Bonjour retry can run on an already active
      // host. Turning off its flag alone would leave the old sockets live.
      // disable() begins shutdown before awaiting the preference write.
      if (!_disposed && request == _enableRequest) await disable();
      rethrow;
    }
    if (_disposed || request != _enableRequest || !enabled) return;
    await _start(address);
  }

  Future<void> _start(String? selected, {bool refreshNetwork = false}) {
    _retry?.cancel();
    final epoch = ++_generation;
    final job = _networkWork.then((_) async {
      bool current() => _canServe && epoch == _generation;
      if (!current()) return;
      _watch(true);
      try {
        await _loadDevices();
        if (!current()) return;
        _name ??= await platform.name(name);
        if (!current()) return;
        final networks = await (interfaces ?? _lan.list)();
        if (!current()) return;
        addresses = [for (final network in networks) network.address];
        final selection = selected ?? _selectedAddress;
        final previous = bus.app.preferences.getString(_selectionKey);
        if (selection == null &&
            previous == null &&
            ConnectInterfaces.needsSelection(
              addresses.map(_lan.identity).nonNulls,
            )) {
          throw const ConnectFailure('selectNetwork');
        }
        final candidates = selection != null
            ? networks.where((n) => n.address == selection)
            : previous == null
            ? networks
            : networks.where((n) => _lan.identity(n.address) == previous);
        final target =
            candidates.where((n) => n.address == address).firstOrNull ??
            candidates.firstOrNull;
        if (target == null) {
          throw ConnectFailure(
            networks.isEmpty ? 'noNetwork' : 'selectNetwork',
          );
        }
        // Pin the adapter even if there was only one possible LAN initially.
        // DHCP may change the IP but must not silently move the listener.
        final identity = _lan.identity(target.address);
        if (identity == null) {
          if (selected != null) _selectedAddress = selected;
        } else if (identity != previous) {
          await _write(bus.app.preferences.setString(_selectionKey, identity));
          if (!current()) return;
        }
        if (!listening || address != target.address) {
          await _stopNetwork();
          if (!current()) return;
          final prefs = bus.app.preferences;
          final port = prefs.getInt(_portKey) ?? 0;
          Future<ConnectListener> bind(int port) => ConnectListener.bind(
            target,
            accept: _accept,
            failed: networkChanged,
            assets: assets,
            port: port,
          );
          late final ConnectListener listener;
          try {
            listener = await bind(port);
          } on SocketException {
            if (port == 0 || !current()) rethrow;
            listener = await bind(0);
          }
          if (!current()) {
            await listener.close();
            return;
          }
          _listener = listener..accepting = accepting;
          if (port != listener.address.port) {
            await prefs.setInt(_portKey, listener.address.port);
          }
        }
        if (!current()) return;
        errorCode = null;
        _refreshWindow();
        // Android's network handle can change while the IP stays identical.
        // The platform deduplicates a publication on an unchanged interface.
        if (!_announced || refreshNetwork) await _advertise();
      } catch (error) {
        if (!current()) return;
        await _stopNetwork();
        errorCode = error is ConnectFailure ? error.code : 'network';
        if (current() &&
            errorCode != 'storage' &&
            errorCode != 'selectNetwork') {
          _retry = Timer(const Duration(seconds: 12), networkChanged);
        }
      }
      _changed();
    });
    _networkWork = job.catchError((Object _) {});
    return job;
  }

  Future<void> _advertise() async {
    final listener = _listener;
    if (listener == null || !_canServe || !accepting || localNetworkDenied) {
      return;
    }
    _advertisementRetry?.cancel();
    _advertisementRetry = null;
    _announced = true;
    _advertisementRequested = true;
    // Discovery is optional. Denial must not disable direct QR connections.
    final sent = await platform.invoke('advertise', {
      'id': store.id,
      'name': name,
      'port': listener.address.port,
      'address': listener.address.host,
      'version': connectVersion,
    });
    if (!sent && listener == _listener) advertisementFailed();
  }

  void advertisementFailed({bool denied = false}) {
    if (!_canServe || !accepting || !listening) return;
    if (denied) {
      localNetworkDenied = true;
      // Releasing the native publication also clears its cached resume
      // parameters. The separate local listener and QR remain available.
      unawaited(_unpublish());
      _changed();
      return;
    }
    if (!_announced || localNetworkDenied) return;
    _announced = false;
    if (_advertisementAttempts >= 4) return;
    _advertisementRetry = Timer(
      Duration(seconds: 2 << _advertisementAttempts++),
      _advertise,
    );
  }

  Future<void> _unpublish() async {
    _advertisementRetry?.cancel();
    _advertisementRetry = null;
    _advertisementAttempts = 0;
    if (!_advertisementRequested) return;
    _advertisementRequested = false;
    _announced = false;
    await platform.invoke('stopAdvertising');
  }

  Future<void> _stopNetwork({
    bool forgetTemporary = false,
    bool explicit = false,
  }) async {
    _retry?.cancel();
    _retry = null;
    if (!_canServe) _watch(false);
    final listener = _listener;
    _listener = null;
    _clearWindow();
    for (final peer in _peers.toList()) {
      peer.wire.close(
        explicit || (forgetTemporary && peer.record?.remembered == false)
            ? 'disconnected'
            : null,
      );
    }
    if (forgetTemporary) {
      for (final timer in _cleanup.values) {
        timer.cancel();
      }
      _cleanup.clear();
      for (final record
          in store.records.values.where((e) => !e.remembered).toList()) {
        _forget(record.deviceId);
      }
    }
    await Future.wait([if (listener != null) listener.close(), _unpublish()]);
  }

  @override
  Future<void> disable() async {
    _enableRequest++;
    _generation++;
    enabled = false;
    _forcedOff = true;
    errorCode = null;
    _visible = false;
    final saved = _saveEnabled(false);
    final stop = _stopNetwork(forgetTemporary: true, explicit: true);
    _changed();
    await Future.wait([stop, saved]);
  }

  void setForeground(bool visible) {
    if (_foreground == visible || !bus.television || _disposed) return;
    _foreground = visible;
    if (visible) {
      if (localNetworkDenied) {
        localNetworkDenied = false;
        _changed();
      }
      if (enabled) unawaited(_start(null));
    } else {
      _generation++;
      _visible = false;
      if (store.records.values.every((r) => !r.remembered)) enabled = false;
      unawaited(_stopNetwork(forgetTemporary: true));
      _changed();
    }
  }

  void networkChanged() {
    _advertisementAttempts = 0;
    if (_canServe) unawaited(_start(null, refreshNetwork: true));
  }

  @override
  Future<void> setAccepting(bool value) async {
    accepting = value;
    _listener?.accepting = value;
    if (!value) {
      _clearWindow();
      for (final peer in _peers.where((p) => !p.active).toList()) {
        peer.wire.close('busy');
      }
      await _unpublish();
    } else {
      _refreshWindow();
      await _advertise();
    }
    _changed();
    await _write(bus.app.preferences.setBool(_acceptKey, value));
  }

  @override
  Future<void> setName(String name) async {
    final label = connectName(name);
    await _write(bus.app.preferences.setString(_nameKey, label));
    _name = label;
    for (final peer in _sessions.values.toList()) {
      peer.push(snapshot: true);
    }
    _changed();
    await _advertise();
  }

  @override
  void Function(String? sessionId)? reserveSearch(String fieldType) {
    if (_disposed ||
        _reservation != null ||
        !const {'search', 'files'}.contains(fieldType)) {
      return null;
    }
    final account = bus.app.active;
    final grant = _reservation = _SingleInput(fieldType);
    return (id) {
      if (_disposed || !identical(_reservation, grant)) return;
      _reservation = null;
      final input = object(bus.state['input']);
      grant.pending = false;
      if (identical(account, bus.app.active) &&
          id != null &&
          input['inputSessionId'] == id &&
          input['fieldType'] == fieldType &&
          !bus.blocked) {
        grant.session = id;
      }
      push();
    };
  }

  @override
  Future<void> showPairing({bool inputOnly = false}) async {
    // Capture the original field before any asynchronous network work.
    // A refresh may renew a QR but must never choose a new input target.
    _pairingInput = inputOnly ? _reservation : null;
    if (inputOnly && _pairingInput == null) {
      final input = object(bus.state['input']);
      final type = input['fieldType'];
      final id = input['inputSessionId'];
      if ((type != 'search' && type != 'files') ||
          id is! String ||
          id.isEmpty) {
        hidePairing();
        errorCode = 'noInput';
        _changed();
        return;
      }
      _pairingInput = _SingleInput(type as String)
        ..pending = false
        ..session = id;
    }
    _visible = true;
    if (!enabled) {
      if (_forcedOff) {
        await _loadDevices();
        _changed();
        return;
      }
      enabled = true;
      await _start(null);
    } else if (!listening) {
      await _start(null);
    } else {
      await refreshPairing();
    }
  }

  @override
  void hidePairing() {
    _visible = false;
    _pairingInput = null;
    _clearWindow();
    _stopIfIdle();
  }

  void _stopIfIdle() {
    if (!_visible && enabled && store.records.isEmpty && _pending == null) {
      enabled = false;
      _generation++;
      unawaited(_stopNetwork());
    }
  }

  void _clearWindow() {
    _window?.dispose();
    _window = null;
    final pending = _pending;
    _pending = null;
    if (pending != null && !pending.active) pending.wire.close('expired');
  }

  @override
  Future<void> refreshPairing() async {
    _clearWindow();
    _refreshWindow();
    _changed();
  }

  void _refreshWindow() {
    if (!_visible ||
        !_canServe ||
        !accepting ||
        !listening ||
        _pending != null ||
        _window != null) {
      return;
    }
    final grant = _pairingInput;
    if (grant != null && !grant.pending && !grant.matches(bus.state['input'])) {
      errorCode = 'noInput';
      return;
    }
    if (errorCode == 'noInput') errorCode = null;
    _window = _PairingWindow(pairingLifetime, grant, refreshPairing);
  }

  void _accept(WebSocket socket) {
    if (!_canServe || !accepting || _peers.length >= 12) {
      unawaited(socket.close(connectCloseCodes['busy']));
      return;
    }
    _peers.add(_Peer(this, socket));
  }

  void _claimed(_Peer peer, _PairingWindow window) {
    final grant = window.input;
    if (_pending != null ||
        window != _window ||
        grant != null && !grant.pending && !grant.matches(bus.state['input']) ||
        !window.valid ||
        !accepting ||
        !_visible ||
        !_canServe) {
      throw const ConnectFailure('expired');
    }
    _pending = peer;
    _window = null;
    window.dispose();
    _changed();
  }

  Future<void> _connected(_Peer peer) async {
    final record = peer.record!;
    final id = record.deviceId;
    if (peer.wire.closed || !_canServe || !accepting) {
      throw const ConnectFailure('expired');
    }
    if (peer.initial) {
      if (_pending != peer ||
          !_visible ||
          store.records.length >= connectDeviceLimit) {
        throw const ConnectFailure('busy');
      }
      store.records[id] = record;
    } else if (!identical(store.records[id], record)) {
      throw const ConnectFailure('unauthorized');
    }
    record.lastSeen = DateTime.now();
    bool current() =>
        !peer.wire.closed &&
        identical(store.records[id], record) &&
        _canServe &&
        accepting &&
        (!peer.initial || _pending == peer && _visible);
    if (record.remembered) {
      // The key must be durable before the first snapshot. During that
      // interval it is provisional, even if a second connection arrives.
      if (peer.initial) _enrolling[record] = Completer<void>();
      try {
        await store.save();
        if (peer.initial) {
          if (!current()) throw const ConnectFailure('expired');
          await _saveEnabled(true);
          if (!current()) throw const ConnectFailure('expired');
        }
      } catch (_) {
        if (peer.initial && identical(store.records[id], record)) {
          _forget(id);
          try {
            // The first write may have completed after a cancellation.
            // Persist its removal with the same fail-closed policy as revoke.
            await _savePolicy();
          } catch (_) {
            if (!_disposed) await disable();
            rethrow;
          } finally {
            _stopIfIdle();
          }
        }
        rethrow;
      } finally {
        _enrolling.remove(record)?.complete();
      }
    }
    if (!current()) {
      if (peer.initial) _forget(id);
      throw const ConnectFailure('expired');
    }
    _sessions[id]?.wire.close('disconnected');
    _cleanup.remove(id)?.cancel();
    _sessions[id] = peer;
    peer.active = true;
    if (peer.initial) {
      _pending = null;
      _visible = false;
      pairingRevision++;
    }
    _observations();
    peer.push(snapshot: true);
    _changed();
  }

  void _closed(_Peer peer) {
    _peers.remove(peer);
    if (_pending == peer) {
      _pending = null;
      _refreshWindow();
      _changed();
    }
    final record = peer.record;
    if (record == null || _sessions[record.deviceId] != peer) {
      if (record != null &&
          peer.initial &&
          !store.records.containsKey(record.deviceId)) {
        record.destroy();
      }
      return;
    }
    final id = record.deviceId;
    _sessions.remove(id);
    release(id);
    if (!record.remembered) {
      if (_disposed || !enabled || record.inputOnly || peer.ended) {
        _forget(id);
      } else {
        _cleanup.remove(id)?.cancel();
        _cleanup[id] = Timer(resumeWindow, () {
          _forget(id);
          _stopIfIdle();
          _changed();
        });
      }
    }
    _observations();
    _stopIfIdle();
    _changed();
  }

  void _observations() {
    if (_disposed) return;
    observe(
      _sessions.values.any(
        (p) => p.permissions.contains(ConnectPermission.playbackInfo),
      ),
      _sessions.values.any(
        (p) =>
            p.technical &&
            p.permissions.contains(ConnectPermission.playbackInfo),
      ),
    );
  }

  void push() {
    for (final peer in _sessions.values.toList()) {
      peer.push();
    }
  }

  ConnectRecord _lookup(String id) =>
      store.records[id] ?? (throw const ConnectFailure('stale'));

  @override
  Future<void> rename(String id, String name) async {
    final record = _lookup(id);
    final previous = record.alias;
    record.alias = connectName(name);
    try {
      if (record.remembered) await store.save();
    } catch (_) {
      record.alias = previous;
      rethrow;
    }
    _changed();
  }

  @override
  Future<void> grant(String id, Set<ConnectPermission> permissions) async {
    final record = _lookup(id);
    if (!connectPermissions.containsAll(permissions) ||
        record.inputOnly ||
        record.type == 'browser' &&
            permissions.contains(ConnectPermission.mediaLaunch)) {
      throw const ConnectFailure('forbidden');
    }
    final previous = record.permissions;
    record.permissions = Set.unmodifiable(permissions);
    final peer = _sessions[id];
    peer?.cancelCommands();
    release(id);
    if (peer != null) peer.technical = false;
    _observations();
    peer?.push(snapshot: true);
    _changed();
    try {
      if (record.remembered) await _savePolicy();
    } catch (_) {
      record.permissions = previous;
      disconnect(id);
      await disable();
      rethrow;
    }
  }

  @override
  void disconnect(String id) {
    for (final peer in _peers.where((p) => p.record?.deviceId == id).toList()) {
      peer.ended = true;
      peer.wire.close('disconnected');
    }
    if (store.records[id]?.remembered == false) _forget(id);
    _stopIfIdle();
    _changed();
  }

  void _forget(String id) {
    _history.remove(id);
    _cleanup.remove(id)?.cancel();
    store.records.remove(id)?.destroy();
  }

  @override
  Future<void> revoke(String id) async {
    final record = _lookup(id);
    _forget(id);
    for (final peer in _peers.where((p) => p.record?.deviceId == id).toList()) {
      peer.ended = true;
      peer.wire.close('unauthorized');
    }
    _stopIfIdle();
    _changed();
    if (record.remembered) {
      try {
        await _savePolicy();
      } catch (_) {
        await disable();
        rethrow;
      }
    }
  }

  @override
  Future<void> revokeAll() async {
    _clearWindow();
    for (final peer in _peers.toList()) {
      peer.ended = true;
      peer.wire.close('unauthorized');
    }
    for (final id in store.records.keys.toList()) {
      _forget(id);
    }
    _stopIfIdle();
    _changed();
    try {
      await _savePolicy();
    } catch (_) {
      await disable();
      rethrow;
    }
    _refreshWindow();
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _reservation = null;
    _generation++;
    unawaited(_stopNetwork(forgetTemporary: true));
    unawaited(_disposeStore());
    super.dispose();
  }

  Future<void> _disposeStore() async {
    // Let any cancelled enrollment persist its rollback before erasing keys.
    await Future.wait([
      _policyWrites,
      for (final c in _enrolling.values) c.future,
    ]);
    await store.dispose();
  }
}

class _SingleInput {
  _SingleInput(this.type);
  final String type;
  bool pending = true;
  String? session;
  bool matches(Object? value) =>
      session != null &&
      value is Json &&
      value['inputSessionId'] == session &&
      value['fieldType'] == type;
}

class _PairingWindow {
  _PairingWindow(Duration lifetime, this.input, VoidCallback expire)
    : expiresAt = DateTime.now().add(lifetime),
      timer = Timer(lifetime, expire);
  final key = randomBytes(32);
  final _SingleInput? input;
  bool get inputOnly => input != null;
  final DateTime expiresAt;
  final Timer timer;
  bool get valid => timer.isActive && DateTime.now().isBefore(expiresAt);
  void dispose() {
    timer.cancel();
    key.fillRange(0, key.length, 0);
  }
}
