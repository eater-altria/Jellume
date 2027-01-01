import 'dart:async';
import 'dart:typed_data';

import 'package:dart_smb2/dart_smb2.dart';
import 'package:flutter/foundation.dart' show compute, visibleForTesting;

import '../http_transport.dart';
import 'file_source.dart';

/// Only expose read operations to the media library.
abstract interface class SmbShare {
  Future<Smb2Stat> stat(String path, Smb2CancelToken token);
  Future<List<Smb2DirEntry>> list(String path, Smb2CancelToken token);
  Stream<List<int>> read(
    String path,
    int start,
    int end,
    Smb2CancelToken token,
  );
  Future<void> close();
}

class _NativeShare implements SmbShare {
  _NativeShare(this.pool);
  final Smb2Pool pool;

  @override
  Future<Smb2Stat> stat(String path, Smb2CancelToken token) =>
      pool.stat(path, cancelToken: token);

  @override
  Future<List<Smb2DirEntry>> list(String path, Smb2CancelToken token) =>
      pool.listDirectory(path, cancelToken: token);

  // streamFile pins one handle per stream, checks identity on reconnect
  // and keeps at most two chunks ahead of a paused consumer.
  @override
  Stream<List<int>> read(
    String path,
    int start,
    int end,
    Smb2CancelToken token,
  ) => pool.streamFile(
    path,
    start: start,
    end: end,
    chunkSize: 512 * 1024,
    cancelToken: token,
  );

  @override
  Future<void> close() => pool.disconnect();
}

class _Login {
  final token = Smb2CancelToken();
  late final Future<SmbShare> result;
  int waiters = 0;
  bool ready = false;
}

class SmbProvider extends FileSystemProvider {
  SmbProvider(super.connection) : _connector = null;

  @visibleForTesting
  SmbProvider.withConnector(super.connection, this._connector);

  final Future<SmbShare> Function(String host, Smb2CancelToken token)?
  _connector;
  _Login? _login;
  RequestScope _lifetime = RequestScope();
  Future<void>? _retirement;
  int _operations = 0;
  Timer? _idle;

  String get _host {
    final raw = connection.host;
    final host = raw.contains(':') ? '[$raw]' : raw;
    return connection.port == 445 ? host : '$host:${connection.port}';
  }

  Smb2Version get _version =>
      connection.encryption ? Smb2Version.any3 : Smb2Version.any;
  String? get _user => connection.guest ? null : connection.username;
  String? get _password => connection.guest ? null : connection.password;
  String? get _domain =>
      connection.guest || connection.domain.isEmpty ? null : connection.domain;

  Future<SmbShare> _open(Smb2CancelToken token) async {
    if (connection.share.isEmpty) {
      throw const FileFailure(FileError.missingShare);
    }
    if (!_safeName(connection.share)) {
      throw const FileFailure(FileError.unsafePath);
    }
    final connector = _connector;
    if (connector != null) return connector(_host, token);
    try {
      return _NativeShare(
        await Smb2Pool.connect(
          host: _host,
          share: connection.share,
          user: _user,
          password: _password,
          domain: _domain,
          seal: connection.encryption,
          signing: connection.signing,
          version: _version,
          timeout: connection.timeout,
          resumeWithin: connection.timeout,
          workers: 3,
          interactiveWorkers: 1,
          pipelined: true,
          cancelToken: token,
        ),
      );
    } on Smb2Exception catch (error) {
      if (error.type == Smb2ErrorType.notFound) {
        throw const FileFailure(FileError.missingShare);
      }
      rethrow;
    }
  }

  // A cancelled page must not abort another request waiting on the same
  // login. The last departing waiter owns cancellation of a pending login.
  Future<SmbShare> _acquire(Smb2CancelToken token) async {
    token.throwIfCancelled();
    var login = _login;
    if (login == null) {
      final fresh = _Login();
      _login = login = fresh;
      fresh.result = _open(fresh.token).then((share) async {
        if (fresh != _login) {
          await share.close();
          throw const Cancelled();
        }
        fresh.ready = true;
        return share;
      });
    }
    if (login.ready) return login.result;
    login.waiters++;
    try {
      return await Future.any([
        login.result,
        token.whenCancelled.then<SmbShare>((_) => throw const Cancelled()),
      ]);
    } finally {
      if (--login.waiters == 0 && !login.ready && _login == login) {
        _login = null;
        login.token.cancel();
      }
    }
  }

