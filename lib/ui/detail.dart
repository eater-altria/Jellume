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
                      final playButton = FilledButton.icon(
                        key: tv ? ValueKey(loading) : null,
                        autofocus: tv && !loading,
                        style: tv
                            ? null
                            : FilledButton.styleFrom(
                                backgroundColor: Colors.transparent,
                                foregroundColor: glassControlForeground(
                                  Theme.of(context).colorScheme,
                                ),
                                minimumSize: const Size(
                                  0,
                                  GlassNavigationButton.diameter,
                                ),
                              ),
                        onPressed: loading ? null : () => play(),
                        icon: const Icon(CupertinoIcons.play_fill, size: 17),
                        label: Text(playLabel),
                      );
                      final controls = Wrap(
                        spacing: tv ? 12 : 10,
                        runSpacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (tv)
                            playButton
                          else
                            Glass(
                              radius: GlassNavigationButton.diameter / 2,
                              effect: GlassEffect.navigation,
                              padding: EdgeInsets.zero,
                              child: playButton,
                            ),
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
                              fontSize: 15,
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
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.overview,
                              maxLines: overviewExpanded ? null : 4,
                              overflow: overviewExpanded
                                  ? null
                                  : TextOverflow.ellipsis,
                              style: style,
                            ),
                            if (canExpand)
                              TextButton(
                                onPressed: () => setState(
                                  () => overviewExpanded = !overviewExpanded,
                                ),
                                child: Text(
                                  overviewExpanded
                                      ? context.tr('收起简介')
                                      : context.tr('展开简介'),
                                ),
                              ),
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
              child: Column(
                children: [
                  SafeArea(
                    top: false,
                    bottom: false,
                    minimum: EdgeInsets.symmetric(horizontal: tvInset),
                    child: const Padding(
                      padding: EdgeInsets.fromLTRB(20, 6, 20, 4),
                      child: Row(children: [GlassBackButton()]),
                    ),
                  ),
                  Expanded(child: content),
                ],
              ),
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

class _DetailHeaderLayout extends StatelessWidget {
  const _DetailHeaderLayout({
    required this.artwork,
    required this.logo,
    required this.child,
  });

  final String? artwork, logo;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!TvMode.of(context) || (artwork == null && logo == null)) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        child: child,
      );
    }
    final visual = ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: AspectRatio(
        aspectRatio: 1.6,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (artwork != null) Artwork(url: artwork),
            if (logo != null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Align(
                  alignment: artwork == null
                      ? Alignment.center
                      : Alignment.bottomLeft,
                  child: FractionallySizedBox(
                    widthFactor: artwork == null ? .78 : .54,
                    heightFactor: artwork == null ? .65 : .28,
                    child: Artwork(
                      url: logo,
                      fit: BoxFit.contain,
                      fallback: const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 560) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [child, const SizedBox(height: 16), visual],
            );
          }
          final imageWidth = constraints.maxWidth * .41;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: imageWidth / 1.6),
                  child: Align(alignment: Alignment.centerLeft, child: child),
                ),
              ),
              const SizedBox(width: 32),
              SizedBox(width: imageWidth, child: visual),
            ],
          );
        },
      ),
    );
  }
}

// Keep the original independent surfaces if the Wrap needs a second row,
// accessibility changes the material, or the play label needs more height.
bool _fitsGlassActionRow(BuildContext context, double width, String label) {
  final theme = Theme.of(context);
  final scaler = MediaQuery.textScalerOf(context);
  if (TvMode.usesLightweightRendering(context) ||
      theme.platform != TargetPlatform.android ||
      Glass.navigationQuality != liquid.GlassQuality.premium ||
      MediaQuery.highContrastOf(context) ||
      MediaQuery.boldTextOf(context) ||
      scaler.scale(14) != 14) {
    return false;
  }
  final style = theme.filledButtonTheme.style;
  final padding = style?.padding
      ?.resolve({})
      ?.resolve(Directionality.of(context));
  if (padding == null) return false;
  final text = TextPainter(
    text: TextSpan(
      text: label,
      style: style?.textStyle?.resolve({}) ?? theme.textTheme.labelLarge,
    ),
    textDirection: Directionality.of(context),
    textScaler: scaler,
    locale: Localizations.localeOf(context),
    maxLines: 1,
  )..layout();
  final textWidth = text.width.ceilToDouble();
  final textHeight = text.height;
  text.dispose();
  const diameter = GlassNavigationButton.diameter;
  // The play button has a 17 pt icon, an 8 pt icon-label gap and the
  // theme's horizontal padding. The two 48 pt buttons have 10 pt Wrap gaps.
  return textHeight + padding.vertical <= diameter + 2 &&
      width >= textWidth + padding.horizontal + 17 + 8 + 2 * (diameter + 10);
}

