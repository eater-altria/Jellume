import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'http_transport.dart';
import 'network_policy.dart';
import 'network_proxy.dart';

/// Disposable image bytes only. Neither URLs nor account credentials are saved
/// in the index. All index/file mutations are serialized; downloads are bounded.
class ArtworkCache {
  static final instance = ArtworkCache();
  final Future<Directory> Function() directory;
  final http.Client Function() clientFactory;
  final DateTime Function() now;
  final int maxBytes, maxEntries, maxImageBytes;
  final Duration unusedAge, refreshAge;
  ArtworkCache({
    Future<Directory> Function()? directory,
    http.Client Function()? clientFactory,
    DateTime Function()? now,
    this.maxBytes = 512 * 1024 * 1024,
    this.maxEntries = 10000,
    this.maxImageBytes = 20 * 1024 * 1024,
    this.unusedAge = const Duration(days: 30),
    this.refreshAge = const Duration(days: 7),
  }) : directory = directory ?? _defaultDirectory,
       clientFactory = clientFactory ?? AppNetwork.client,
       now = now ?? DateTime.now;

  static Future<Directory> _defaultDirectory() async =>
      Directory('${(await getApplicationCacheDirectory()).path}/artwork-v1');
  int _bytes = 0;
  final _entries = <String, _Entry>{};
  final _pending = <String, _Download>{};
  final _sources = <String, RequestScope>{};
  final _waiting = <Completer<void>>[];
  RequestScope _scope = RequestScope();
  http.Client? _client;
  int _active = 0, _generation = 0;
  int get generation => _generation;
  Directory? _root;
  Future<void>? _initializing;
  Future<void> _tail = Future.value();
  Timer? _flushTimer;
  DateTime? _lastPrune;

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  final _digests = <(String, String), Future<String>>{};
  final _uses = <(String, String), DateTime>{};

  Future<String> keyFor(String url, String account) {
    final key = (url, account);
    final cached = _digests.remove(key);
    if (cached == null && _digests.length >= 1024) {
      final oldest = _digests.keys.first;
      _digests.remove(oldest);
      _uses.remove(oldest);
    }
    return _digests[key] = cached ?? _digest(url, account);
  }

  void noteUse(String url, String account) {
    final key = (url, account), used = _uses[key], time = now();
    if (used != null && time.difference(used) < const Duration(minutes: 1)) {
      return;
    }
    final digest = keyFor(url, account);
    _uses[key] = time;
    unawaited(digest.then(touch));
  }

  // Keep ordinary v1 digest keys unchanged. A hashed prefix lets a fresh
  // process retire a file library without storing its ID or an account map.
  static final _validKey = RegExp(r'^(?:f[a-f0-9]{64}-)?[a-f0-9]{64}$');
  static String _owner(String account) =>
      'f${sha256.convert(utf8.encode(account))}';
  static String? _source(String key) =>
      key.length == 130 && key[65] == '-' ? key.substring(0, 65) : null;

  Future<String> _digest(String url, String account) async {
    final hash = sha256.convert(utf8.encode(jsonEncode([account, url])));
    return account.startsWith('file:')
        ? '${_owner(account)}-$hash'
        : hash.toString();
  }

  Future<void> invalidateFileSource(String serverId) {
    final owner = _owner('file:$serverId');
    return _purgeSources((candidate) => candidate == owner);
  }

  Future<void> retainFileSources(Set<String> currentServerIds) {
    final keep = currentServerIds.map((id) => _owner('file:$id')).toSet();
    return _purgeSources((owner) => !keep.contains(owner));
  }

  Future<void> _purgeSources(bool Function(String) remove) async {
    for (final owner in _sources.keys.where(remove).toList()) {
      _sources.remove(owner)!.cancel();
    }
    final decisions = <String, bool>{};
    bool retired(String account) =>
        account.startsWith('file:') &&
        decisions.putIfAbsent(account, () => remove(_owner(account)));
    _digests.removeWhere((key, _) => retired(key.$2));
    _uses.removeWhere((key, _) => retired(key.$2));
    await _initialize();
    await _serial(() async {
      final keys = _entries.keys.where((key) {
        final owner = _source(key);
        return owner != null && remove(owner);
      }).toList();
      if (keys.isEmpty) return;
      for (final key in keys) {
        await _remove(key);
      }
      await _writeIndex();
    });
  }

