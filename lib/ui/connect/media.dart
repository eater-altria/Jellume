import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:material_ui/material_ui.dart';

import '../../core/connect/media.dart';
import '../../core/connect/media_resolver.dart';
import '../../core/files/file_source.dart';
import '../../core/models.dart';
import '../../core/presentation.dart' show SourceSummary;
import '../../core/http_transport.dart' show ApiException;
import '../../core/tvos_media_compatibility.dart' show tvAudioLanguage;
import '../../core/subtitles.dart' show matchesSubtitleLanguage;
import '../../l10n/strings.dart';
import '../../player/player_page.dart';
import '../components.dart';
import '../detail.dart';
import '../tv_mode.dart';
import '../trakt_resume.dart';
import 'entry.dart';
import 'scope.dart';
import 'pending_queue.dart';

part 'media_target.dart';

Never _fail(String code) => throw ConnectFailure(code);

String _code(Object error) => switch (error) {
  ConnectFailure e => e.code,
  ApiException(status: 401 || 403) => 'forbidden',
  ApiException(status: 404) => 'notFound',
  FileFailure(code: FileError.notFound) => 'notFound',
  FileFailure(code: FileError.permission || FileError.authentication) =>
    'forbidden',
  FileFailure() => 'unavailable',
  _ => 'failed',
};

Duration _position(Object? value) {
  if (value is! int || value < 0 || value > 31536000000) _fail('invalid');
  return Duration(milliseconds: value);
}

Future<int> _choose(
  NavigatorState nav,
  ConnectBus bus,
  RequestScope scope,
  String title,
  List<String> choices,
  ConnectMediaReference ref,
) async {
  scope.check();
  if (!nav.mounted || bus.blocked) _fail('busy');
  final release = bus.blockRemote();
  final trigger = FocusManager.instance.primaryFocus;
  final scroll = ScrollController();
  try {
    final route = DialogRoute<int>(
      context: nav.context,
      barrierDismissible: false,
      builder: (context) => GlassConfirmation(
        title: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.tr(title)),
            if (ref.file)
              Text(
                RemotePath.name(ref.path),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
          ],
        ),
        content: SizedBox(
          height: MediaQuery.sizeOf(context).height * .45,
          child: TvScrollNavigation(
            controller: scroll,
            child: ListView.builder(
              controller: scroll,
              itemCount: choices.length,
              itemBuilder: (context, i) => TvAction(
                onPressed: () => Navigator.pop(context, i),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(choices[i]),
                ),
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr('取消')),
          ),
        ],
      ),
    );
    unawaited(
      scope.whenCancelled.then((_) {
        if (nav.mounted && route.isActive) nav.removeRoute(route);
      }),
    );
    final index = await nav.push(route);
    await route.completed;
    scope.check();
    return index ?? _fail('cancelled');
  } finally {
    scroll.dispose();
    release();
    if (trigger?.context != null && trigger!.canRequestFocus) {
      tvRequestFocus(trigger);
    }
  }
}

typedef _Started = ({ConnectPlayer player, String id});

// The optional revision also advertises guarded in-place seeks. A v1 peer
// without it must never be sent new seek fields it might silently ignore.
Json _handoffReading(ConnectCommand command, ConnectPlayer player) {
  if (player is! ConnectHandoffPlayer ||
      command.browser ||
      !command.permissions.contains(ConnectPermission.playbackControl)) {
    return const {};
  }
  return {
    'seekRevision': player.seekRevision,
    'seekable': player.handoffSeekable,
    'playing': player.playing,
    'positionMs': player.position.inMilliseconds,
  };
}

typedef _Reading = ({
  int revision,
  bool seekable,
  bool playing,
  Duration position,
});

_Reading? _reading(Json response) {
  if (!response.containsKey('seekRevision')) return null;
  final revision = response['seekRevision'];
  final seekable = response['seekable'];
  final playing = response['playing'];
  if (revision is! int ||
      revision < 0 ||
      revision > 9007199254740991 ||
      seekable is! bool ||
      playing is! bool) {
    _fail('invalid');
  }
  return (
    revision: revision,
    seekable: seekable,
    playing: playing,
    position: _position(response['positionMs']),
  );
}

