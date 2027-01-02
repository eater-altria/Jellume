part of 'host.dart';

/// A short-lived authenticated transport, distinct from the device record.
/// Disconnect cancels pending work and leases, never the playback session.
class _Peer {
  _Peer(this.host, WebSocket socket) {
    wire = ConnectWire(socket, receive: _receive, onClose: _closed);
    wire.greet({
      'messageType': 'challenge',
      'sessionId': sessionId,
      'hostId': host.store.id,
    });
  }

  final ConnectHost host;
  final sessionId = encodeConnect(randomBytes(24));
  late final ConnectWire wire;
  final _scope = RequestScope();
  final _running = <String, RequestScope>{};
  final _keys = ConnectBudget(14, 16);
  final _operations = ConnectBudget(10, 14);
  final _enqueue = ConnectBudget(4, 8);
  final _sensitive = ConnectBudget(1, 2);
  Timer? _lease;
  ConnectRecord? record;
  bool active = false, initial = false, technical = false, ended = false;
  int _revision = 0, _grantRevision = 0;
  Set<ConnectPermission> _capabilities = const {};
  Set<ConnectPermission> get permissions =>
      record!.permissions.intersection(_capabilities);
  Json _previous = const {};
  _SingleInput? _input;
  bool _stateQueued = false, _snapshotRequested = false;

  Future<void> _authenticate(Object? frame) async {
    final packet = parseGreeting(frame, 'authenticate');
    final id = packet['deviceId'] as String;
    initial = id == 'pair';
    final window = host._window;
    final existing = host.store.records[id];
    if (initial && (window == null || !window.valid)) {
      throw const ConnectFailure('expired');
    }
    if (!initial &&
        (existing == null ||
            existing.inputOnly ||
            host._enrolling.containsKey(existing))) {
      throw const ConnectFailure('unauthorized');
    }
    final cipher = await ConnectCipher.derive(
      secret: initial ? window!.key : existing!.key,
      host: true,
      sessionId: sessionId,
      clientNonce: packet['clientNonce'] as String,
      hostId: host.store.id,
      deviceId: id,
    );
    if (wire.closed) {
      cipher.dispose();
      return;
    }
    wire.cipher = cipher;
    final hello = await cipher.open(decodeConnect(packet['proof']));
    _scope.check();
    if (hello['messageType'] != 'hello') throw const ConnectFailure('invalid');
    final data = hello['payload'] as Json;
    final type = data['type'] as String;
    final name = connectName(data['name']);
    final caps = (data['capabilities'] as List).cast<String>();
    if (!controllerTypes.contains(type) ||
        data['code'] != cipher.code ||
        caps.length > 24) {
      throw const ConnectFailure('unauthorized');
    }
    _capabilities = connectPermissions
        .where((p) => caps.contains(p.name))
        .toSet();
    if (type == 'browser') _capabilities.remove(ConnectPermission.mediaLaunch);
    if (_capabilities.isEmpty) throw const ConnectFailure('incompatible');

    if (initial) {
      host._claimed(this, window!);
      final deadline = window.expiresAt.difference(DateTime.now());
      if (deadline <= Duration.zero) throw const ConnectFailure('expired');
      wire.deadline(deadline, reason: 'expired');
      await wire.send({'messageType': 'waiting', 'payload': const {}});
      _scope.check();
      final deviceId = randomId();
      final answer = await host.approve(
        ConnectApproval(
          ConnectDevice(id: deviceId, name: name, type: type),
          cipher.code,
          _scope,
          inputOnly: window.inputOnly,
        ),
      );
      _scope.check();
      if (answer == ConnectDecision.deny ||
          (type == 'browser' && answer == ConnectDecision.always) ||
          window.inputOnly != (answer == ConnectDecision.inputOnly)) {
        throw const ConnectFailure('denied');
      }
      final oneInput = answer == ConnectDecision.inputOnly;
      _input = window.input;
      record = ConnectRecord(
        hostId: host.store.id,
        deviceId: deviceId,
        type: type,
        name: name,
        key: randomBytes(32),
        lastSeen: DateTime.now(),
        remembered: answer == ConnectDecision.always,
        inputOnly: oneInput,
        permissions: oneInput
            ? const {ConnectPermission.textInput}
            : _capabilities,
      );
    } else {
      if (type != existing!.type ||
          !identical(existing, host.store.records[id])) {
        throw const ConnectFailure('unauthorized');
      }
      record = existing;
    }
    wire.deadline(const Duration(seconds: 10));
    await wire.send({
      'messageType': 'approved',
      'payload': {
        'deviceId': record!.deviceId,
        'host': host._description,
        'remembered': record!.remembered,
        if (initial) 'credential': encodeConnect(record!.key),
      },
    });
  }

