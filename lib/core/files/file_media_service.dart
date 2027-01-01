import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../l10n/strings.dart';
import '../artwork_cache.dart';
import '../http_transport.dart';
import '../models.dart';
import 'file_catalog.dart';
import 'file_database.dart';
import 'file_source.dart';
import 'metadata_models.dart';
import 'scrape_engine.dart';
import 'scrape_models.dart';
import 'scrape_notifications.dart';
import 'scrape_store.dart';
import 'smb_provider.dart';
import 'tmdb_client.dart';
import 'webdav_provider.dart';

part 'scrape_runner.dart';

FileSystemProvider _defaultProvider(FileConnection connection) =>
    switch (connection.protocol) {
      FileProtocol.webdav => WebDavProvider(connection),
      FileProtocol.smb => SmbProvider(connection),
    };

TmdbClient _defaultMetadata(String token) => TmdbClient(token: token);

/// App-owned: selecting another account never tears down a job. Connections
/// are retired on identity change, removal or disposal, not on route pops.
class FileMediaService extends ChangeNotifier {
  FileMediaService({
    required this._secure,
    required this._servers,
    required this._strings,
    required this._artworkAccount,
    this._mayRemoveOrphans,
    FileDatabase? database,
    ArtworkCache? artwork,
    ScrapeNotifications? notifications,
    String bundledToken = const String.fromEnvironment(
      'TMDB_READ_ACCESS_TOKEN',
    ),
    this._providerFactory = _defaultProvider,
    this._metadataFactory = _defaultMetadata,
  }) : _bundledToken = bundledToken.trim(),
       _database = database ?? FileDatabase(),
       _artwork = artwork ?? ArtworkCache.instance {
    _notifications =
        notifications ??
        ScrapeNotifications(
          onOpen: (id) {
            if (_disposed) return;
            _requested = id;
            _deliverOpen();
          },
          onExpired: () {
            _backgroundAllowed = false;
            if (!_foreground) _interrupt();
          },
        );
  }

  static const _tokenKey = 'media.tmdb.read.v1';
  final FlutterSecureStorage _secure;
  final bool Function()? _mayRemoveOrphans;
  final List<Server> Function() _servers;
  final AppStrings Function() _strings;
  final String Function(Server) _artworkAccount;
  final FileSystemProvider Function(FileConnection) _providerFactory;
  final TmdbClient Function(String) _metadataFactory;
  // A distribution credential is replaceable at build time. Never copy it
  // to the user's keychain, a library, a backup or an editable text field.
  final String _bundledToken;
  bool _personal = false;
  bool get hasBundledToken => _bundledToken.isNotEmpty;
  bool get hasPersonalToken => _personal;
  final FileDatabase _database;
  final ArtworkCache _artwork;
  late final FileCatalog catalog = FileCatalog(_database.open);
  late final ScrapeStore _store = ScrapeStore(_database, catalog);
  late final ScrapeNotifications _notifications;
  TmdbClient? _metadata;
  bool get hasToken => _metadata != null;
  TmdbClient get _tmdb =>
      _metadata ?? (throw const MetadataFailure(MatchIssue.credentials));

  final _providers = <String, ({Server login, FileSystemProvider client})>{};
  final _jobs = <String, ScrapeTask>{};
  final _uncommitted = <String>{};
  final _lifetime = RequestScope();
  final openTask = ValueNotifier<String?>(null);
  final completed = ValueNotifier<ScrapeTask?>(null);
  String? _requested;
  bool _disposed = false, _foreground = true, _backgroundAllowed = false;
  int _players = 0;
  bool get playing => _players > 0;
  final _libraryVersions = <String, int>{};
  int libraryVersion(String serverId) => _libraryVersions[serverId] ?? 0;
  void _libraryChanged(String serverId) =>
      _libraryVersions[serverId] = libraryVersion(serverId) + 1;
  Future<void>? _initializing, _runner;
  Future<void> _commands = Future.value();
  String? _running;
  RequestScope? _work;
  final _refresh = Stopwatch()..start();
  Timer? _pendingRefresh;

