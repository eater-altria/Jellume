import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/scrape_models.dart';
import 'package:jellume/core/files/scrape_notifications.dart';
import 'package:jellume/l10n/strings.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('app.altriayu.jellume/scrape');
  const strings = AppStrings.source;
  final calls = <MethodCall>[];
  final opened = <String>[];
  var expired = 0;
  late ScrapeNotifications alerts;

  ScrapeTask task(
    ScrapeStatus status, {
    String id = 'job',
    int done = 0,
    int total = 10,
    int failed = 0,
    int pending = 0,
    int skipped = 0,
    int directoryErrors = 0,
  }) => ScrapeTask(
    id: id,
    serverId: 'private-server',
    root: 'private-folder',
    options: const ScrapeOptions(),
    status: status,
    created: DateTime.utc(2026),
    scanned: 10,
    total: total,
    failed: failed,
    pending: pending,
    skipped: skipped,
    directoryErrors: directoryErrors,
    success: done,
    current: 'private-file',
    error: 'private-error',
  );

  Future<void> send(String name, String value) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(name, value)),
      (_) {},
    );
  }

  setUp(() {
    calls.clear();
    opened.clear();
    expired = 0;
    alerts = ScrapeNotifications(
      onOpen: opened.add,
      onExpired: () => expired++,
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'initialize') return 'cold';
      if (call.method == 'begin') return true;
      return null;
    });
  });

  tearDown(() {
    alerts.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test(
    'cold and running taps, phase changes, throttling and private payloads',
    () async {
      await alerts.initialize();
      await alerts.initialize();
      await send('open', 'warm');
      expect(opened, ['cold', 'warm']);
      final scan = task(ScrapeStatus.scanning);
      expect(await alerts.begin(scan, strings), isTrue);
      expect(await alerts.begin(scan, strings), isTrue);
      await alerts.progress(scan, strings);
      await alerts.progress(task(ScrapeStatus.scraping), strings);
      await alerts.progress(task(ScrapeStatus.scraping, done: 1), strings);
      final done = task(ScrapeStatus.partiallyCompleted, done: 9);
      await alerts.finish(done, strings);
      await alerts.finish(done, strings);
      await alerts.progress(scan, strings);
      expect(calls.map((c) => c.method), [
        'initialize',
        'begin',
        'progress',
        'finish',
      ]);
      expect((calls.last.arguments as Map)['title'], '媒体刮削部分完成');
      for (final call in calls) {
        expect(call.arguments.toString(), isNot(contains('private-')));
      }
    },
  );

  test(
    'old expiry cannot interrupt a new run and disposal clears the lease',
    () async {
      final scan = task(ScrapeStatus.scanning);
      await alerts.begin(scan, strings);
      final first = (calls.last.arguments as Map)['run'] as String;
      await alerts.clear(scan.id);
      await alerts.begin(scan, strings);
      final second = (calls.last.arguments as Map)['run'] as String;
      await send('expired', first);
      expect(expired, 0);
      await send('expired', second);
      await send('expired', second);
      expect(expired, 1);
      await alerts.finish(task(ScrapeStatus.completed), strings);
      expect(calls.last.method, 'begin');
      await alerts.begin(scan, strings);
      alerts.dispose();
      expect(calls.last.method, 'clear');
      expect(await alerts.begin(scan, strings), isFalse);
    },
  );

  test(
    'scanning counts files separately and scraping reports real results',
    () async {
      await alerts.begin(task(ScrapeStatus.scanning, total: 7), strings);
      final scan = calls.last.arguments as Map;
      expect(scan['body'], '已扫描 10 个文件 · 发现 7 个视频');
      expect(scan['total'], 0);
      await alerts.progress(
        task(
          ScrapeStatus.scraping,
          total: 7,
          done: 2,
          failed: 1,
          pending: 1,
          skipped: 1,
          directoryErrors: 1,
        ),
        strings,
      );
      final scrape = calls.last.arguments as Map;
      expect(scrape['done'], 5);
      expect(scrape['total'], 7);
      expect(
        scrape['body'],
        '71% · 已处理 5 / 7 · 成功 2 · 失败 1 · 待确认 1 · 跳过 1 · 目录错误 1',
      );
    },
  );

  test('zero videos never shows a fabricated percentage', () async {
    await alerts.begin(task(ScrapeStatus.scraping, total: 0), strings);
    expect((calls.last.arguments as Map)['body'], isNot(contains('%')));
  });

  test(
    'clear removes terminal results without interrupting another run',
    () async {
      for (final status in [
        ScrapeStatus.completed,
        ScrapeStatus.partiallyCompleted,
        ScrapeStatus.failed,
      ]) {
        await alerts.begin(task(ScrapeStatus.scanning), strings);
        await alerts.finish(task(status), strings);
        expect(calls.last.method, 'finish');
        await alerts.begin(task(ScrapeStatus.scanning, id: 'next'), strings);
        final run = (calls.last.arguments as Map)['run'];
        await alerts.clear('job');
        expect(calls.last.method, 'clear');
        expect(calls.last.arguments, {'id': 'job', 'run': null});
        await alerts.progress(task(ScrapeStatus.scraping, id: 'next'), strings);
        expect(calls.last.method, 'progress');
        expect((calls.last.arguments as Map)['run'], run);
        await alerts.clear('next');
      }
    },
  );

  testWidgets('throttle sends the latest counts and drops cancelled updates', (
    tester,
  ) async {
    await alerts.begin(task(ScrapeStatus.scraping), strings);
    await alerts.progress(task(ScrapeStatus.scraping, done: 1), strings);
    await alerts.progress(task(ScrapeStatus.scraping, done: 2), strings);
    await tester.pump(const Duration(seconds: 1));
    expect(calls.last.method, 'progress');
    expect((calls.last.arguments as Map)['done'], 2);
    await alerts.progress(task(ScrapeStatus.scraping, done: 3), strings);
    await alerts.clear('job');
    await tester.pump(const Duration(seconds: 1));
    expect(calls.last.method, 'clear');
  });

  test('clearing during initialization prevents a late start', () async {
    final initialized = Completer<String?>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'initialize') return initialized.future;
      return null;
    });
    final pending = alerts.begin(task(ScrapeStatus.scanning), strings);
    await alerts.clear('job');
    initialized.complete(null);
    expect(await pending, isFalse);
    expect(calls.map((c) => c.method), ['initialize', 'clear']);
  });

  test(
    'unavailable or restricted native execution falls back to foreground',
    () async {
      messenger.setMockMethodCallHandler(channel, null);
      expect(await alerts.begin(task(ScrapeStatus.scanning), strings), isFalse);
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => throw PlatformException(code: 'restricted'),
      );
      expect(
        await alerts.begin(task(ScrapeStatus.scanning, id: 'next'), strings),
        isFalse,
      );
      await alerts.finish(task(ScrapeStatus.failed, id: 'next'), strings);
    },
  );
}
