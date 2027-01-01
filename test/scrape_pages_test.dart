import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/file_catalog.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/l10n/catalog.dart';
import 'package:jellume/core/files/metadata_models.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/files/file_media_service.dart';
import 'package:jellume/core/files/scrape_models.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/files/scrape_pages.dart';
import 'package:jellume/ui/mobile_shell.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _Catalog extends Fake implements FileCatalog {
  bool locked = false;
  int? matchedId;
  @override
  Future<String?> itemForPath(String serverId, String path) async =>
      matchedId?.toString();
  @override
  Future<bool> isLocked(String serverId, String path) async => locked;
  @override
  Future<MediaItem> item(String serverId, String itemId) async =>
      MediaItem({'Id': itemId, 'Name': 'Matched film', 'Type': 'Movie'});
}

class _Files extends ChangeNotifier implements FileMediaService {
  @override
  final _Catalog catalog = _Catalog();
  List<int> correctedEpisodes = [];
  int pageCount = 1;
  final searches = <int>[];
  String? failure;
  @override
  Future<void> resume(String id) async {
    if (failure case final message?) throw FormatException(message);
  }

  @override
  Future<List<TmdbCandidate>> search(
    String title,
    MediaKind kind,
    String language,
    RequestScope scope, {
    int? year,
    int page = 1,
    void Function(bool)? onMore,
  }) async {
    searches.add(page);
    onMore?.call(page < pageCount);
    return [
      for (int i = 0; i < (pageCount == 1 ? 1 : 12); i++)
        TmdbCandidate(id: page * 100 + i, kind: kind, title: 'Result $page-$i'),
    ];
  }

  @override
  Future<String> correct(
    ScrapeResult result,
    int tmdbId,
    MediaKind kind,
    RequestScope scope, {
    int? season,
    List<int> episodes = const [],
    bool locked = true,
  }) async {
    correctedEpisodes = episodes;
    catalog.matchedId = tmdbId;
    catalog.locked = locked;
    return tmdbId.toString();
  }

  @override
  Future<void> unlock(ScrapeResult result) async {
    catalog.locked = false;
  }

  @override
  final completed = ValueNotifier<ScrapeTask?>(null);
  @override
  final openTask = ValueNotifier<String?>(null);
  @override
  bool playing = false;
  @override
  void setPlaying(bool value) {
    playing = value;
    notifyListeners();
  }

  @override
  Future<void> ready() async {}
  @override
  bool get hasToken => true;
  @override
  bool get hasPersonalToken => true;
  @override
  bool get hasBundledToken => false;
  @override
  Server? server(String id) => fixtureServer;
  @override
  ScrapeTask? task(String id) => tasks.where((t) => t.id == id).firstOrNull;
  @override
  final tasks = [
    ScrapeTask(
      id: 'job',
      serverId: fixtureServer.id,
      root: 'sample',
      options: const ScrapeOptions(),
      status: ScrapeStatus.scraping,
      created: DateTime(2024),
      total: 50,
      failed: 35,
    ),
  ];
  @override
  Future<List<ScrapeResult>> results(
    String id,
    ResultKind kind, {
    int offset = 0,
    int limit = 50,
  }) async => List.generate(
    35,
    (i) => ScrapeResult(taskId: id, path: 'Movie $i.mp4', kind: kind),
  ).skip(offset).take(limit).toList();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
  @override
  void dispose() {
    completed.dispose();
    openTask.dispose();
    super.dispose();
  }
}

