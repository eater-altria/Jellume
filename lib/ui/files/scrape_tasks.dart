part of 'scrape_pages.dart';

String _status(ScrapeStatus status) => switch (status) {
  ScrapeStatus.queued => '排队中',
  ScrapeStatus.scanning => '正在扫描',
  ScrapeStatus.scraping => '正在刮削',
  ScrapeStatus.paused => '已暂停',
  ScrapeStatus.completed => '刮削完成',
  ScrapeStatus.partiallyCompleted => '部分完成',
  ScrapeStatus.failed => '刮削失败',
  ScrapeStatus.cancelled => '已取消',
  ScrapeStatus.interrupted => '已中断',
};

String _resultLabel(ResultKind kind) => switch (kind) {
  ResultKind.success => '成功',
  ResultKind.failed => '失败',
  ResultKind.pending => '待确认',
  ResultKind.skipped => '已跳过',
};

int _count(ScrapeTask task, ResultKind kind) => switch (kind) {
  ResultKind.success => task.success,
  ResultKind.failed => task.failed + task.directoryErrors,
  ResultKind.pending => task.pending,
  ResultKind.skipped => task.skipped,
};

String _summary(BuildContext context, ScrapeTask t) => [
  context.tr(_status(t.status)),
  if (t.progress == null)
    context.tr('已扫描 {0}', [t.scanned])
  else
    '${t.processed} / ${t.total}',
].join(' · ');

class _Tasks extends StatefulWidget {
  const _Tasks(this.id, {this.fromList = false});
  final bool fromList;
  final String? id;
  @override
  State<_Tasks> createState() => _TasksState();
}

class _TasksState extends _PageState<_Tasks> {
  bool loading = true;
  bool unavailable = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      await files.ready();
    } catch (e) {
      if (mounted) {
        failure = _error(context, e);
        unavailable = true;
      }
    }
    if (mounted) {
      setState(() => loading = false);
      restore();
    }
  }

  String source(ScrapeTask t) =>
      files.server(t.serverId)?.name ?? context.tr('来源已移除');

  Widget summary(ScrapeTask t) {
    final resume =
        t.status == ScrapeStatus.paused || t.status == ScrapeStatus.interrupted;
    final local = t.created.toLocal();
    final labels = MaterialLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        heading(source(t)),
        Text(
          '/${t.root}',
          maxLines: widget.id == null ? 2 : null,
          overflow: widget.id == null ? TextOverflow.ellipsis : null,
        ),
        Text(
          '${labels.formatShortDate(local)}  ${labels.formatTimeOfDay(TimeOfDay.fromDateTime(local))}',
        ),
        Text(
          _summary(context, t),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (t.error case final reason?
            when reason.isNotEmpty && (widget.id != null || resume))
          Semantics(
            liveRegion: resume,
            child: Text(
              context.tr(reason),
              style: resume
                  ? TextStyle(color: Theme.of(context).colorScheme.error)
                  : null,
            ),
          ),
        if (t.progress != null)
          LinearProgressIndicator(value: t.progress!.clamp(0.0, 1.0)),
        Text(
          [
            for (final k in ResultKind.values)
              '${context.tr(_resultLabel(k))} ${_count(t, k)}',
          ].join(' · '),
        ),
      ],
    );
  }

  Widget action(String label, Future<void> Function() operation) =>
      OutlinedButton(
        onPressed: busy ? null : () => run(operation),
        child: Text(context.tr(label)),
      );

  List<Widget> details(ScrapeTask t) {
    final service = files;
    final resume =
        t.status == ScrapeStatus.paused || t.status == ScrapeStatus.interrupted;
    return [
      panel([
        summary(t),
        Text(
          [
            context.tr(_kind(t.options.kind)),
            t.options.language,
            context.tr(t.options.recursive ? '包含子目录' : '仅当前目录'),
          ].join(' · '),
        ),
        if (t.active && t.current != null)
          Text(t.current!, maxLines: 2, overflow: TextOverflow.ellipsis),
        if (t.directoryErrors > 0)
          Text(context.tr('无法读取的目录 {0}', [t.directoryErrors])),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            if (t.active) action('暂停', () => service.pause(t.id)),
            if (resume) action('继续', () => service.resume(t.id)),
            if (t.active || resume)
              action('取消任务', () async {
                if (await _confirm(context, context.tr('取消这次刮削？'), '取消任务') &&
                    current) {
                  await service.cancel(t.id);
                }
              }),
            if (t.terminal &&
                !resume &&
                (t.failed > 0 ||
                    t.directoryErrors > 0 ||
                    t.status == ScrapeStatus.failed))
              action('重试失败项', () async {
                final next = await service.retry(t.id);
                if (mounted && current && next.id != t.id) {
                  Navigator.of(context).pushReplacement<void, void>(
                    _routeFor(_Tasks(next.id, fromList: widget.fromList)),
                  );
                }
              }),
            OutlinedButton(
              onPressed: () => showTmdbSettings(context),
              child: Text(context.tr('TMDB 设置')),
            ),
          ],
        ),
      ]),
      panel([
        for (final k in ResultKind.values)
          OutlinedButton(
            onPressed: () => _push(context, _Results(t, k)),
            child: Text('${context.tr(_resultLabel(k))} · ${_count(t, k)}'),
          ),
      ]),
    ];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: files,
    builder: (context, _) {
      final id = widget.id;
      if (unavailable) {
        return page('任务中心', [
          OutlinedButton(
            onPressed: () {
              setState(() {
                unavailable = false;
                failure = null;
                loading = true;
              });
              load();
            },
            child: Text(context.tr('重试')),
          ),
        ]);
      }
      if (loading) return page('任务中心', [const LinearProgressIndicator()]);
      if (id != null) {
        final task = files.task(id);
        return page('任务详情', [
          if (task != null) ...details(task) else Text(context.tr('任务不存在')),
          TextButton(
            onPressed: () {
              if (widget.fromList) {
                Navigator.of(context).pop();
              } else {
                Navigator.of(context)
                    .pushReplacement<void, void>(_routeFor(const _Tasks(null)));
              }
            },
            child: Text(context.tr('全部任务')),
          ),
        ]);
      }
      final tasks = files.tasks;
      return page(
        '任务中心',
        [
          if (tasks.isEmpty) Text(context.tr('暂无刮削任务')),
          OutlinedButton(
            onPressed: () => showTmdbSettings(context),
            child: Text(context.tr('TMDB 设置')),
          ),
        ],
        tail: SliverList.builder(
          itemCount: tasks.length,
          findChildIndexCallback: (key) {
            final i = tasks.indexWhere((t) => ValueKey(t.id) == key);
            return i < 0 ? null : i;
          },
          itemBuilder: (context, i) {
            final task = tasks[i];
            return Padding(
              key: ValueKey(task.id),
              padding: const EdgeInsets.only(bottom: 12),
              child: Glass(
                effect: GlassEffect.scrolling,
                padding: EdgeInsets.zero,
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.all(18),
                  ),
                  onPressed: () =>
                      _push(context, _Tasks(task.id, fromList: true)),
                  child: summary(task),
                ),
              ),
            );
          },
        ),
      );
    },
  );
}