bool _stillPlaying(ConnectBus bus, ResolvedMedia media, _Started started) =>
    identical(bus.player, started.player) &&
    started.id.isNotEmpty &&
    started.player.playbackId == started.id &&
    sameConnectAccount(media.server, bus.app.active) &&
    sameConnectAccount(media.server, started.player.server) &&
    started.player.item.id == media.item.id &&
    started.player.sourceId == media.sourceId;

Future<_Started> _launch(
  NavigatorState nav,
  ConnectBus bus,
  ResolvedMedia media,
  RequestScope scope, {
  required bool restart,
  Duration? position,
}) async {
  scope.check();
  if (!sameConnectAccount(media.server, bus.app.active) ||
      !nav.mounted ||
      bus.blocked) {
    _fail('stale');
  }
  if (position != null &&
      media.item.duration > Duration.zero &&
      position >= media.item.duration) {
    _fail('conflict');
  }
  final player = bus.player;
  if (player != null) {
    if (!sameConnectAccount(media.server, player.server)) _fail('wrongAccount');
    await player.play(
      media.item,
      sourceId: media.sourceId,
      position: position,
      restart: restart,
      scope: scope,
    );
    final result = (player: player, id: player.playbackId);
    if (!_stillPlaying(bus, media, result)) _fail('stale');
    return result;
  }
  TraktStart? selected;
  if (bus.app.trakt.appliesTo(media.server)) {
    final release = bus.blockRemote();
    try {
      selected = await resolveTraktStart(
        nav.overlay!.context,
        bus.app,
        media.server,
        media.item,
        scope,
        sourceId: media.sourceId,
        restart: restart || position != null,
      );
    } finally {
      release();
    }
    scope.check();
    if (selected == null) _fail('cancelled');
    if (!nav.mounted ||
        bus.player != null ||
        bus.blocked ||
        !sameConnectAccount(media.server, bus.app.active)) {
      _fail('stale');
    }
    if (position == null) restart = selected.restart;
  }
  final plan = selected?.plan;
  final started = Completer<bool>();
  var confirmed = false;
  _Started? receipt;
  void complete(bool value) {
    if (!started.isCompleted) {
      confirmed = value;
      final current = bus.player;
      if (value && current != null) {
        receipt = (player: current, id: current.playbackId);
      }
      started.complete(value);
    }
  }

  final route = MaterialPageRoute<void>(
    builder: (context) {
      if (!sameConnectAccount(media.server, bus.app.active) ||
          (!confirmed && scope.cancelled)) {
        complete(false);
        return const SizedBox.shrink();
      }
      return PlayerPage(
        server: media.server,
        item: media.item,
        sourceId: media.sourceId,
        restart: restart,
        connectPosition: position,
        traktPlan: plan != null && bus.app.trakt.isCurrent(plan) ? plan : null,
        onConnectStarted: complete,
      );
    },
  );
  // Reserve the frame before PlayerPage registers itself with Connect.
  final release = bus.blockRemote();
  try {
    unawaited(nav.push(route).then((_) => complete(false)));
    WidgetsBinding.instance.addPostFrameCallback((_) => release());
    await Future.any([started.future, scope.whenCancelled.then((_) => false)])
        .timeout(const Duration(seconds: 45), onTimeout: () => false);
    // First motion reaches us in a microtask, potentially after disconnect.
    if (!confirmed) await Future<void>.delayed(Duration.zero);
    if (!confirmed) {
      complete(false);
      if (nav.mounted && route.isActive) nav.removeRoute(route);
      _fail(scope.cancelled ? 'cancelled' : 'unavailable');
    }
  } finally {
    release();
  }
  final result = receipt;
  if (result == null || !_stillPlaying(bus, media, result)) _fail('stale');
  return result;
}

final class ConnectMediaBridge {
  ConnectMediaBridge(this.bus, this.navigator) {
    _unbind = bus.bind('media', _handle);
  }
  final ConnectBus bus;
  final NavigatorState? Function() navigator;
  late final VoidCallback _unbind;
  RequestScope? _busy;
  void dispose() {
    _unbind();
    _busy?.cancel();
  }

