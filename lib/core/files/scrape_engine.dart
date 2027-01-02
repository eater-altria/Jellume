import 'dart:async';
import 'dart:isolate';
import 'dart:math';

import '../http_transport.dart';
import 'file_source.dart';
import 'media_parser.dart';
import 'metadata_models.dart';
import 'scrape_models.dart';
import 'scrape_store.dart';
import 'tmdb_client.dart';

/// Only immutable relative names enter the parsing isolate. It receives no
/// platform handles, authentication state or database connection.
Future<List<ParsedMedia?>> _parse(List<String> names, MediaKind kind) =>
    Isolate.run(() => [for (final path in names) _parseOne(path, kind)]);

ParsedMedia? _parseOne(String path, MediaKind kind) {
  try {
    return parseMediaPath(path, kind: kind);
  } catch (_) {
    return null;
  }
}

String scrapeError(Object error) => switch (error) {
  FileFailure() => error.message,
  MetadataFailure() => error.message,
  TimeoutException() => '连接超时，请检查网络后重试',
  _ => '无法访问本机媒体库，请检查可用空间',
};

/// Directory reads and metadata fetches have independent concurrency bounds.
/// There is only one writer and only one active task across all libraries.
class ScrapeEngine {
  ScrapeEngine({
    required this.store,
    required this.provider,
    required this.metadata,
    required this.playing,
    required this.publish,
    required this.prefetch,
  });
  final ScrapeStore store;
  final FileSystemProvider provider;
  final TmdbClient metadata;
  final bool Function() playing;
  final void Function(ScrapeTask task) publish;
  final Future<void> Function(MediaMatch match, RequestScope scope) prefetch;

  Future<({List<RemoteFile> entries, String? error})> _read(
    String path,
    RequestScope scope,
  ) async {
    if (RemotePath.segments(path).length > 128) {
      return (
        entries: <RemoteFile>[],
        error: const FileFailure(FileError.tooLarge).message,
      );
    }
    for (var attempt = 0; ; attempt++) {
      scope.check();
      final work = RequestScope.linked([scope]);
      try {
        final entries = await provider.listDirectory(path, work);
        work.check();
        return (entries: entries, error: null);
      } on Cancelled {
        rethrow;
      } catch (error) {
        scope.check();
        final transient =
            error is TimeoutException ||
            error is FileFailure && error.retryable;
        if (!transient || attempt >= 2) {
          return (entries: <RemoteFile>[], error: scrapeError(error));
        }
        await scope.delay(Duration(milliseconds: 350 << attempt));
      } finally {
        work.cancel();
      }
    }
  }

  Future<ScrapeTask> _scan(ScrapeTask t, RequestScope scope) async {
    // Some servers follow aliases but expose neither link attributes nor
    // stable IDs. Bound both branching and depth in that case.
    var directoryCount = await store.directoryCount(t.id);
    while (true) {
      scope.check();
      // Both protocols return complete directory listings. Consume just one
      // at a time, leaving network capacity for browsing and foreground seeks.
      final path = (await store.directories(t.id, 1)).firstOrNull;
      if (path == null) break;
      t = await store.current(t.id, path, scope);
      publish(t);
      final listing = await _read(path, scope);
      scope.check();
      directoryCount -= await store.beginDirectory(t, path, scope);
      final entries = listing.entries;
      var error = listing.error;
      final refresh = Stopwatch()..start();
      final timeSlice = Stopwatch()..start();
      var files = 0;
      Set<String>? ancestors;
      for (int i = 0; i < entries.length; i += 96) {
        scope.check();
        final chunk = entries.sublist(i, min(i + 96, entries.length));
        // Reject a provider returning a parent, sibling or absolute URL.
        // Incomplete listings cannot authorize any missing-file updates.
        try {
          for (final entry in chunk) {
            if (entry.path == path || entry.parent != path) {
              throw const FileFailure(FileError.unsafePath);
            }
            if (!entry.isDirectory) files++;
          }
        } on FileFailure catch (e) {
          error = e.message;
          break;
        }
        if (t.options.recursive) {
          if (chunk.any((f) => f.isDirectory && f.remoteId != null)) {
            ancestors ??= await store.ancestorIds(t.id, path);
          }
          chunk.removeWhere((entry) {
            if (!entry.isDirectory) return false;
            if (entry.remoteId != null &&
                ancestors?.contains(entry.remoteId) == true) {
              error ??= '检测到循环目录，已跳过重复路径';
              return true;
            }
            if (directoryCount >= 100000) {
              error ??= const FileFailure(FileError.tooLarge).message;
              return true;
            }
            directoryCount++;
            return false;
          });
        }
        final hasWork = chunk.any(
          (entry) => entry.isVideo || t.options.recursive && entry.isDirectory,
        );
        if (hasWork) {
          await store.scanBatch(t, chunk, scope);
          if (i + 96 < entries.length && refresh.elapsedMilliseconds >= 160) {
            t = await store.task(t.id);
            publish(t);
            refresh.reset();
          }
          if (playing()) await scope.delay(const Duration(milliseconds: 35));
        }
        // A directory made up of non-media files can run without any
        // database awaits. Let input, rendering and cancellation run too.
        if (timeSlice.elapsedMilliseconds >= 6) {
          await Future<void>.delayed(Duration.zero);
          timeSlice.reset();
        }
      }
      t = await store.finishDirectory(t, path, files, scope, error: error);
      publish(t);
      if (playing()) await scope.delay(const Duration(milliseconds: 130));
    }
    final result = await store.finishScan(t, scope);
    publish(result);
    return result;
  }

