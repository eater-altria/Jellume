import 'dart:async';
import 'dart:collection';

import 'package:dart_smb2/dart_smb2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/smb_provider.dart';
import 'package:jellume/core/http_transport.dart';

const _size = (1 << 33) + 17;
final _time = DateTime.utc(2026);

Smb2Stat _info({bool folder = false, int attributes = 0}) => Smb2Stat(
  type: folder ? Smb2FileType.directory : Smb2FileType.file,
  size: folder ? 0 : _size,
  modified: _time,
  created: _time,
  accessed: _time,
  changed: _time,
  attributes: attributes,
  fileId: 123,
);

class _Listing extends ListBase<Smb2DirEntry> {
  _Listing(this.length, {this.onBatch});
  @override
  final int length;
  final void Function()? onBatch;
  final batches = <int>[];

  @override
  set length(int value) => throw UnsupportedError('read-only');

  @override
  Smb2DirEntry operator [](int index) {
    RangeError.checkValidIndex(index, this);
    return Smb2DirEntry(
      name: index == 2048 ? 'link' : '电影 $index.mp4',
      stat: _info(attributes: index == 2048 ? 0x400 : 0),
    );
  }

  @override
  void operator []=(int index, Smb2DirEntry value) =>
      throw UnsupportedError('read-only');

  @override
  List<Smb2DirEntry> sublist(int start, [int? end]) {
    batches.add((end ?? length) - start);
    onBatch?.call();
    return super.sublist(start, end);
  }
}

class _Share implements SmbShare {
  List<Smb2DirEntry>? listing;
  final paths = <String>[];
  final reads = <(String, int, int)>[];
  final tokens = <Smb2CancelToken>[];
  bool closed = false;
  bool short = false;
  bool block = false;
  final started = Completer<void>();

  @override
  Future<Smb2Stat> stat(String path, Smb2CancelToken token) async {
    paths.add(path);
    return _info(
      folder: !path.endsWith('.mp4'),
      attributes: path.endsWith('link') ? 0x400 : 0,
    );
  }

  @override
  Future<List<Smb2DirEntry>> list(String path, Smb2CancelToken token) async {
    paths.add(path);
    if (listing case final entries?) return entries;
    return [
      for (final name in ['..', 'a/b', r'a\b', 'x:stream', '%2f', 'movie.mp4'])
        Smb2DirEntry(name: name, stat: _info()),
      Smb2DirEntry(name: 'link', stat: _info(folder: true, attributes: 0x400)),
    ];
  }