  List<ScrapeTask> get tasks => List.unmodifiable(
    _jobs.values.toList()..sort((a, b) => b.created.compareTo(a.created)),
  );
  ScrapeTask? task(String id) => _jobs[id];
  Server? server(String serverId) =>
      _servers().where((s) => s.isFileSource && s.id == serverId).firstOrNull;

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _commands.then((_) {
      _lifetime.check();
      return action();
    });
    _commands = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  void _notify({bool throttle = false}) {
    if (_disposed) return;
    if (throttle && _refresh.elapsedMilliseconds < 160) {
      _pendingRefresh ??= Timer(const Duration(milliseconds: 160), _notify);
      return;
    }
    _pendingRefresh?.cancel();
    _pendingRefresh = null;
    _refresh.reset();
    notifyListeners();
  }

  void _deliverOpen() {
    if (!_disposed && _requested != null && _jobs.containsKey(_requested)) {
      openTask.value = _requested;
      _requested = null;
    }
  }

  /// Accounts without a file server do not open a database on every launch.
  void attach() {
    if (_disposed) return;
    if (!_servers().any((s) => s.isFileSource)) {
      if (_mayRemoveOrphans?.call() == true) {
        unawaited(_cleanOrphans().catchError((Object _) {}));
      }
      return;
    }
    unawaited(
      ready().catchError((Object _) {
        _notify();
      }),
    );
  }

  Future<void> _cleanOrphans() async {
    if (!await _database.exists()) return;
    await _serial(() async {
      if (_mayRemoveOrphans?.call() == true &&
          !_servers().any((s) => s.isFileSource)) {
        final orphaned = await _store.tasks();
        await _store.restore({});
        await _artwork.retainFileSources({}).catchError((Object _) {});
        for (final t in orphaned) {
          await _notifications.clear(t.id);
        }
      }
    });
  }

  Future<void> ready() {
    _lifetime.check();
    return _initializing ??= _restore().onError((
      Object error,
      StackTrace stack,
    ) {
      _initializing = null;
      if (error is Cancelled) throw error;
      throw const FileFailure(FileError.storage);
    });
  }

  Future<void> _restore() async {
    await _notifications.initialize();
    _lifetime.check();
    final secret = await _secure.read(key: _tokenKey);
    _lifetime.check();
    final owners = _servers()
        .where((s) => s.isFileSource)
        .map((s) => s.id)
        .toSet();
    if (owners.isNotEmpty) {
      await _store.restore(owners);
      for (final owner in owners) {
        _lifetime.check();
        await _prune(owner);
      }
      if (_mayRemoveOrphans?.call() == true) {
        await _artwork.retainFileSources(owners).catchError((Object _) {});
      }
      final saved = await _store.tasks();
      _lifetime.check();
      _jobs.addEntries(
        saved
            .where((t) => server(t.serverId) != null)
            .map((t) => MapEntry(t.id, t)),
      );
    }
    final personal = secret?.trim() ?? '';
    _personal = personal.isNotEmpty;
    final effective = _personal ? personal : _bundledToken;
    if (effective.isNotEmpty) _metadata = _metadataFactory(effective);
    _deliverOpen();
    _notify();
    _schedule();
  }

  void _check(Server s) {
    _lifetime.check();
    if (!s.isFileSource || s.needsHttpConsent || !s.sameLogin(server(s.id))) {
      throw const Cancelled();
    }
  }

  FileSystemProvider createProvider(FileConnection connection) =>
      _providerFactory(connection);

  FileSystemProvider provider(Server s) {
    _check(s);
    final cached = _providers[s.id];
    if (cached != null) {
      if (cached.login.sameLogin(s)) return cached.client;
      // Account persistence may still be retiring an earlier entry. Never
      // give a new login access through a pool authenticated by its predecessor.
      _providers.remove(s.id);
      unawaited(cached.client.retire().catchError((Object _) {}));
    }
    final client = createProvider(s.fileSource!);
    _providers[s.id] = (login: s, client: client);
    return client;
  }