  Future<void> _receive(Object? frame) async {
    if (wire.cipher == null) return _authenticate(frame);
    final packet = frame as Json;
    final type = packet['messageType'];
    final data = packet['payload'] as Json;
    if (!active) {
      if (type != 'ready' || record == null) {
        throw const ConnectFailure('unauthorized');
      }
      await host._connected(this);
      if (wire.closed) return;
      if (record!.inputOnly) {
        _lease = Timer(const Duration(minutes: 3), () => wire.close('expired'));
      }
    } else if (type == 'end') {
      ended = true;
      wire.close('disconnected');
    } else if (type == 'ping') {
      unawaited(wire.send({'messageType': 'pong', 'payload': const {}}));
    } else if (type == 'cancel') {
      _running[packet['requestId']]?.cancel();
    } else if (type == 'command') {
      final id = packet['requestId'] as String;
      decodeConnect(id, length: 16);
      final action = packet['action'] as String;
      if (action.length > 64 || packet['stateRevision'] is! int) {
        throw const ConnectFailure('invalid');
      }
      unawaited(_run(id, action, data));
    } else {
      throw const ConnectFailure('unsupported');
    }
    wire.deadline(connectHeartbeat * 3);
  }

  Future<void> _run(String requestId, String action, Json data) async {
    final deviceId = record!.deviceId;
    final grantRevision = _grantRevision;
    String? error;
    Json result = const {};
    RequestScope? work;
    try {
      if (wire.closed || !_live) throw const ConnectFailure('unauthorized');
      if (!connectActions.containsKey(action)) {
        throw const ConnectFailure('unsupported');
      }
      final grants = permissions;
      if (!connectAllows(grants, action)) {
        throw const ConnectFailure('forbidden');
      }
      if (_running.length >= connectPendingLimit) {
        throw const ConnectFailure('busy');
      }
      final budget = switch (action) {
        'navigation.key' => _keys,
        'media.enqueue' => _enqueue,
        'media.current' => _operations,
        'config.open' => _sensitive,
        _ when action.startsWith('media.') => _sensitive,
        _ => _operations,
      };
      if (!budget.take()) throw const ConnectFailure('rateLimited');
      final seen = host._history.putIfAbsent(deviceId, () => <String>{});
      if (_running.containsKey(requestId) || !seen.add(requestId)) {
        throw const ConnectFailure('duplicate');
      }
      if (seen.length > 512) seen.remove(seen.first);
      if (action == 'info.subscribe') {
        if (data.length != 1 || data['enabled'] is! bool) {
          throw const ConnectFailure('invalid');
        }
        technical = data['enabled'] == true;
        host._observations();
        push();
      } else {
        if (host.bus.blocked) throw const ConnectFailure('busy');
        final input = host.bus.state['input'];
        if (action.startsWith('input.') &&
            input is Json &&
            !connectCanEdit(
              grants,
              input['fieldType'],
              singleSearch: record!.inputOnly,
            )) {
          throw const ConnectFailure('forbidden');
        }
        if (record!.inputOnly && _input?.matches(input) != true) {
          throw const ConnectFailure('noInput');
        }
        final scope = work = RequestScope.linked([_scope]);
        _running[requestId] = scope;
        final command = ConnectCommand(
          deviceId,
          action,
          data,
          scope,
          grants,
          browser: record!.type == 'browser',
        );
        result = await Future<Json>.sync(() => host.dispatch(command)).timeout(
          connectTimeout(action),
          onTimeout: () {
            scope.cancel();
            throw const ConnectFailure('timeout');
          },
        );
        if (scope.cancelled) throw const ConnectFailure('cancelled');
      }
    } catch (e) {
      error = connectErrorCode(e);
    } finally {
      if (work != null) {
        _running.remove(requestId);
        work.cancel();
      }
    }
    if (wire.closed || !_live) return;
    if (error == 'conflict' || error == 'stale') push(snapshot: true);
    await wire.sendPrepared(() {
      if (!_live) return null;
      // A result (for example queue artwork) may include optional fields
      // allowed by a second grant. Never send an old projection after a change.
      if (grantRevision != _grantRevision) error ??= 'cancelled';
      if (error == null && !connectAllows(permissions, action)) {
        error = 'forbidden';
      }
      return {
        'messageType': 'result',
        'requestId': requestId,
        'stateRevision': _revision,
        'errorCode': ?error,
        'payload': error == null ? result : const <String, dynamic>{},
      };
    });
    if (record!.inputOnly &&
        error == null &&
        (action == 'input.submit' || action == 'input.cancel')) {
      wire.close('disconnected');
    } else if (record!.inputOnly && _running.isEmpty) {
      // A focus change racing the final edit must release the lease too.
      push();
    }
  }