  Future<void> _initialize() => _initializing ??=
      _serial(() async {
        final root = await directory();
        await root.create(recursive: true);
        _root = root;
        final indexed = <String, _Entry>{};
        try {
          final data = jsonDecode(
            await File('${root.path}/index.json').readAsString(),
          );
          if (data is Map && data['version'] == 1 && data['entries'] is Map) {
            for (final row in (data['entries'] as Map).entries) {
              if (_validKey.hasMatch('${row.key}')) {
                final entry = _Entry.parse(row.value);
                if (entry != null && entry.size <= maxImageBytes) {
                  indexed[row.key as String] = entry;
                }
              }
            }
          }
        } catch (_) {
          // Missing/corrupt index is recoverable: discard its unindexed files.
        }
        _entries.clear();
        _bytes = 0;
        // Reconcile names here. Reads verify the actual length before use.
        await for (final file in root.list(followLinks: false)) {
          final name = file.uri.pathSegments.last;
          if (file is Link) {
            await file.delete();
          } else if (file is File && name != 'index.json') {
            final key = name.endsWith('.img')
                ? name.substring(0, name.length - 4)
                : '';
            final entry = indexed.remove(key);
            if (entry == null) {
              await file.delete();
            } else {
              _entries[key] = entry;
              _bytes += entry.size;
            }
          }
        }
        await _prune();
        await _writeIndex();
      }).catchError((Object error, StackTrace stack) {
        _initializing = null;
        Error.throwWithStackTrace(error, stack);
      });

  File _file(String key) => File('${_root!.path}/$key.img');

  Future<Uint8List> _readImage(String key, int size) async {
    final file = await _file(key).open();
    try {
      // Bound the read even if a file grew beyond its indexed size.
      final bytes = await file.read(size + 1);
      if (bytes.length != size) throw const FormatException();
      return bytes;
    } finally {
      await file.close();
    }
  }

  void _touch(_Entry entry) {
    final time = now();
    // Rebuilds and multiple decode sizes within a minute count as one use.
    final elapsed = time.difference(entry.used);
    if (elapsed < const Duration(minutes: 1)) return;
    entry.hits = entry.hits * math.pow(.5, elapsed.inSeconds / 604800) + 1;
    entry.used = time;
    _scheduleFlush();
  }

  /// Called even when Flutter serves the already decoded image from memory.
  Future<void> touch(String key) async {
    try {
      await _initialize();
      await _serial(() async {
        final entry = _entries[key];
        if (entry != null) _touch(entry);
        if (_lastPrune == null ||
            now().difference(_lastPrune!) >= const Duration(hours: 1)) {
          await _prune();
        }
      });
    } catch (_) {}
  }

  Future<Uint8List> load(
    String url,
    String key, {
    int? generation,
    Map<String, String> headers = const {},
    MediaHttpApproval? approvedServer,
    RequestScope? scope,
  }) async {
    scope?.check();
    final requestGeneration = generation ?? _generation;
    if (requestGeneration != _generation) {
      throw const FormatException('Image request cancelled');
    }
    final owner = _source(key);
    final lifetime = owner == null
        ? _scope
        : _sources.putIfAbsent(owner, () => RequestScope.linked([_scope]));
    final running = _pending[key];
    if (running != null && !running.refresh && !running.scope.cancelled) {
      return _subscribe(key, running, scope);
    }
    Uint8List? cached;
    var stale = false;
    try {
      await _initialize();
      cached = await _serial(() async {
        scope?.check();
        lifetime.check();
        if (_lastPrune == null ||
            now().difference(_lastPrune!) >= const Duration(hours: 1)) {
          await _prune();
        }
        final entry = _entries[key];
        if (entry == null) return null;
        try {
          final bytes = await _readImage(key, entry.size);
          _touch(entry);
          stale =
              now().difference(entry.fetched) >= refreshAge &&
              (entry.refreshAttempt == null ||
                  now().difference(entry.refreshAttempt!) >=
                      const Duration(minutes: 5));
          if (stale) entry.refreshAttempt = now();
          return bytes;
        } catch (_) {
          await _remove(key);
          return null;
        }
      });
    } on Cancelled {
      if (requestGeneration != _generation) {
        throw const FormatException('Image request cancelled');
      }
      rethrow;
    } catch (_) {
      // Storage unavailable/full: network images remain usable.
    }
    if (requestGeneration != _generation) {
      throw const FormatException('Image request cancelled');
    }
    scope?.check();
    lifetime.check();
    if (cached != null) {
      if (stale) {
        unawaited(
          _download(
            url,
            key,
            lifetime,
            headers,
            approvedServer,
            scope,
            refresh: true,
          ).then<void>((_) {}, onError: (Object _, StackTrace _) {}),
        );
      }
      return cached;
    }
    return _download(url, key, lifetime, headers, approvedServer, scope);
  }

