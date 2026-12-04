import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/player_cache.dart';

void main() {
  const mb = PlayerCachePolicy.bytesPerMB;

  group('PlayerCachePolicy', () {
    test('keeps small budgets in RAM and splits forward/backward without doubling', () {
      for (final sizeMB in [1, 150, 256]) {
        final plan = PlayerCachePolicy.resolve(
          requestedMB: sizeMB,
          cacheDirectory: '/tmp/unused',
          availableDiskBytes: 20 * 1024 * mb,
        );
        expect(plan.onDisk, isFalse);
        expect(plan.cacheDirectory, isNull);
        expect(plan.totalBytes, sizeMB * mb);
        expect(plan.forwardBytes + plan.backBytes, plan.totalBytes);
        expect(plan.forwardBytes, greaterThan(plan.backBytes));

        final props = plan.toMpvProperties();
        expect(props['cache'], 'yes');
        expect(props['cache-on-disk'], 'no');
        expect(props['demuxer-cache-dir'], '');
        expect(props['demuxer-max-bytes'], '${plan.forwardBytes}');
        expect(props['demuxer-max-back-bytes'], '${plan.backBytes}');
      }
    });

    test('moves large budgets to disk with ordered mpv properties and 512 MB back cap', () {
      final plan = PlayerCachePolicy.resolve(
        requestedMB: 8192,
        cacheDirectory: '/cache/mpv-cache/session-1',
        availableDiskBytes: 20 * 1024 * mb,
      );
      expect(plan.onDisk, isTrue);
      expect(plan.cacheDirectory, '/cache/mpv-cache/session-1');
      expect(plan.totalBytes, 8192 * mb);
      expect(plan.backBytes, 512 * mb);
      expect(plan.forwardBytes, (8192 - 512) * mb);

      final keys = plan.toMpvProperties().keys.toList();
      expect(
        keys.indexOf('demuxer-cache-dir'),
        lessThan(keys.indexOf('cache-on-disk')),
      );
      expect(plan.toMpvProperties()['cache-on-disk'], 'yes');
      expect(
        plan.toMpvProperties()['demuxer-cache-dir'],
        '/cache/mpv-cache/session-1',
      );
    });

    test('caps constructor initialBufferBytes so pre-config RAM stays within threshold', () {
      expect(PlayerCachePolicy.initialBufferBytes(150), 75 * mb);
      expect(PlayerCachePolicy.initialBufferBytes(256), 128 * mb);
      expect(PlayerCachePolicy.initialBufferBytes(8192), 128 * mb);
      expect(PlayerCachePolicy.initialBufferBytes(99999), 128 * mb);
      expect(PlayerCachePolicy.initialBufferBytes(0), mb ~/ 2);
    });

    test('shrinks disk cache to keep 1 GB free and falls back to RAM when space is critical', () {
      // 2.5 GB available -> 1.5 GB usable on disk.
      final shrunk = PlayerCachePolicy.resolve(
        requestedMB: 8192,
        cacheDirectory: '/cache/mpv-cache/session-2',
        availableDiskBytes: 2560 * mb,
      );
      expect(shrunk.onDisk, isTrue);
      expect(shrunk.totalBytes, 1536 * mb);
      expect(shrunk.forwardBytes + shrunk.backBytes, 1536 * mb);

      // 1.2 GB available -> 200 MB usable (<= 256 MB RAM threshold) -> RAM fallback.
      final fallback = PlayerCachePolicy.resolve(
        requestedMB: 8192,
        cacheDirectory: '/cache/mpv-cache/session-3',
        availableDiskBytes: 1224 * mb,
      );
      expect(fallback.onDisk, isFalse);
      expect(fallback.cacheDirectory, isNull);
      expect(fallback.totalBytes, 256 * mb);
      expect(fallback.forwardBytes + fallback.backBytes, 256 * mb);
    });

    test('falls back safely to capped RAM when disk cache directory is unavailable', () {
      final plan = PlayerCachePolicy.resolve(
        requestedMB: 4096,
        cacheDirectory: null,
        availableDiskBytes: 20 * 1024 * mb,
      );
      expect(plan.onDisk, isFalse);
      expect(plan.totalBytes, 256 * mb);
      expect(plan.forwardBytes + plan.backBytes, 256 * mb);
    });
  });

  group('PlayerCacheStorage', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('jellume-mpv-cache-');
    });

    tearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('does not touch disk for small budgets', () async {
      final storage = PlayerCacheStorage(
        rootDirectory: () async => Directory('${tempRoot.path}/mpv-cache'),
        availableBytes: (_) async => throw StateError('should not be queried'),
      );
      final lease = await storage.prepare(requestedMB: 150);
      expect(lease.plan.onDisk, isFalse);
      expect(lease.directory, isNull);
      expect(await Directory('${tempRoot.path}/mpv-cache').exists(), isFalse);
      await lease.release();
    });

    test('isolates active sessions during stale cleanup and deletes on release', () async {
      final cacheRoot = Directory('${tempRoot.path}/mpv-cache');
      await cacheRoot.create(recursive: true);
      final staleDir = Directory('${cacheRoot.path}/session-stale');
      await staleDir.create(recursive: true);
      await File('${staleDir.path}/leftover.bin').writeAsBytes([1, 2, 3]);

      final storage = PlayerCacheStorage(
        rootDirectory: () async => cacheRoot,
        availableBytes: (_) async => 10 * 1024 * mb,
      );
      final leaseA = await storage.prepare(requestedMB: 2048);
      final leaseB = await storage.prepare(requestedMB: 4096);

      expect(leaseA.plan.onDisk, isTrue);
      expect(leaseB.plan.onDisk, isTrue);
      expect(leaseA.directory!.path, isNot(leaseB.directory!.path));
      expect(await leaseA.directory!.exists(), isTrue);
      expect(await leaseB.directory!.exists(), isTrue);

      await storage.cleanupStale();
      expect(await staleDir.exists(), isFalse);
      expect(await leaseA.directory!.exists(), isTrue);
      expect(await leaseB.directory!.exists(), isTrue);

      await leaseA.release();
      await leaseA.release(); // idempotent
      expect(await leaseA.directory!.exists(), isFalse);
      expect(await leaseB.directory!.exists(), isTrue);

      await leaseB.release();
      expect(await leaseB.directory!.exists(), isFalse);
    });

    test('removes empty directory immediately when low disk space forces RAM fallback', () async {
      final cacheRoot = Directory('${tempRoot.path}/mpv-cache');
      final storage = PlayerCacheStorage(
        rootDirectory: () async => cacheRoot,
        availableBytes: (_) async => 512 * mb,
      );
      final lease = await storage.prepare(requestedMB: 4096);
      expect(lease.plan.onDisk, isFalse);
      expect(lease.plan.totalBytes, 256 * mb);
      expect(lease.directory, isNull);
      final entries = await cacheRoot.list().toList();
      expect(entries, isEmpty);
      await lease.release();
    });

    test('falls back safely to capped RAM when root directory creation throws', () async {
      final storage = PlayerCacheStorage(
        rootDirectory: () async => throw const FileSystemException('read-only'),
        availableBytes: (_) async => 10 * 1024 * mb,
      );
      final lease = await storage.prepare(requestedMB: 8192);
      expect(lease.plan.onDisk, isFalse);
      expect(lease.plan.totalBytes, 256 * mb);
      expect(lease.directory, isNull);
      await lease.release();
    });
  });

  test('applyPlayerCachePlan forwards mpv properties in exact order', () async {
    final recorded = <(String, String)>[];
    final plan = PlayerCachePolicy.resolve(
      requestedMB: 1024,
      cacheDirectory: '/cache/mpv-cache/session-9',
      availableDiskBytes: 8192 * mb,
    );
    await applyPlayerCachePlan(
      null,
      plan,
      setProperty: (name, value) async => recorded.add((name, value)),
    );
    expect(recorded, [
      ('cache', 'yes'),
      ('demuxer-cache-dir', '/cache/mpv-cache/session-9'),
      ('cache-on-disk', 'yes'),
      ('demuxer-max-bytes', '${768 * mb}'),
      ('demuxer-max-back-bytes', '${256 * mb}'),
    ]);
  });
}