  Future<ScrapeOutcome> _identify(
    ScrapeTask t,
    RemoteFile file,
    ParsedMedia? parsed,
    RequestScope scope,
  ) async {
    scope.check();
    try {
      if (parsed == null) throw const MetadataFailure(MatchIssue.invalidTitle);
      final match = await metadata.identify(parsed, t.options.language, scope);
      scope.check();
      if (!playing() && (t.options.posters || t.options.backdrops)) {
        await prefetch(match, scope);
      }
      scope.check();
      return (
        file: file,
        match: match,
        result: ResultKind.success,
        error: null,
      );
    } on Cancelled {
      rethrow;
    } catch (error) {
      scope.check();
      if (error is MetadataFailure &&
          (error.issue == MatchIssue.credentials ||
              error.issue == MatchIssue.rateLimit)) {
        rethrow;
      }
      final pending = error is MetadataFailure && error.pending;
      return (
        file: file,
        match: null,
        result: pending ? ResultKind.pending : ResultKind.failed,
        error: error is MetadataFailure || error is FileFailure
            ? scrapeError(error)
            : const MetadataFailure(MatchIssue.malformed).message,
      );
    }
  }

  Future<ScrapeTask> execute(ScrapeTask t, RequestScope scope) async {
    if (t.status == ScrapeStatus.scanning) t = await _scan(t, scope);
    final cursor = Stopwatch();
    while (true) {
      scope.check();
      final files = await store.videos(t.id, 48);
      if (files.isEmpty) break;
      final parsed = await _parse(
        files.map((file) => file.path).toList(),
        t.options.kind,
      );
      for (int i = 0; i < files.length;) {
        scope.check();
        final end = min(files.length, i + (playing() ? 1 : 3));
        // The exact recovery checkpoint is the set of unprocessed rows.
        // Persist the display cursor at most twice a second. In-memory
        // updates still reflect the current batch between checkpoints.
        final path = files[i].path;
        if (!cursor.isRunning || cursor.elapsedMilliseconds >= 500) {
          t = await store.current(t.id, path, scope);
          cursor
            ..reset()
            ..start();
        } else {
          t = t.withCurrent(path);
        }
        publish(t);
        // A server-wide throttle or revoked token must not turn every
        // unprocessed file into a failed result. Preserve the current batch.
        var retries = 0;
        late final List<ScrapeOutcome> outcomes;
        while (true) {
          try {
            outcomes = await Future.wait([
              for (int j = i; j < end; j++)
                _identify(t, files[j], parsed[j], scope),
            ]);
            break;
          } on MetadataFailure catch (e) {
            if (e.issue != MatchIssue.rateLimit || retries++ >= 2) rethrow;
            final wait = metadata.retryAfter;
            if (wait > const Duration(minutes: 2)) rethrow;
            await scope.delay(
              wait < const Duration(seconds: 1)
                  ? const Duration(seconds: 1)
                  : wait,
            );
          }
        }
        t = (await store.commit(t, outcomes, scope)).withCurrent(path);
        publish(t);
        i = end;
        if (playing()) await scope.delay(const Duration(milliseconds: 320));
      }
    }
    return t;
  }
}