  Future<Uint8List> _download(
    String url,
    String key,
    RequestScope lifetime,
    Map<String, String> headers,
    MediaHttpApproval? approvedServer,
    RequestScope? scope, {
    bool refresh = false,
  }) {
    var job = _pending[key];
    if (job == null || job.scope.cancelled) {
      job = _pending[key] = _Download(lifetime, refresh);
      job.result = _fetch(url, key, job.scope, headers, approvedServer);
    }
    return _subscribe(key, job, scope);
  }

  Future<Uint8List> _subscribe(
    String key,
    _Download job,
    RequestScope? scope,
  ) async {
    job.readers++;
    final waiter = scope == null ? null : RequestScope.linked([scope]);
    try {
      if (waiter == null) return await job.result;
      final bytes = await Future.any<Uint8List>([
        job.result,
        waiter.whenCancelled.then<Uint8List>((_) => throw const Cancelled()),
      ]);
      waiter.check();
      return bytes;
    } finally {
      waiter?.cancel();
      if (--job.readers == 0) {
        if (identical(_pending[key], job)) _pending.remove(key);
        job.scope.cancel();
      }
    }
  }

  Future<Uint8List> _fetch(
    String url,
    String key,
    RequestScope work,
    Map<String, String> headers,
    MediaHttpApproval? approvedServer,
  ) async {
    if (_waiting.length >= 256) throw const FormatException('Image queue full');
    if (_active >= 4) {
      final ready = Completer<void>();
      _waiting.add(ready);
      unawaited(
        work.whenCancelled.then((_) {
          if (_waiting.remove(ready)) {
            ready.completeError(
              const FormatException('Image request cancelled'),
            );
          }
        }),
      );
      await ready.future;
    } else {
      _active++;
    }
    try {
      work.check();
      final bytes = await readHttpBytes(
        _client ??= clientFactory(),
        Uri.parse(url),
        approvedServer: approvedServer,
        limit: maxImageBytes,
        sizeError: 'Image too large',
        addressError: 'Unsafe image redirect',
        timeout: const Duration(seconds: 20),
        requireOk: true,
        scope: work,
        headers: headers,
      );
      if (bytes.isEmpty) throw const FormatException('Empty image');
      work.check();
      if (bytes.length <= maxBytes) {
        try {
          await _initialize();
          await _serial(() async {
            work.check();
            final temp = File('${_file(key).path}.part');
            await temp.writeAsBytes(bytes, flush: true);
            if (work.cancelled) {
              await temp.delete();
              return;
            }
            await temp.rename(_file(key).path);
            if (work.cancelled) {
              await _remove(key);
              return;
            }
            final old = _entries[key];
            _bytes += bytes.length - (old?.size ?? 0);
            _entries[key] = _Entry(bytes.length, now(), now(), old?.hits ?? 1);
            if (_overCapacity) await _prune();
            _scheduleFlush();
          });
        } catch (_) {}
      }
      work.check();
      return bytes;
    } on FormatException catch (e) {
      // Uri.parse errors can include the original address.
      if (const {
        'Image too large',
        'Unsafe image redirect',
        'Empty image',
      }.contains(e.message)) {
        rethrow;
      }
      throw const FormatException('Invalid image address');
    } on Cancelled {
      throw const FormatException('Image request cancelled');
    } catch (_) {
      throw const FormatException('Image unavailable');
    } finally {
      if (_waiting.isNotEmpty) {
        _waiting.removeAt(0).complete();
      } else {
        _active--;
      }
    }
  }

