part of 'scrape_pages.dart';

class _Token extends StatefulWidget {
  const _Token();
  @override
  State<_Token> createState() => _TokenState();
}

class _TokenState extends _PageState<_Token> {
  final token = TextEditingController();
  bool ready = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (current) load();
    });
  }

  Future<void> load() => run(() async {
    await files.ready();
    ready = true;
  });

  Future<void> clearPersonal() async {
    if (busy || !current || !files.hasPersonalToken) return;
    final question = files.hasBundledToken
        ? '清除个人令牌并恢复使用应用提供的令牌？'
        : '清除 TMDB 访问令牌？';
    if (!await _confirm(context, context.tr(question), '清除') ||
        !current ||
        !files.hasPersonalToken) {
      return;
    }
    await save(clear: true);
  }

  Future<void> save({bool clear = false}) => run(() async {
    final value = clear ? '' : token.text.trim();
    if (!clear && value.isEmpty) {
      failure = context.tr('请输入 TMDB 访问令牌');
      return;
    }
    await files.saveToken(value, scope);
    if (!mounted || !current) return;
    token.clear();
    final message = clear && files.hasBundledToken
        ? '已恢复使用应用提供的令牌'
        : clear
        ? '已清除'
        : '已验证并保存';
    toast(context, context.tr(message));
    Navigator.pop(context);
  });

  @override
  void dispose() {
    token.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => page('TMDB 设置', [
    if (ready)
      panel([
        heading(
          context.tr(
            files.hasPersonalToken
                ? '正在使用个人访问令牌'
                : files.hasBundledToken
                ? '正在使用应用提供的访问令牌'
                : '未配置访问令牌',
          ),
        ),
        if (files.hasBundledToken && !files.hasPersonalToken)
          Text(context.tr('无需额外配置。若要改用个人令牌，请在下方输入并验证。')),
        Text(context.tr('从 TMDB 账号的 API 设置复制 API Read Access Token。保存前会验证令牌。')),
        field('TMDB 访问令牌', token, secret: true, submit: save),
        FilledButton(
          onPressed: busy ? null : save,
          child: Text(context.tr('验证并保存')),
        ),
        if (files.hasPersonalToken)
          OutlinedButton(
            onPressed: busy ? null : clearPersonal,
            child: Text(context.tr('清除令牌')),
          ),
      ])
    else if (!busy && failure != null)
      OutlinedButton(onPressed: load, child: Text(context.tr('重试'))),
  ], settings: true);
}

