part of 'search_history.dart';

// Express the reference layout at 720p and keep it usable in smaller TV
// viewports. Text still follows the user's platform text scale.
double _historyScale(BuildContext context) =>
    (MediaQuery.sizeOf(context).shortestSide / 720).clamp(.7, 1.5);

class _TvSeriesHistoryRoute extends StatelessWidget {
  const _TvSeriesHistoryRoute({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scale = _historyScale(context);
    return Scaffold(
      body: Ambient(
        projectedLight: true,
        child: SafeArea(
          minimum: EdgeInsets.symmetric(
            horizontal: 56 * scale,
            vertical: 20 * scale,
          ),
          child: child,
        ),
      ),
    );
  }
}

class _TvHistoryFocus {
  final results = FocusNode(canRequestFocus: false);
  final refresh = FocusNode();

  void restoreAfterUpdate() {
    if (!results.hasFocus) return;
    String? cardId(FocusNode node) =>
        node.context?.findAncestorWidgetOfExactType<MediaCard>()?.item.id;
    final previous = FocusManager.instance.primaryFocus;
    if (previous == null) return;
    final id = cardId(previous);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final context = refresh.context;
      if (context == null || ModalRoute.isCurrentOf(context) != true) return;
      final current = FocusManager.instance.primaryFocus;
      if (current == previous ||
          (current != null && current is! FocusScopeNode)) {
        return;
      }
      final cards = results.traversalDescendants.where(
        (n) => cardId(n) != null,
      );
      final target =
          cards.where((n) => cardId(n) == id).firstOrNull ??
          cards.firstOrNull ??
          refresh;
      tvRequestFocus(target);
    });
  }

  void dispose() {
    results.dispose();
    refresh.dispose();
  }
}

class _TvHistoryTitle extends StatelessWidget {
  const _TvHistoryTitle({
    required this.series,
    required this.pager,
    required this.refreshFocus,
  });

  final MediaPager? pager;
  final FocusNode refreshFocus;

  final MediaItem? series;

  @override
  Widget build(BuildContext context) {
    final scale = _historyScale(context);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          12 * scale,
          (series == null ? 48 : 16) * scale,
          12 * scale,
          (series == null ? 56 : 36) * scale,
        ),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  series == null
                      ? context.tr('观看记录')
                      : context.tr('{0} · 观看记录', [
                          series!.localizedName(context.strings),
                        ]),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.headlineLarge?.copyWith(
                    fontSize: 38 * scale,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            if (pager case final page?)
              IconButton(
                focusNode: refreshFocus,
                tooltip: context.tr('刷新'),
                onPressed: () => page.load(refresh: true),
                icon: page.refreshing
                    ? const SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(CupertinoIcons.arrow_clockwise),
              ),
          ],
        ),
      ),
    );
  }
}

class _TvWatchHistoryResults extends StatefulWidget {
  const _TvWatchHistoryResults({
    required this.server,
    required this.series,
    required this.pager,
    required this.scroll,
    required this.onOpen,
  });

  final Server server;
  final bool series;
  final MediaPager pager;
  final ScrollController scroll;
  final ValueChanged<MediaItem> onOpen;

  @override
  State<_TvWatchHistoryResults> createState() => _TvWatchHistoryResultsState();
}

class _TvWatchHistoryResultsState extends State<_TvWatchHistoryResults> {
  final _episodeFocus = FocusNode(canRequestFocus: false);

  @override
  void initState() {
    super.initState();
    if (!widget.series) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      final firstEpisode = _episodeFocus.traversalDescendants.firstOrNull;
      if (firstEpisode != null) FocusScope.of(context).autofocus(firstEpisode);
    });
  }

  @override
  void dispose() {
    _episodeFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scale = _historyScale(context);
    final gap = 40 * scale;
    final items = widget.pager.items;
    final series = widget.series;
    return CustomScrollView(
      controller: widget.scroll,
      scrollCacheExtent: const ScrollCacheExtent.viewport(.75),
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: 12 * scale),
          sliver: SliverLayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.crossAxisExtent;
              final columns = series
                  ? 1
                  : ((width + gap) / (166 * scale + gap)).floor().clamp(1, 4);
              final cardWidth = series
                  ? width.clamp(0.0, 920 * scale)
                  : ((width - gap * (columns - 1)) / columns).clamp(
                      0.0,
                      190 * scale,
                    );
              // Enlarge the shared card as a whole so its focus outline,
              // captions, badges and hit target stay aligned with the artwork.
              final magnification = (series ? 1.82 : 1.25) * scale;
              return SliverList.separated(
                itemCount: (items.length / columns).ceil(),
                separatorBuilder: (_, _) => SizedBox(height: 32 * scale),
                itemBuilder: (context, row) => Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (
                      int column = 0;
                      column < columns && row * columns + column < items.length;
                      column++
                    ) ...[
                      if (column > 0) SizedBox(width: gap),
                      SizedBox(
                        width: cardWidth,
                        child: _historyCard(
                          items[row * columns + column],
                          width: cardWidth / magnification,
                          first: series && row == 0 && column == 0,
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
        SliverToBoxAdapter(child: PagerFooter(pager: widget.pager)),
        SliverToBoxAdapter(child: SizedBox(height: 24 * scale)),
      ],
    );
  }

  Widget _historyCard(
    MediaItem item, {
    required double width,
    required bool first,
  }) {
    final card = FittedBox(
      fit: BoxFit.fitWidth,
      child: SizedBox(
        width: width,
        child: MediaCard(
          key: ValueKey(item.id),
          server: widget.server,
          item: item,
          horizontal: widget.series,
          landscape: widget.series && item.isEpisode,
          showEpisodeSeason: true,
          badgesBelowArtwork: true,
          onTap: () => widget.onOpen(item),
        ),
      ),
    );
    return first ? Focus(focusNode: _episodeFocus, child: card) : card;
  }
}