class _Results extends StatefulWidget {
  const _Results(this.task, this.kind);
  final ScrapeTask task;
  final ResultKind kind;
  @override
  State<_Results> createState() => _ResultsState();
}

class _ResultsState extends _PageState<_Results> {
  static const size = 30;
  int offset = 0;
  List<ScrapeResult> rows = [];
  bool more = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (current) fetch(0);
    });
  }

  Future<void> fetch(int start) => run(() async {
    final service = files;
    var data = await service.results(
      widget.task.id,
      widget.kind,
      offset: start,
      limit: size + 1,
    );
    if (!mounted || !current) return;
    if (data.isEmpty && start > 0) {
      start -= size;
      data = await service.results(
        widget.task.id,
        widget.kind,
        offset: start,
        limit: size + 1,
      );
      if (!current) return;
    }
    rows = data.take(size).toList();
    more = data.length > size;
    if (offset != start && scroll.hasClients) scroll.jumpTo(0);
    offset = start;
  });

  Future<void> open(ScrapeResult row) async {
    var changed = false;
    final editor = _Editor(row, widget.task, () => changed = true);
    await _push(context, editor);
    if (current && changed) await fetch(offset);
  }

  Widget pager() => Wrap(
    spacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      if (offset > 0)
        OutlinedButton(
          onPressed: busy ? null : () => fetch(offset - size),
          child: Text(context.tr('上一页')),
        ),
      Text(context.tr('第 {0} 页', [offset ~/ size + 1])),
      if (more)
        OutlinedButton(
          onPressed: busy ? null : () => fetch(offset + size),
          child: Text(context.tr('下一页')),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) => page(
    _resultLabel(widget.kind),
    [
      OutlinedButton(
        onPressed: busy ? null : () => fetch(offset),
        child: Text(context.tr('刷新')),
      ),
      if (rows.isEmpty && !busy) Text(context.tr('暂无结果')),
      if (offset > 0 || more) pager(),
    ],
    tail: SliverList.builder(
      itemCount: rows.length + 1,
      itemBuilder: (context, i) {
        if (i == rows.length) {
          return more || offset > 0 ? pager() : const SizedBox.shrink();
        }
        final r = rows[i];
        return Padding(
          key: ValueKey(r.path),
          padding: const EdgeInsets.only(bottom: 10),
          child: Glass(
            effect: GlassEffect.scrolling,
            padding: EdgeInsets.zero,
            child: ListTile(
              title: Text(r.path.isEmpty ? '/' : r.path),
              subtitle: Text(
                [
                  if (r.locked) context.tr('已锁定'),
                  if (r.error != null) context.tr(r.error!),
                  if (!r.directory) context.tr('查看或纠错') else context.tr('目录'),
                ].join(' · '),
              ),
              onTap: r.directory ? null : () => open(r),
            ),
          ),
        );
      },
    ),
  );
}
