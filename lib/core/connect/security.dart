import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'protocol.dart';

typedef ConnectPacket = Map<String, dynamic>;

final _random = Random.secure();
final _encoded = RegExp(r'^[A-Za-z0-9_-]+$');
final _controls = RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]');

Uint8List randomBytes(int length) =>
    Uint8List.fromList(List.generate(length, (_) => _random.nextInt(256)));

String encodeConnect(List<int> data) =>
    base64Url.encode(data).replaceAll('=', '');
String randomId() => encodeConnect(randomBytes(16));

Uint8List decodeConnect(Object? value, {int? length, int limit = 4096}) {
  if (value is! String || value.length > limit || !_encoded.hasMatch(value)) {
    throw const ConnectFailure('invalid');
  }
  final decoded = base64Url.decode(base64Url.normalize(value));
  if ((length != null && decoded.length != length) ||
      encodeConnect(decoded) != value) {
    throw const ConnectFailure('invalid');
  }
  return decoded;
}

String connectName(Object? value) {
  if (value is! String ||
      value.trim().isEmpty ||
      value.length > 64 ||
      _controls.hasMatch(value)) {
    throw const ConnectFailure('invalid');
  }
  return value.trim();
}

ConnectPacket parseGreeting(Object? frame, String type) {
  if (frame is! String || frame.length > 4096) {
    throw const ConnectFailure('invalid');
  }
  final data = jsonDecode(frame);
  if (data is! ConnectPacket || data['messageType'] != type) {
    throw const ConnectFailure('invalid');
  }
  if (data['protocolVersion'] != connectVersion) {
    throw const ConnectFailure('incompatible');
  }
  return data;
}

/// Per-socket traffic keys. Both parties contribute 192 bits of fresh entropy.
/// Directional AES-GCM keys use implicit, contiguous big-endian counters.
/// A failed open is terminal; keys are never reused on reconnect.
final class ConnectCipher {
  ConnectCipher._(
    this.sessionId,
    this._host,
    this._sendKey,
    this._receiveKey,
    this.code,
  );

  static final _kdf = Hkdf(hmac: Hmac.sha256(), outputLength: 68);
  static final _cipher = AesGcm.with256bits();
  final bool _host;
  final SecretKeyData _sendKey, _receiveKey;
  final String sessionId, code;
  int _nextSend = 0, _nextReceive = 0;
  bool _disposed = false;

  static Future<ConnectCipher> derive({
    required Uint8List secret,
    required bool host,
    required String sessionId,
    required String clientNonce,
    required String hostId,
    required String deviceId,
  }) async {
    if (secret.length != 32) throw const ConnectFailure('invalid');
    decodeConnect(hostId, length: 16);
    if (deviceId != 'pair') decodeConnect(deviceId, length: 16);
    final salt = [
      ...decodeConnect(sessionId, length: 24),
      ...decodeConnect(clientNonce, length: 24),
    ];
    final input = SecretKeyData(
      Uint8List.fromList(secret),
      overwriteWhenDestroyed: true,
    );
    try {
      final output = await _kdf.deriveKey(
        secretKey: input,
        nonce: salt,
        info: utf8.encode('Jellume Connect/$connectVersion/$hostId/$deviceId'),
      );
      try {
        final bytes = Uint8List.fromList(output.bytes);
        SecretKeyData key(int start) => SecretKeyData(
          bytes.sublist(start, start + 32),
          overwriteWhenDestroyed: true,
        );
        final confirmation =
            ByteData.sublistView(bytes).getUint32(64) % 1000000;
        final result = ConnectCipher._(
          sessionId,
          host,
          key(host ? 32 : 0),
          key(host ? 0 : 32),
          confirmation.toString().padLeft(6, '0'),
        );
        bytes.fillRange(0, bytes.length, 0);
        return result;
      } finally {
        output.destroy();
      }
    } finally {
      input.destroy();
    }
  }

  Uint8List _nonce(int sequence) {
    if (_disposed || sequence >= 0x100000000) {
      throw const ConnectFailure('expired');
    }
    return (ByteData(12)..setUint32(8, sequence)).buffer.asUint8List();
  }

  Future<Uint8List> seal(ConnectPacket message) async {
    final sequence = _nextSend++;
    final clear = utf8.encode(
      jsonEncode({
        ...message,
        'protocolVersion': connectVersion,
        'sequence': sequence,
        'sessionId': sessionId,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      }),
    );
    try {
      if (clear.length + 16 >
          (_host ? connectResponseLimit : connectCommandLimit)) {
        throw const ConnectFailure('invalid');
      }
      final sealed = await _cipher.encrypt(
        clear,
        secretKey: _sendKey,
        nonce: _nonce(sequence),
        aad: [connectVersion, _host ? 1 : 0],
      );
      return sealed.concatenation(nonce: false);
    } finally {
      clear.fillRange(0, clear.length, 0);
    }
  }

  Future<ConnectPacket> open(Object? frame) async {
    if (frame is! List<int> ||
        frame.length < 17 ||
        frame.length > (_host ? connectCommandLimit : connectResponseLimit)) {
      throw const ConnectFailure('invalid');
    }
    final sequence = _nextReceive++;
    final clear = await _cipher.decrypt(
      SecretBox(
        frame.sublist(0, frame.length - 16),
        nonce: _nonce(sequence),
        mac: Mac(frame.sublist(frame.length - 16)),
      ),
      secretKey: _receiveKey,
      aad: [connectVersion, _host ? 0 : 1],
    );
    try {
      final packet = jsonDecode(utf8.decode(clear));
      if (_disposed ||
          packet is! ConnectPacket ||
          packet['protocolVersion'] != connectVersion ||
          packet['sequence'] != sequence ||
          packet['sessionId'] != sessionId ||
          packet['messageType'] is! String ||
          packet['timestamp'] is! int ||
          packet['payload'] is! ConnectPacket) {
        throw const ConnectFailure('invalid');
      }
      return packet;
    } finally {
      clear.fillRange(0, clear.length, 0);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _sendKey.destroy();
    _receiveKey.destroy();
  }
}