  bool get _live =>
      active &&
      host._canServe &&
      host._sessions[record!.deviceId] == this &&
      identical(host.store.records[record!.deviceId], record);

  Json _projection() => projectConnectState(
    host.bus.state,
    record!.deviceId,
    permissions,
    technical: technical,
    blocked: host.bus.blocked,
    browser: record!.type == 'browser',
    singleSearch: record!.inputOnly,
  );

  void push({bool snapshot = false}) {
    if (!_live || wire.closed) return;
    if (record!.inputOnly) {
      // Until the initiating search regains focus, even another search field
      // on the same route must remain completely hidden.
      final pending = _input?.pending == true;
      final next = pending ? const <String, dynamic>{} : _projection();
      if (!pending &&
          (_input?.session == null ||
              !host.bus.blocked && _input?.matches(next['input']) != true)) {
        if (_running.isEmpty) wire.close('disconnected');
        return;
      }
      final packet = _statePacket(next, snapshot);
      if (packet != null) unawaited(wire.send(packet));
      return;
    }

    // Keep at most one unsent state update. Resolve permissions at the time
    // the write actually starts, including after any grant change.
    _snapshotRequested |= snapshot;
    if (_stateQueued) return;
    _stateQueued = true;
    unawaited(
      wire.sendPrepared(() {
        _stateQueued = false;
        if (!_live) return null;
        final full = _snapshotRequested;
        _snapshotRequested = false;
        return _statePacket(_projection(), full);
      }),
    );
  }

  Json? _statePacket(Json next, bool snapshot) {
    final data = snapshot ? next : connectDelta(_previous, next);
    if (!snapshot && data.isEmpty) return null;
    _previous = next;
    return {
      'messageType': snapshot ? 'snapshot' : 'event',
      'stateRevision': ++_revision,
      if (snapshot) ...{
        'permissions': [for (final p in permissions) p.name],
        'host': host._description,
      },
      'payload': data,
    };
  }

  void cancelCommands() {
    _grantRevision++;
    for (final scope in _running.values) {
      scope.cancel();
    }
  }

  void _closed(String? reason) {
    if (reason == 'disconnected' &&
        wire.socket.closeCode == connectCloseCodes['disconnected']) {
      ended = true;
    }
    _scope.cancel();
    _lease?.cancel();
    host._closed(this);
  }
}
