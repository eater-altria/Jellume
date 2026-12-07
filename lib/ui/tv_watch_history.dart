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
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const GlassBackButton(autofocus: true),
              Expanded(child: child),
            ],
          ),
        ),
      ),
    );
  }
}

class _TvHistoryTitle extends StatelessWidget {
  const _TvHistoryTitle({required this.series});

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
            style: Theme.of(context).textTheme.headlineLarge
                ?.copyWith(fontSize: 38 * scale, fontWeight: FontWeight.w600),
          ),
        ),
      ),
    );
  }
}

class _TvWatchHistoryResults extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final scale = _historyScale(context);
    final gap = 40 * scale;
    final items = pager.items;
    return CustomScrollView(
      controller: scroll,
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
                        child: FittedBox(
                          fit: BoxFit.fitWidth,
                          child: SizedBox(
                            width: cardWidth / magnification,
                            child: _card(items[row * columns + column]),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
        SliverToBoxAdapter(child: PagerFooter(pager: pager)),
        SliverToBoxAdapter(child: SizedBox(height: 24 * scale)),
      ],
    );
  }

  Widget _card(MediaItem item) => MediaCard(
    key: ValueKey(item.id),
    server: server,
    item: item,
    horizontal: series,
    landscape: series && item.isEpisode,
    showEpisodeSeason: true,
    badgesBelowArtwork: true,
    onTap: () => onOpen(item),
  );
}