  @override
  Stream<List<int>> read(
    String path,
    int start,
    int end,
    Smb2CancelToken token,
  ) async* {
    reads.add((path, start, end));
    tokens.add(token);
    if (!started.isCompleted) started.complete();
    if (block) {
      await token.whenCancelled;
      token.throwIfCancelled();
    }
    for (var n = start; n < end - (short ? 1 : 0); n++) {
      yield [n & 255];
    }
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

Matcher _failure(FileError code) =>
    throwsA(isA<FileFailure>().having((e) => e.code, 'code', code));

void main() {
  late _Share share;
  late FileConnection connection;
  late SmbProvider provider;
  late RequestScope scope;
  setUp(() {
    scope = RequestScope();
    share = _Share();
    connection = FileConnection.smb(
      host: 'nas.invalid',
      port: 5445,
      share: 'Media',
      root: 'Root',
      guest: true,
    );
    provider = SmbProvider.withConnector(connection, (_, _) async => share);
  });
  tearDown(() => provider.disconnect());

  test(
    'large listings preserve order and filter links across batches',
    () async {
      final listing = _Listing(4100);
      share.listing = listing;
      final result = await provider.listDirectory('中文', scope);
      expect(listing.batches, [2048, 2048, 4]);
      expect(result, hasLength(4099));
      expect(result[2047].path, '中文/电影 2047.mp4');
      expect(result[2048].path, '中文/电影 2049.mp4');
      expect(result.last.path, '中文/电影 4099.mp4');
    },
  );

  test(
    'cancelled and oversized listings never expose a truncated scan',
    () async {
      final oversized = _Listing(100001);
      share.listing = oversized;
      await expectLater(
        provider.listDirectory('', scope),
        _failure(FileError.tooLarge),
      );
      expect(oversized.batches, isEmpty);
      final cancelled = _Listing(10000, onBatch: scope.cancel);
      share.listing = cancelled;
      await expectLater(
        provider.listDirectory('', scope),
        throwsA(isA<Cancelled>()),
      );
      expect(cancelled.batches, [2048]);
    },
  );

  testWidgets('only an idle pool expires and a later lookup logs in again', (
    tester,
  ) async {
    // The blocking read's completer must belong to the widget test clock.
    share = _Share();
    scope = RequestScope();
    var logins = 0;
    provider = SmbProvider.withConnector(connection, (_, _) async {
      logins++;
      return share;
    });
    final file = await provider.stat('Test.mp4', scope);
    share.block = true;
    final stream = provider
        .openRead(file, scope, endExclusive: 1)
        .listen((_) {});
    await tester.pump();
    expect(share.started.isCompleted, isTrue);
    await tester.pump(const Duration(minutes: 3));
    expect(share.closed, isFalse);
    await stream.cancel();
    await tester.pump(const Duration(minutes: 1));
    await provider.stat('Test.mp4', scope);
    expect(logins, 1);
    await tester.pump(const Duration(minutes: 2));
    expect(share.closed, isTrue);
    share = _Share();
    await provider.stat('Test.mp4', scope);
    expect(logins, 2);
    await provider.disconnect();
  });

  test(
    'only safe children are exposed and reparse ancestors are blocked',
    () async {
      final entries = await provider.listDirectory('影片 中文', scope);
      expect(entries.single.path, '影片 中文/movie.mp4');
      expect(share.paths.last, 'Root/影片 中文');
      for (final path in [
        '../x',
        '../',
        '%2e%2e/x',
        r'a\x',
        'file:stream',
        'link/movie.mp4',
        'a./x',
      ]) {
        await expectLater(
          provider.stat(path, scope),
          _failure(FileError.unsafePath),
        );
      }
      expect(share.paths, isNot(contains('Root/link/movie.mp4')));
    },
  );

  test('concurrent absolute ranges beyond 4 GiB and at EOF', () async {
    final file = await provider.resolvePlaybackSource('movie.mp4', scope);
    final bytes = await Future.wait([
      provider.readRange(file, _size - 3, 3, scope),
      provider.readRange(file, 255, 3, scope),
    ]);
    expect(bytes, [
      [14, 15, 16],
      [255, 0, 1],
    ]);
    expect(
      share.reads,
      unorderedEquals([
        ('Root/movie.mp4', _size - 3, _size),
        ('Root/movie.mp4', 255, 258),
      ]),
    );
    expect(
      await provider.openRead(file, scope, start: _size).toList(),
      isEmpty,
    );
    await expectLater(
      provider.openRead(file, scope, start: 2, endExclusive: 1).drain<void>(),
      _failure(FileError.invalidRange),
    );
    expect(share.reads, hasLength(2));
  });

  test(
    'reject an in-place change within the same millisecond before reading',
    () async {
      final current = await provider.stat('movie.mp4', scope);
      final stale = RemoteFile(
        path: current.path,
        isDirectory: false,
        size: current.size,
        remoteId: current.remoteId,
        modified: current.modified!.add(const Duration(microseconds: 1)),
      );
      expect(stale.fingerprint, isNot(current.fingerprint));
      await expectLater(
        provider.readRange(stale, 3, 2, scope),
        _failure(FileError.changed),
      );
      expect(share.reads, isEmpty);
    },
  );

  test(
    'retirement cancels active work and permanently rejects old references',
    () async {
      var logins = 0;
      provider = SmbProvider.withConnector(connection, (_, _) async {
        logins++;
        return share;
      });
      final file = await provider.stat('movie.mp4', scope);
      final delayed = provider.openRead(file, scope, endExclusive: 1);
      share.block = true;
      final cancelled = throwsA(isA<Cancelled>());
      final active = expectLater(
        provider.readRange(file, 0, 1, scope),
        cancelled,
      );
      await share.started.future;
      await provider.retire();
      await active;
      expect(share.closed, isTrue);
      expect(share.tokens.single.isCancelled, isTrue);
      expect(scope.cancelled, isFalse);
      await provider.disconnect();
      await provider.retire();
      await expectLater(delayed.drain<void>(), cancelled);
      await expectLater(provider.connect(scope), cancelled);
      await expectLater(provider.authenticate(scope), cancelled);
      await expectLater(provider.testConnection(scope), cancelled);
      await expectLater(provider.listShares(scope), cancelled);
      await expectLater(provider.listDirectory('', scope), cancelled);
      await expectLater(provider.stat(file.path, scope), cancelled);
      await expectLater(
        provider.resolvePlaybackSource(file.path, scope),
        cancelled,
      );
      await expectLater(provider.readRange(file, 0, 0, scope), cancelled);
      await expectLater(provider.readRange(file, 0, 1, scope), cancelled);
      expect(logins, 1);
      expect(share.reads, hasLength(1));
    },
  );

  test('retirement closes a late login without publishing the share', () async {
    final pending = Completer<SmbShare>();
    final started = Completer<Smb2CancelToken>();
    provider = SmbProvider.withConnector(connection, (_, token) {
      started.complete(token);
      return pending.future;
    });
    final login = expectLater(
      provider.connect(scope),
      throwsA(isA<Cancelled>()),
    );
    final token = await started.future;
    final shutdown = provider.retire();
    expect(token.isCancelled, isTrue);
    pending.complete(share);
    await shutdown;
    await login;
    expect(share.closed, isTrue);
    await expectLater(provider.connect(scope), throwsA(isA<Cancelled>()));
  });

  test('ordinary disconnect permits a new session until retirement', () async {
    final replacement = _Share();
    var attempts = 0;
    provider = SmbProvider.withConnector(
      connection,
      (_, _) async => ++attempts == 1 ? share : replacement,
    );
    final file = await provider.stat('movie.mp4', scope);
    await provider.disconnect();
    expect(share.closed, isTrue);
    expect(await provider.readRange(file, 42, 2, scope), [42, 43]);
    expect(replacement.reads, hasLength(1));
    await provider.retire();
    expect(replacement.closed, isTrue);
    await expectLater(provider.connect(scope), throwsA(isA<Cancelled>()));
    expect(attempts, 2);
  });

  test('reject changed file and premature EOF', () async {
    const stale = RemoteFile(path: 'movie.mp4', isDirectory: false, size: 20);
    await expectLater(
      provider.readRange(stale, 0, 1, scope),
      _failure(FileError.changed),
    );
    expect(share.reads, isEmpty);
    final file = await provider.stat('movie.mp4', scope);
    share.short = true;
    await expectLater(
      provider.readRange(file, 0, 5, scope),
      _failure(FileError.changed),
    );
  });

  test('one cancelled waiter leaves the shared login alive', () async {
    final login = Completer<SmbShare>();
    var count = 0;
    late Smb2CancelToken loginToken;
    late String address;
    provider = SmbProvider.withConnector(connection, (host, token) {
      count++;
      address = host;
      loginToken = token;
      return login.future;
    });
    final cancelled = expectLater(
      provider.connect(scope),
      throwsA(isA<Cancelled>()),
    );
    final other = provider.connect(RequestScope());
    scope.cancel();
    await cancelled;
    expect(loginToken.isCancelled, isFalse);
    login.complete(share);
    await other;
    expect(count, 1);
    expect(address, 'nas.invalid:5445');
  });

  test(
    'cancel last waiter, dispose late pool and reconnect independently',
    () async {
      final login = Completer<SmbShare>();
      late Smb2CancelToken loginToken;
      final next = _Share();
      provider = SmbProvider.withConnector(connection, (host, token) {
        loginToken = token;
        return login.isCompleted ? Future.value(next) : login.future;
      });
      final cancelled = expectLater(
        provider.connect(scope),
        throwsA(isA<Cancelled>()),
      );
      scope.cancel();
      await cancelled;
      expect(loginToken.isCancelled, isTrue);
      login.complete(share);
      await provider.connect(RequestScope());
      expect(share.closed, isTrue);
      expect(next.closed, isFalse);
      await provider.disconnect();
      expect(next.closed, isTrue);
    },
  );

  test(
    'cancel during native read by scope, subscription or disconnect',
    () async {
      for (final mode in ['scope', 'listener', 'disconnect']) {
        share = _Share()..block = true;
        final local = RequestScope();
        final file = await provider.stat('movie.mp4', local);
        final stream = provider.openRead(file, local, endExclusive: 100);
        if (mode == 'listener') {
          final sub = stream.listen((_) => fail('unexpected data'));
          await share.started.future;
          await sub.cancel();
        } else {
          final done = expectLater(
            stream.drain<void>(),
            throwsA(isA<Cancelled>()),
          );
          await share.started.future;
          if (mode == 'scope') {
            local.cancel();
          } else {
            await provider.disconnect();
          }
          await done;
        }
        expect(share.tokens.single.isCancelled, isTrue);
        await provider.disconnect();
      }
    },
  );

  test('failed login is redacted and retries use a fresh connection', () async {
    var attempts = 0;
    provider = SmbProvider.withConnector(
      FileConnection.smb(
        host: 'fd00::1',
        port: 5445,
        share: 'Media',
        username: 'fixture',
      ),
      (host, token) async {
        if (host != '[fd00::1]:5445') {
          throw StateError('incorrect IPv6 authority');
        }
        if (++attempts == 1) {
          throw const Smb2Exception('private path', type: Smb2ErrorType.auth);
        }
        return share;
      },
    );
    await expectLater(
      provider.connect(scope),
      _failure(FileError.authentication),
    );
    await provider.connect(scope);
    expect(attempts, 2);
  });

  test(
    'pausing bounds read-ahead and a paused stream can be cancelled',
    () async {
      final file = await provider.stat('movie.mp4', scope);
      final first = Completer<void>();
      late StreamSubscription<List<int>> sub;
      sub = provider.openRead(file, scope, endExclusive: 100).listen((chunk) {
        sub.pause();
        first.complete();
      });
      await first.future;
      await sub.cancel();
      expect(share.tokens.single.isCancelled, true);
    },
  );

  const host = String.fromEnvironment('FILE_TEST_HOST');
  test(
    'Samba fixture enumerates shares and reads independent ranges',
    () async {
      provider = SmbProvider(
        FileConnection.smb(
          host: host,
          port: 5445,
          share: 'Media',
          username: 'fixture',
          password: 'fixture-pass',
        ),
      );
      expect(await provider.listShares(scope), contains('Media'));
      await provider.testConnection(scope);
      // STRESS=1 creates a sparse file with "end" at offset 2^32.
      final root = await provider.listDirectory('', scope);
      final large = root.where((file) => file.name == 'large.bin').firstOrNull;
      if (const bool.fromEnvironment('FILE_TEST_STRESS')) {
        expect(
          large,
          isNotNull,
          reason: 'Start the Samba fixture with STRESS=1',
        );
        final watch = Stopwatch()..start();
        final many = await provider.listDirectory('many', scope);
        watch.stop();
        expect(many, hasLength(10000));
        expect(
          many.map((f) => f.name),
          containsAll(['00000.bin', '09999.bin']),
        );
        // ignore: avoid_print
        print('DIRECTORY_BENCH smb 10000 ${watch.elapsedMicroseconds} us');
      }
      if (large != null) {
        const boundary = 1 << 32;
        expect(large.size, boundary + 3);
        final reads = await Future.wait([
          provider.readRange(large, boundary - 2, 5, scope),
          provider.readRange(large, boundary, 3, scope),
          provider.readRange(large, boundary + 1, 2, scope),
        ]);
        expect(reads[0], [0, 0, ...'end'.codeUnits]);
        expect(reads[1], 'end'.codeUnits);
        expect(reads[2], 'nd'.codeUnits);
      }
      final files = await provider.listDirectory('影片 中文', scope);
      await expectLater(
        provider.listDirectory('denied', scope),
        _failure(FileError.permission),
      );
      expect(files.map((e) => e.name), contains('Film.2024.zh.srt'));
      final video = files.singleWhere((e) => e.name == 'Film.2024.mp4');
      final size = video.size!;
      expect(size, greaterThan(64));
      final edge = await provider.stat('edge/中文 #100% + &.bin', scope);
      expect(await provider.readRange(edge, 65533, 4, scope), [
        253,
        254,
        255,
        33,
      ]);
      final zero = await provider.stat('edge/zero.bin', scope);
      expect(await provider.openRead(zero, scope).toList(), isEmpty);
      final offsets = [size - 17, 4, size ~/ 2];
      final chunks = await Future.wait([
        for (final offset in offsets)
          provider.readRange(video, offset, 17, scope),
      ]);
      expect(String.fromCharCodes(chunks[1].take(4)), 'ftyp');
      for (var i = 0; i < offsets.length; i++) {
        final start = offsets[i] - 2;
        expect(
          (await provider.readRange(video, start, 19, scope)).skip(2),
          chunks[i],
        );
      }
      await provider.disconnect();
      expect(await provider.readRange(video, 4, 17, scope), chunks[1]);
    },
    skip: host != '127.0.0.1',
  );
  for (final mistake in [FileError.authentication, FileError.missingShare]) {
    test('Samba fixture distinguishes ${mistake.name}', () async {
      provider = SmbProvider(
        FileConnection.smb(
          host: host,
          port: 5445,
          share: mistake == FileError.missingShare ? 'NoSuchFixture' : 'Media',
          username: 'fixture',
          password: mistake == FileError.authentication
              ? 'bad-fixture'
              : 'fixture-pass',
        ),
      );
      await expectLater(provider.testConnection(scope), _failure(mistake));
    }, skip: host != '127.0.0.1');
  }
}