  Future<T> _run<T>(
    RequestScope scope,
    Future<T> Function(Smb2CancelToken) work,
  ) async {
    _idle?.cancel();
    _operations++;
    final local = RequestScope.linked([scope, _lifetime]);
    final token = Smb2CancelToken();
    unawaited(local.whenCancelled.then((_) => token.cancel()));
    try {
      local.check();
      if (connection.protocol != FileProtocol.smb) {
        throw const FileFailure(FileError.invalidAddress);
      }
      if (connection.guest && (connection.signing || connection.encryption)) {
        throw const FileFailure(FileError.unsupportedAuth);
      }
      if (!connection.guest && connection.username.isEmpty) {
        throw const FileFailure(FileError.authentication);
      }
      final result = await work(token);
      local.check();
      return result;
    } catch (error) {
      local.check();
      if (error is FileFailure || error is Cancelled) rethrow;
      if (error is! Smb2Exception) {
        throw const FileFailure(FileError.unavailable);
      }
      if (error.type == Smb2ErrorType.io &&
          (error.message.startsWith('The file shrank while it was read') ||
              error.message.startsWith('The file was replaced by another'))) {
        throw const FileFailure(FileError.changed);
      }
      throw FileFailure(switch (error.type) {
        Smb2ErrorType.auth => FileError.authentication,
        Smb2ErrorType.accessDenied => FileError.permission,
        Smb2ErrorType.notFound ||
        Smb2ErrorType.notADirectory ||
        Smb2ErrorType.isADirectory => FileError.notFound,
        Smb2ErrorType.timeout => FileError.timeout,
        Smb2ErrorType.notSupported => FileError.unsupportedAuth,
        Smb2ErrorType.cancelled => throw const Cancelled(),
        Smb2ErrorType.connection ||
        Smb2ErrorType.state => FileError.disconnected,
        _ => FileError.unavailable,
      });
    } finally {
      local.cancel();
      // A paused consumer still holds an operation. Retire the three-worker
      // pool only after the last stream, scan and interactive read all end.
      if (--_operations == 0 && _login?.ready == true && _retirement == null) {
        _idle = Timer(const Duration(minutes: 2), () {
          if (_operations == 0) unawaited(disconnect());
        });
      }
    }
  }

  @override
  Future<void> connect(RequestScope scope) => _run(scope, (token) async {
    await _acquire(token);
  });

  @override
  Future<List<String>> listShares(RequestScope scope) =>
      _run(scope, (token) async {
        final shares = await Smb2Pool.listSharesOn(
          host: _host,
          user: _user,
          password: _password,
          domain: _domain,
          seal: connection.encryption,
          signing: connection.signing,
          version: _version,
          timeout: connection.timeout,
          cancelToken: token,
        );
        return {
          for (final share in shares)
            if (share.isDisk && !share.isHidden && _safeName(share.name))
              share.name,
        }.toList()..sort();
      });

  static bool _safeName(String name) {
    if (name.endsWith('.') || name.endsWith(' ') || name.contains(':')) {
      return false;
    }
    try {
      RemotePath.component(name);
      return true;
    } on FileFailure {
      return false;
    }
  }

  String _path(String path) {
    final parts = [
      ...RemotePath.segments(connection.root),
      ...RemotePath.segments(path),
    ];
    if (!parts.every(_safeName)) throw const FileFailure(FileError.unsafePath);
    return parts.join('/');
  }

  static bool _link(Smb2Stat info) =>
      info.type == Smb2FileType.link || info.attributes & 0x400 != 0;

  // Validate every ancestor, including a manually entered library root.
  Future<Smb2Stat> _inspect(
    SmbShare share,
    String path,
    Smb2CancelToken token,
  ) async {
    var prefix = '';
    for (final segment in path.split('/')) {
      prefix = prefix.isEmpty ? segment : '$prefix/$segment';
      final info = await share.stat(prefix, token);
      if (_link(info)) throw const FileFailure(FileError.unsafePath);
      if (prefix == path) return info;
      if (!info.isDirectory) throw const FileFailure(FileError.notFound);
    }
    throw const FileFailure(FileError.unsafePath);
  }

  static RemoteFile _file(String path, Smb2Stat info) => RemoteFile(
    path: path,
    isDirectory: info.isDirectory,
    size: info.isDirectory ? null : info.size,
    modified: info.modified,
    remoteId: info.fileId == 0 ? null : info.fileId.toString(),
  );

  @override
  Future<RemoteFile> stat(String path, RequestScope scope) =>
      _run(scope, (token) async {
        final full = _path(path);
        return _file(path, await _inspect(await _acquire(token), full, token));
      });

  static List<RemoteFile> _convert((String, List<Smb2DirEntry>) listing) {
    final (path, entries) = listing;
    return [
      for (final entry in entries)
        if (!_link(entry.stat) && _safeName(entry.name))
          _file(RemotePath.join(path, entry.name), entry.stat),
    ];
  }

