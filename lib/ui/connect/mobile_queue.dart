part of 'mobile.dart';

extension _Queue on _Remote {
  bool get modeAvailable =>
      allowed(ConnectPermission.queueManagement) &&
      (queue['modes'] as List? ?? []).isNotEmpty;
  Widget modes() {
    final q = queue;
    return Column(
      children: [
        for (final mode in q['modes'] ?? [])
          if (_modes.containsKey(mode))
            row(
              _modes[mode]!,
              () => command('queue.mode', {
                'mode': mode,
                'revision': q['revision'],
              }),
              selected: mode == q['mode'],
            ),
      ],
    );
  }

  Future<bool> loadPage(_QueueWindow page, bool previous) async {
    if (page.loading || page != window) return false;
    update(() => page.loading = true);
    try {
      await page.load(previous);
      return mounted &&
          visible &&
          window == page &&
          tab == 2 &&
          !sub &&
          !editing;
    } catch (e) {
      if (mounted && window == page && tab == 2) {
        error(e is ConnectFailure ? e.code : 'failed');
      }
      return false;
    } finally {
      if (mounted && window == page) update(() => page.loading = false);
    }
  }

  Widget currentCard({double? viewport}) {
    final playing = p['playing'] == true;
    final ready = can('setPlaying');
    final title = _join([p['title'], episode]);
    final time = _joinClock(position, duration);
    return LayoutBuilder(
      builder: (context, bounds) {
        final available = MediaQuery.sizeOf(context);
        final short = viewport == null
            ? available.height < 360
            : viewport < 375;
        final preferred = bounds.maxWidth / 1.56;
        final scale = MediaQuery.textScalerOf(context).scale(17) / 17;
        final proportion = (.5 - (scale - 1) * .25).clamp(.32, .5);
        final height = math.min(
          preferred,
          (viewport == null
                  ? available.height * (short ? .35 : .43)
                  : viewport * (short ? .36 : proportion))
              .clamp(short ? 110.0 : 150.0, 385.0),
        );
        const shape = BorderRadius.all(Radius.circular(17));
        return ClipRRect(
          borderRadius: shape,
          child: Stack(
            children: [
              Positioned.fill(child: cover()),
              const Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Color(0x33091221),
                        Color(0xf80e182e),
                      ],
                      stops: [0.26, .55, 1],
                    ),
                  ),
                ),
              ),
              Material(
                type: MaterialType.transparency,
                child: InkWell(
                  key: const ValueKey('queue-now-playing'),
                  onTap: () => select(1),
                  borderRadius: shape,
                  child: Container(
                    constraints: BoxConstraints(minHeight: height),
                    padding: short
                        ? const EdgeInsets.all(9)
                        : const EdgeInsets.fromLTRB(14, 12, 14, 13),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: .52),
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  playing
                                      ? Icons.equalizer_rounded
                                      : Icons.pause_rounded,
                                  color: Colors.white,
                                  size: 15,
                                ),
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Text(
                                    status,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11.5,
                                      height: 1.2,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Padding(
                          padding: EdgeInsets.only(top: short ? 6 : 24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Expanded(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          title,
                                          maxLines: short ? 1 : 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontWeight: FontWeight.w700,
                                            fontSize: short ? 16 : 19,
                                            height: 1.24,
                                          ),
                                        ),
                                        if (time.isNotEmpty) ...[
                                          const SizedBox(height: 4),
                                          Text(
                                            time,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 14,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  if (ready) ...[
                                    const SizedBox(width: 8),
                                    IconButton.filled(
                                      tooltip: tr(playing ? '暂停' : '播放'),
                                      onPressed: toggle,
                                      style: IconButton.styleFrom(
                                        minimumSize: const Size.square(42),
                                        backgroundColor: Colors.white
                                            .withValues(alpha: .91),
                                        foregroundColor: const Color(
                                          0xff15223a,
                                        ),
                                      ),
                                      icon: Icon(
                                        playing
                                            ? Icons.pause_rounded
                                            : Icons.play_arrow_rounded,
                                        size: 25,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              if (duration > 0) ...[
                                SizedBox(height: short ? 6 : 11),
                                TweenAnimationBuilder<double>(
                                  key: ValueKey((
                                    p['playbackId'],
                                    position,
                                    playing,
                                  )),
                                  tween: Tween(
                                    begin: position / duration,
                                    end:
                                        (position +
                                            (playing &&
                                                    p['buffering'] != true &&
                                                    p['completed'] != true &&
                                                    !MediaQuery.disableAnimationsOf(
                                                      context,
                                                    )
                                                ? 1000 *
                                                      (p['rate'] as num? ?? 1)
                                                : 0)) /
                                        duration,
                                  ),
                                  duration: const Duration(seconds: 1),
                                  builder: (context, value, child) =>
                                      LinearProgressIndicator(
                                        value: value.clamp(0.0, 1.0),
                                        minHeight: 4,
                                        color: Colors.white,
                                        backgroundColor: Colors.white30,
                                        borderRadius: BorderRadius.circular(4),
                                        semanticsLabel: tr('播放进度'),
                                      ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  String _joinClock(int elapsed, int total) => total > 0
      ? '${_clockText(elapsed)} / ${_clockText(total)}'
      : elapsed > 0
      ? _clockText(elapsed)
      : '';

  bool get queueCanClear =>
      allowed(ConnectPermission.queueManagement) &&
      (window?.total ?? 0) > (queue['currentId'] == null ? 0 : 1);

  Future<void> clearQueue() async {
    final target = device;
    final list = window;
    if (!queueCanClear || list == null) return;
    if (!await confirm(
          '清空队列',
          tr(queue['currentId'] == null ? '确认清空播放队列？' : '保留当前播放内容'),
        ) ||
        !mounted) {
      return;
    }
    if (target != device || list != window) {
      error('conflict');
      return;
    }
    if (await command('queue.clear', {'revision': list.revision}) && mounted) {
      update(() => queueEditing = false);
    }
  }

  Widget queueHeading({
    required int count,
    required bool earlier,
    required bool split,
  }) => Padding(
    padding: EdgeInsets.fromLTRB(
      4,
      earlier || !split && p.isNotEmpty
          ? MediaQuery.sizeOf(context).height < 620
                ? 8
                : 16
          : 0,
      0,
      4,
    ),
    child: Row(
      children: [
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: Text(
                  tr(earlier ? '此前的项目' : '接下来播放'),
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 7),
              Semantics(
                liveRegion: !earlier,
                child: Text(
                  '$count',
                  style: TextStyle(
                    color: ink.withValues(alpha: .56),
                    fontSize: 19,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (!earlier && queueCanClear)
          TextButton(
            key: const ValueKey('queue-edit'),
            onPressed: () => update(() => queueEditing = !queueEditing),
            style: TextButton.styleFrom(
              foregroundColor: muted,
              padding: const EdgeInsets.only(left: 9, right: 4),
              minimumSize: const Size(48, 48),
            ),
            child: Text(
              tr(queueEditing ? '完成' : '编辑'),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ),
      ],
    ),
  );

  Widget queueAdd({required bool separated}) => _QueueLine(
    separated: separated,
    editing: queueEditing,
    onTap: () => pickConnectQueueMedia(context),
    thumbnail: ColoredBox(
      color: ink.withValues(alpha: dark ? .14 : .065),
      child: Center(child: Icon(Icons.add_rounded, size: 27, color: muted)),
    ),
    title: tr('从媒体库添加'),
    color: muted,
  );

  Widget queueLayout(bool split) {
    final list = SliverMainAxisGroup(slivers: queueSlivers(split));
    if (!split) {
      return SliverLayoutBuilder(
        builder: (context, constraints) => SliverPadding(
          padding: EdgeInsets.symmetric(
            horizontal: math.max(16, (constraints.crossAxisExtent - 700) / 2),
          ),
          sliver: list,
        ),
      );
    }
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      sliver: SliverCrossAxisGroup(
        slivers: [
          SliverCrossAxisExpanded(
            flex: 43,
            sliver: SliverPadding(
              padding: const EdgeInsets.only(right: 18),
              sliver: SliverToBoxAdapter(child: currentCard()),
            ),
          ),
          SliverCrossAxisExpanded(flex: 57, sliver: list),
        ],
      ),
    );
  }

  List<Widget> queueSlivers(bool split) {
    final q = queue;
    final page = window;
    final items = page?.items ?? const <Json>[];
    Widget paging(bool previous) => SliverToBoxAdapter(
      child: Center(
        child: TextButton.icon(
          onPressed: page == null || page.loading
              ? null
              : () => loadPage(page, previous),
          icon: Icon(previous ? Icons.expand_less : Icons.expand_more),
          label: Text(tr(previous ? '加载前面的项目' : '加载更多')),
        ),
      ),
    );
    final active = items.indexWhere((item) => item['id'] == q['currentId']);
    final manage = allowed(ConnectPermission.queueManagement);
    final target = device;
    final current = lastPlayback;
    void send(String action, [Json args = const {}]) {
      if (!mounted || target != device || current != lastPlayback) return;
      if (queue['revision'] != q['revision']) {
        error('conflict');
        return;
      }
      command('queue.$action', {'revision': q['revision'], ...args});
    }

    Widget tile(Json item, int index, {bool earlier = false}) {
      final id = item['id'];
      final name = item['title'] as String;
      final caption = item['subtitle'] as String? ?? '';
      final next = !earlier && index == 0 && (active >= 0 || page?.offset == 0);
      Future<void> choose(String v) async {
        switch (v) {
          case '下一部播放':
            if (page != null && active + 1 == items.length && page.after) {
              // The popup's result arrives before ModalRoute notifies this
              // page that it is current again. Verify it after the pop.
              await WidgetsBinding.instance.endOfFrame;
              if (!mounted || !visible || page != window) return;
              if (!await loadPage(page, false)) return;
            }
            final loaded = page?.items ?? items;
            final playing = loaded.indexWhere((e) => e['id'] == q['currentId']);
            send('move', {
              'id': id,
              'beforeId': playing + 1 < loaded.length
                  ? loaded[playing + 1]['id']
                  : null,
            });
          case '移除':
            send('remove', {'id': id});
          case '详情':
            await showDialog<void>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text(name),
                content: Text(caption),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text(tr('关闭')),
                  ),
                ],
              ),
            );
        }
      }

      List<PopupMenuEntry<String>> choices(BuildContext _) => [
        for (final key in [
          '详情',
          if (manage && !next) '下一部播放',
          if (manage) '移除',
        ])
          PopupMenuItem(value: key, child: Text(tr(key))),
      ];
      Future<void> more(BuildContext anchor) async {
        final box = anchor.findRenderObject();
        final overlay = Overlay.of(context).context.findRenderObject();
        if (box is! RenderBox || overlay is! RenderBox) return;
        final origin = box.localToGlobal(Offset.zero, ancestor: overlay);
        final action = await showMenu<String>(
          context: context,
          position: RelativeRect.fromRect(
            origin & box.size,
            Offset.zero & overlay.size,
          ),
          items: choices(context),
        );
        if (mounted && action != null) await choose(action);
      }

      final edit = manage && queueEditing;
      final playable = connectAllows(c.permissions, 'queue.play');
      final tile = Builder(
        builder: (anchor) => _QueueLine(
          separated: index > 0,
          editing: edit,
          leading: edit
              ? IconButton(
                  tooltip: tr('移除'),
                  icon: const Icon(Icons.remove_circle_outline),
                  color: Theme.of(context).colorScheme.error,
                  onPressed: () => send('remove', {'id': id}),
                )
              : null,
          thumbnail: _LibraryImage(
            hint: page!.art[id],
            width: 360,
            fallback: _Thumb(
              pool: images,
              window: page,
              id: id,
              color: surface,
            ),
          ),
          title: name,
          subtitle: caption,
          onTap: !edit && playable
              ? () => send('play', {'id': id})
              : () => more(anchor),
          onLongPress: () => more(anchor),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!manage)
                PopupMenuButton<String>(
                  itemBuilder: choices,
                  onSelected: choose,
                  tooltip: tr(_more),
                  icon: const Icon(Icons.more_horiz),
                ),
              if (manage)
                ReorderableDragStartListener(
                  index: index,
                  child: SizedBox(
                    width: 44,
                    height: 52,
                    child: Align(
                      alignment: const Alignment(.7, 0),
                      child: Icon(
                        Icons.drag_handle_rounded,
                        size: 23,
                        color: muted,
                        semanticLabel: tr('拖动排序'),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
      return Material(
        key: ValueKey(id),
        color: Colors.transparent,
        child: manage
            ? Dismissible(
                key: ValueKey(id),
                direction: DismissDirection.endToStart,
                background: Align(
                  alignment: Alignment.centerRight,
                  child: Icon(
                    Icons.delete_outline,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
                confirmDismiss: (_) async {
                  send('remove', {'id': id});
                  return false;
                },
                child: tile,
              )
            : tile,
      );
    }

    final earlierCount = active < 0 ? 0 : active + (page?.offset ?? 0);
    final remaining = (page?.total ?? 0) - (active < 0 ? 0 : earlierCount + 1);
    return [
      if (!split && p.isNotEmpty)
        SliverLayoutBuilder(
          builder: (context, constraints) => SliverToBoxAdapter(
            child: currentCard(
              viewport:
                  constraints.viewportMainAxisExtent -
                  constraints.precedingScrollExtent,
            ),
          ),
        ),
      for (final earlier in [false, if (earlierCount > 0) true]) ...[
        SliverToBoxAdapter(
          child: queueHeading(
            split: split,
            earlier: earlier,
            count: earlier ? earlierCount : remaining,
          ),
        ),
        if (page != null && page.before && (earlier || active < 0))
          paging(true),
        if (!earlier && items.length <= active + 1 && page?.after != true)
          SliverToBoxAdapter(child: Text(tr('暂无待播内容'))),
        SliverReorderableList(
          key: ValueKey((q['revision'], earlier, page?.offset)),
          itemCount: earlier ? active : items.length - active - 1,
          itemBuilder: (_, i) =>
              tile(items[earlier ? i : i + active + 1], i, earlier: earlier),
          onReorderItem: (from, to) async {
            if (!manage || from == to) return;
            final start = earlier ? 0 : active + 1;
            final list = items.toList();
            final item = list.removeAt(from + start);
            Object? anchor;
            if (to + start < list.length) {
              anchor = list[to + start]['id'];
            } else if (page != null && page.after) {
              if (!await loadPage(page, false)) return;
              anchor = page.items[items.length]['id'];
            }
            send('move', {'id': item['id'], 'beforeId': anchor});
          },
        ),
        if (!earlier && page != null && page.after) paging(false),
        if (!earlier && connectAllows(c.permissions, 'media.enqueue'))
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(
                top:
                    !queueEditing &&
                        !split &&
                        remaining > 0 &&
                        MediaQuery.sizeOf(context).height < 600
                    ? 8
                    : 0,
              ),
              child: queueAdd(separated: remaining > 0),
            ),
          ),
      ],
      if (queueCanClear && queueEditing)
        SliverToBoxAdapter(
          child: Center(
            child: TextButton(
              onPressed: clearQueue,
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
              child: Text(tr('清空队列')),
            ),
          ),
        ),
    ];
  }
}

/// Consistent 16:9 geometry for stills and the library action. The trailing
/// drag affordance owns its hit area independently of the play target.
class _QueueLine extends StatelessWidget {
  const _QueueLine({
    required this.thumbnail,
    required this.title,
    required this.onTap,
    this.onLongPress,
    this.subtitle,
    this.trailing,
    this.leading,
    this.color,
    this.separated = false,
    this.editing = false,
  });
  final Widget thumbnail;
  final String title;
  final String? subtitle;
  final Widget? trailing, leading;
  final VoidCallback? onTap, onLongPress;
  final Color? color;
  final bool separated, editing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        children: [
          if (separated)
            Divider(
              height: 1,
              thickness: .6,
              color: theme.colorScheme.onSurface.withValues(alpha: .14),
            ),
          LayoutBuilder(
            builder: (context, box) {
              final width = leading == null
                  ? (box.maxWidth * .322).clamp(64.0, 152.0)
                  : (box.maxWidth * .24).clamp(56.0, 84.0);
              final compact = leading != null && box.maxWidth < 255;
              return Row(
                children: [
                  ?leading,
                  Expanded(
                    child: InkWell(
                      onTap: onTap,
                      onLongPress: onLongPress,
                      borderRadius: BorderRadius.circular(13),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          vertical:
                              editing || MediaQuery.sizeOf(context).height < 600
                              ? 7
                              : 11,
                        ),
                        child: Row(
                          children: [
                            if (!compact) ...[
                              ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: SizedBox(
                                  width: width,
                                  height: width / 1.74,
                                  child: thumbnail,
                                ),
                              ),
                              const SizedBox(width: 10),
                            ],
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w600,
                                      height: 1.35,
                                      color:
                                          color ?? theme.colorScheme.onSurface,
                                    ),
                                  ),
                                  if (subtitle != null &&
                                      subtitle!.isNotEmpty) ...[
                                    const SizedBox(height: 3),
                                    Text(
                                      subtitle!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: secondaryText(context),
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  ?trailing,
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
