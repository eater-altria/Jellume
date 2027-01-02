part of 'file_media_service.dart';

extension _ScrapeRunner on FileMediaService {
  ScrapeTask? get _next {
    if (_disposed || !_foreground || !hasToken) return null;
    return tasks.reversed.where((t) {
      final s = server(t.serverId);
      return s != null &&
          !s.needsHttpConsent &&
          (t.status == ScrapeStatus.queued ||
              t.status == ScrapeStatus.interrupted);
    }).firstOrNull;
  }

  void _schedule() {
    if (_runner != null || _next == null) return;
    _runner = Future<void>.microtask(_run).whenComplete(() {
      _runner = null;
      _schedule();
    });
  }

  Future<void> _stop(String id, ScrapeStatus state, {String? error}) {
    if (_running == id) _work?.cancel();
    return _serial(() async {
      final t = task(id);
      if (t == null || t.terminal || t.status == state) return;
      if (state == ScrapeStatus.interrupted &&
          t.status != ScrapeStatus.scanning &&
          t.status != ScrapeStatus.scraping) {
        return;
      }
      if (_running == id) _work?.cancel();
      _jobs[id] = await _store.transition(id, state, error: error);
      await _notifications.clear(id);
      _libraryChanged(t.serverId);
      _notify();
      if (state.terminal) await _prune(t.serverId);
    });
  }

  void _publish(ScrapeTask t, RequestScope scope) {
    scope.check();
    if (_running != t.id || _disposed || !_jobs.containsKey(t.id)) {
      throw const Cancelled();
    }
    final before = _jobs[t.id];
    _jobs[t.id] = t;
    if (before?.status != t.status) _libraryChanged(t.serverId);
    _notify(throttle: before?.status == t.status);
    unawaited(_notifications.progress(t, _strings()).catchError((Object _) {}));
  }

  Future<void> _run() async {
    final scope = RequestScope.linked([_lifetime]);
    try {
      final job = await _serial(() async {
        final queued = _next;
        if (queued == null) return null;
        _running = queued.id;
        _work = scope;
        final start = await _store.start(queued.id);
        _jobs[start.id] = start;
        _notify();
        return start;
      });
      if (job == null) return;
      scope.check();
      final source = server(job.serverId);
      if (source == null) throw const Cancelled();
      _backgroundAllowed = await _notifications.begin(job, _strings());
      if (!_foreground && !_backgroundAllowed) throw const Cancelled();
      scope.check();
      final engine = ScrapeEngine(
        store: _store,
        provider: provider(source),
        metadata: _tmdb,
        playing: () => playing,
        publish: (t) => _publish(t, scope),
        prefetch: (match, scope) =>
            _prefetch(source, job.options, match, scope),
      );
      await engine.execute(job, scope);
      scope.check();
      await _finish(job.id, scope);
    } on MetadataFailure catch (error) {
      final id = _running;
      if (id != null && !_disposed && !scope.cancelled) {
        try {
          await _stop(id, ScrapeStatus.paused, error: error.message);
        } catch (_) {
          await _storageError(id);
        }
      }
    } on Cancelled {
      final id = _running;
      if (id != null && !_disposed) {
        try {
          await _stop(id, ScrapeStatus.interrupted);
        } catch (_) {
          await _storageError(id);
        }
      }
    } catch (error) {
      final id = _running;
      if (id != null && !_disposed && !scope.cancelled) {
        try {
          await _finish(id, scope, error: scrapeError(error));
        } catch (_) {
          if (!scope.cancelled) await _storageError(id);
        }
      }
    } finally {
      scope.cancel();
      _running = null;
      _work = null;
      _backgroundAllowed = false;
    }
  }

  Future<void> _finish(String id, RequestScope scope, {String? error}) =>
      _serial(() async {
        scope.check();
        final updated = error == null
            ? await _store.complete(id, scope)
            : await _store.transition(
                id,
                ScrapeStatus.failed,
                error: error,
                scope: scope,
              );
        if (_disposed || !_jobs.containsKey(id)) return;
        _jobs[id] = updated;
        _libraryChanged(updated.serverId);
        completed.value = updated;
        _notify();
        await _notifications.finish(updated, _strings());
        await _prune(updated.serverId);
      });

  Future<void> _prune(String serverId) async {
    try {
      final discarded = await _store.prune(serverId);
      if (_disposed || discarded.isEmpty) return;
      for (final old in discarded) {
        _jobs.remove(old);
        _uncommitted.remove(old);
      }
      _notify();
      for (final old in discarded) {
        await _notifications.clear(old);
      }
    } catch (_) {
      // Retry on the next terminal state or launch. A cleanup failure does
      // not change the result of a successful scan.
    }
  }

  Future<void> _storageError(String id) async {
    // A full or temporarily unavailable volume must not cause a retry loop.
    // The committed checkpoint is still eligible for recovery on next launch.
    final t = task(id);
    if (t == null || _disposed) return;
    _uncommitted.add(id);
    _jobs[id] = ScrapeTask(
      id: id,
      serverId: t.serverId,
      root: t.root,
      options: t.options,
      created: t.created,
      started: t.started,
      status: ScrapeStatus.failed,
      finished: DateTime.now().toUtc(),
      scanned: t.scanned,
      total: t.total,
      enumerated: t.enumerated,
      success: t.success,
      skipped: t.skipped,
      pending: t.pending,
      failed: t.failed,
      directoryErrors: t.directoryErrors,
      error: const FileFailure(FileError.storage).message,
    );
    _notify();
    await _notifications.clear(id);
  }

  Future<void> _prefetch(
    Server s,
    ScrapeOptions options,
    MediaMatch match,
    RequestScope scope,
  ) async {
    final urls = <String>{};
    for (final data in [match.work, ?match.season, ...match.episodes]) {
      if (options.posters) {
        urls.add(string(object(data['ImageTags'])['Primary']));
      }
      final images = data['BackdropImageTags'];
      if (options.backdrops && images is List) {
        urls.addAll(images.whereType<String>().take(1));
      }
    }
    for (final url in urls) {
      scope.check();
      if (playing) return;
      final uri = Uri.tryParse(url);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host != 'image.tmdb.org' ||
          uri.port != 443 ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment ||
          !uri.path.startsWith('/t/p/')) {
        continue;
      }
      final key = await _artwork.keyFor(url, _artworkAccount(s));
      try {
        await _artwork.load(url, key, scope: scope);
      } catch (_) {
        // Artwork is optional. Normal lazy loading can recover a cache miss.
        scope.check();
      }
    }
  }
}