  Future<void> reconcile(List<Server> previous) async {
    var storageFailed = false;
    for (final old in previous.where((s) => s.isFileSource)) {
      final current = server(old.id);
      if (old.sameLogin(current)) continue;
      final active = _jobs[_running];
      if (active?.serverId == old.id) _work?.cancel();
      final retired = _providers[old.id];
      if (retired != null && retired.login.sameLogin(old)) {
        _providers.remove(old.id);
        await retired.client.retire().catchError((Object _) {});
      }
      if (current == null) {
        final jobs = _jobs.values.where((t) => t.serverId == old.id).toList();
        for (final job in jobs) {
          _jobs.remove(job.id);
          _uncommitted.remove(job.id);
          if (_requested == job.id) _requested = null;
          if (openTask.value == job.id) openTask.value = null;
          await _notifications.clear(job.id);
        }
        if (completed.value?.serverId == old.id) completed.value = null;
        await _artwork.invalidateFileSource(old.id).catchError((Object _) {});
        try {
          await _serial(() => _store.delete(old.id));
        } catch (_) {
          // Retire the other accounts even when this database is full.
          storageFailed = true;
        }
        _libraryVersions.remove(old.id);
      } else if (active != null && active.serverId == old.id) {
        try {
          await _stop(active.id, ScrapeStatus.interrupted);
        } catch (_) {
          await _storageError(active.id);
        }
      }
    }
    _notify();
    _schedule();
    if (storageFailed) throw const FileFailure(FileError.storage);
  }

  Future<void> saveToken(String token, RequestScope scope) async {
    await ready();
    scope.check();
    final value = token.trim();
    if (value.length > 8192 || RegExp(r'[\x00-\x20\x7f]').hasMatch(value)) {
      throw const MetadataFailure(MatchIssue.credentials);
    }
    TmdbClient? replacement;
    final attempt = RequestScope.linked([scope, _lifetime]);
    try {
      if (value.isNotEmpty) {
        replacement = _metadataFactory(value);
        await replacement.testConnection(attempt);
      } else if (hasBundledToken) {
        // Clearing a personal override must also work while offline.
        replacement = _metadataFactory(_bundledToken);
      }
      await _serial(() async {
        attempt.check();
        try {
          await _secure.write(
            key: _tokenKey,
            value: value.isEmpty ? null : value,
          );
        } catch (_) {
          throw const FileFailure(FileError.storage);
        }
        _lifetime.check();
        final prior = _metadata;
        _metadata = replacement;
        _personal = value.isNotEmpty;
        replacement = null;
        prior?.close();
        _work?.cancel();
        _notify();
      });
    } finally {
      attempt.cancel();
      replacement?.close();
    }
    _schedule();
  }

  Future<MediaItem> registerVideo(
    Server s,
    RemoteFile file,
    RequestScope scope,
  ) async {
    scope.check();
    _check(s);
    if (!file.isVideo) throw const FileFailure(FileError.malformed);
    final id = await _serial(() {
      scope.check();
      _check(s);
      return catalog.registerVideo(s.id, file);
    });
    final result = await catalog.item(s.id, id);
    scope.check();
    _check(s);
    return result;
  }

  Future<Map<String, int>> folderCounts(
    Server s,
    String parent, {
    bool includeParent = false,
  }) async {
    _check(s);
    final counts = await catalog.folderCounts(
      s.id,
      parent,
      includeParent: includeParent,
    );
    _check(s);
    return counts;
  }

  Future<List<String>> roots(Server s) async {
    _check(s);
    return _store.roots(s.id);
  }

  Future<void> addRoot(Server s, String root) => _setRoot(s, root, true);
  Future<void> removeRoot(Server s, String root) => _setRoot(s, root, false);
  Future<void> _setRoot(Server s, String root, bool enabled) =>
      _serial(() async {
        _check(s);
        await _store.setRoot(s.id, root, enabled);
        _notify();
      });

  Future<ScrapeTask> enqueue(
    Server s,
    String root,
    ScrapeOptions options,
  ) async {
    await ready();
    return _queue(s, root, options);
  }

  Future<ScrapeTask> retry(String id) async {
    await ready();
    final t = task(id);
    if (t == null || !t.terminal) throw const Cancelled();
    final s = server(t.serverId);
    if (s == null) throw const Cancelled();
    if (_uncommitted.contains(id)) {
      final restored = await _serial(() async {
        _check(s);
        final saved = await _store.recover(id);
        _uncommitted.remove(id);
        _jobs[id] = saved;
        _notify();
        _schedule();
        return saved;
      });
      if (!restored.terminal) return restored;
    }
    return _queue(s, t.root, t.options, retry: t);
  }

