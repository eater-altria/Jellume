import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'connect.dart';
import 'device_store.dart';
import 'security.dart';
import 'state.dart';
import 'transport.dart';

/// One attempt, one handshake, one ordered stream. No command outlives it.
/// A new connection always starts with a fresh snapshot and request table.
class ConnectConnection {
  ConnectConnection({
    required this.address,
    required this.type,
    required this.name,
    required this.onCode,
    required this.onState,
    required this.onClosed,
    this.ticket,
    this.record,
    this.dial = openConnectSocket,
  });

  final Uri address;
  final String type, name;
  final void Function(String) onCode;
  final FutureOr<void> Function(ConnectRecord record, Json state, bool snapshot)
  onState;
  final void Function(String? reason) onClosed;
  final Future<WebSocket> Function(Uri address) dial;
  final Uint8List? ticket;
  ConnectRecord? record;
  ConnectWire? _wire;
  final _ready = Completer<void>();
  final _pending = <String, ({Timer timer, Completer<Json> result})>{};
  bool _closed = false, _approved = false, _ending = false;
  int _revision = 0;
  Json _state = const {};
  String? _hostId;
  Timer? _heartbeat;

  bool get connected => !_closed && !_ending && _revision != 0;

  Future<void> open() {
    unawaited(_dial());
    return _ready.future;
  }

  Future<void> _dial() async {
    try {
      final socket = await dial(address);
      if (_closed) {
        await socket.close();
        return;
      }
      _wire = ConnectWire(
        socket,
        receive: _receive,
        onClose: _finish,
        drainOnClose: true,
      );
    } catch (_) {
      _finish('network');
    }
  }

  Future<void> _challenge(Object? frame) async {
    final packet = parseGreeting(frame, 'challenge');
    final hostId = _hostId = packet['hostId'] as String;
    if (record != null && hostId != record!.hostId) {
      // A DHCP lease may now belong to another TV. It has no authority to
      // revoke the pairing with our TV. Try another address without sending
      // even the device identifier to this endpoint.
      throw const ConnectFailure('network');
    }
    final deviceId = record?.deviceId ?? 'pair';
    final nonce = encodeConnect(randomBytes(24));
    final cipher = await ConnectCipher.derive(
      secret: record?.key ?? ticket!,
      host: false,
      hostId: hostId,
      sessionId: packet['sessionId'] as String,
      deviceId: deviceId,
      clientNonce: nonce,
    );
    ticket?.fillRange(0, ticket!.length, 0);
    if (_closed) {
      cipher.dispose();
      return;
    }
    _wire!.cipher = cipher;
    final proof = await cipher.seal({
      'messageType': 'hello',
      'payload': {
        'name': name,
        'type': type,
        'code': cipher.code,
        'capabilities': [for (final p in connectPermissions) p.name],
      },
    });
    _wire!.greet({
      'messageType': 'authenticate',
      'deviceId': deviceId,
      'clientNonce': nonce,
      'proof': encodeConnect(proof),
    });
  }