class _DetailBackdropScope extends InheritedWidget {
  final String? image;
  const _DetailBackdropScope({required this.image, required super.child});

  static String? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_DetailBackdropScope>()?.image;

  @override
  bool updateShouldNotify(_DetailBackdropScope oldWidget) =>
      image != oldWidget.image;
}

class _DetailScrollBehavior extends ScrollBehavior {
  final ScrollBehavior parent;
  const _DetailScrollBehavior(this.parent);

  @override
  TargetPlatform getPlatform(BuildContext context) =>
      parent.getPlatform(context);

  @override
  Set<PointerDeviceKind> get dragDevices => parent.dragDevices;

  @override
  MultitouchDragStrategy getMultitouchDragStrategy(BuildContext context) =>
      parent.getMultitouchDragStrategy(context);

  @override
  Set<LogicalKeyboardKey> get pointerAxisModifiers =>
      parent.pointerAxisModifiers;

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => parent.buildScrollbar(context, child, details);

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    // Paint the page backdrop inside Android's StretchEffect ImageFiltered pass
    // so scrolling glass controls sample the page background rather than
    // transparent pixels when the user pulls past the edge.
    return parent.buildOverscrollIndicator(
      context,
      _DetailAmbient(child: child),
      details,
    );
  }

  @override
  GestureVelocityTrackerBuilder velocityTrackerBuilder(BuildContext context) =>
      parent.velocityTrackerBuilder(context);

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      parent.getScrollPhysics(context);

  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(
    BuildContext context,
  ) => parent.getKeyboardDismissBehavior(context);

  @override
  bool shouldNotify(_DetailScrollBehavior oldDelegate) =>
      parent != oldDelegate.parent;
}

class _DetailAmbient extends StatelessWidget {
  final Widget child;
  const _DetailAmbient({required this.child});

  @override
  Widget build(BuildContext context) =>
      Ambient.detail(image: _DetailBackdropScope.of(context), child: child);
}

class _DetailSection extends StatelessWidget {
  final String title;
  final Widget child;
  final ValueChanged<BuildContext> onAll;
  const _DetailSection({
    required this.title,
    required this.child,
    required this.onAll,
  });
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 24),
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Builder(
                builder: (trigger) => TextButton(
                  onPressed: () => onAll(trigger),
                  child: Text(context.tr('查看全部')),
                ),
              ),
            ],
          ),
        ),
        child,
      ],
    ),
  );
}

class PersonCard extends StatelessWidget {
  final Json person;
  final Server server;
  final double? shelfWidth;
  static double extent(BuildContext context, {double? shelfWidth}) {
    final scaler = MediaQuery.textScalerOf(context);
    final imageHeight = shelfWidth == null ? 78.0 : shelfWidth / 1.65;
    return imageHeight + 18 + 3 * scaler.scale(12) + 1.5 * scaler.scale(10);
  }