  @override
  Future<List<RemoteFile>> listDirectory(String path, RequestScope scope) =>
      _run(scope, (token) async {
        final full = _path(path);
        final share = await _acquire(token);
        if (full.isNotEmpty &&
            !(await _inspect(share, full, token)).isDirectory) {
          throw const FileFailure(FileError.notFound);
        }
        final entries = await share.list(full, token);
        token.throwIfCancelled();
        if (entries.length > 100000) {
          throw const FileFailure(FileError.tooLarge);
        }
        if (entries.length <= 512) return _convert((path, entries));
        // The native client returns a whole directory. Bound the additional
        // copy into the parsing isolate and check cancellation between batches.
        // Never publish a partial directory (it would invalidate the missing
        // file check during an incremental scan).
        const batch = 2048;
        final converted = <RemoteFile>[];
        for (var offset = 0; offset < entries.length; offset += batch) {
          final end = (offset + batch).clamp(0, entries.length);
          final part = await compute(_convert, (
            path,
            entries.sublist(offset, end),
          ), debugLabel: 'SMB listing');
          token.throwIfCancelled();
          converted.addAll(part);
        }
        return converted;
      });

  @override
  Stream<List<int>> openRead(
    RemoteFile file,
    RequestScope scope, {
    int start = 0,
    int? endExclusive,
  }) {
    final output = StreamController<List<int>>();
    late RequestScope read;
    late Future<void> pumping;
    Completer<void>? paused;
    void resume() {
      paused?.complete();
      paused = null;
    }

    Future<void> pump() async {
      try {
        await _run<void>(read, (token) async {
          final full = _path(file.path);
          final size = file.size;
          final end = endExclusive ?? size;
          if (file.isDirectory ||
              size == null ||
              end == null ||
              start < 0 ||
              start > end ||
              end > size) {
            throw const FileFailure(FileError.invalidRange);
          }
          if (start == end) return;
          final share = await _acquire(token);
          final now = await _inspect(share, full, token);
          if (!now.isFile ||
              now.size != size ||
              (file.modified != null &&
                  file.modified!.microsecondsSinceEpoch !=
                      now.modified.microsecondsSinceEpoch) ||
              (file.remoteId != null &&
                  now.fileId != 0 &&
                  file.remoteId != now.fileId.toString())) {
            throw const FileFailure(FileError.changed);
          }
          var remaining = end - start;
          unawaited(token.whenCancelled.then((_) => resume()));
          await for (final bytes in share.read(full, start, end, token)) {
            if (paused != null && !token.isCancelled) await paused!.future;
            read.check();
            token.throwIfCancelled();
            if (bytes.isEmpty || bytes.length > remaining) {
              throw const FileFailure(FileError.changed);
            }
            remaining -= bytes.length;
            output.add(bytes);
          }
          if (remaining != 0) throw const FileFailure(FileError.changed);
        });
      } catch (error, stack) {
        if (output.hasListener) output.addError(error, stack);
      } finally {
        read.cancel();
        unawaited(output.close());
      }
    }

    output.onListen = () {
      read = RequestScope.linked([scope]);
      pumping = pump();
    };
    output.onPause = () => paused ??= Completer<void>();
    output.onResume = resume;
    output.onCancel = () {
      read.cancel();
      resume();
      return pumping;
    };
    return output.stream;
  }

  @override
  Future<Uint8List> readRange(
    RemoteFile file,
    int start,
    int length,
    RequestScope scope,
  ) async {
    // The base implementation returns empty ranges without opening a stream.
    _lifetime.check();
    return super.readRange(file, start, length, scope);
  }

  @override
  Future<RemoteFile> resolvePlaybackSource(
    String path,
    RequestScope scope,
  ) async {
    _lifetime.check();
    return super.resolvePlaybackSource(path, scope);
  }

  @override
  Future<void> disconnect() => _retirement ?? _close(permanent: false);

  @override
  Future<void> retire() => _retirement ??= _close(permanent: true);

  Future<void> _close({required bool permanent}) async {
    _idle?.cancel();
    _idle = null;
    _lifetime.cancel();
    // Keep the cancelled parent for all future calls, including streams
    // created before retirement but first listened to afterwards.
    if (!permanent) _lifetime = RequestScope();
    final login = _login;
    _login = null;
    if (login == null) return;
    login.token.cancel();
    try {
      await (await login.result).close();
    } catch (_) {
      // Pending logins fail on cancellation. Never forward native details.
    }
  }
}