  Future<void> _receive(Object? frame) async {
    if (_ending) return;
    final wire = _wire!;
    if (wire.cipher == null) return _challenge(frame);
    final data = frame as Json;
    final payload = data['payload'] as Json;
    switch (data['messageType']) {
      case 'waiting':
        if (_approved || record != null) throw const ConnectFailure('invalid');
        onCode(wire.cipher!.code);
        wire.deadline(const Duration(seconds: 185));
      case 'approved':
        if (_approved) throw const ConnectFailure('invalid');
        _approved = true;
        final host = payload['host'] as Json;
        final id = payload['deviceId'] as String;
        decodeConnect(id, length: 16);
        if (host['id'] != _hostId ||
            !televisionTypes.contains(host['type']) ||
            record != null && record!.deviceId != id) {
          throw const ConnectFailure('unauthorized');
        }
        record ??= ConnectRecord(
          hostId: _hostId!,
          name: connectName(host['name']),
          type: host['type'],
          deviceId: id,
          key: decodeConnect(payload['credential'], length: 32),
          lastSeen: DateTime.now(),
          permissions: const {},
          endpoint: address,
          remembered: payload['remembered'] == true,
        );
        wire.deadline(const Duration(seconds: 10));
        await wire.send({'messageType': 'ready', 'payload': const {}});
      case 'snapshot':
      case 'event':
        if (!_approved || record == null) throw const ConnectFailure('invalid');
        final revision = data['stateRevision'] as int;
        final snapshot = data['messageType'] == 'snapshot';
        if (revision != _revision + 1 || !snapshot && _revision == 0) {
          throw const ConnectFailure('stale');
        }
        final peer = record!;
        if (snapshot) {
          final host = data['host'] as Json;
          if (host['id'] != _hostId) throw const ConnectFailure('unauthorized');
          peer.name = connectName(host['name']);
          peer.endpoint = address;
          if (_revision == 0) peer.lastSeen = DateTime.now();
          final grants = (data['permissions'] as List).cast<String>();
          peer.permissions = connectPermissions
              .where((p) => grants.contains(p.name))
              .toSet();
        }
        _revision = revision;
        _state = applyConnectDelta(snapshot ? const {} : _state, payload);
        await onState(peer, _state, snapshot);
        if (_closed) return;
        if (!_ready.isCompleted) {
          _ready.complete();
          _heartbeat = Timer.periodic(connectHeartbeat, (_) {
            unawaited(wire.send({'messageType': 'ping', 'payload': const {}}));
          });
        }
      case 'result':
        final call = _pending.remove(data['requestId']);
        if (call == null) return;
        call.timer.cancel();
        final error = data['errorCode'];
        if (error != null) {
          call.result.completeError(
            ConnectFailure(
              connectErrors.containsKey(error) ? error as String : 'failed',
            ),
          );
        } else {
          call.result.complete(payload);
        }
      case 'pong':
        if (!connected) throw const ConnectFailure('invalid');
      default:
        throw const ConnectFailure('unsupported');
    }
    if (connected) wire.deadline(connectHeartbeat * 3);
  }

  Future<Json> send(
    String action, [
    Json payload = const {},
    RequestScope? scope,
  ]) {
    if (scope?.cancelled == true) {
      return Future.error(const ConnectFailure('cancelled'));
    }
    if (!connected) return Future.error(const ConnectFailure('disconnected'));
    if (_pending.length >= connectPendingLimit) {
      return Future.error(const ConnectFailure('busy'));
    }
    final id = randomId();
    final result = Completer<Json>();
    var committed = false;
    void abort(String reason) {
      final call = _pending.remove(id);
      if (call == null) return;
      call.timer.cancel();
      result.completeError(ConnectFailure(reason));
      if (!committed || !connected) return;
      unawaited(
        _wire!.send({
          'messageType': 'cancel',
          'requestId': id,
          'payload': const {},
        }),
      );
    }

    final timer = Timer(connectTimeout(action), () => abort('timeout'));
    _pending[id] = (timer: timer, result: result);
    unawaited(
      _wire!.sendPrepared(() {
        if (!_pending.containsKey(id) || scope?.cancelled == true) return null;
        committed = true;
        return {
          'messageType': 'command',
          'action': action,
          'requestId': id,
          'stateRevision': _revision,
          'payload': payload,
        };
      }),
    );
    if (scope == null) return result.future;
    // Detach this listener even if a long-lived caller reuses its scope.
    // When the response wins the race the request is already out of _pending.
    final watch = RequestScope.linked([scope]);
    unawaited(watch.whenCancelled.then((_) => abort('cancelled')));
    return result.future.whenComplete(watch.cancel);
  }

  Future<void> disconnect() async {
    if (connected) {
      _ending = true;
      _cancelPending();
      await _wire!.send({'messageType': 'end', 'payload': const {}});
    }
    _wire?.close('disconnected');
    _finish('disconnected');
  }

  void close() {
    _wire?.close();
    _finish('disconnected');
  }

  void _finish(String? reason) {
    if (_closed) return;
    _closed = true;
    _heartbeat?.cancel();
    ticket?.fillRange(0, ticket!.length, 0);
    if (ticket != null && _revision == 0) record?.destroy();
    if (!_ready.isCompleted) {
      _ready.completeError(ConnectFailure(reason ?? 'network'));
    }
    _cancelPending();
    _state = const {};
    onClosed(reason);
  }

  void _cancelPending() {
    for (final call in _pending.values) {
      call.timer.cancel();
      call.result.completeError(const ConnectFailure('disconnected'));
    }
    _pending.clear();
  }
}