  Future<Json> _handle(ConnectCommand command) async {
    command.check();
    if (!bus.television ||
        !command.permissions.contains(ConnectPermission.mediaLaunch)) {
      _fail('forbidden');
    }
    if (_busy != null || bus.blocked) _fail('busy');
    final scope = _busy = RequestScope.linked([command.scope]);
    try {
      final p = command.payload;
      final action = command.action;
      final player = bus.player;
      final id = player?.playbackId;
      if (action == 'media.current') {
        if (!command.permissions.contains(ConnectPermission.playbackInfo)) {
          _fail('forbidden');
        }
        if (p.length != 1 || p['playbackId'] is! String) _fail('invalid');
        if (player == null || id != p['playbackId']) _fail('stale');
        final sourceId = player.sourceId;
        final itemId = player.item.id;
        final ref = await describeMedia(
          bus.app,
          player.server,
          player.item,
          player.sourceId,
          scope,
        );
        if (!identical(bus.player, player) ||
            id != player.playbackId ||
            player.sourceId != sourceId ||
            player.item.id != itemId) {
          _fail('stale');
        }
        return {
          'reference': ref.data,
          'positionMs': player.position.inMilliseconds,
          ..._handoffReading(command, player),
        };
      }
      final nav = navigator();
      if (nav == null || !nav.mounted) _fail('unavailable');
      final queue = action == 'media.enqueue';
      final detail = action == 'media.detail';
      if (queue) {
        if (!command.permissions.containsAll({
          ConnectPermission.queueManagement,
          ConnectPermission.playbackInfo,
        })) {
          _fail('forbidden');
        }
        if (p.length != 3 || p['revision'] is! int || p['next'] is! bool) {
          _fail('invalid');
        }
        final revision =
            object(bus.state['queue'])['revision'] ??
            (player == null ? 0 : null);
        if (revision != p['revision']) {
          _fail('conflict');
        }
      } else if (detail) {
        if (p.length != 1) _fail('invalid');
        if (player != null || bus.localPlayback.value) _fail('busy');
      } else if (action == 'media.play') {
        if (p['restart'] is! bool ||
            p.keys.any(
              (k) => !{'restart', 'reference', 'positionMs'}.contains(k),
            ) ||
            p['restart'] == true && p.containsKey('positionMs')) {
          _fail('invalid');
        }
      } else {
        _fail('unsupported');
      }
      final position = p.containsKey('positionMs')
          ? _position(p['positionMs'])
          : null;
      final ref = ConnectMediaReference.parse(p['reference']);
      // Changing accounts clears the old pending queue. A failed append
      // must never cause that side effect, even while a local picker is open.
      void beforeSwitch() {
        if (!nav.mounted ||
            bus.blocked ||
            bus.player != null ||
            bus.localPlayback.value) {
          _fail('stale');
        }
        if (queue && bus.state['queue'] != null) _fail('conflict');
      }

      final media =
          await ConnectMediaResolver(
            bus.app,
            (title, choices) => _choose(nav, bus, scope, title, choices, ref),
            scope,
          ).resolve(
            ref,
            allowSwitch: player == null && (!queue || p['revision'] == 0),
            beforeSwitch: beforeSwitch,
          );
      scope.check();
      if (!nav.mounted ||
          bus.blocked ||
          bus.player?.playbackId != id ||
          !sameConnectAccount(media.server, bus.app.active)) {
        _fail('stale');
      }
      _Started? receipt;
      if (queue) {
        if (player == null) {
          await enqueuePending(
            bus,
            media,
            next: p['next'],
            revision: p['revision'],
          );
        } else {
          await player.enqueue(
            media.item,
            sourceId: media.sourceId,
            next: p['next'],
            revision: p['revision'],
          );
        }
      } else if (detail) {
        if (bus.player != null || bus.localPlayback.value) _fail('busy');
        unawaited(
          nav.push(
            MaterialPageRoute<void>(
              builder: (_) => DetailPage(
                server: media.server,
                initial: media.item,
                initialSourceId: media.sourceId,
                requireConnectSource: true,
              ),
            ),
          ),
        );
      } else {
        receipt = await _launch(
          nav,
          bus,
          media,
          scope,
          restart: p['restart'],
          position: position,
        );
      }
      scope.check();
      if (receipt != null && !_stillPlaying(bus, media, receipt)) {
        _fail('stale');
      }
      return {
        if (receipt != null &&
            command.permissions.contains(ConnectPermission.playbackInfo)) ...{
          'playbackId': receipt.id,
          if (position != null) ..._handoffReading(command, receipt.player),
        },
      };
    } catch (e) {
      _fail(scope.cancelled ? 'cancelled' : _code(e));
    } finally {
      scope.cancel();
      _busy = null;
    }
  }
}