class _Editor extends StatefulWidget {
  const _Editor(this.row, this.task, this.onChanged);
  final ScrapeResult row;
  final ScrapeTask task;
  final VoidCallback onChanged;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends _PageState<_Editor> {
  late final parsed = parseMediaPath(
    widget.row.path,
    kind: widget.task.options.kind,
  );
  late final title = TextEditingController(text: parsed.title);
  late final year = TextEditingController(text: parsed.year?.toString());
  late final id = TextEditingController(text: parsed.tmdbId?.toString());
  late final season = TextEditingController(text: parsed.season?.toString());
  late final episodes = TextEditingController(text: parsed.episodes.join(','));
  late MediaKind kind = parsed.kind == MediaKind.tv
      ? MediaKind.tv
      : MediaKind.movie;
  bool lock = true, locked = false;
  List<TmdbCandidate>? candidates;
  int number = 1;
  bool more = false;
  (String, String)? searched;
  final firstCandidate = FocusNode();
  MediaItem? item;

  @override
  void initState() {
    super.initState();
    title.addListener(reset);
    year.addListener(reset);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (current) run(refresh);
    });
  }

  void reset() {
    if (candidates != null &&
        searched != (title.text.trim(), year.text.trim())) {
      setState(() => candidates = null);
    }
  }

  @override
  void dispose() {
    firstCandidate.dispose();
    for (final c in [title, year, id, season, episodes]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> refresh() async {
    final sid = widget.task.serverId;
    final path = widget.row.path;
    final catalog = files.catalog;
    final itemId = await catalog.itemForPath(sid, path);
    locked = await catalog.isLocked(sid, path);
    item = itemId == null ? null : await catalog.item(sid, itemId);
  }

  Future<void> detail() => run(() async {
    final app = AppScope.read(context);
    final target = files.server(widget.task.serverId);
    if (target == null) throw const FileFailure(FileError.notFound);
    final previous = app.active;
    if (previous?.id != target.id) {
      if (!await _confirm(
            context,
            context.tr('切换到「{0}」并查看详情？', [target.name]),
            '切换',
          ) ||
          !current ||
          !mounted ||
          !identical(previous, app.active)) {
        return;
      }
      await selectSavedServer(context, app, target);
    }
    if (!mounted || !current || app.active?.id != target.id) return;
    await refresh();
    if (!mounted || !current || app.active?.id != target.id || item == null) {
      return;
    }
    await _push(context, DetailPage(server: app.active!, initial: item!));
  });

  Future<void> remove({required bool unlock}) => run(() async {
    if (!await _confirm(
          context,
          context.tr(unlock ? '保留当前匹配并允许后续刮削更新？' : '解除当前匹配并移除锁定？'),
          unlock ? '解锁' : '解除匹配',
        ) ||
        !current) {
      return;
    }
    if (unlock) {
      await files.unlock(widget.row);
    } else {
      await files.unmatch(widget.row);
    }
    widget.onChanged();
    if (current) await refresh();
  });

  Future<void> search([int page = 1]) async {
    if (page < 1 || page > 500) return;
    var reveal = false;
    await run(() async {
      final query = title.text.trim();
      final value = year.text.trim();
      if (query.isEmpty ||
          value.isNotEmpty && !RegExp(r'^\d{4}$').hasMatch(value)) {
        failure = context.tr('请输入片名，年份可留空或填写四位数字');
        return;
      }
      var hasMore = false;
      final data = await files.search(
        query,
        kind,
        widget.task.options.language,
        scope,
        year: int.tryParse(value),
        page: page,
        onMore: (v) => hasMore = v,
      );
      if (!current || query != title.text.trim() || value != year.text.trim()) {
        return;
      }
      candidates = data;
      number = page;
      searched = (query, value);
      more = hasMore && page < 500;
      reveal = data.isNotEmpty;
    });
    if (!reveal || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!current || candidates == null || number != page) return;
      final target = firstCandidate.context;
      if (target == null || !target.mounted) return;
      if (TvMode.of(context)) {
        tvRequestFocus(firstCandidate, alignment: 0.15);
      } else {
        Scrollable.ensureVisible(target, alignment: 0.15);
      }
    });
  }

  Future<void> apply(int? tmdbId, String name) => run(() async {
    if (tmdbId == null || tmdbId <= 0) {
      failure = context.tr('请输入有效的 TMDB ID');
      return;
    }
    int? sn;
    final numbers = <int>[];
    if (kind == MediaKind.tv) {
      sn = int.tryParse(season.text.trim());
      final values = episodes.text
          .trim()
          .split(RegExp(r'[,，\s]+'))
          .map(int.tryParse);
      if (sn == null || sn < 0 || values.any((v) => v == null || v < 0)) {
        failure = context.tr('请填写季号和集号，多集用逗号分隔');
        return;
      }
      numbers.addAll(values.cast<int>().toSet());
    }
    final label = [
      if (name.isNotEmpty) name,
      context.tr(_kind(kind)),
      'TMDB $tmdbId',
      if (sn != null) 'S$sn E${numbers.join(",")}',
    ].join(' · ');
    if (!await _confirm(context, label, '确认匹配') || !current) return;
    await files.correct(
      widget.row,
      tmdbId,
      kind,
      scope,
      season: sn,
      episodes: numbers,
      locked: lock,
    );
    widget.onChanged();
    if (!mounted || !current) return;
    await refresh();
    if (!mounted || !current) return;
    candidates = null;
    if (scroll.hasClients) scroll.jumpTo(0);
    restore(force: true);
    toast(context, context.tr('匹配已更新'));
  });

  @override
  Widget build(BuildContext context) => page('手动匹配', [
    panel([
      Text(widget.row.path),
      if (item != null) ...[
        heading(item!.localizedName(context.strings)),
        if (locked) Text(context.tr('已锁定')),
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton(
              onPressed: busy ? null : detail,
              child: Text(context.tr('查看详情')),
            ),
            if (locked)
              OutlinedButton(
                onPressed: busy ? null : () => remove(unlock: true),
                child: Text(context.tr('解锁')),
              ),
            TextButton(
              onPressed: busy ? null : () => remove(unlock: false),
              child: Text(context.tr('解除匹配')),
            ),
          ],
        ),
      ],
    ]),
    panel([
      choices(const {MediaKind.movie: '电影', MediaKind.tv: '电视剧'}, kind, (k) {
        kind = k;
        candidates = null;
      }),
      if (kind == MediaKind.tv) ...[
        field('季号', season, numeric: true),
        field('集号（多集用逗号分隔）', episodes),
      ],
      toggle('锁定匹配，跳过自动更新', lock, (v) => lock = v),
      field('TMDB ID', id, numeric: true),
      OutlinedButton(
        onPressed: busy ? null : () => apply(int.tryParse(id.text.trim()), ''),
        child: Text(context.tr('按 ID 匹配')),
      ),
    ]),
    panel([
      field('片名', title, submit: search),
      field('年份', year, numeric: true),
      FilledButton(
        onPressed: busy ? null : search,
        child: Text(context.tr('搜索 TMDB')),
      ),
      if (!files.hasToken)
        OutlinedButton(
          onPressed: busy ? null : () => showTmdbSettings(context),
          child: Text(context.tr('TMDB 设置')),
        ),
    ]),
  ], tail: candidates == null ? null : _matches(candidates!));

  // Keep the first row mounted while replacing a page from the bottom.
  Widget _matches(List<TmdbCandidate> data) => SliverToBoxAdapter(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (data.isEmpty) Text(context.tr('暂无结果')),
        for (final (index, c) in data.indexed)
          Glass(
            effect: GlassEffect.scrolling,
            padding: EdgeInsets.zero,
            child: ListTile(
              focusNode: index == 0 ? firstCandidate : null,
              title: Text(
                [
                  c.title,
                  if (c.year != null) c.year,
                  'TMDB ${c.id}',
                ].join(' · '),
              ),
              subtitle: Text(
                [
                  if (c.originalTitle != c.title) c.originalTitle,
                  c.overview,
                ].join('\n').trim(),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: busy ? null : () => apply(c.id, c.title),
            ),
          ),
        Wrap(
          spacing: 8,
          children: [
            if (number > 1)
              OutlinedButton(
                onPressed: busy ? null : () => search(number - 1),
                child: Text(context.tr('上一页')),
              ),
            if (more)
              OutlinedButton(
                onPressed: busy ? null : () => search(number + 1),
                child: Text(context.tr('下一页')),
              ),
          ],
        ),
      ],
    ),
  );
}
