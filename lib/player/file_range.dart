import 'dart:async';

import '../core/files/file_source.dart';
import '../core/http_transport.dart';
import 'media_connection.dart';
import 'relay_metrics.dart';

/// An immutable, already resolved file. Neither the loopback path nor any
/// headers supplied by the decoder can select a different file.
final class FileRangeSource {
  FileRangeSource(this.provider, this.file) {
    if (file.isDirectory || (file.size ?? 0) <= 0) {
      throw const FileFailure(FileError.invalidRange);
    }
  }

  final FileSystemProvider provider;
  final RemoteFile file;
  final uri = Uri(scheme: 'jellume', path: 'original');
  static final _bytes = RegExp(r'^bytes=(\d*)-(\d*)$', caseSensitive: false);

  (int, int)? _bounds(String? range, int size) {
    if (range == null) return (0, size);
    final match = _bytes.firstMatch(range);
    if (match == null) return null;
    final last = int.tryParse(match[2]!);
    if (match[1]!.isEmpty) {
      if (last == null || last <= 0) return null;
      return (size - last.clamp(0, size), size);
    }
    final first = int.tryParse(match[1]!);
    if (first == null || first >= size) return null;
    if (match[2]!.isEmpty) return (first, size);
    if (last == null || last < first) return null;
    return (first, last.clamp(first, size - 1) + 1);
  }

  MediaResponse open(
    MediaConnection connection,
    String method,
    String? range,
    RelayRead? timing,
  ) {
    final size = file.size!;
    final bounds = _bounds(range, size);
    final status = bounds == null
        ? 416
        : range == null
        ? 200
        : 206;
    timing?.connecting(range != null, requestedRange: range);
    timing?.connected();
    timing?.headers(status, range: range != null);
    if (bounds == null) {
      return MediaResponse.file(uri, status, 0, {
        'content-range': 'bytes */$size',
      }, const Stream.empty());
    }
    final (start, stop) = bounds;
    return MediaResponse.file(
      uri,
      status,
      stop - start,
      {
        'accept-ranges': 'bytes',
        'content-length': '${stop - start}',
        if (range != null) 'content-range': 'bytes $start-${stop - 1}/$size',
      },
      method == 'HEAD'
          ? const Stream.empty()
          : _read(connection.beginRead(), start, stop, timing),
    );
  }

  Stream<List<int>> _read(
    RequestScope work,
    int start,
    int stop,
    RelayRead? timing,
  ) => Stream<List<int>>.multi((out) {
    if (work.cancelled) {
      out.close();
      return;
    }
    var remaining = stop - start;
    // Propagate subscription cancellation immediately, even when the NAS
    // has not produced a byte yet. An async* loop can be stuck in moveNext.
    final Stream<List<int>> bytes;
    try {
      bytes = provider.openRead(
        file,
        work,
        start: start,
        endExclusive: stop == file.size ? null : stop,
      );
    } catch (error, stack) {
      work.cancel();
      out.addError(error, stack);
      out.close();
      return;
    }
    final input = bytes.listen(
      (chunk) {
        if (work.cancelled || chunk.isEmpty) return;
        remaining -= chunk.length;
        if (remaining < 0) {
          out.addErrorSync(const FileFailure(FileError.invalidRange));
          out.closeSync();
          return;
        }
        timing?.input(chunk.length);
        out.addSync(chunk);
      },
      onError: (Object error, StackTrace stack) {
        // Providers can end normally or report Cancelled on teardown. A
        // live read that fails or ends short must still fail the response.
        if (error is! Cancelled || !work.cancelled) {
          out.addErrorSync(error, stack);
        }
        out.closeSync();
      },
      onDone: () {
        if (!work.cancelled && remaining != 0) {
          out.addErrorSync(const FileFailure(FileError.invalidRange));
        }
        out.closeSync();
      },
      cancelOnError: true,
    );
    out.onPause = input.pause;
    out.onResume = input.resume;
    out.onCancel = () async {
      work.cancel();
      try {
        await input.cancel();
      } on Cancelled {
        // A pending async* producer can report the requested cancellation
        // on the cancel future instead of delivering it to onError.
      }
    };
  });
}
