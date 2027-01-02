import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:jellume/core/connect/connect.dart';
import 'package:jellume/core/connect/security.dart';
import 'package:jellume/core/connect/transport.dart';

/// Uses the production wire format with explicit request IDs and frame
/// boundaries. Tests count encrypted payloads without retaining clear text.
class WireController {
  WireController._(this.socket) : frames = StreamIterator(socket);
  final WebSocket socket;
  final StreamIterator<dynamic> frames;
  late final ConnectCipher cipher;
  int received = 0, sent = 0, revision = 0;
  String? deviceId;
  String? _credential;
  final events = <Json>[];

  static Future<WireController> connect(Uri link) async =>
      WireController._(await openConnectSocket(Uri.parse(link.origin)));

  Future<dynamic> readFrame() async {
    final next = await frames.moveNext().timeout(const Duration(seconds: 6));
    if (!next) return null;
    final data = frames.current;
    received += data is String
        ? utf8.encode(data).length
        : (data as List).length;
    return data;
  }

  Future<void> authenticate(
    Uri link, {
    bool wrongCode = false,
    int version = 1,
    WireController? previous,
    String type = 'android',
  }) async {
    final challenge = parseGreeting(await readFrame(), 'challenge');
    final nonce = encodeConnect(randomBytes(24));
    final id = previous?.deviceId ?? 'pair';
    cipher = await ConnectCipher.derive(
      secret: decodeConnect(previous?._credential ?? link.fragment, length: 32),
      host: false,
      sessionId: challenge['sessionId'],
      clientNonce: nonce,
      hostId: challenge['hostId'],
      deviceId: id,
    );
    final proof = await cipher.seal({
      'messageType': 'hello',
      'payload': {
        'type': type,
        'name': 'Test controller',
        'code': wrongCode
            ? (cipher.code == '999999' ? '000000' : '999999')
            : cipher.code,
        'capabilities': connectPermissions.map((e) => e.name).toList(),
      },
    });
    socket.add(
      jsonEncode({
        'protocolVersion': version,
        'messageType': 'authenticate',
        'deviceId': id,
        'clientNonce': nonce,
        'proof': encodeConnect(proof),
      }),
    );
  }

  Future<Json> open(
    Uri link, {
    WireController? previous,
    String type = 'android',
  }) async {
    await authenticate(link, previous: previous, type: type);
    if (previous == null) await receive('waiting');
    final response = await receive('approved');
    deviceId = response['payload']['deviceId'];
    _credential = response['payload']['credential'] ?? previous?._credential;
    await send({'messageType': 'ready', 'payload': const {}});
    return (await receive('snapshot'))['payload'];
  }

  Future<void> send(Json message) async {
    final data = await cipher.seal(message);
    sent += data.length;
    socket.add(data);
  }

  Future<Json> receive(String type) async {
    while (true) {
      final frame = await readFrame();
      if (frame == null) {
        throw StateError('Socket closed before expected reply');
      }
      final data = await cipher.open(frame);
      if (data['messageType'] == 'event' || data['messageType'] == 'snapshot') {
        if (data['stateRevision'] != revision + 1) {
          throw StateError('Revision gap');
        }
        revision++;
        events.add(data['payload'] as Json);
      }
      if (data['messageType'] == type) return data;
      if (data['messageType'] != 'event' && data['messageType'] != 'snapshot') {
        throw StateError('Unexpected message type');
      }
    }
  }

  Json command(String action, Json data, {String? id}) => {
    'messageType': 'command',
    'action': action,
    'requestId': id ?? randomId(),
    'payload': data,
    'stateRevision': revision,
  };

  Future<Json> request(String action, Json data, {String? id}) async {
    final packet = command(action, data, id: id);
    await send(packet);
    final result = await receive('result');
    if (result['requestId'] != packet['requestId']) {
      throw StateError('Mismatched request');
    }
    return result;
  }

  Future<void> close() async {
    if (socket.readyState == WebSocket.open) {
      try {
        await send({'messageType': 'end', 'payload': const {}});
      } catch (_) {}
    }
    await socket.close();
    try {
      while (await frames.moveNext().timeout(const Duration(seconds: 1))) {}
    } catch (_) {}
    await frames.cancel();
    cipher.dispose();
  }
}