  const PersonCard({
    super.key,
    required this.person,
    required this.server,
    this.shelfWidth,
  });
  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(context, (s) => s.flag('showPreviewImage'))!;
    return PressableCard(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => BrowsePage(
            server: server,
            title: string(person['Name']),
            backdrop: context.findAncestorWidgetOfExactType<Ambient>()?.image,
            params: {
              'PersonIds': person['Id'],
              'IncludeItemTypes': 'Movie,Series,BoxSet,MusicAlbum',
            },
          ),
        ),
      ),
      child: SizedBox(
        width: shelfWidth ?? 88,
        child: Column(
          crossAxisAlignment: shelfWidth == null
              ? CrossAxisAlignment.center
              : CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: shelfWidth ?? 78,
              height: shelfWidth == null ? 78 : shelfWidth! / 1.65,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(
                  shelfWidth == null ? 39 : 12,
                ),
                child: Artwork(
                  url:
                      app.flag('showPreviewImage') &&
                          person['PrimaryImageTag'] != null
                      ? app
                            .api(server)
                            .image(
                              string(person['Id']),
                              'Primary',
                              tag: person['PrimaryImageTag'],
                              width: shelfWidth == null
                                  ? 180
                                  : (shelfWidth! * 2).ceil(),
                            )
                      : null,
                  fallback: ColoredBox(
                    color: Theme.of(context)
                        .colorScheme
                        .surfaceContainerHighest,
                    child: const Icon(
                      CupertinoIcons.person,
                      color: Color(0xff8c9db8),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              string(person['Name']),
              maxLines: 2,
              textAlign: shelfWidth == null
                  ? TextAlign.center
                  : TextAlign.start,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 3),
            Text(
              string(person['Role'], string(person['Type'])),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10, color: secondaryText(context)),
            ),
          ],
        ),
      ),
    );
  }
}

void showPeople(BuildContext context, List<Json> people, Server server) =>
    sheet(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetHeader(context.tr('全部演职人员')),
          Flexible(
            child: GridView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.all(20),
              itemCount: people.length,
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 120,
                mainAxisExtent: PersonCard.extent(context),
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
              ),
              itemBuilder: (context, i) =>
                  PersonCard(person: people[i], server: server),
            ),
          ),
        ],
      ),
    );

class SourceInformation extends StatelessWidget {
  final Json source, fallback;
  final bool expanded;
  const SourceInformation({
    super.key,
    required this.source,
    this.fallback = const {},
    this.expanded = false,
  });

  @override
  Widget build(BuildContext context) {
    final sourceStreams = objects(source['MediaStreams']);
    final streams = sourceStreams.isEmpty
        ? objects(fallback['MediaStreams'])
        : sourceStreams;
    final video = streams.where((s) => s['Type'] == 'Video').firstOrNull ?? {};
    final bitrate = number(source['Bitrate'], number(video['BitRate']));
    String tracks(String type) => streams
        .where((s) => s['Type'] == type)
        .map(
          (s) => string(
            s['DisplayTitle'],
            string(s['Language'], string(s['Codec'])),
          ),
        )
        .where((s) => s.isNotEmpty)
        .join(' · ');
    final summary = {
      context.tr('分辨率'): resolution(video, false),
      context.tr('编码'): string(video['Codec']).toUpperCase(),
      context.tr('码率'): bitrate > 0
          ? '${(bitrate / 1000000).toStringAsFixed(2)} Mbps'
          : '',
      context.tr('大小'): formatSize(
        number(source['Size'], number(fallback['Size'])),
      ),
      context.tr('音轨'): tracks('Audio'),
      context.tr('字幕'): tracks('Subtitle'),
    };
    final fps = number(
      video['RealFrameRate'],
      number(video['AverageFrameRate']),
    );
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      initiallyExpanded: expanded,
      title: Text(string(source['Name'], context.tr('媒体文件'))),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final entry in summary.entries)
          if (entry.value.isNotEmpty) _MediaField(entry.key, entry.value),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(context.tr('高级技术信息')),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (fps > 0)
              _MediaField(
                context.tr('帧率'),
                '${double.parse(fps.toStringAsFixed(3))} fps',
              ),
            for (final key in [
              'Path',
              'Container',
              'Size',
              'Bitrate',
              'Protocol',
            ])
              if (source[key] != null) _MediaField(key, '${source[key]}'),
            for (final stream in streams)
              ExpansionTile(
                title: Text(
                  string(stream['DisplayTitle'], string(stream['Type'])),
                ),
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final entry in stream.entries)
                    if (entry.value != null &&
                        entry.value is! Map &&
                        entry.value is! List)
                      _MediaField(entry.key, '${entry.value}'),
                ],
              ),
          ],
        ),
      ],
    );
  }
}

class _MediaField extends StatelessWidget {
  final String label, value;
  const _MediaField(this.label, this.value);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: SelectableText.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label  ',
            style: TextStyle(
              color: secondaryText(context),
              fontWeight: FontWeight.w600,
            ),
          ),
          TextSpan(text: value),
        ],
      ),
    ),
  );
}
