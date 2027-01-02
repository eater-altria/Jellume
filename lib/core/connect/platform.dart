import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, WidgetsBinding;

import '../network_policy.dart';
import 'connect.dart';
import 'security.dart';

/// Only sanitized advertisements cross this boundary. Discovery is an address
/// hint. The stored credential must still authenticate both sides of a socket.
final class ConnectEndpoint {
  const ConnectEndpoint(
    this.id,
    this.name,
    this.uri, [
    this.alternates = const [],
  ]);
  final List<Uri> alternates;
  final String id, name;
  final Uri uri;

  static ConnectEndpoint? parse(Json data) {
    try {
      final host = data['address'];
      final port = data['port'];
      final id = data['id'] as String;
      decodeConnect(id, length: 16);
      if (data['version'] != connectVersion ||
          host is! String ||
          port is! int ||
          port < 1 ||
          port > 65535 ||
          !isAllowedHttpHost(host) ||
          isLoopbackIp(host)) {
        return null;
      }
      return ConnectEndpoint(
        id,
        connectName(data['name']),
        Uri(scheme: 'http', host: host, port: port),
        [
          if (data['addresses'] case final List candidates)
            for (final candidate in candidates.whereType<String>().take(8))
              if (candidate != host &&
                  isAllowedHttpHost(candidate) &&
                  !isLoopbackIp(candidate))
                Uri(scheme: 'http', host: candidate, port: port),
        ],
      );
    } catch (_) {
      return null;
    }
  }
}

class ConnectPlatform {
  static const _channel = MethodChannel('app.altriayu.jellume/connect');
  Future<void> Function(String method, Json data)? _receive;

  static Future<String?> scan() async {
    try {
      final link = await _channel.invokeMethod<String>('scan');
      if (link == null) return null;
      // Android can deliver onActivityResult before Flutter's resumed event.
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != null && state != AppLifecycleState.resumed) {
        final resumed = Completer<void>();
        final observer = AppLifecycleListener(
          onResume: () {
            if (!resumed.isCompleted) resumed.complete();
          },
        );
        try {
          await resumed.future.timeout(
            const Duration(seconds: 10),
            onTimeout: () => throw const ConnectFailure('cancelled'),
          );
        } finally {
          observer.dispose();
        }
      }
      return link;
    } on MissingPluginException {
      throw const ConnectFailure('unsupported');
    } on PlatformException catch (error) {
      throw ConnectFailure(error.code == 'busy' ? 'busy' : 'camera');
    }
  }

  void listen(Future<void> Function(String method, Json data) receive) {
    _receive = receive;
    _channel.setMethodCallHandler((call) async {
      final receiver = _receive;
      if (receiver == null) return;
      try {
        await receiver(call.method, object(call.arguments));
      } catch (_) {
        // Native discovery errors and stale media buttons are non-fatal.
      }
    });
  }

  void dispose() {
    _receive = null;
    _channel.setMethodCallHandler(null);
  }

  Future<String> name(String fallback) async {
    try {
      final value = await _channel
          .invokeMethod<String>('deviceName')
          .timeout(const Duration(seconds: 2));
      return connectName(value);
    } catch (_) {
      return fallback;
    }
  }

  Future<bool> invoke(String method, [Json? data]) async {
    try {
      await _channel
          .invokeMethod<void>(method, data)
          .timeout(const Duration(seconds: 5));
      return true;
    } catch (_) {
      return false;
    }
  }

  bool get supportsMediaSession => Platform.isAndroid;
}

/// A local film always takes priority. Publishing uses a narrow projection,
/// never artwork URLs, server identity, session handles or file paths.
final class ConnectMediaControls {
  ConnectMediaControls(this.platform, this.bus) {
    bus.client.addListener(_update);
    bus.localPlayback.addListener(_update);
  }
  final ConnectPlatform platform;
  final ConnectBus bus;
  bool _publishing = false;

  void _update() {
    final client = bus.client;
    final playback = client.state['playback'];
    if (!client.connected ||
        bus.localPlayback.value ||
        !client.permissions.contains(ConnectPermission.playbackControl) ||
        playback is! Json ||
        playback['actions'] is! List ||
        !(playback['actions'] as List).contains('playback.setPlaying')) {
      _clear();
      return;
    }
    _publishing = true;
    unawaited(
      platform.invoke('nowPlaying', {
        'device': client.device?.name,
        for (final key in const [
          'title',
          'subtitle',
          'playing',
          'positionMs',
          'durationMs',
          'rate',
          'hasNext',
          'hasPrevious',
          'seekable',
          'playbackId',
        ])
          key: playback[key],
      }),
    );
  }

  Future<void> command(Json data) async {
    final action = data['action'];
    if (!_publishing ||
        bus.localPlayback.value ||
        action is! String ||
        !const {
          'playback.setPlaying',
          'playback.next',
          'playback.previous',
          'playback.seek',
        }.contains(action)) {
      return;
    }
    final args = object(data['payload']);
    if (args['playbackId'] !=
        object(bus.client.state['playback'])['playbackId']) {
      return;
    }
    try {
      await bus.client.send(action, args);
    } catch (_) {
      _update();
    }
  }

  void _clear() {
    if (_publishing) unawaited(platform.invoke('clearNowPlaying'));
    _publishing = false;
  }

  void dispose() {
    bus.client.removeListener(_update);
    bus.localPlayback.removeListener(_update);
    _clear();
  }
}