void _checkClient(ConnectController client, String? id) {
  if (!client.connected || id == null || client.device?.id != id) {
    _fail('disconnected');
  }
  if (!client.permissions.contains(ConnectPermission.mediaLaunch)) {
    _fail('forbidden');
  }
}

Future<void> handoffToTv(BuildContext context) => _handoff(context, true);
Future<void> handoffFromTv(BuildContext context) => _handoff(context, false);

/// A slow TV may be waiting for a physical source choice. Keep the player
/// interactive and let the user withdraw just this unconfirmed request.
final class ConnectWait {
  ConnectWait(this.context, this.scope, {this.playback = false});

  final BuildContext context;
  final RequestScope scope;
  final bool playback;
  Timer? _delay;
  OverlayEntry? _entry;
  bool _closed = false;
  bool _cancelledByUser = false;
  bool get cancelledByUser => _cancelledByUser;

  Future<T> run<T>(Future<T> request) async {
    _delay = Timer(const Duration(milliseconds: 500), _show);
    try {
      final result = await Future.any<T>([
        request,
        scope.whenCancelled.then<T>((_) => _fail('cancelled')),
      ]);
      if (scope.cancelled) _fail('cancelled');
      return result;
    } finally {
      dispose();
    }
  }

  void _cancel() {
    if (_closed || scope.cancelled) return;
    _cancelledByUser = true;
    scope.cancel();
    dispose();
  }

