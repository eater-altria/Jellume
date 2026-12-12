import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/pagination.dart';
import '../core/presentation.dart';
import '../player/player_page.dart';
import 'browse.dart';
import 'page_visibility.dart';
import 'components.dart';
import 'theme.dart';
import 'tv_mode.dart';

part 'detail_layout.dart';
part 'detail_people.dart';
part 'detail_source_information.dart';

class DetailPage extends StatefulWidget {
  final Server server;
  final MediaItem initial;
  const DetailPage({super.key, required this.server, required this.initial});
  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage>
    with PageVisibility<DetailPage> {
  final _scroll = ScrollController();
  late MediaItem media = widget.initial;
  RequestScope scope = RequestScope();
  bool detailsPending = false, similarPending = false;
  RequestScope? favoriteRequest;
  RequestScope episodeScope = RequestScope();
  bool initialized = false,
      loading = true,
      episodesLoading = false,
      overviewExpanded = false;
  Object? error, episodeError, similarError;
  List<MediaItem> seasons = [], episodes = [], similar = [];
  String? seasonId, sourceId;
  @override
  void visibilityChanged(bool active) {
    if (!active) {
      scope.cancel();
      episodeScope.cancel();
      return;
    }
    if (!initialized || detailsPending) {
      initialized = true;
      load();
    } else {
      scope = RequestScope();
      if (episodesLoading) loadEpisodes();
      if (similarPending) loadSimilar();
    }
  }

  Future<void> load() async {
    scope.cancel();
    final work = scope = RequestScope();
    detailsPending = true;
    setState(() {
      loading = true;
      error = null;
    });
    final api = AppScope.read(context).api(widget.server);
    try {
      final item = await api.item(media.id, work);
      if (!mounted || work.cancelled) return;
      setState(() {
        media = item;
        loading = false;
        if (!item.sources.any((s) => s['Id'] == sourceId)) {
          sourceId = item.sources.firstOrNull?['Id'];
        }
      });
      if (item.isSeries) {
        final result = await api.seasons(item.id, work);
        work.check();
        if (!mounted) return;
        setState(() {
          seasons = result.items;
          if (!seasons.any((s) => s.id == seasonId)) {
            seasonId = seasons.firstOrNull?.id;
          }
        });
        if (seasonId != null) loadEpisodes();
      }
    } catch (e) {
      if (mounted && !work.cancelled) {
        setState(() {
          error = e;
          loading = false;
        });
      }
    }
    if (work.cancelled || !mounted) return;
    detailsPending = false;
    await loadSimilar();
  }

  Future<void> loadSimilar() async {
    final api = AppScope.read(context).api(widget.server);
    final work = scope;
    similarPending = true;
    try {
      final result = await api.similar(media.id, work, limit: 12);
      work.check();
      if (mounted) {
        setState(() {
          similar = result.items;
          similarError = null;
        });
      }
    } catch (e) {
      if (mounted && !work.cancelled) setState(() => similarError = e);
    } finally {
      if (!work.cancelled) similarPending = false;
    }
  }

  Future<void> loadEpisodes() async {
    episodeScope.cancel();
    episodeScope = RequestScope();
    final work = episodeScope;
    setState(() {
      episodesLoading = true;
      episodeError = null;
    });
    try {
      final result = await AppScope.read(context)
          .api(widget.server)
          .episodes(media.id, seasonId, work);
      work.check();
      if (mounted) {
        setState(() {
          episodes = result.items;
          episodesLoading = false;
        });
      }
    } catch (e) {
      if (mounted && !work.cancelled) {
        setState(() {
          episodeError = e;
          episodesLoading = false;
        });
      }
    }
  }

  Future<void> play({bool restart = false, MediaItem? item}) async {
    if (TvMode.of(context) && ModalRoute.of(context)?.isCurrent != true) return;
    var target = item ?? media;
    if (target.isSeries) {
      if (episodes.isEmpty) {
        toast(context, context.tr('请先选择一季并加载剧集'));
        return;
      }
      final app = AppScope.read(context);
      target =
          episodes
              .map((i) => app.current(widget.server, i))
              .where((i) => !i.played)
              .firstOrNull ??
          episodes.first;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerPage(
          server: widget.server,
          item: target,
          sourceId: target.id == media.id ? sourceId : null,
          restart: restart,
          queue: target.isEpisode ? episodes : const [],
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> toggleFavorite(MediaItem item) async {
    if (favoriteRequest != null) return;
    final work = RequestScope();
    setState(() => favoriteRequest = work);
    try {
      await AppScope.read(context)
          .toggleMediaStatus(widget.server, item, work, favorite: true);
    } catch (error) {
      if (mounted && isPageActive && !work.cancelled) {
        toast(context, readableError(error, context.strings));
      }
    } finally {
      if (mounted && identical(favoriteRequest, work)) {
        setState(() => favoriteRequest = null);
      }
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    favoriteRequest?.cancel();
    scope.cancel();
    episodeScope.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(
      context,
      (s) => (
        s.itemPatch(widget.server, media),
        s.cardSettingsRevision,
        s.flag('resumeFromLastPosition'),
      ),
    )!;
    final api = app.api(widget.server);
    final item = app.current(widget.server, media);
    final backdrop = app.flag('showPreviewImage')
        ? api.artwork(item, 'Backdrop', 1920)
        : null;
    final logo = app.flag('showPreviewImage')
        ? api.artwork(item, 'Logo', 700)
        : null;
    final hasArtwork = backdrop != null || logo != null;
    final surface = CupertinoDynamicColor.resolve(
      CupertinoColors.systemBackground,
      context,
    );
    final padding = MediaQuery.paddingOf(context);
    final size = MediaQuery.sizeOf(context);
    final tv = TvMode.of(context);
    final appleTv = TvMode.isAppleTv(context);
    final episodeWidth = tv
        ? (size.width * .18).clamp(164.0, appleTv ? 320.0 : 288.0)
        : 235.0;
    final personWidth = tv ? (size.width * .16).clamp(142.0, 260.0) : null;
    final tvInset = (size.width * .055 - 20).clamp(0.0, double.infinity);
    final similarWidth = appleTv ? 178.0 : 130.0;
    final compact = size.width > size.height && size.height < 600;
    final bodyMargin = EdgeInsets.symmetric(
      horizontal: tv
          ? tvInset
          : ((size.width - 840) / 2).clamp(0.0, double.infinity),
    );
    final content = CustomScrollView(
      controller: tv ? _scroll : null,
      scrollBehavior: tv
          ? null
          : _DetailScrollBehavior(ScrollConfiguration.of(context)),
      scrollCacheExtent: tv ? const ScrollCacheExtent.viewport(.75) : null,
      slivers: [
        if (!tv)
          SliverAppBar(
            pinned: true,
            forceMaterialTransparency: true,
            backgroundColor: Colors.transparent,
            systemOverlayStyle:
                (isDark(context)
                        ? SystemUiOverlayStyle.light
                        : SystemUiOverlayStyle.dark)
                    .copyWith(statusBarColor: Colors.transparent),
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            toolbarHeight: 60,
            automaticallyImplyLeading: false,
            expandedHeight: hasArtwork && compact
                ? ((size.height - padding.vertical) * .27).clamp(60.0, 130.0)
                : backdrop != null
                ? (size.height * .8).clamp(
                    60.0,
                    size.width < 600 ? 340.0 : 440.0,
                  )
                : logo != null
                ? 178
                : null,
            flexibleSpace: Stack(
              fit: StackFit.expand,
              children: [
                if (hasArtwork)
                  FlexibleSpaceBar(
                    // Keep the feathered bottom edge attached to the body as the header shrinks.
                    collapseMode: CollapseMode.pin,
                    background: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (backdrop != null)
                          ShaderMask(
                            shaderCallback: (rect) => const LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: [.44, .76, 1],
                              colors: [
                                Colors.white,
                                Color(0x99ffffff),
                                Colors.transparent,
                              ],
                            ).createShader(rect),
                            blendMode: BlendMode.dstIn,
                            child: Artwork(url: backdrop),
                          ),
                        if (logo != null)
                          Positioned(
                            left: padding.left + 24,
                            right: padding.right + 24,
                            bottom: 24,
                            height: compact ? 40 : 90,
                            child: Artwork(
                              url: logo,
                              fit: BoxFit.contain,
                              alignment: Alignment.centerLeft,
                              fallback: const SizedBox.shrink(),
                            ),
                          ),
                      ],
                    ),
                  ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: padding.top + 16,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            surface.withValues(alpha: .65),
                            surface.withValues(alpha: 0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        SliverSafeArea(
          minimum: bodyMargin,
          top: false,
          bottom: false,
          sliver: SliverToBoxAdapter(
            child: _DetailHeaderLayout(
              artwork: tv && app.flag('showPreviewImage')
                  ? backdrop ?? api.artwork(item, 'Thumb', 1280)
                  : null,
              logo: logo,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (item.isEpisode && item.seriesId.isNotEmpty)
                    TextButton(
                      onPressed: () => openMedia(
                        context,
                        widget.server,
                        MediaItem({
                          'Id': item.seriesId,
                          'Type': 'Series',
                          'Name': item.seriesName,
                        }),
                      ),
                      child: Text(item.seriesName),
                    ),
                  if (tv)
                    Semantics(
                      header: true,
                      child: Text(
                        item.localizedName(context.strings),
                        style: Theme.of(context).textTheme.headlineLarge
                            ?.copyWith(
                              fontSize: (size.width * .043).clamp(32.0, 64.0),
                              fontWeight: FontWeight.w600,
                              height: 1.12,
                            ),
                      ),
                    )
                  else
                    SelectableText(
                      item.localizedName(context.strings),
                      style: TextStyle(
                        fontSize: compact ? 23 : 29,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                        letterSpacing: -.7,
                      ),
                    ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      if (item.rating > 0)
                        Text(
                          '★ ${item.rating.toStringAsFixed(1)}',
                          style: TextStyle(
                            color: isDark(context)
                                ? const Color(0xffffcf73)
                                : const Color(0xff805b11),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      if (!tv ||
                          item.localizedSubtitle(context.strings).isNotEmpty)
                        Text(
                          item.localizedSubtitle(context.strings),
                          style: TextStyle(color: secondaryText(context)),
                        ),
                      if (tv && item.genres.isNotEmpty)
                        Text(
                          item.genres.join(' · '),
                          style: TextStyle(color: secondaryText(context)),
                        ),
                      if (string(item.data['OfficialRating']).isNotEmpty)
                        Text(
                          string(item.data['OfficialRating']),
                          style: TextStyle(color: secondaryText(context)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final playLabel =
                          !item.isSeries &&
                              item.positionTicks > 0 &&
                              app.flag('resumeFromLastPosition')
                          ? context.tr('继续 {0}', [
                              clockTime(
                                Duration(
                                  microseconds: item.positionTicks ~/ 10,
                                ),
                              ),
                            ])
                          : context.tr('播放');
                      final favoriteLabel = item.favorite
                          ? context.tr('取消收藏')
                          : context.tr('收藏');
                      final favoriteIcon = Icon(
                        item.favorite
                            ? CupertinoIcons.star_fill
                            : CupertinoIcons.star,
                      );
                      final playButton = GlassActionButton(
                        key: tv ? ValueKey(loading) : null,
                        autofocus: tv && !loading,
                        onPressed: loading ? null : () => play(),
                        icon: const Icon(CupertinoIcons.play_fill, size: 17),
                        label: Text(playLabel),
                      );
                      final controls = Wrap(
                        spacing: tv ? 12 : 10,
                        runSpacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          playButton,
                          if (tv)
                            OutlinedButton.icon(
                              onPressed: () => toggleFavorite(item),
                              icon: favoriteIcon,
                              label: Text(favoriteLabel),
                            )
                          else
                            GlassNavigationButton(
                              child: IconButton(
                                tooltip: favoriteLabel,
                                onPressed: favoriteRequest == null
                                    ? () => toggleFavorite(item)
                                    : null,
                                icon: favoriteIcon,
                              ),
                            ),
                          GlassNavigationButton(
                            child: Builder(
                              builder: (trigger) => IconButton(
                                tooltip: context.tr('更多操作'),
                                onPressed: () => mediaActions(
                                  trigger,
                                  widget.server,
                                  item,
                                  onRestart: () => play(restart: true),
                                ),
                                icon: const Icon(CupertinoIcons.ellipsis),
                              ),
                            ),
                          ),
                        ],
                      );
                      if (!_fitsGlassActionRow(
                        context,
                        constraints.maxWidth,
                        playLabel,
                      )) {
                        return controls;
                      }
                      return GlassNavigationGroup(
                        dark: isDark(context),
                        child: controls,
                      );
                    },
                  ),
                  if (error != null)
                    InlineStatus(
                      StatusKind.error,
                      readableError(error!, context.strings),
                      retry: load,
                    ),
                  if (item.sources.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: DropdownButtonFormField<String>(
                        initialValue: sourceId,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: context.tr('媒体版本'),
                        ),
                        items: item.sources
                            .map(
                              (s) => DropdownMenuItem(
                                value: string(s['Id']),
                                child: Text(
                                  string(s['Name'], string(s['Container'])),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (v) => setState(() => sourceId = v),
                      ),
                    ),
                  if (!tv && item.genres.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Text(
                        item.genres.join(' · '),
                        style: TextStyle(
                          color: secondaryText(context),
                          fontSize: 13,
                        ),
                      ),
                    ),
                  if (item.overview.isNotEmpty) ...[
                    const SizedBox(height: 15),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final style = DefaultTextStyle.of(context).style
                            .copyWith(
                              color: secondaryText(context),
                              height: 1.6,
                              fontSize: appleTv ? 22.5 : 15,
                            );
                        final measure = TextPainter(
                          text: TextSpan(text: item.overview, style: style),
                          textDirection: Directionality.of(context),
                          textScaler: MediaQuery.textScalerOf(context),
                          locale: Localizations.maybeLocaleOf(context),
                          maxLines: 4,
                          ellipsis: '…',
                        )..layout(maxWidth: constraints.maxWidth);
                        final canExpand = measure.didExceedMaxLines;
                        measure.dispose();
                        final toggle = TextButton(
                          onPressed: () => setState(
                            () => overviewExpanded = !overviewExpanded,
                          ),
                          child: Text(
                            overviewExpanded
                                ? context.tr('收起简介')
                                : context.tr('展开简介'),
                          ),
                        );
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Keep the Apple TV focus target above the text as it expands.
                            if (appleTv && canExpand) toggle,
                            Text(
                              item.overview,
                              maxLines: overviewExpanded ? null : 4,
                              overflow: overviewExpanded
                                  ? null
                                  : TextOverflow.ellipsis,
                              style: style,
                            ),
                            if (!appleTv && canExpand) toggle,
                          ],
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (item.isSeries)
          SliverSafeArea(
            minimum: bodyMargin,
            top: false,
            bottom: false,
            sliver: SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: GlassPicker<String>(
                              title: context.tr('选择季'),
                              showTitle: false,
                              value: seasonId,
                              options: {
                                for (final season in seasons)
                                  season.id: season.localizedName(
                                    context.strings,
                                  ),
                              },
                              onChanged: (id) {
                                setState(() => seasonId = id);
                                loadEpisodes();
                              },
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: episodes.isEmpty
                              ? null
                              : () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => BrowsePage(
                                      server: widget.server,
                                      title:
                                          '${item.localizedName(context.strings)} · ${seasons.where((s) => s.id == seasonId).firstOrNull?.localizedName(context.strings) ?? context.tr('剧集')}',
                                      backdrop: backdrop,
                                      fetch: fullCollectionPages(
                                        (scope) => api.episodes(
                                          item.id,
                                          seasonId,
                                          scope,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                          child: Text(context.tr('查看全部')),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (episodesLoading)
                      const Padding(
                        padding: EdgeInsets.all(32),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                    if (episodeError != null)
                      InlineStatus(
                        StatusKind.error,
                        readableError(episodeError!, context.strings),
                        retry: loadEpisodes,
                      ),
                    if (!episodesLoading &&
                        episodes.isEmpty &&
                        episodeError == null)
                      Padding(
                        padding: EdgeInsets.all(20),
                        child: Text(context.tr('此季没有可用剧集')),
                      ),
                    if (!episodesLoading && episodes.isNotEmpty)
                      SizedBox(
                        height: mediaCardExtent(
                          context,
                          episodeWidth,
                          landscape: true,
                        ),
                        child: ListView.separated(
                          key: ValueKey(seasonId),
                          scrollCacheExtent: tv
                              ? const ScrollCacheExtent.viewport(.5)
                              : null,
                          scrollDirection: Axis.horizontal,
                          itemCount: episodes.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 12),
                          itemBuilder: (context, i) => SizedBox(
                            width: episodeWidth,
                            child: MediaCard(
                              server: widget.server,
                              item: episodes[i],
                              landscape: true,
                              onTap: () => openMedia(
                                context,
                                widget.server,
                                episodes[i],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        if (item.people.isNotEmpty)
          SliverSafeArea(
            minimum: bodyMargin,
            top: false,
            bottom: false,
            sliver: SliverToBoxAdapter(
              child: _DetailSection(
                title: context.tr('演职人员'),
                onAll: (trigger) =>
                    showPeople(trigger, item.people, widget.server),
                child: SizedBox(
                  height: PersonCard.extent(context, shelfWidth: personWidth),
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    scrollDirection: Axis.horizontal,
                    itemCount: item.people.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 14),
                    itemBuilder: (context, i) => PersonCard(
                      shelfWidth: personWidth,
                      person: item.people[i],
                      server: widget.server,
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (similar.isNotEmpty)
          SliverSafeArea(
            minimum: bodyMargin,
            top: false,
            bottom: false,
            sliver: SliverToBoxAdapter(
              child: _DetailSection(
                title: context.tr('类似作品'),
                onAll: (_) => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => BrowsePage(
                      server: widget.server,
                      title: context.tr('类似作品'),
                      backdrop: backdrop,
                      fetch: fullCollectionPages(
                        (scope) => api.similar(item.id, scope),
                      ),
                    ),
                  ),
                ),
                child: SizedBox(
                  height: mediaCardExtent(context, similarWidth),
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    scrollDirection: Axis.horizontal,
                    itemCount: similar.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 13),
                    itemBuilder: (context, i) => SizedBox(
                      width: similarWidth,
                      child: MediaCard(
                        server: widget.server,
                        item: similar[i],
                        onTap: () =>
                            openMedia(context, widget.server, similar[i]),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (similarError != null)
          SliverSafeArea(
            minimum: bodyMargin,
            top: false,
            bottom: false,
            sliver: SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: InlineStatus(
                  StatusKind.error,
                  readableError(similarError!, context.strings),
                  retry: loadSimilar,
                ),
              ),
            ),
          ),
        if (item.sources.isNotEmpty ||
            objects(item.data['MediaStreams']).isNotEmpty ||
            number(item.data['Size']) > 0)
          SliverSafeArea(
            minimum: bodyMargin,
            top: false,
            bottom: false,
            sliver: SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('媒体信息'),
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (item.sources.isEmpty)
                      SourceInformation(source: item.data, expanded: true)
                    else
                      for (final source in item.sources)
                        SourceInformation(
                          key: ValueKey(source['Id'] ?? source),
                          source: source,
                          fallback: item.sources.length == 1
                              ? item.data
                              : const {},
                          expanded:
                              item.sources.length == 1 ||
                              sourceId != null && source['Id'] == sourceId,
                        ),
                  ],
                ),
              ),
            ),
          ),
        SliverToBoxAdapter(child: SizedBox(height: 32 + padding.bottom)),
      ],
    );
    if (tv) {
      return Scaffold(
        body: Ambient.detail(
          image: backdrop,
          child: TvScrollNavigation(
            controller: _scroll,
            child: SafeArea(
              // Each shelf already accounts for the horizontal safe area.
              left: false,
              right: false,
              bottom: false,
              child: content,
            ),
          ),
        ),
      );
    }
    return Scaffold(
      body: _DetailBackdropScope(
        image: backdrop,
        child: Stack(
          fit: StackFit.expand,
          children: [
            content,
            // Match the library toolbar: sample the composited page from a
            // stationary overlay, outside the collapsing sliver's transform.
            Positioned(
              left: padding.left + 14,
              right: padding.right + 14,
              top: padding.top + 6,
              child: liquid.GlassBackdropGroup(
                enabled:
                    !TvMode.usesLightweightRendering(context) &&
                    Theme.of(context).platform == TargetPlatform.android,
                child: const Row(children: [GlassBackButton(), Spacer()]),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