  Future<void> _remove(String key) async {
    final file = _file(key);
    if (await file.exists()) await file.delete();
    _bytes -= _entries.remove(key)?.size ?? 0;
    _scheduleFlush();
  }

  Future<void> invalidate(String key) async {
    try {
      await _initialize();
      await _serial(() => _remove(key));
    } catch (_) {}
  }

  bool get _overCapacity => _bytes > maxBytes || _entries.length > maxEntries;

  Future<void> _prune() async {
    final time = now();
    for (final row in _entries.entries.toList()) {
      if (time.difference(row.value.used) >= unusedAge) await _remove(row.key);
    }
    if (_overCapacity) {
      double score(_Entry e) =>
          math.log(1 + e.hits) /
          (1 + math.max(0, time.difference(e.used).inSeconds) / 86400);
      final ordered = _entries.keys.toList()
        ..sort((a, b) {
          final rank = score(_entries[a]!).compareTo(score(_entries[b]!));
          return rank != 0
              ? rank
              : _entries[a]!.used.compareTo(_entries[b]!.used);
        });
      for (final key in ordered) {
        if (_bytes <= maxBytes * .8 &&
            _entries.length <= math.max(1, (maxEntries * .8).floor())) {
          break;
        }
        await _remove(key);
      }
    }
    _lastPrune = time;
  }

  void _scheduleFlush() {
    _flushTimer ??= Timer(const Duration(seconds: 2), () {
      _flushTimer = null;
      unawaited(flush().catchError((Object _) {}));
    });
  }

  Future<void> _writeIndex() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    final temp = File('${_root!.path}/index.json.part');
    await temp.writeAsString(
      jsonEncode({
        'version': 1,
        'entries': _entries.map((key, value) => MapEntry(key, value.toJson())),
      }),
      flush: true,
    );
    await temp.rename('${_root!.path}/index.json');
  }

  Future<void> flush() async {
    await _initialize();
    await _serial(_writeIndex);
  }

  Future<({int bytes, int count})> stats() async {
    await _initialize();
    return _serial(() async {
      await _prune();
      return (bytes: _bytes, count: _entries.length);
    });
  }

  Future<void> clear() async {
    _generation++;
    _digests.clear();
    _uses.clear();
    _scope.cancel();
    _sources.clear();
    _scope = RequestScope();
    _client?.close();
    _client = null;
    for (final waiter in _waiting) {
      waiter.completeError(const FormatException('Image request cancelled'));
    }
    _waiting.clear();
    await _initialize();
    await _serial(() async {
      for (final key in _entries.keys.toList()) {
        await _remove(key);
      }
      await _writeIndex();
    });
  }
}

class _Download {
  _Download(RequestScope lifetime, this.refresh)
    : scope = RequestScope.linked([lifetime]);
  final RequestScope scope;
  final bool refresh;
  late final Future<Uint8List> result;
  int readers = 0;
}

class _Entry {
  final int size;
  DateTime used, fetched;
  DateTime? refreshAttempt;
  double hits;
  _Entry(this.size, this.used, this.fetched, this.hits);
  static _Entry? parse(dynamic value) {
    try {
      final size = value['size'] as int;
      final hits = (value['hits'] as num).toDouble();
      if (size <= 0 || !hits.isFinite || hits < 1) return null;
      return _Entry(
        size,
        DateTime.fromMillisecondsSinceEpoch(value['used'] as int),
        DateTime.fromMillisecondsSinceEpoch(value['fetched'] as int),
        hits,
      );
    } catch (_) {
      return null;
    }
  }

  Map<String, Object> toJson() => {
    'size': size,
    'used': used.millisecondsSinceEpoch,
    'fetched': fetched.millisecondsSinceEpoch,
    'hits': hits,
  };
}
