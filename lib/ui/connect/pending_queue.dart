import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/api.dart';
import '../../core/connect/connect.dart';
import '../../core/connect/media_resolver.dart';
import '../../core/models.dart';
import '../../player/connect_state.dart';
import '../../player/player_page.dart';
import '../../player/queue.dart';
import '../trakt_resume.dart';

final _owners = Expando<ConnectPendingQueue>();

Future<void> enqueuePending(
  ConnectBus bus,
  ResolvedMedia media, {
  required bool next,
  required int revision,
}) async {
  final owner = _owners[bus];
  if (owner == null) throw const ConnectFailure('unavailable');
  owner._enqueue(media, next, revision);
}

PlaybackQueue? takeConnectQueue(
  ConnectBus? bus,
  MediaApi api,
  MediaItem initial,
  String? sourceId,
) => bus == null ? null : _owners[bus]?._take(api, initial, sourceId);

final _transfers = Expando<void Function(bool)>();

/// During the first open the pending list is still the rollback point.
/// Acknowledged edits to the player queue would disappear on a failed open.
bool connectQueueAwaitingStart(PlaybackQueue queue) =>
    _transfers[queue] != null;

/// Only the first outcome of this exact player queue can settle the handoff.
void finishConnectQueue(PlaybackQueue? queue, {required bool started}) {
  if (queue == null) return;
  final finish = _transfers[queue];
  _transfers[queue] = null;
  finish?.call(started);
}

/// The player disposes its queue on failed startup. Rebuild with a fresh
/// revision, translating only the IDs that had already reached controllers.
final class _RestoredQueue extends PlaybackQueue {
  _RestoredQueue(
    MediaApi api,
    MediaItem anchor,
    List<MediaItem> entries,
    List<String> ids,
    List<String?> sources,
  ) : super(api, anchor, [anchor, ...entries]) {
    for (final (i, item) in entries.indexed) {
      final local = super.entryId(item);
      _published[local] = ids[i];
      _local[ids[i]] = local;
      rememberSource(item, sources[i]);
    }
    managed = true;
  }

  final _published = <String, String>{};
  final _local = <String, String>{};

  @override
  String entryId(MediaItem item) {
    final local = super.entryId(item);
    return _published[local] ?? local;
  }

  @override
  MediaItem resolve(Object? id) {
    if (_published.containsKey(id)) throw const ConnectFailure('stale');
    return super.resolve(_local[id] ?? id);
  }
}

/// Before playback, keep a private anchor in the current slot. PlaybackQueue
/// can then perform its normal insert-next, clear, move and shuffle operations.
/// The anchor has no wire ID and never reaches the player.
final class ConnectPendingQueue {
  ConnectPendingQueue(this.bus, this.navigator) {
    _owners[bus]?.dispose();
    _owners[bus] = this;
    _unbind = bus.bind('queue', _handle);
    bus.app.addListener(_accountChanged);
    bus.localPlayback.addListener(_playbackChanged);
  }

