import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show compute, mapEquals;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../core/files/file_source.dart';
import '../../core/files/scrape_models.dart';
import '../../core/http_transport.dart';
import '../../core/models.dart';
import '../../core/presentation.dart';
import '../../core/top_shelf.dart';
import '../../l10n/strings.dart';
import '../../player/player_page.dart';
import '../components.dart';
import '../detail.dart';
import '../home.dart';
import '../page_visibility.dart';
import '../theme.dart';
import '../tv_mode.dart';
import 'scrape_pages.dart';

class FileBrowserPage extends StatefulWidget {
  const FileBrowserPage({
    super.key,
    required this.server,
    required this.active,
    required this.bottomInset,
    required this.search,
    this.topShelf,
    this.hiddenEntryLimit = 8192,
  });

  final Server server;
  final bool active;
  final double bottomInset;
  final VoidCallback search;
  final TopShelfPublisher? topShelf;
  // Aggregate retained rows across hidden directories of this browser.
  final int hiddenEntryLimit;

  @override
  State<FileBrowserPage> createState() => _FileBrowserPageState();
}

class _FileBrowserPageState extends State<FileBrowserPage> {
  late final _budget = _DirectoryBudget(widget.hiddenEntryLimit);
  bool library = false;
  bool visited = false;
  late final files = AppScope.read(context).files;
  late int version;

  @override
  void initState() {
    super.initState();
    version = files.libraryVersion(widget.server.id);
    files.addListener(_indexChanged);
  }

  void _indexChanged() {
    final latest = files.libraryVersion(widget.server.id);
    if (version != latest) setState(() => version = latest);
  }