  Future<ScrapeTask> _queue(
    Server s,
    String root,
    ScrapeOptions options, {
    ScrapeTask? retry,
  }) => _serial(() async {
    _check(s);
    if (!hasToken) throw const MetadataFailure(MatchIssue.credentials);
    final t = await _store.enqueue(s.id, root, options, retry: retry);
    _check(s);
    _jobs[t.id] = t;
    _notify();
    _schedule();
    return t;
  });

  Future<void> pause(String id) => _stop(id, ScrapeStatus.paused);
  Future<void> cancel(String id) => _stop(id, ScrapeStatus.cancelled);
  Future<void> resume(String id) => _serial(() async {
    if (!hasToken) throw const MetadataFailure(MatchIssue.credentials);
    final t = task(id);
    if (t == null || t.terminal) throw const Cancelled();
    _jobs[id] = await _store.transition(id, ScrapeStatus.queued);
    _notify();
    _schedule();
  });

  Future<List<ScrapeResult>> results(
    String id,
    ResultKind kind, {
    int offset = 0,
    int limit = 50,
  }) async {
    if (!_jobs.containsKey(id)) return const [];
    final rows = await _store.results(id, kind, offset: offset, limit: limit);
    if (!_jobs.containsKey(id)) throw const Cancelled();
    return rows;
  }

  Future<List<TmdbCandidate>> search(
    String title,
    MediaKind kind,
    String language,
    RequestScope scope, {
    int? year,
    int page = 1,
    void Function(bool)? onMore,
  }) async {
    await ready();
    return _tmdb.search(
      title,
      kind,
      language,
      scope,
      year: year,
      page: page,
      onMore: onMore,
    );
  }

  Future<String> correct(
    ScrapeResult result,
    int tmdbId,
    MediaKind kind,
    RequestScope scope, {
    int? season,
    List<int> episodes = const [],
    bool locked = true,
  }) async {
    final t = task(result.taskId);
    if (t == null || result.directory) throw const Cancelled();
    final data = await _tmdb.details(
      tmdbId,
      kind,
      t.options.language,
      scope,
      season: season,
      episodes: episodes,
    );
    scope.check();
    final item = await _edit(result, scope, match: data, locked: locked);
    return item ?? (throw const FileFailure(FileError.changed));
  }

  Future<void> unmatch(ScrapeResult result) async {
    await _edit(result, _lifetime);
  }

  Future<void> unlock(ScrapeResult result) async {
    await _edit(result, _lifetime, unlock: true);
  }

  Future<String?> _edit(
    ScrapeResult result,
    RequestScope scope, {
    MediaMatch? match,
    bool locked = false,
    bool unlock = false,
  }) => _serial(() async {
    final job = task(result.taskId);
    if (job == null || server(job.serverId) == null) throw const Cancelled();
    final (updated, id) = await _store.edit(
      result,
      scope,
      match: match,
      locked: locked,
      unlock: unlock,
    );
    _jobs[job.id] = updated;
    _libraryChanged(job.serverId);
    _notify();
    return id;
  });

  void setPlaying(bool active) {
    if (active) {
      _players++;
    } else if (_players > 0) {
      _players--;
    }
    _notify();
  }

  /// Inactive includes permission panels. Only call this on a real pause,
  /// detach or resume. The platform lease, never a timer, authorizes work.
  void setForeground(bool value, {bool detached = false}) {
    if (_disposed) return;
    _foreground = value;
    if (value) {
      _schedule();
    } else if (!_backgroundAllowed || detached) {
      _interrupt();
    }
  }

  void _interrupt() {
    final id = _running;
    if (id != null) {
      unawaited(_stop(id, ScrapeStatus.interrupted).catchError((Object _) {}));
    }
  }

  Future<void> get settled => _runner ?? Future.value();

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _pendingRefresh?.cancel();
    _lifetime.cancel();
    _work?.cancel();
    _metadata?.close();
    _notifications.dispose();
    for (final provider in _providers.values) {
      unawaited(provider.client.retire().catchError((Object _) {}));
    }
    _providers.clear();
    _jobs.clear();
    openTask.dispose();
    completed.dispose();
    unawaited(_close().catchError((Object _) {}));
    super.dispose();
  }

  Future<void> _close() async {
    await _commands;
    await _runner;
    await _database.close();
  }
}
