import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show AssetBundle;

import '../state.dart';
import 'client.dart';
import 'connect.dart';
import 'host.dart';
import 'platform.dart';
import 'state.dart';

typedef _Binding = ({ConnectHandler handle, void Function(String)? release});

/// A single owner per running Jellume instance. No route, navigator or player
/// is retained after its registration is released.
class ConnectService implements ConnectBus {
  ConnectService(
    this.app, {
    required this.television,
    required ConnectApprover approve,
    bool appleTv = false,
    ConnectPlatform? platform,
    Future<List<InternetAddress>> Function()? interfaces,
    AssetBundle? assets,
    bool loopback = false,
    Duration pairingLifetime = const Duration(minutes: 3),
    Duration resumeWindow = const Duration(minutes: 2),
  }) : platform = platform ?? ConnectPlatform() {
    host = ConnectHost(
      this,
      this.platform,
      type: appleTv ? 'appleTv' : 'androidTv',
      approve: approve,
      dispatch: _dispatch,
      release: _release,
      observe: _observe,
      interfaces: interfaces,
      assets: assets,
      pairingLifetime: pairingLifetime,
      resumeWindow: resumeWindow,
    );
    client = ConnectClient(
      this,
      this.platform,
      type: Platform.isIOS ? 'ios' : 'android',
      loopback: loopback,
    );
  }

  @override
  final AppState app;
  @override
  final bool television;
  final ConnectPlatform platform;
  @override
  late final ConnectHost host;
  @override
  late final ConnectClient client;
  @override
  final ValueNotifier<bool> observing = ValueNotifier(false);
  @override
  final ValueNotifier<bool> technical = ValueNotifier(false);
  @override
  final ValueNotifier<bool> localPlayback = ValueNotifier(false);
  ConnectMediaControls? _controls;
  final _handlers = <String, List<_Binding>>{};
  final _players = <ConnectPlayer>[];
  final _state = <String, dynamic>{};
  @override
  Json get state => Map.unmodifiable(_state);
  bool _disposed = false, _started = false, _dirty = false;
  bool _foreground = true, _restorePending = false;
  int _blocks = 0;
  @override
  bool get blocked => _blocks > 0 || _disposed;

  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    platform.listen(_native);
    if (!television && platform.supportsMediaSession) {
      _controls = ConnectMediaControls(platform, this);
    }
    if (!_foreground) {
      _restorePending = true;
      return;
    }
    await _restore();
  }

  Future<void> _restore() async {
    _restorePending = false;
    try {
      await (television ? host.restore() : client.restore());
    } catch (_) {
      // A locked keychain must not make the rest of the app unusable.
    }
  }

  Future<void> _native(String method, Json data) async {
    if (_disposed) return;
    switch (method) {
      case 'networkChanged':
        if (television) {
          host.networkChanged();
        } else {
          client.networkChanged();
        }
      case 'found':
        final endpoint = ConnectEndpoint.parse(data);
        if (endpoint != null) client.found(endpoint);
      case 'lost':
        if (data['id'] is String) client.lost(data['id']);
      case 'discoveryFailed':
        final denied = data['denied'] == true;
        if (television) {
          host.advertisementFailed(denied: denied);
        } else {
          client.discoveryFailed(denied: denied);
        }
      case 'command':
        await _controls?.command(data);
    }
  }

  void setForeground(bool foreground) {
    if (_disposed) return;
    _foreground = foreground;
    if (television) {
      host.setForeground(foreground);
    } else {
      client.setForeground(foreground);
    }
    if (foreground && _restorePending) unawaited(_restore());
  }

  void _observe(bool info, bool stats) {
    if (_disposed) return;
    observing.value = info;
    technical.value = stats;
  }

  @override
  void setLocalPlayback(bool active) {
    if (_disposed) return;
    localPlayback.value = active;
    if (active && !television) client.checkBackground();
  }

  @override
  ConnectPlayer? get player => _players.lastOrNull;
  @override
  VoidCallback attachPlayer(ConnectPlayer value) {
    _players.add(value);
    return () => _players.remove(value);
  }

  @override
  VoidCallback bind(
    String namespace,
    ConnectHandler handler, {
    void Function(String deviceId)? disconnected,
  }) {
    final handlers = _handlers.putIfAbsent(namespace, () => []);
    final binding = (handle: handler, release: disconnected);
    handlers.add(binding);
    return () => handlers.remove(binding);
  }

  FutureOr<Json> _dispatch(ConnectCommand command) {
    command.check();
    if (!television || blocked) throw const ConnectFailure('busy');
    final namespace = command.action.split('.').first;
    final binding = _handlers[namespace]?.lastOrNull;
    if (binding == null) {
      throw ConnectFailure(switch (namespace) {
        'playback' || 'queue' => 'noPlayback',
        'input' => 'noInput',
        _ => 'unsupported',
      });
    }
    if (command.action == 'queue.page') {
      return Future<Json>.sync(() => binding.handle(command)).then(
        (page) => projectConnectArt(
          page,
          command.permissions,
          browser: command.browser,
        ),
      );
    }
    return binding.handle(command);
  }

  void _release(String device) {
    if (_disposed) return;
    for (final binding
        in _handlers.values.expand((values) => values).toList()) {
      binding.release?.call(device);
    }
  }

  @override
  VoidCallback blockRemote() {
    _blocks++;
    _notify();
    var released = false;
    return () {
      if (released) return;
      released = true;
      _blocks--;
      _notify();
    };
  }

  @override
  void publish(String section, Json? value) {
    if (!television || _disposed) return;
    final safe = value == null ? null : connectSection(section, value);
    if (safe == null) {
      if (_state.remove(section) == null) return;
    } else {
      _state[section] = safe;
    }
    _notify();
  }

  void _notify() {
    if (_disposed || _dirty || host.onlineCount == 0) return;
    _dirty = true;
    scheduleMicrotask(() {
      _dirty = false;
      if (!_disposed) host.push();
    });
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _controls?.dispose();
    host.dispose();
    client.dispose();
    _handlers.clear();
    _players.clear();
    _state.clear();
    platform.dispose();
    observing.dispose();
    technical.dispose();
    localPlayback.dispose();
  }
}