  @override
  void dispose() {
    files.removeListener(_indexChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(FileBrowserPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.server.sameLogin(oldWidget.server)) {
      visited = library = false;
      version = files.libraryVersion(widget.server.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 16),
          child: Glass(
            radius: 28,
            effect: GlassEffect.scrollOverlay,
            padding: const EdgeInsets.all(3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final useLibrary in [false, true])
                  Flexible(
                    child: GlassOptionButton(
                      context.tr(useLibrary ? '媒体库' : '文件'),
                      selected: library == useLibrary,
                      onPressed: () => setState(() {
                        library = useLibrary;
                        visited |= useLibrary;
                      }),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: library ? 1 : 0,
            children: [
              ExcludeFocus(
                excluding: library,
                child: _Directory(
                  key: ObjectKey(widget.server),
                  server: widget.server,
                  active: widget.active && !library,
                  bottomInset: widget.bottomInset,
                  path: '',
                  ancestors: const {},
                  budget: _budget,
                ),
              ),
              if (visited)
                ExcludeFocus(
                  excluding: !library,
                  child: HomePage(
                    key: ValueKey(widget.server.id),
                    libraryVersion: version,
                    topShelf: widget.topShelf,
                    server: widget.server,
                    active: widget.active && library,
                    search: widget.search,
                    bottomInset: widget.bottomInset,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

enum _Order { name, modified, size }

typedef _SortRequest = (List<RemoteFile>, _Order, bool, bool);

// Compute the decoded sort keys once. Large listings run off the UI isolate
// and never capture a BuildContext, credentials or a provider connection.
(List<RemoteFile>, int) _arrange(_SortRequest request) {
  final (files, order, descending, foldersFirst) = request;
  var media = 0;
  final keyed = files.map((file) {
    final group = file.isDirectory
        ? (foldersFirst ? 0 : 1)
        : file.isVideo
        ? 1
        : 2;
    if (group < 2) media++;
    final field = switch (order) {
      _Order.name => null,
      _Order.modified => file.modified?.millisecondsSinceEpoch,
      _Order.size => file.size,
    };
    return (file, group, field, file.name.toLowerCase());
  }).toList();
  keyed.sort((a, b) {
    if (a.$2 != b.$2) return a.$2.compareTo(b.$2);
    final x = a.$3, y = b.$3;
    if ((x == null) != (y == null)) return x == null ? 1 : -1;
    var delta = x?.compareTo(y!) ?? 0;
    if (delta == 0) delta = a.$4.compareTo(b.$4);
    if (delta == 0) delta = a.$1.path.compareTo(b.$1.path);
    return descending ? -delta : delta;
  });
  return (keyed.map((e) => e.$1).toList(growable: false), media);
}

enum _Action {
  open,
  scrape,
  rescrape,
  add,
  remove,
  task,
  play,
  details,
  folderInfo,
}

// Routes share this queue only while they belong to the same browser.
// Visible and disposed routes never count against the retained row budget.
class _DirectoryBudget {
  _DirectoryBudget(this.limit) : assert(limit >= 0);
  final int limit;
  final _hidden = <_DirectoryState, int>{};
  int _used = 0;

  void remove(_DirectoryState page) {
    _used -= _hidden.remove(page) ?? 0;
  }

  void retain(_DirectoryState page) {
    remove(page);
    final rows =
        (page.entries?.length ?? 0) +
        page.counts.length +
        (page.roots?.length ?? 0) +
        page.tasks.length;
    if (rows == 0) return;
    // A single oversized directory cannot fit even after clearing its peers.
    if (rows > limit) {
      page._releaseListing();
      return;
    }
    while (_used + rows > limit) {
      final oldest = _hidden.keys.first;
      remove(oldest);
      oldest._releaseListing();
    }
    _hidden[page] = rows;
    _used += rows;
  }
}

typedef _CardFocus = ({String path, int index, bool menu});

class _Directory extends StatefulWidget {
  const _Directory({
    super.key,
    required this.server,
    required this.active,
    required this.path,
    required this.ancestors,
    required this.budget,
    this.bottomInset = 0,
  });

  final Server server;
  final bool active;
  final String path;
  final _DirectoryBudget budget;
  final Map<String, ModalRoute<dynamic>> ancestors;
  final double bottomInset;

  @override
  State<_Directory> createState() => _DirectoryState();
}

class _DirectoryState extends State<_Directory>
    with PageVisibility<_Directory> {
  static const _gridGap = 12.0;
  static const _bottomGap = 20.0;
  final scroll = ScrollController();
  final _focusAnchor = FocusNode(debugLabel: 'Restored file control');
  String? _anchorPath;
  bool _anchorMenu = false;
  _CardFocus? _focused, _returnFocus;
  double? _returnOffset;
  int _visibility = 0;
  bool _popped = false;
  int _columns = 1;
  double _stride = 0;
  int get _visibleCount =>
      showOther || mediaCount == 0 ? entries?.length ?? 0 : mediaCount;
  final folderAction = FocusNode(debugLabel: 'Folder scan');
  RequestScope? listing, opening;
  String? openingPath, error;
  List<RemoteFile>? entries;
  int mediaCount = 0;
  bool showOther = false;
  Map<String, int> counts = const {};
  Map<String, ScrapeTask> tasks = const {};
  Set<String>? roots;
  bool indexFailed = false;
  int indexVersion = -1;
  int generation = 0;
  bool descending = false;
  _Order order = _Order.name;
  Server get server => widget.server;
  String get path => widget.path;
  bool get root => path.isEmpty;
  bool get current =>
      mounted &&
      isPageActive &&
      server.sameLogin(AppScope.read(context).active);
  late final files = AppScope.read(context).files;

  @override
  bool get pageEnabled => widget.active;

  @override
  void initState() {
    super.initState();
    files.addListener(_changed);
  }

  @override
  void dispose() {
    widget.budget.remove(this);
    files.removeListener(_changed);
    listing?.cancel();
    opening?.cancel();
    _focusAnchor.dispose();
    folderAction.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  void didPop() {
    _popped = true;
    widget.budget.remove(this);
    super.didPop();
  }

  void _releaseListing() {
    if (!mounted || isPageActive) return;
    _returnOffset ??= scroll.hasClients ? scroll.offset : 0;
    _returnFocus ??= _focused;
    _anchorPath = null;
    _focused = null;
    // A retained route may not lay out its offstage slivers until it returns.
    setState(() {
      entries = null;
      mediaCount = 0;
      roots = null;
      counts = const {};
      tasks = const {};
    });
  }

  void _restoreListing(int epoch) {
    final offset = _returnOffset;
    if (offset == null) return;
    final target = _returnFocus;
    bool valid() => current && _visibility == epoch && _returnOffset != null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!valid() || !scroll.hasClients) return;
      final position = scroll.position;
      var destination = offset;
      if (target != null && _visibleCount > 0) {
        // A changed directory or orientation may put this path outside the
        // previous viewport. Use the fixed grid pitch to mount that row.
        final rows = (_visibleCount + _columns - 1) ~/ _columns;
        final top =
            position.maxScrollExtent +
            position.viewportDimension -
            widget.bottomInset -
            _bottomGap -
            (rows - target.index ~/ _columns) * _stride +
            _gridGap;
        if (top < offset ||
            top + _stride - _gridGap > offset + position.viewportDimension) {
          destination = top - (position.viewportDimension - _stride) / 2;
        }
      }
      scroll.jumpTo(destination.clamp(0.0, position.maxScrollExtent));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!valid()) return;
        _returnOffset = null;
        _returnFocus = null;
        if (target == null ||
            !TvMode.of(context) ||
            ModalRoute.isCurrentOf(context) != true) {
          return;
        }
        if (_focusAnchor.context?.mounted == true &&
            _focusAnchor.canRequestFocus) {
          _focusAnchor.requestFocus();
        } else {
          tvRequestFocus(folderAction);
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    });
  }

  @override
  void visibilityChanged(bool active) {
    final epoch = ++_visibility;
    widget.budget.remove(this);
    if (!active) {
      generation++;
      listing?.cancel();
      opening?.cancel();
      listing = opening = null;
      openingPath = null;
      // Tab changes can arrive during build. Eviction may rebuild a sibling.
      scheduleMicrotask(() {
        if (mounted && !_popped && epoch == _visibility && !isPageActive) {
          widget.budget.retain(this);
        }
      });
      return;
    }
    scheduleMicrotask(() {
      if (!current || epoch != _visibility) return;
      _changed(refresh: false);
      if (entries == null && listing == null) {
        _load();
      } else {
        _index();
        if (entries != null) _restoreListing(epoch);
      }
    });
  }

  void _changed({bool refresh = true}) {
    if (!current) return;
    final latest = <String, ScrapeTask>{};
    for (final task in files.tasks) {
      if (task.serverId != server.id ||
          (task.root != path && RemotePath.parent(task.root) != path)) {
        continue;
      }
      if (!latest.containsKey(task.root) ||
          (task.active && !latest[task.root]!.active)) {
        latest[task.root] = task;
      }
    }
    if (!mapEquals(tasks, latest)) setState(() => tasks = latest);
    if (refresh && indexVersion != files.libraryVersion(server.id)) _index();
  }

  Future<void> _index() async {
    final ticket = ++generation;
    indexVersion = files.libraryVersion(server.id);
    try {
      await files.ready();
      if (!current || ticket != generation) return;
      final (nextCounts, nextRoots) = await (
        files.folderCounts(server, path, includeParent: true),
        files.roots(server),
      ).wait;
      if (!current || ticket != generation) return;
      setState(() {
        indexFailed = false;
        counts = nextCounts;
        roots = nextRoots.toSet();
      });
    } catch (_) {
      if (!current || ticket != generation) return;
      setState(() {
        roots = null;
        indexFailed = true;
      });
    }
  }

  String _message(Object e) =>
      e is FileFailure ? e.message : '操作失败，请检查配置和网络后重试';

  Future<void> _load() async {
    if (!current) return;
    listing?.cancel();
    final scope = RequestScope();
    setState(() {
      listing = scope;
      error = null;
    });
    _index();
    try {
      final result = await files.provider(server).listDirectory(path, scope);
      if (!current || scope.cancelled) return;
      await _sort(result, scope: scope);
    } catch (e) {
      if (current && !scope.cancelled) {
        setState(() => error = _message(e));
        if (_returnFocus != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (current &&
                error != null &&
                ModalRoute.isCurrentOf(context) == true) {
              tvRequestFocus(folderAction);
            }
          });
        }
      }
    } finally {
      if (mounted && listing == scope) setState(() => listing = null);
    }
  }

  Future<void> _sort(List<RemoteFile> result, {RequestScope? scope}) async {
    final epoch = _visibility;
    final foldersFirst = AppScope.read(context).flag('sortFoldersSeparately');
    while (current && scope?.cancelled != true) {
      final request = (result, order, descending, foldersFirst);
      final (sorted, media) = result.length > 512
          ? await compute(_arrange, request, debugLabel: 'File directory sort')
          : _arrange(request);
      if (!current || epoch != _visibility || scope?.cancelled == true) return;
      // A refresh can replace the list while a sort from the menu is running.
      if (scope == null && entries != result) return;
      if ((order, descending) != (request.$2, request.$3)) {
        if (scope == null) return;
        continue;
      }
      setState(() {
        entries = sorted;
        mediaCount = media;
        final target = _returnFocus;
        if (target != null && _visibleCount > 0) {
          final found = sorted.indexWhere((f) => f.path == target.path);
          final index = found >= 0 && found < _visibleCount
              ? found
              : math.min(target.index, _visibleCount - 1);
          _anchorPath = sorted[index].path;
          _anchorMenu = target.menu;
          _returnFocus = (
            path: sorted[index].path,
            index: index,
            menu: target.menu,
          );
        }
      });
      _restoreListing(epoch);
      return;
    }
  }

  Future<void> _restore(Future<void> Function() action) async {
    final focus = FocusManager.instance.primaryFocus;
    await action();
    if (!mounted ||
        _returnOffset != null ||
        focus == null ||
        !TvMode.of(context) ||
        focus.hasFocus) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!current || ModalRoute.isCurrentOf(context) != true) return;
      if (focus.context != null && focus.canRequestFocus) {
        tvRequestFocus(focus);
      } else if (folderAction.canRequestFocus) {
        tvRequestFocus(folderAction);
      }
    });
  }

  Future<void> _openDirectory(String target) async {
    if (!current || target == path) return;
    opening?.cancel();
    final navigator = Navigator.of(context);
    final previous = widget.ancestors[target];
    if (previous != null && previous.isActive) {
      navigator.popUntil((r) => r == previous || r.isFirst);
      return;
    }
    final parents = {
      for (final entry in widget.ancestors.entries)
        if (entry.value.isActive && RemotePath.contains(entry.key, target))
          entry.key: entry.value,
      if (RemotePath.contains(path, target)) path: ModalRoute.of(context)!,
    };
    final account = server;
    final budget = widget.budget;
    await navigator.push<void>(
      MaterialPageRoute(
        builder: (_) => _Directory(
          server: account,
          active: true,
          path: target,
          ancestors: parents,
          budget: budget,
        ),
      ),
    );
  }

  Future<void> _video(RemoteFile file, {bool details = false}) async {
    if (!current || opening != null) return;
    final scope = RequestScope();
    setState(() {
      opening = scope;
      openingPath = file.path;
    });
    try {
      final item = await files.registerVideo(server, file, scope);
      if (!current ||
          scope.cancelled ||
          !mounted ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      final account = server;
      final source = item.sources
          .where((s) => s['Path'] == file.path)
          .firstOrNull;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => details
              ? DetailPage(
                  server: account,
                  initial: item,
                  initialSourceId: source?['Id'] as String?,
                )
              : PlayerPage(
                  server: account,
                  item: item,
                  sourceId: source?['Id'] as String?,
                ),
        ),
      );
    } catch (e) {
      if (mounted && current && !scope.cancelled) {
        toast(context, context.tr(_message(e)));
      }
    } finally {
      if (mounted && opening == scope) {
        setState(() {
          opening = null;
          openingPath = null;
        });
      }
    }
  }

  Future<T?> _choose<T>(
    BuildContext trigger,
    String title,
    Map<T, String> options, {
    T? selected,
    String? subtitle,
  }) => sheet<T>(
    context,
    Builder(
      builder: (dialog) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 12),
        children: [
          SheetHeader(title),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 8),
              child: Text(subtitle),
            ),
          if (options.isEmpty)
            TextButton(
              autofocus: TvMode.of(dialog),
              onPressed: () => Navigator.pop(dialog),
              child: Text(dialog.tr('关闭')),
            ),
          for (final entry in options.entries)
            ListTile(
              autofocus:
                  TvMode.of(dialog) &&
                  entry.key == (selected ?? options.keys.first),
              selected: entry.key == selected,
              trailing: entry.key == selected
                  ? const Icon(CupertinoIcons.checkmark)
                  : null,
              title: Text(entry.value),
              onTap: () => Navigator.pop(dialog, entry.key),
            ),
        ],
      ),
    ),
    trigger: trigger,
  );

  Future<void> _sortMenu(BuildContext trigger) async {
    final choice = await _choose(
      trigger,
      context.tr('排序方式'),
      {
        for (final field in _Order.values)
          for (final reverse in [false, true])
            (field, reverse): [
              context.tr(switch (field) {
                _Order.name => '名称',
                _Order.modified => '修改时间',
                _Order.size => '大小',
              }),
              context.tr(reverse ? '降序' : '升序'),
            ].join(' · '),
      },
      selected: (order, descending),
    );
    if (!current || choice == null) return;
    final epoch = _visibility;
    order = choice.$1;
    descending = choice.$2;
    if (entries case final currentEntries?) await _sort(currentEntries);
    if (current && epoch == _visibility && scroll.hasClients) scroll.jumpTo(0);
  }

  Future<void> _menu(BuildContext trigger, [RemoteFile? file]) async {
    final target = file?.path ?? path;
    final folder = file?.isDirectory ?? true;
    final task = tasks[target];
    final pinned = roots?.contains(target) == true;
    final action = await _choose(
      trigger,
      file?.name ?? _title,
      {
        if (folder) ...{
          if (file != null) _Action.open: context.tr('打开文件夹'),
          _Action.scrape: context.tr('刮削此文件夹'),
          if (task == null || task.terminal)
            _Action.rescrape: context.tr('重新刮削此文件夹'),
          if (task != null)
            _Action.task: context.tr(task.terminal ? '查看刮削结果' : '查看刮削任务'),
          if (roots != null)
            if (pinned)
              _Action.remove: context.tr('移出媒体库根目录')
            else
              _Action.add: context.tr('设为媒体库根目录'),
          _Action.folderInfo: context.tr('查看详情'),
        } else if (file!.isVideo) ...{
          _Action.play: context.tr('播放'),
          _Action.details: context.tr('查看详情'),
        },
      },
      subtitle: [
        if (target.isNotEmpty) target,
        if (file != null) _metadata(file),
      ].where((s) => s.isNotEmpty).join('\n'),
    );
    if (action == null || !mounted || !current) return;
    try {
      switch (action) {
        case _Action.open:
          await _openDirectory(target);
        case _Action.play:
          await _video(file!);
        case _Action.details:
          await _video(file!, details: true);
        case _Action.folderInfo:
          if (!trigger.mounted) return;
          final count = counts[target];
          final modified = file?.modified?.toLocal();
          await _choose<void>(
            trigger,
            context.tr('文件夹详情'),
            const {},
            subtitle: [
              '${server.name} · ${server.label}',
              '/$target',
              if (pinned) context.tr('媒体库根目录'),
              if (modified != null)
                MaterialLocalizations.of(context).formatFullDate(modified),
              if (indexFailed)
                context.tr('无法读取媒体库索引')
              else if (roots != null)
                context.tr('已索引 {0} 个视频', [count ?? 0]),
              if (task != null) ...[
                _status(task),
                context.tr('成功 {0} · 失败 {1} · 待确认 {2} · 跳过 {3}', [
                  task.success,
                  task.failed,
                  task.pending,
                  task.skipped,
                ]),
              ],
            ].join('\n'),
          );
        case _Action.scrape:
        case _Action.rescrape:
          await showScrapeSetup(
            context,
            server,
            target,
            rescrape: action == _Action.rescrape,
          );
        case _Action.task:
          await showScrapeTasks(context, taskId: task!.id);
        case _Action.add:
        case _Action.remove:
          if (pinned) {
            if (!await GlassConfirmation.ask(
                  context,
                  title: '移出媒体库根目录',
                  message: '仅移除此目录的根目录设置，远端文件不会被删除。',
                ) ||
                !current) {
              return;
            }
            await files.removeRoot(server, target);
          } else {
            await files.addRoot(server, target);
          }
          if (mounted && current) {
            toast(context, context.tr(pinned ? '已移出媒体库根目录' : '已设为媒体库根目录'));
            await _index();
          }
      }
    } catch (e) {
      if (mounted && current) toast(context, context.tr(_message(e)));
    }
  }

  String get _title => root ? server.name : RemotePath.name(path);

  String _metadata(RemoteFile file) {
    final modified = file.modified?.toLocal();
    final count = counts[file.path];
    return [
      if (file.isDirectory && count != null) context.tr('已索引 {0} 个视频', [count]),
      if (!file.isDirectory && file.size != null)
        file.size! < 1048576
            ? '${file.size} B'
            : formatSize(file.size!.toDouble()),
      if (modified != null &&
          (!file.isDirectory || AppScope.read(context).flag('showFolderTime')))
        MaterialLocalizations.of(context).formatShortDate(modified),
    ].join(' · ');
  }

  String _status(ScrapeTask task) => context.tr(switch (task.status) {
    ScrapeStatus.queued => '等待刮削',
    ScrapeStatus.scanning => '正在扫描',
    ScrapeStatus.scraping => '正在刮削',
    ScrapeStatus.paused => '刮削已暂停',
    ScrapeStatus.completed => '刮削完成',
    ScrapeStatus.partiallyCompleted => '部分刮削完成',
    ScrapeStatus.failed => '刮削失败',
    ScrapeStatus.cancelled => '刮削已取消',
    ScrapeStatus.interrupted => '刮削已中断',
  });

  Widget _button(
    String label,
    IconData icon,
    Future<void> Function(BuildContext) action, {
    FocusNode? focusNode,
  }) => Builder(
    builder: (trigger) => IconButton(
      focusNode: focusNode,
      tooltip: context.tr(label),
      icon: Icon(icon),
      onPressed: () => _restore(() => action(trigger)),
    ),
  );

  Widget _toolbar(bool tv) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Wrap(
      alignment: WrapAlignment.center,
      runSpacing: 6,
      spacing: 8,
      children: [
        GlassActionButton(
          focusNode: folderAction,
          autofocus: !root && tv,
          icon: const Icon(CupertinoIcons.sparkles, size: 18),
          label: Text(context.tr('刮削此文件夹')),
          onPressed: () => showScrapeSetup(context, server, path),
        ),
        Glass(
          effect: GlassEffect.scrolling,
          padding: EdgeInsets.zero,
          child: Wrap(
            children: [
              IconButton(
                tooltip: context.tr('刷新'),
                icon: const Icon(CupertinoIcons.arrow_clockwise),
                onPressed: _load,
              ),
              _button('排序方式', CupertinoIcons.arrow_up_arrow_down, _sortMenu),
              _button(
                '查看刮削任务',
                CupertinoIcons.list_bullet,
                (context) => showScrapeTasks(context),
              ),
              _button('文件夹操作', CupertinoIcons.ellipsis, _menu),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _breadcrumbs() {
    final segments = RemotePath.segments(path);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      reverse: true,
      child: Row(
        children: [
          for (var i = 0; i <= segments.length; i++) ...[
            if (i != 0) const Icon(CupertinoIcons.chevron_right, size: 14),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 200),
              child: TextButton(
                onPressed: i == segments.length
                    ? null
                    : () => _openDirectory(segments.take(i).join('/')),
                child: Text(
                  i == 0 ? server.name : segments[i - 1],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _taskTile(ScrapeTask task) => Glass(
    effect: GlassEffect.scrolling,
    padding: EdgeInsets.zero,
    child: ListTile(
      title: Text(
        [
          _status(task),
          if (task.total > 0) '${task.processed}/${task.total}',
        ].join(' · '),
      ),
      subtitle: task.active
          ? LinearProgressIndicator(value: task.progress)
          : null,
      trailing: const Icon(CupertinoIcons.chevron_right),
      onTap: () => showScrapeTasks(context, taskId: task.id),
    ),
  );

  Widget _card(RemoteFile file, bool tv, int index) {
    void remember(bool focused, bool menu) {
      if (focused) {
        _focused = (path: file.path, index: index, menu: menu);
      } else if (mounted &&
          isPageActive &&
          ModalRoute.isCurrentOf(context) == true &&
          _focused?.path == file.path &&
          _focused?.menu == menu) {
        _focused = null;
      }
    }

    final folder = file.isDirectory;
    final task = tasks[file.path];
    final metadata = _metadata(file);
    final pinned = roots?.contains(file.path) == true;
    final theme = Theme.of(context);
    final color = theme.colorScheme.primary;
    final icon = folder
        ? CupertinoIcons.folder_fill
        : file.isVideo
        ? CupertinoIcons.play_rectangle_fill
        : CupertinoIcons.doc;
    final key = ValueKey(file.path);
    final card = Glass(
      key: tv ? null : key,
      effect: GlassEffect.scrolling,
      accentSurface: true,
      radius: 20,
      padding: EdgeInsets.zero,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Builder(
            builder: (trigger) {
              void more() => _restore(() => _menu(trigger, file));
              void open() {
                if (folder) {
                  _restore(() => _openDirectory(file.path));
                } else if (file.isVideo) {
                  _restore(() => _video(file));
                } else {
                  more();
                }
              }

              final body = InkWell(
                focusNode: !_anchorMenu && file.path == _anchorPath
                    ? _focusAnchor
                    : null,
                onFocusChange: tv ? (value) => remember(value, false) : null,
                borderRadius: BorderRadius.circular(20),
                onTap: open,
                onLongPress: more,
                child: TvFocusHighlight(
                  radius: 20,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          height: 42,
                          child: Row(
                            children: [
                              Icon(icon, color: color, size: tv ? 36 : 30),
                              if (pinned)
                                Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: Icon(
                                    CupertinoIcons.pin_fill,
                                    size: 16,
                                    semanticLabel: context.tr('媒体库根目录'),
                                  ),
                                ),
                              if (openingPath == file.path)
                                const SizedBox.square(
                                  dimension: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Text(
                          file.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: tv ? 19 : 15,
                            height: 1.3,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        if (metadata.isNotEmpty)
                          Text(
                            metadata,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.3,
                              color: secondaryText(context),
                            ),
                          ),
                        if (task != null)
                          Text(
                            _status(task),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.3,
                              color: color,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              );
              if (!tv) return body;
              return CallbackShortcuts(
                bindings: {
                  const SingleActivator(
                    LogicalKeyboardKey.contextMenu,
                    includeRepeats: false,
                  ): more,
                },
                child: TvLongPress(onTap: open, onLongPress: more, child: body),
              );
            },
          ),
          PositionedDirectional(
            top: 0,
            end: 0,
            child: Focus(
              canRequestFocus: false,
              onFocusChange: tv ? (value) => remember(value, true) : null,
              child: _button(
                '更多',
                CupertinoIcons.ellipsis,
                (trigger) => _menu(trigger, file),
                focusNode: _anchorMenu && file.path == _anchorPath
                    ? _focusAnchor
                    : null,
              ),
            ),
          ),
        ],
      ),
    );
    if (!tv) return card;
    return Focus(
      key: key,
      canRequestFocus: false,
      child: TvFocusArtwork(
        radius: 20,
        scale: 1.035,
        includeDescendants: true,
        child: card,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tv = TvMode.of(context);
    final app = AppScope.select(
      context,
      (s) => (s.active, s.flag('showFolderTime')),
    )!;
    if (!server.sameLogin(app.active)) {
      listing?.cancel();
      opening?.cancel();
      if (!root) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              ModalRoute.isCurrentOf(context) == true &&
              !server.sameLogin(AppScope.read(context).active)) {
            Navigator.popUntil(context, (route) => route.isFirst);
          }
        });
      }
      return const SizedBox.shrink();
    }
    if (!isPageActive && _returnOffset != null && entries == null) {
      return const SizedBox.shrink();
    }
    final scale = MediaQuery.textScalerOf(context);
    final height =
        (tv ? 90 : 72) + 2.7 * (scale.scale(tv ? 19 : 15) + scale.scale(13));
    final task = tasks[path];
    final pad = tv ? 24.0 : 14.0;
    final phone = !tv && MediaQuery.sizeOf(context).shortestSide < 600;
    final other = (entries?.length ?? 0) - mediaCount;
    final content = LayoutBuilder(
      builder: (context, bounds) {
        final width = bounds.maxWidth - 2 * pad;
        final columns = width < 240
            ? 1
            : phone
            ? 2
            : math.max(2, (width / (tv ? 265 : 200)).floor());
        _columns = columns;
        _stride = height + _gridGap;
        return CustomScrollView(
          controller: scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            FadingHeaderSliver(
              fadeDistance: 60,
              child: root
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(18, 6, 18, 4),
                      child: GlassHeaderTitle(_title),
                    )
                  : GlassHeader(_title, reserveBackButtonSpace: true),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                pad,
                0,
                pad,
                widget.bottomInset + _bottomGap,
              ),
              sliver: SliverMainAxisGroup(
                slivers: [
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!root) _breadcrumbs(),
                        _toolbar(tv),
                        if (task != null) _taskTile(task),
                        if (roots?.contains(path) == true)
                          Text(
                            context.tr('媒体库根目录'),
                            textAlign: TextAlign.center,
                          ),
                        if (root &&
                            roots != null &&
                            roots!.any((r) => r.isNotEmpty))
                          Wrap(
                            children: [
                              for (final target in roots!)
                                if (target.isNotEmpty)
                                  TextButton.icon(
                                    icon: const Icon(
                                      CupertinoIcons.pin_fill,
                                      size: 16,
                                    ),
                                    label: Text(
                                      target,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    onPressed: () =>
                                        _restore(() => _openDirectory(target)),
                                  ),
                            ],
                          ),
                        if (indexFailed)
                          InlineStatus(
                            StatusKind.error,
                            context.tr('无法读取媒体库索引'),
                            retry: _index,
                          ),
                        if (listing != null) const LinearProgressIndicator(),
                        if (error != null)
                          InlineStatus(
                            StatusKind.error,
                            context.tr(error!),
                            retry: _load,
                          )
                        else if (entries?.isEmpty == true && listing == null)
                          InlineStatus(StatusKind.info, context.tr('此文件夹为空')),
                        if (other > 0 && mediaCount > 0)
                          Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: TextButton.icon(
                              onPressed: () =>
                                  setState(() => showOther = !showOther),
                              icon: Icon(
                                showOther
                                    ? CupertinoIcons.eye_slash
                                    : CupertinoIcons.eye,
                              ),
                              label: Text(
                                context.tr(
                                  showOther ? '隐藏其他文件' : '显示其他文件（{0}）',
                                  [other],
                                ),
                              ),
                            ),
                          ),
                        const SizedBox(height: 10),
                      ],
                    ),
                  ),
                  if (entries != null)
                    SliverGrid.builder(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columns,
                        mainAxisExtent: height,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: _gridGap,
                      ),
                      itemCount: _visibleCount,
                      // Do not capture the list in the retained sliver delegate.
                      itemBuilder: (_, index) {
                        final file = entries?.elementAtOrNull(index);
                        return file == null ? null : _card(file, tv, index);
                      },
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
    final child = tv
        ? TvScrollNavigation(controller: scroll, child: content)
        : RefreshIndicator(onRefresh: _load, child: content);
    return root
        ? child
        : GlassRoutePage.withPinnedBackButton(
            maxWidth: tv ? double.infinity : 1280,
            child: child,
          );
  }
}