Future<_Files> _mount(
  WidgetTester tester, {
  bool tv = false,
  bool shell = false,
  bool apple = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  final _Files files = _Files();
  final app = AppState(
    await SharedPreferences.getInstance(),
    filesFactory: (_) => files,
  );
  addTearDown(app.dispose);
  final nav = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: tv,
        appleTv: apple,
        lightweightRendering: tv && !apple,
        child: MaterialApp(
          navigatorKey: nav,
          navigatorObservers: [scrapeRouteObserver],
          theme: tv
              ? tvTheme(ThemeData(), lightweightRendering: !apple)
              : ThemeData(),
          builder: (context, child) =>
              ScrapeOverlay(navigator: () => nav.currentState, child: child!),
          home: shell
              ? const MobileShell()
              : Scaffold(
                  body: Builder(
                    builder: (context) => Column(
                      children: [
                        FilledButton(
                          autofocus: true,
                          onPressed: () => showTmdbSettings(context),
                          child: const Text('Token'),
                        ),
                        FilledButton(
                          onPressed: () => showDialog<void>(
                            context: context,
                            builder: (_) =>
                                const AlertDialog(title: Text('Modal')),
                          ),
                          child: const Text('Dialog'),
                        ),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return files;
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      target,
      240,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<_Files> _editor(WidgetTester tester) async {
  final files = await _mount(tester);
  files.openTask.value = 'job';
  await tester.pumpAndSettle();
  await _tap(tester, '失败 · 35');
  await _tap(tester, 'Movie 0.mp4');
  return files;
}

ScrapeTask _job(String id, ScrapeStatus status, {String? error}) => ScrapeTask(
  id: id,
  serverId: fixtureServer.id,
  root: id,
  options: const ScrapeOptions(),
  status: status,
  created: DateTime(2024),
  error: error,
);

void main() {
  test('File source and matching errors have all UI translations', () {
    for (final key in [
      for (final code in FileError.values) FileFailure(code).message,
      for (final issue in MatchIssue.values) MetadataFailure(issue).message,
      '文件服务器',
      '刮削任务',
      '此目录已有刮削任务，请先完成或取消该任务',
    ]) {
      expect(messageCatalog[key], hasLength(3), reason: key);
      expect(messageCatalog[key], everyElement(isNotEmpty), reason: key);
    }
  });
  testWidgets(
    'A new notification replaces an open detail and repeated IDs do not stack',
    (tester) async {
      final files = await _mount(tester);
      files.tasks.add(_job('other', ScrapeStatus.completed));
      for (final id in ['job', 'other', 'other']) {
        files.openTask.value = id;
        await tester.pumpAndSettle();
        expect(files.openTask.value, isNull);
        expect(find.text(id == 'job' ? '/sample' : '/other'), findsOneWidget);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Token'), findsOneWidget);
      expect(find.text('任务详情'), findsNothing);
    },
  );

  testWidgets(
    'All tasks reuses a single list after direct entry and repeated switches',
    (tester) async {
      final files = await _mount(tester);
      files.tasks.add(_job('other', ScrapeStatus.completed));
      files.openTask.value = 'job';
      await tester.pumpAndSettle();
      await _tap(tester, '全部任务');
      for (final path in ['/other', '/sample', '/other']) {
        await _tap(tester, path);
        expect(find.text('任务详情'), findsOneWidget);
        await _tap(tester, '全部任务');
        expect(find.text('任务中心'), findsOneWidget);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Token'), findsOneWidget);
    },
  );

  testWidgets('Suspension reasons and only the known overlap error are shown', (
    tester,
  ) async {
    final files = await _mount(tester);
    const reason = '请检查 TMDB 访问令牌';
    for (final state in [ScrapeStatus.paused, ScrapeStatus.interrupted]) {
      files.tasks.add(_job(state.name, state, error: reason));
      files.openTask.value = state.name;
      await tester.pumpAndSettle();
      expect(find.text(reason), findsOneWidget);
    }
    files.failure = 'private diagnostic';
    await _tap(tester, '继续');
    expect(find.textContaining('private diagnostic'), findsNothing);
    expect(find.text('操作失败，请重试'), findsWidgets);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    const conflict = '此目录已有刮削任务，请先完成或取消该任务';
    files.failure = conflict;
    await _tap(tester, '继续');
    expect(find.text(conflict), findsWidgets);
  });

  testWidgets(
    'Manual episode zero is accepted alone and in a multi-episode file',
    (tester) async {
      final files = await _editor(tester);
      await _tap(tester, '电视剧');
      for (final input in ['0', '0,2']) {
        await tester.enterText(find.byType(TextField).at(0), '1');
        await tester.enterText(find.byType(TextField).at(1), input);
        await tester.enterText(find.byType(TextField).at(2), '123');
        await _tap(tester, '按 ID 匹配');
        await _tap(tester, '确认匹配');
        expect(files.correctedEpisodes, input == '0' ? [0] : [0, 2]);
      }
    },
  );

  testWidgets(
    'Selection alone keeps single-page results and edits invalidate them',
    (tester) async {
      final files = await _editor(tester);
      await _tap(tester, '搜索 TMDB');
      expect(files.searches, [1]);
      expect(find.text('下一页'), findsNothing);
      final field = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '片名',
      );
      final title = tester.widget<TextField>(field).controller!;
      title.selection = const TextSelection.collapsed(offset: 0);
      await tester.pumpAndSettle();
      expect(find.textContaining('Result 1-0'), findsOneWidget);
      title.text = 'Changed';
      await tester.pumpAndSettle();
      expect(find.textContaining('Result 1-0'), findsNothing);
    },
  );

  testWidgets(
    'Search follows the reported last page and reveals its first row',
    (tester) async {
      final files = await _editor(tester);
      files.pageCount = 3;
      await _tap(tester, '搜索 TMDB');
      for (final page in [2, 3]) {
        await _tap(tester, '下一页');
        expect(
          find.textContaining('Result $page-0').hitTestable(),
          findsOneWidget,
        );
      }
      expect(find.text('下一页'), findsNothing);
      await _tap(tester, '上一页');
      expect(files.searches, [1, 2, 3, 2]);
      expect(find.textContaining('Result 2-0').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('Progress avoids dialogs and playback and opens paged failures', (
    tester,
  ) async {
    final files = await _mount(tester);
    final progress = find.textContaining('正在刮削');
    expect(progress, findsOneWidget);
    await tester.tap(find.text('Dialog'));
    await tester.pumpAndSettle();
    expect(progress, findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    files.setPlaying(true);
    await tester.pumpAndSettle();
    expect(progress, findsNothing);
    files.setPlaying(false);
    await tester.pumpAndSettle();
    await tester.tap(progress);
    await tester.pumpAndSettle();
    final failed = find.text('失败 · 35');
    await tester.ensureVisible(failed);
    await tester.tap(failed);
    await tester.pumpAndSettle();
    expect(find.text('Movie 0.mp4'), findsOneWidget);
    await tester.tap(find.text('下一页').first);
    await tester.pumpAndSettle();
    expect(find.text('Movie 30.mp4'), findsOneWidget);
    await tester.tap(find.text('上一页').first);
    await tester.pumpAndSettle();
    expect(find.text('Movie 0.mp4'), findsOneWidget);
  });

  testWidgets(
    'Notification waits for playback, correction persists after unlock',
    (tester) async {
      final files = await _mount(tester);
      files.setPlaying(true);
      files.openTask.value = 'job';
      await tester.pumpAndSettle();
      expect(files.openTask.value, 'job');
      files.setPlaying(false);
      await tester.pumpAndSettle();
      expect(files.openTask.value, isNull);
      Future<void> tap(String label) async {
        final target = find.text(label).last;
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap('失败 · 35');
      await tap('Movie 0.mp4');
      await tester.enterText(find.byType(TextField).first, '123');
      await tap('按 ID 匹配');
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(files.catalog.matchedId, isNull);
      await tap('确认匹配');
      expect(files.catalog.matchedId, 123);
      expect(files.catalog.locked, isTrue);
      await tap('解锁');
      await tap('解锁');
      expect(files.catalog.locked, isFalse);
      expect(find.text('Matched film'), findsOneWidget);
    },
  );

  for (final apple in [false, true]) {
    testWidgets(
      'TV task entry keeps focus through progress and returns to its tab apple=$apple',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(960, 540);
        addTearDown(tester.view.reset);
        final files = await _mount(tester, tv: true, apple: apple, shell: true);
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key, platform: apple ? 'ios' : 'android');
          await tester.pumpAndSettle();
        }

        Future<void> back() async {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }

        final entry = find.byKey(const ValueKey('tv-task-center'));
        final tab = tester
            .widget<TextButton>(find.widgetWithText(TextButton, '服务器'))
            .focusNode!;
        final button = tester.widget<TextButton>(entry).focusNode!;
        expect(tab.hasPrimaryFocus, isTrue);
        await press(LogicalKeyboardKey.arrowDown);
        expect(button.hasFocus, isFalse);
        await press(LogicalKeyboardKey.arrowUp);
        expect(tab.hasPrimaryFocus, isTrue);
        await press(LogicalKeyboardKey.arrowUp);
        expect(button.hasPrimaryFocus, isTrue);
        final before = tester.getRect(entry);
        expect(
          before.bottom,
          lessThanOrEqualTo(
            tester.getRect(find.widgetWithText(TextButton, '服务器')).top,
          ),
        );
        files.tasks[0] = ScrapeTask(
          id: 'job',
          serverId: fixtureServer.id,
          root: 'sample',
          options: const ScrapeOptions(),
          status: ScrapeStatus.completed,
          created: DateTime(2024),
          success: 50,
          total: 50,
        );
        files.completed.value = files.tasks.first;
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 7));
        await tester.pumpAndSettle();
        expect(button.hasPrimaryFocus, isTrue);
        expect(tester.getRect(entry).center.dy, before.center.dy);
        await press(LogicalKeyboardKey.arrowDown);
        expect(tab.hasPrimaryFocus, isTrue);
        expect(entry, findsNothing);
        await press(LogicalKeyboardKey.arrowUp);
        expect(button.hasPrimaryFocus, isTrue);
        await press(
          apple ? LogicalKeyboardKey.enter : LogicalKeyboardKey.select,
        );
        expect(find.text('任务中心'), findsOneWidget);
        expect(entry, findsNothing);
        await back();
        expect(button.hasPrimaryFocus, isTrue);
        await back();
        expect(tab.hasPrimaryFocus, isTrue);
        expect(entry, findsNothing);
        await press(LogicalKeyboardKey.arrowRight);
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '搜索'))
              .focusNode!
              .hasPrimaryFocus,
          isTrue,
        );
      },
    );

    testWidgets(
      'TV progress avoids focused controls on child pages apple=$apple',
      (tester) async {
        final files = await _mount(tester, tv: true, apple: apple);
        final nav = Navigator.of(tester.element(find.text('Token')));
        final first = FocusNode(), last = FocusNode();
        addTearDown(first.dispose);
        addTearDown(last.dispose);
        nav.push<void>(
          MaterialPageRoute(
            builder: (context) => Scaffold(
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Align(
                    alignment: Alignment.topRight,
                    child: TextButton(
                      autofocus: true,
                      focusNode: first,
                      onPressed: () {},
                      child: const Text('First'),
                    ),
                  ),
                  TextButton(
                    focusNode: last,
                    onPressed: () {},
                    child: const Text('Last'),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final hint = find.byKey(const ValueKey('tv-task-hint'));
        expect(first.hasPrimaryFocus, isTrue);
        expect(
          tester.getRect(hint).top,
          greaterThan(tester.getRect(find.text('First')).bottom),
        );
        await tester.sendKeyEvent(
          LogicalKeyboardKey.arrowDown,
          platform: apple ? 'ios' : 'android',
        );
        await tester.pumpAndSettle();
        expect(last.hasPrimaryFocus, isTrue);
        expect(
          tester.getRect(hint).bottom,
          lessThan(tester.getRect(find.text('Last')).top),
        );
        files.setPlaying(true);
        await tester.pumpAndSettle();
        expect(hint, findsNothing);
        files.setPlaying(false);
        await tester.pumpAndSettle();
        expect(last.hasPrimaryFocus, isTrue);
        expect(hint, findsOneWidget);
        showDialog<void>(
          context: tester.element(find.text('Last')),
          builder: (_) => const AlertDialog(title: Text('Modal')),
        );
        await tester.pumpAndSettle();
        expect(hint, findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(hint, findsOneWidget);
        expect(last.hasPrimaryFocus, isTrue);
        files.tasks[0] = _job('job', ScrapeStatus.completed);
        files.completed.value = files.tasks.first;
        await tester.pumpAndSettle();
        expect(find.textContaining('刮削完成'), findsOneWidget);
        await tester.pump(const Duration(seconds: 7));
        await tester.pumpAndSettle();
        expect(hint, findsNothing);
        expect(last.hasPrimaryFocus, isTrue);
      },
    );

    testWidgets('Token keyboard and focus return on TV apple=$apple', (
      tester,
    ) async {
      await _mount(tester, tv: true, apple: apple);
      Future<void> select() async {
        await tester.sendKeyEvent(
          apple ? LogicalKeyboardKey.enter : LogicalKeyboardKey.select,
          platform: apple ? 'ios' : 'android',
        );
        await tester.pumpAndSettle();
      }

      final trigger = FocusManager.instance.primaryFocus;
      await select();
      final field = FocusManager.instance.primaryFocus;
      expect(
        tester
            .widget<TvKeyboardTarget>(find.byType(TvKeyboardTarget))
            .sensitive,
        isTrue,
      );
      await select();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(field));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(trigger));
    });
  }
}
