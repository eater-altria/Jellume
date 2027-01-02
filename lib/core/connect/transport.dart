import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../network_policy.dart';
import 'protocol.dart';
import 'security.dart';

/// Accept only the Connect QR format. Never pass the fragment or a caller's
/// authority to the socket factory. Loopback is reserved for test fixtures.
({Uri address, String secret}) connectLink(
  String raw, {
  bool loopback = false,
}) {
  if (raw.length > 192 ||
      !RegExp(
        r'^http://(?:\[[a-fA-F0-9:]+\]|[0-9.]+)(?::[1-9][0-9]{0,4})?/connect#[\w-]{43}$',
      ).hasMatch(raw)) {
    throw const ConnectFailure('invalid');
  }
  final link = Uri.tryParse(raw);
  if (link == null ||
      link.port > 65535 ||
      !isAllowedHttpHost(link.host) ||
      (!loopback && isLoopbackIp(link.host))) {
    throw const ConnectFailure('invalid');
  }
  decodeConnect(link.fragment, length: 32);
  return (address: Uri.parse(link.origin), secret: link.fragment);
}

Future<WebSocket> openConnectSocket(Uri address) async {
  if (address.scheme != 'http' ||
      !isAllowedHttpHost(address.host) ||
      address.userInfo.isNotEmpty ||
      address.port <= 0 ||
      address.port > 65535) {
    throw const ConnectFailure('invalid');
  }
  // Do not use a media-server proxy, follow an off-origin redirect or resolve
  // host names. Only the original numeric LAN endpoint is eligible.
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..findProxy = ((_) => 'DIRECT')
    ..connectionFactory = (uri, _, _) {
      if (uri.origin != address.origin || uri.path != connectSocketPath) {
        throw const ConnectFailure('forbidden');
      }
      return Socket.startConnect(InternetAddress(address.host), address.port);
    };
  try {
    return await WebSocket.connect(
      Uri(
        scheme: 'ws',
        host: address.host,
        port: address.port,
        path: connectSocketPath,
      ).toString(),
      headers: {'Origin': address.origin},
      customClient: client,
      compression: CompressionOptions.compressionOff,
      maxPayloadLength: connectResponseLimit,
    ).timeout(const Duration(seconds: 7));
  } finally {
    client.close(force: true);
  }
}

const connectCloseCodes = {
  'unauthorized': 4401,
  'denied': 4403,
  'expired': 4404,
  'incompatible': 4406,
  'disconnected': 4410,
  'busy': 4412,
  'invalid': 4422,
  'rateLimited': 4429,
  'storage': 4450,
};

String? closeError(int? code) => connectCloseCodes.entries
    .where((entry) => entry.value == code)
    .firstOrNull
    ?.key;

/// Bounded burst allowance with monotonic refill, independent of wall clock.
class ConnectBudget {
  ConnectBudget(this.rate, this.burst) : _tokens = burst.toDouble();
  final int rate, burst;
  final _clock = Stopwatch()..start();
  double _tokens;
  int _last = 0;
  bool take() {
    final now = _clock.elapsedMicroseconds;
    _tokens = min(burst.toDouble(), _tokens + (now - _last) * rate / 1000000);
    _last = now;
    if (_tokens < 1) return false;
    _tokens--;
    return true;
  }
}

/// Orders AEAD operations and bounds both directions. Business code never
/// receives a socket or an unverified command.
class ConnectWire {
  ConnectWire(
    this.socket, {
    required this.receive,
    required this.onClose,
    bool drainOnClose = false,
  }) {
    socket.listen(
      _enqueue,
      onError: (Object _) => close(),
      onDone: () {
        final reason = closeError(socket.closeCode);
        if (drainOnClose) {
          unawaited(_reads.then((_) => close(reason)));
        } else {
          close(reason);
        }
      },
      cancelOnError: true,
    );
    deadline(const Duration(seconds: 10));
  }

  final WebSocket socket;
  final FutureOr<void> Function(Object? frame) receive;
  final void Function(String? reason) onClose;
  final _rate = ConnectBudget(36, 56);
  ConnectCipher? cipher;
  Future<void> _reads = Future.value(), _writes = Future.value();
  Timer? _timer;
  bool closed = false;
  int _reading = 0, _writing = 0;

  void deadline(Duration? timeout, {String reason = 'timeout'}) {
    _timer?.cancel();
    if (timeout != null && !closed) {
      _timer = Timer(timeout, () => close(reason));
    }
  }

  void _enqueue(Object? frame) {
    if (closed) return;
    if (!_rate.take() || _reading >= connectPendingLimit) {
      close('rateLimited');
      return;
    }
    _reading++;
    _reads = _reads.then((_) async {
      try {
        if (closed) return;
        final packet = cipher == null ? frame : await cipher!.open(frame);
        if (!closed) await receive(packet);
      } catch (error) {
        close(error is ConnectFailure ? error.code : 'invalid');
      } finally {
        _reading--;
      }
    });
  }

  void greet(ConnectPacket data) {
    if (!closed) {
      socket.add(jsonEncode({'protocolVersion': connectVersion, ...data}));
    }
  }

  Future<void> send(ConnectPacket message) => sendPrepared(() => message);

  /// Resolve the packet once earlier socket writes have drained. Dropping an
  /// obsolete request here consumes neither a sequence number nor a nonce.
  Future<void> sendPrepared(ConnectPacket? Function() prepare) {
    if (closed || _writing >= connectPendingLimit + 4) {
      if (!closed) close('rateLimited');
      return Future.value();
    }
    _writing++;
    return _writes = _writes.then((_) async {
      try {
        if (closed) return;
        final message = prepare();
        if (message == null) return;
        final bytes = await cipher!.seal(message);
        if (!closed) {
          await socket
              .addStream(Stream.value(bytes))
              .timeout(const Duration(seconds: 8));
        }
      } catch (_) {
        close();
      } finally {
        _writing--;
      }
    });
  }

  void close([String? reason]) {
    if (closed) return;
    closed = true;
    _timer?.cancel();
    cipher?.dispose();
    // Keep reading through the WebSocket close handshake; cancelling here
    // strands the peer and the SDK close timer. _enqueue drops late data.
    unawaited(_shutdown(reason));
    onClose(reason);
  }

  Future<void> _shutdown(String? reason) async {
    try {
      await _writes;
      await socket.close(
        connectCloseCodes[reason] ?? WebSocketStatus.goingAway,
      );
    } catch (_) {
      // Remote end may already be gone.
    }
  }
}