  final ConnectBus bus;
  final NavigatorState? Function() navigator;
  late final VoidCallback _unbind;
  final _images = ConnectQueueImages();
  PlaybackQueue? _queue, _transferred;
  RequestScope? _launch;
  Server? _launchServer;
  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _owners[bus] = null;
    _unbind();
    bus.app.removeListener(_accountChanged);
    bus.localPlayback.removeListener(_playbackChanged);
    _launch?.cancel();
    _forgetTransfer();
    _clear();
  }

  void _clear() {
    _images.clear();
    final queue = _queue;
    _queue = null;
    if (queue == null) return;
    queue.dispose();
    if (bus.player == null) bus.publish('queue', null);
  }

  void _forgetTransfer() {
    final queue = _transferred;
    if (queue == null) return;
    _transfers[queue] = null;
    _transferred = null;
    if (bus.player == null) bus.publish('queue', null);
  }

  void _accountChanged() {
    final active = bus.app.active;
    bool changed(Server? previous) =>
        previous != null && !sameConnectAccount(previous, active);
    if (changed(_launchServer)) {
      _launchServer = null;
      _launch?.cancel();
    }
    if (changed(_transferred?.api.server)) _forgetTransfer();
    if (changed(_queue?.api.server)) _clear();
  }

  void _playbackChanged() {
    if (!bus.localPlayback.value && bus.player == null && _queue != null) {
      _publish();
    }
  }

  void _check() {
    if (_disposed || !bus.television) throw const ConnectFailure('unavailable');
    _accountChanged();
    if (bus.blocked ||
        bus.player != null ||
        bus.localPlayback.value ||
        _transferred != null ||
        _launch != null) {
      throw const ConnectFailure('busy');
    }
  }

  void _enqueue(ResolvedMedia media, bool next, int revision) {
    _check();
    if (!sameConnectAccount(media.server, bus.app.active)) {
      throw const ConnectFailure('wrongAccount');
    }
    if (media.item.id.isEmpty) throw const ConnectFailure('invalid');
    if (revision != (_queue?.revision ?? 0)) {
      throw const ConnectFailure('conflict');
    }
    final queue = _queue ??= PlaybackQueue(
      bus.app.api(media.server),
      MediaItem({}),
      const [],
    );
    if (queue.items.length > PlaybackQueue.pageSize) {
      throw const ConnectFailure('queueFull');
    }
    queue.insert(
      media.item,
      sourceId: media.sourceId,
      next: next,
      expected: queue.revision,
    );
    _publish();
  }

  Json _page(PlaybackQueue queue, Object? offset) {
    if (offset is! int || offset < 0) throw const ConnectFailure('invalid');
    return {
      ...connectQueuePage(queue, offset + 1),
      'offset': offset,
      'total': queue.items.length - 1,
    };
  }

  void _publish() {
    final queue = _queue!;
    if (queue.items.length == 1) {
      _clear();
      return;
    }
    bus.publish('queue', {
      ..._page(queue, 0),
      'match': true,
      'mode': queue.mode,
      'modes': PlaybackQueue.modes,
    });
  }

  PlaybackQueue? _take(MediaApi api, MediaItem initial, String? sourceId) {
    _accountChanged();
    final queue = _queue;
    if (queue == null ||
        !sameConnectAccount(queue.api.server, api.server) ||
        bus.player != null ||
        _launch?.cancelled == true) {
      return null;
    }
    _queue = null;
    _images.clear();
    // Save only the original pending items, before a direct media launch
    // can prepend its own selection or replace a remembered source.
    final snapshot = queue.items.skip(1).toList();
    final mode = queue.mode;
    final sources = snapshot.map(queue.sourceFor).toList();
    final ids = snapshot.map(queue.entryId).toList();
    _transferred = queue;
    _transfers[queue] = (started) {
      _transferred = null;
      if (started ||
          _disposed ||
          !sameConnectAccount(queue.api.server, bus.app.active)) {
        return;
      }
      _queue = _RestoredQueue(queue.api, MediaItem({}), snapshot, ids, sources)
        ..mode = mode;
      if (bus.player == null) _publish();
    };
    final entries = snapshot.toList();
    if (!entries.any((item) => item.id == initial.id)) {
      entries.insert(0, initial);
    }
    queue
      ..items = List.unmodifiable(entries)
      ..initial = initial
      ..managed = true
      ..select(initial, sourceId: sourceId == '' ? null : sourceId);
    return queue;
  }

  Future<Json> _handle(ConnectCommand command) async {
    command.check();
    _check();
    final action = command.action;
    if (!connectAllows(command.permissions, action)) {
      throw const ConnectFailure('forbidden');
    }
    final p = command.payload;
    final queue = _queue;
    if (queue == null) throw const ConnectFailure('stale');
    queue.checkRevision(p['revision']);
    switch (action) {
      case 'queue.match':
        final result = await connectQueueMatch(bus, queue, command);
        _check();
        if (!identical(queue, _queue)) throw const ConnectFailure('stale');
        return result;
      case 'queue.page':
        return _page(queue, p['offset']);
      case 'queue.thumbnail':
        final result = await _images.read(
          queue,
          queue.resolve(p['id']),
          command.scope,
        );
        command.check();
        _check();
        if (!identical(queue, _queue)) throw const ConnectFailure('stale');
        queue.checkRevision(p['revision']);
        return result;
      case 'queue.play':
        await _play(queue, queue.resolve(p['id']), command.scope);
      default:
        queue.edit(action, p);
        _publish();
    }
    return {'revision': object(bus.state['queue'])['revision'] ?? 0};
  }

  Future<void> _play(
    PlaybackQueue queue,
    MediaItem item,
    RequestScope parent,
  ) async {
    final nav = navigator();
    if (nav == null || !nav.mounted) throw const ConnectFailure('unavailable');
    final server = _launchServer = queue.api.server;
    final work = _launch = RequestScope.linked([parent]);
    final started = Completer<bool>();
    var confirmed = false;
    void complete(bool ok) {
      if (started.isCompleted) return;
      confirmed = ok;
      started.complete(ok);
    }

    final source = queue.sourceFor(item);
    MaterialPageRoute<void>? route;
    try {
      TraktStart? selected;
      if (bus.app.trakt.appliesTo(server)) {
        final release = bus.blockRemote();
        try {
          selected = await resolveTraktStart(
            nav.overlay!.context,
            bus.app,
            server,
            item,
            work,
            sourceId: source,
          );
        } finally {
          release();
        }
        if (work.cancelled || selected == null) {
          throw const ConnectFailure('cancelled');
        }
        if (!nav.mounted ||
            bus.blocked ||
            bus.player != null ||
            bus.localPlayback.value ||
            !identical(_queue, queue) ||
            !sameConnectAccount(server, bus.app.active)) {
          throw const ConnectFailure('stale');
        }
      }
      final plan = selected?.plan;
      final restart = selected?.restart ?? false;
      route = MaterialPageRoute<void>(
        builder: (_) {
          if (!sameConnectAccount(server, bus.app.active) ||
              (!confirmed && work.cancelled)) {
            complete(false);
            return const SizedBox.shrink();
          }
          return PlayerPage(
            server: server,
            item: item,
            sourceId: source,
            restart: restart,
            traktPlan: plan != null && bus.app.trakt.isCurrent(plan)
                ? plan
                : null,
            onConnectStarted: complete,
          );
        },
      );
      // Reserve the gap between push and the player's own handler registration.
      final release = bus.blockRemote();
      try {
        unawaited(nav.push(route).then((_) => complete(false)));
        WidgetsBinding.instance.addPostFrameCallback((_) => release());
        await Future.any([
          started.future,
          work.whenCancelled.then((_) => false),
        ]).timeout(const Duration(seconds: 45), onTimeout: () => false);
        // First motion is reported in a microtask. A disconnect must not tear
        // down a player that has already started.
        if (!confirmed) await Future<void>.delayed(Duration.zero);
        if (!confirmed) {
          throw ConnectFailure(work.cancelled ? 'cancelled' : 'unavailable');
        }
      } finally {
        release();
      }
    } finally {
      if (!confirmed) {
        complete(false);
        if (nav.mounted && route != null && route.isActive) {
          nav.removeRoute(route);
        }
      }
      if (route != null) finishConnectQueue(queue, started: confirmed);
      _launch = null;
      _launchServer = null;
      work.cancel();
    }
  }
}