  void _show() {
    if (_closed ||
        scope.cancelled ||
        !context.mounted ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    final entry = OverlayEntry(
      builder: (context) => SafeArea(
        minimum: const EdgeInsets.all(12),
        child: Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: EdgeInsets.only(
              top: MediaQuery.sizeOf(context).height < 260 ? 0 : 52,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Glass(
                effect: playback ? GlassEffect.playback : GlassEffect.soft,
                dark: playback,
                prominent: playback,
                padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 4, 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.tv, size: 21),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          playback
                              ? context.tr('正在等待电视接续播放…')
                              : context.tr('正在等待电视响应…'),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    TextButton(
                      key: const ValueKey('connect-wait-cancel'),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(64, 48),
                        visualDensity: VisualDensity.standard,
                      ),
                      onPressed: _cancel,
                      child: Text(context.tr('取消')),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    overlay.insert(entry);
    _entry = entry;
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    _delay?.cancel();
    _entry
      ?..remove()
      ..dispose();
    _entry = null;
  }
}

// Allow ordinary playback (including 3x), stalls and a small timestamp
// tolerance. A seek outside that window invalidates this handoff.
class _TransferProgress {
  _TransferProgress(this.last);
  Duration last;
  final clock = Stopwatch()..start();
  bool conflict = false;
  void sample(Duration next) {
    final delta = next - last;
    const jitter = connectHandoffTolerance;
    if (delta < -jitter || delta > clock.elapsed * 3 + jitter) conflict = true;
    last = next;
    clock.reset();
  }
}

// These errors reject a command before the player changes state. A missing
// reply (including timeout or disconnect) cannot establish who owns playback.
const _pauseRefusals = {
  'busy',
  'conflict',
  'stale',
  'noPlayback',
  'forbidden',
  'unsupported',
  'invalid',
  'rateLimited',
  'denied',
  'wrongAccount',
};

final _transfers = Expando<bool>();

void _checkHandoffClient(ConnectController client, String? device) {
  _checkClient(client, device);
  if (!client.permissions.containsAll({
    ConnectPermission.playbackInfo,
    ConnectPermission.playbackControl,
  })) {
    _fail('forbidden');
  }
}

Future<void> _handoff(BuildContext context, bool toTv) async {
  final bus = ConnectScope.read(context);
  if (bus == null || bus.television) return;
  final client = bus.client;
  if (_transfers[bus] == true) {
    toast(context, context.tr('正在接续播放，请稍候'));
    return;
  }
  if (!toTv &&
      (bus.localPlayback.value ||
          bus.player != null &&
              ModalRoute.of(context)?.settings.name == '/connect')) {
    toast(context, context.tr('请先退出本机播放器，再接续电视播放'));
    return;
  }
  final device = client.device?.id;
  final scope = RequestScope();
  final nav = Navigator.of(context, rootNavigator: true);
  final player = bus.player;
  final id = toTv
      ? player?.playbackId
      : object(client.state['playback'])['playbackId'];
  var launched = false;
  var sourceGone = false;
  ConnectWait? wait;
  VoidCallback? releaseSource;
  Timer? observe;
  _TransferProgress? tvProgress;
  Object? lastTvPosition = object(client.state['playback'])['positionMs'];
  void changed() {
    final position = object(client.state['playback'])['positionMs'];
    if (position is int && position != lastTvPosition) {
      tvProgress?.sample(Duration(milliseconds: position));
      lastTvPosition = position;
    }
    if (!client.connected ||
        device != client.device?.id ||
        !toTv && id != object(client.state['playback'])['playbackId']) {
      scope.cancel();
    }
  }

  _transfers[bus] = true;
  client.addListener(changed);
  try {
    _checkHandoffClient(client, device);
    if (id is! String) _fail('noPlayback');
    if (toTv) {
      if (player == null) _fail('noPlayback');
      final sourceId = player.sourceId;
      final itemId = player.item.id;
      final account = player.server;
      final sender = player is ConnectHandoffPlayer ? player : null;
      final initialSeek = sender?.seekRevision;
      bool retired() =>
          !context.mounted ||
          !identical(player, bus.player) ||
          id != player.playbackId;
      bool sameSource() =>
          !retired() &&
          player.sourceId == sourceId &&
          player.item.id == itemId &&
          sameConnectAccount(account, bus.app.active) &&
          sameConnectAccount(account, player.server);
      void sourceChanged() {
        if (launched || scope.cancelled || sameSource()) return;
        sourceGone = true;
        scope.cancel();
      }

      bus.app.addListener(sourceChanged);
      bus.localPlayback.addListener(sourceChanged);
      releaseSource = () {
        bus.app.removeListener(sourceChanged);
        bus.localPlayback.removeListener(sourceChanged);
      };
      _TransferProgress? progress;
      void sample() {
        sourceChanged();
        final current = progress;
        if (current == null) return;
        if (!sameSource() || sender?.seekRevision != initialSeek) {
          current.conflict = true;
        } else {
          current.sample(player.position);
        }
      }

      observe = Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => sample(),
      );
      final pending = wait = ConnectWait(context, scope, playback: true);
      final (ref, start, result) = await pending.run(() async {
        final reference = await describeMedia(
          bus.app,
          account,
          player.item,
          sourceId,
          scope,
        );
        scope.check();
        _checkHandoffClient(client, device);
        if (!sameSource()) _fail('stale');
        if (sender?.seekRevision != initialSeek) _fail('conflict');
        final start = player.position;
        progress = _TransferProgress(start);
        final response = await client.sendScoped('media.play', {
          'reference': reference.data,
          'restart': false,
          'positionMs': start.inMilliseconds,
        }, scope);
        return (reference, start, response);
      }());
      launched = true;
      if (retired()) return;
      scope.check();
      _checkHandoffClient(client, device);
      final targetId = result['playbackId'];
      if (targetId is! String || targetId.isEmpty) _fail('stale');
      var receiver = _reading(result);
      final visibleId = object(client.state['playback'])['playbackId'];
      if (visibleId != targetId) {
        // A result can beat its state event. The host verifies the instance
        // on both sides of this read, even for manually mapped file sources.
        final confirmed = await client.send('media.current', {
          'playbackId': targetId,
        });
        scope.check();
        _checkHandoffClient(client, device);
        _position(confirmed['positionMs']);
        final current = _reading(confirmed);
        if (receiver != null && current?.revision != receiver.revision) {
          _fail('conflict');
        }
        receiver = current ?? receiver;
        final received = ConnectMediaReference.parse(confirmed['reference']);
        // A physical file mapping may change local paths and account roots.
        // Library references must still denote the same server item and cut.
        if (received.kind != ref.kind ||
            (!ref.file &&
                const [
                  'origin',
                  'account',
                  'item',
                  'version',
                  'series',
                  'season',
                  'episode',
                ].any(
                  (key) =>
                      ref.data.containsKey(key) &&
                      ref.data[key] != received.data[key],
                ))) {
          _fail('stale');
        }
        final latestId = object(client.state['playback'])['playbackId'];
        if (latestId != null && latestId != visibleId && latestId != targetId) {
          _fail('stale');
        }
      }
      if (retired()) return;
      sample();
      if (receiver != null && (receiver.revision != 0 || !receiver.playing)) {
        // The viewer already took control of the newly opened TV player.
        _fail('conflict');
      }
      var mayRetire = true;
      try {
        if (progress!.conflict) _fail('conflict');
        if (sender != null &&
            receiver != null &&
            (receiver.position - progress!.last).abs() >
                connectHandoffTolerance) {
          if (!sender.handoffSeekable || !receiver.seekable) _fail('conflict');
          final expected = receiver.revision;
          // Until the guarded acknowledgement arrives a changed TV may
          // belong to another controller. Do not compensate by pausing it.
          mayRetire = false;
          final reply = await client.sendScoped('playback.seek', {
            'playbackId': targetId,
            'positionMs': progress!.last.inMilliseconds,
            'expectedPositionMs': receiver.position.inMilliseconds,
            'expectedSeekRevision': expected,
          }, scope);
          if (retired()) return;
          scope.check();
          _checkHandoffClient(client, device);
          final aligned = _reading(reply);
          final current = object(client.state['playback'])['playbackId'];
          if (reply['playbackId'] != targetId ||
              aligned == null ||
              aligned.revision != expected + 1 ||
              !aligned.playing ||
              !aligned.seekable ||
              current != null && current != visibleId && current != targetId) {
            _fail('stale');
          }
          receiver = aligned;
          mayRetire = true;
          sample();
          if (progress!.conflict ||
              (aligned.position - progress!.last).abs() >
                  connectHandoffTolerance) {
            _fail('conflict');
          }
        }
        observe.cancel();
        await player.pauseForHandoff(id);
      } on ConnectFailure catch (error) {
        // Closing the originating route after confirmation does not revoke
        // an independently playing television or pause a new local instance.
        if (retired()) return;
        if (!mayRetire ||
            !_pauseRefusals.contains(error.code) ||
            scope.cancelled ||
            !client.connected ||
            client.device?.id != device ||
            !connectAllows(client.permissions, 'playback.handoff')) {
          rethrow;
        }
        // The TV checks both the acknowledged session and any newer seek.
        await client.send('playback.handoff', {
          'playbackId': targetId,
          'expectedPositionMs': (receiver?.position ?? start).inMilliseconds,
          if (receiver != null) 'expectedSeekRevision': receiver.revision,
        });
        launched = false;
        rethrow;
      }
      await _applyTvTracks(client, device, result, ref);
    } else {
      final result = await client.send('media.current', {'playbackId': id});
      final ref = ConnectMediaReference.parse(result['reference']);
      if (!context.mounted || !nav.mounted) _fail('cancelled');
      final media =
          await ConnectMediaResolver(
            bus.app,
            (title, choices) => _choose(nav, bus, scope, title, choices, ref),
            scope,
          ).resolve(
            ref,
            allowSwitch: player == null,
            beforeSwitch: () {
              _checkHandoffClient(client, device);
              if (!context.mounted ||
                  !nav.mounted ||
                  bus.player != null ||
                  bus.localPlayback.value ||
                  ModalRoute.isCurrentOf(context) == false) {
                _fail('stale');
              }
            },
          );
      scope.check();
      _checkHandoffClient(client, device);
      if (!context.mounted ||
          !nav.mounted ||
          bus.player != player ||
          ModalRoute.isCurrentOf(context) == false) {
        _fail('stale');
      }
      final latest = await client.send('media.current', {'playbackId': id});
      final source = _reading(latest);
      if (_reading(result)?.revision != source?.revision) _fail('conflict');
      if (!mapEquals(
        ref.data,
        ConnectMediaReference.parse(latest['reference']).data,
      )) {
        _fail('stale');
      }
      if (!context.mounted ||
          !nav.mounted ||
          bus.player != player ||
          ModalRoute.isCurrentOf(context) == false) {
        _fail('stale');
      }
      _checkHandoffClient(client, device);
      final progress = tvProgress = _TransferProgress(
        _position(latest['positionMs']),
      );
      final receipt = await _launch(
        nav,
        bus,
        media,
        scope,
        restart: false,
        position: progress.last,
      );
      launched = true;
      final target = receipt.player;
      final targetId = receipt.id;
      final receiver = target is ConnectHandoffPlayer ? target : null;
      var targetRevision = 0;
      bool sameTarget() =>
          _stillPlaying(bus, media, receipt) &&
          (receiver == null ||
              receiver.playing && receiver.seekRevision == targetRevision);
      if (!sameTarget()) _fail('stale');
      var targetProgress = _TransferProgress(target.position);
      // A slow final read must not turn a recent seek into apparent normal
      // playback just because the request spent a long time in flight.
      observe = Timer.periodic(const Duration(milliseconds: 500), (_) {
        if (sameTarget()) {
          targetProgress.sample(target.position);
        } else {
          targetProgress.conflict = true;
        }
      });
      var pauseRequested = false;
      var canAlignSource = source?.seekable == true;
      Future<Duration> confirmSource() async {
        scope.check();
        _checkHandoffClient(client, device);
        final check = await client.send('media.current', {'playbackId': id});
        scope.check();
        _checkHandoffClient(client, device);
        final checkedPosition = _position(check['positionMs']);
        final reading = _reading(check);
        canAlignSource = canAlignSource && reading?.seekable == true;
        progress.sample(checkedPosition);
        if (progress.conflict ||
            reading?.revision != source?.revision ||
            !mapEquals(
              ref.data,
              ConnectMediaReference.parse(check['reference']).data,
            )) {
          _fail('conflict');
        }
        if (!sameTarget()) _fail('stale');
        return checkedPosition;
      }

      try {
        var checkedPosition = await confirmSource();
        if (receiver != null &&
            source != null &&
            (target.position - checkedPosition).abs() >
                connectHandoffTolerance) {
          if (!canAlignSource || !receiver.handoffSeekable) _fail('conflict');
          observe.cancel();
          await receiver.alignForHandoff(
            expectedPlaybackId: targetId,
            expectedSeekRevision: targetRevision,
            expectedPosition: target.position,
            target: checkedPosition,
            scope: scope,
          );
          targetRevision++;
          if (!sameTarget()) _fail('stale');
          targetProgress = _TransferProgress(target.position);
          checkedPosition = await confirmSource();
          if (!canAlignSource ||
              !receiver.handoffSeekable ||
              (target.position - checkedPosition).abs() >
                  connectHandoffTolerance) {
            _fail('conflict');
          }
        }
        pauseRequested = true;
        await client.send('playback.handoff', {
          'playbackId': id,
          'expectedPositionMs': checkedPosition.inMilliseconds,
          if (source != null) 'expectedSeekRevision': source.revision,
        });
      } catch (error) {
        // A failed read cannot have paused the TV. Once the pause is sent,
        // only a definite rejection lets us retire the receiving session.
        if (pauseRequested &&
            (error is! ConnectFailure ||
                !_pauseRefusals.contains(error.code))) {
          rethrow;
        }
        if (!sameTarget()) rethrow;
        targetProgress.sample(target.position);
        if (targetProgress.conflict) rethrow;
        await target.pauseForHandoff(targetId);
        launched = false;
        rethrow;
      }
    }
  } catch (e) {
    if (sourceGone || wait?.cancelledByUser == true) return;
    if (context.mounted) {
      if (launched) {
        toast(context, context.tr('目标设备已起播，请检查原设备是否已暂停'));
      } else if (e is ConnectFailure && e.code == 'conflict') {
        toast(context, context.tr('原设备已切换内容或进度，接续已取消'));
      } else {
        await _showFailure(context, client, device, e, fromTv: !toTv);
      }
    }
  } finally {
    wait?.dispose();
    releaseSource?.call();
    observe?.cancel();
    _transfers[bus] = null;
    client.removeListener(changed);
    scope.cancel();
  }
}
