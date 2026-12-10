import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/pagination.dart';
import '../core/home_controller.dart';
import '../core/top_shelf.dart';
import 'page_visibility.dart';
import 'page_control.dart';
import 'library_cover_collage.dart';
import 'media_artwork_frame.dart';
import 'browse.dart';
import 'components.dart';
import 'theme.dart';
import 'tv_mode.dart';
import 'servers.dart';
import 'disconnected_page.dart';

class HomePage extends StatefulWidget {
  final Server? server;
  final bool active;
  final VoidCallback search;
  final double bottomInset;
  final TopShelfPublisher? topShelf;
  const HomePage({
    super.key,
    this.bottomInset = 0,
    this.server,
    required this.search,
    this.active = true,
    this.topShelf,
  });
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with PageVisibility<HomePage> {
  HomeController? controller;
  @override
  bool get pageEnabled => widget.active;
  List<MediaItem> get libraries => controller?.libraries ?? [];
  Map<String, MediaPager> get rows => controller?.rows ?? {};
  bool get loading => controller?.loading ?? false;
  Object? get error => controller?.error;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (controller != null || widget.server == null) return;
    final preload = widget.topShelf != null && !isPageActive;
    final home = controller = HomeController(
      AppScope.select(context, (s) => s.active)!.api(widget.server!),
      active: isPageActive || preload,
    )..addListener(update);
    unawaited(
      home.refresh().whenComplete(() {
        if (preload && mounted) home.setActive(isPageActive);
      }),
    );
  }

  @override
  void visibilityChanged(bool active) => controller?.setActive(active);
  Future<void> load() => controller?.refresh() ?? Future.value();
  void update() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final server = widget.server;
    if (server == null) {
      return DisconnectedPage(
        tab: DisconnectedTab.home,
        bottomInset: widget.bottomInset,
        onAdd: ServerForm.show,
      );
    }
    final app = AppScope.select(
      context,
      (s) => (s.active, s.revision, s.flag('showPreviewImage')),
    )!;
    final api = app.api(server);
    final heroes = controller?.heroes ?? <MediaItem>[];
    final hero = controller?.hero;
    if (controller != null && !loading && error == null) {
      widget.topShelf?.publish(api, heroes, context.strings);
    }
    final tv = TvMode.of(context);
    final sections =
        controller?.sections.where((entry) => entry.key != 'resume').toList() ??
        [];
    final actions = <Widget>[
      if (!tv) ...[
        Builder(
          builder: (trigger) => IconButton(
            tooltip: context.tr('选择服务器'),
            onPressed: () => sheet(
              trigger,
              SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SheetHeader(context.tr('切换服务器')),
                    ...app.servers.map(
                      (s) => ListTile(
                        leading: ServerIcon(s.protocol),
                        title: Text(s.name),
                        subtitle: Text(s.userName),
                        trailing: s.id == server.id
                            ? const Icon(CupertinoIcons.checkmark)
                            : null,
                        onTap: () {
                          app.select(s);
                          Navigator.pop(context);
                        },
                      ),
                    ),
                    const SizedBox(height: 18),
                  ],
                ),
              ),
            ),
            icon: const Icon(CupertinoIcons.square_stack_3d_up),
          ),
        ),
        IconButton(
          tooltip: context.tr('搜索'),
          onPressed: widget.search,
          icon: const Icon(CupertinoIcons.search),
        ),
      ],
    ];
    final home = Ambient(
      contentBackground: true,
      image: hero == null ? null : api.artwork(hero, 'Backdrop', 480),
      child: RefreshIndicator(
        onRefresh: load,
        child: CustomScrollView(
          key: PageStorageKey('home/${server.id}'),
          scrollCacheExtent: tv ? const ScrollCacheExtent.viewport(.75) : null,
          slivers: [
            SliverToBoxAdapter(
              child: tv
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                      child: Text(
                        server.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(color: secondaryText(context)),
                      ),
                    )
                  : PageTitle(
                      context.tr('现在，开始放映'),
                      subtitle: server.name,
                      actions: actions,
                    ),
            ),
            if (error != null)
              SliverToBoxAdapter(
                child: FeedbackPane(
                  title: context.tr('媒体库加载失败'),
                  message: readableError(error!, context.strings),
                  retry: load,
                ),
              ),
            if (loading && libraries.isEmpty)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(60),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ),
            if (heroes.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: HeroCarousel(
                    server: server,
                    items: heroes,
                    active: isPageActive,
                    onChanged: controller!.selectHero,
                  ),
                ),
              ),
            if (rows['resume'] case final resume?)
              SliverToBoxAdapter(
                child: MediaSection(
                  key: ValueKey(resume),
                  active: isPageActive,
                  server: server,
                  title: context.tr('继续观看'),
                  pager: resume,
                  landscape: true,
                ),
              ),
            if (libraries.isNotEmpty)
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: EdgeInsets.fromLTRB(20, 0, 20, 12),
                      child: Text(
                        context.tr('我的媒体'),
                        style: tv
                            ? Theme.of(context).textTheme.headlineSmall
                            : const TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w600,
                              ),
                      ),
                    ),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final width = tv
                            ? _tvShelfCardWidth(constraints.maxWidth)
                            : 188.0;
                        return SizedBox(
                          height: tv
                              ? width * 9 / 16 + _tvShelfFocusGutter * 2
                              : 116,
                          child: ListView.separated(
                            scrollCacheExtent: tv
                                ? const ScrollCacheExtent.viewport(.5)
                                : null,
                            padding: EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: tv ? _tvShelfFocusGutter : 0,
                            ),
                            scrollDirection: Axis.horizontal,
                            itemCount: libraries.length,
                            separatorBuilder: (_, _) =>
                                SizedBox(width: tv ? _tvShelfGap : 12),
                            itemBuilder: (context, i) {
                              final lib = libraries[i];
                              final image = app.flag('showPreviewImage')
                                  ? api.artwork(lib)
                                  : null;
                              return LibraryTile(
                                width: width,
                                server: server,
                                library: lib,
                                items: rows[lib.id]?.items ?? const [],
                                cover: image,
                                onTap: () => openMedia(
                                  context,
                                  server,
                                  lib,
                                  libraryRoot: true,
                                ),
                              );
                            },
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 24),
                  ],
                ),
              ),
            if (sections.isNotEmpty)
              SliverList.builder(
                itemCount: sections.length,
                findChildIndexCallback: (key) {
                  final index = sections.indexWhere(
                    (entry) => ValueKey(entry.key) == key,
                  );
                  return index < 0 ? null : index;
                },
                itemBuilder: (context, index) {
                  final entry = sections[index];
                  return MediaSection(
                    key: ValueKey(entry.key),
                    isLatest: entry.key != 'next',
                    active: isPageActive,
                    server: server,
                    title: entry.key == 'next'
                        ? context.tr('接下来')
                        : context.tr('最新{0}', [
                            libraries
                                    .where((l) => l.id == entry.key)
                                    .firstOrNull
                                    ?.localizedName(context.strings) ??
                                '',
                          ]),
                    pager: entry.value,
                    landscape: entry.key == 'next',
                  );
                },
              ),
            if (!loading && error == null && libraries.isEmpty)
              SliverToBoxAdapter(
                child: FeedbackPane(
                  title: context.tr('还没有媒体库'),
                  message: context.tr('请先在服务器中添加媒体库，并授予当前账号访问权限。'),
                ),
              ),
            SliverToBoxAdapter(
              child: SizedBox(height: widget.bottomInset + 12),
            ),
          ],
        ),
      ),
    );
    if (Theme.of(context).platform != TargetPlatform.android) return home;
    return NotificationListener<OverscrollIndicatorNotification>(
      onNotification: (notification) {
        // RefreshIndicator owns the top pull. A second, stretched rendering
        // pass moves the poster relative to the lenses' screen-space samples.
        if (notification.depth == 0 && notification.leading) {
          notification.disallowIndicator();
        }
        return false;
      },
      child: home,
    );
  }
}

class HeroCarousel extends StatefulWidget {
  final Server server;
  final List<MediaItem> items;
  final bool active;
  final ValueChanged<MediaItem> onChanged;
  const HeroCarousel({
    super.key,
    required this.server,
    required this.items,
    required this.active,
    required this.onChanged,
  });
  @override
  State<HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<HeroCarousel> {
  int index = 0;
  ({int index, Object token})? _remotePage;
  bool focusedOnTv = false;
  bool interactingWithDots = false;
  final pages = PageController();
  Timer? timer;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (mounted &&
          widget.active &&
          !focusedOnTv &&
          !interactingWithDots &&
          pages.hasClients &&
          widget.items.length > 1 &&
          !TvMode.usesLightweightRendering(context) &&
          !MediaQuery.disableAnimationsOf(context) &&
          (ModalRoute.of(context)?.isCurrent ?? true)) {
        pages.animateToPage(
          (index + 1) % widget.items.length,
          duration: const Duration(milliseconds: 400),
          curve: Curves.easeInOut,
        );
      }
    });
  }

  void _goToPage(int target, {required bool animated}) {
    if (!pages.hasClients || target < 0 || target >= widget.items.length) {
      return;
    }
    if (!animated ||
        TvMode.usesLightweightRendering(context) ||
        MediaQuery.disableAnimationsOf(context)) {
      pages.jumpToPage(target);
    } else {
      pages.animateToPage(
        target,
        duration: const Duration(milliseconds: 300),
        curve: const Cubic(0.32, 0.72, 0, 1),
      );
    }
  }

  @override
  void didUpdateWidget(HeroCarousel old) {
    super.didUpdateWidget(old);
    final currentId = old.items.elementAtOrNull(index)?.id;
    final next = widget.items.indexWhere((i) => i.id == currentId);
    final target = next < 0 ? 0 : next;
    final pending = _remotePage?.index;
    final targetChanged =
        pending != null &&
        widget.items.elementAtOrNull(pending)?.id !=
            old.items.elementAtOrNull(pending)?.id;
    if (target != index || targetChanged) {
      _remotePage = null;
      index = target;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && pages.hasClients) pages.jumpToPage(target);
      });
    }
  }

  KeyEventResult handleDirection(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => -1,
      LogicalKeyboardKey.arrowRight => 1,
      _ => 0,
    };
    if (direction == 0 || !pages.hasClients) {
      return KeyEventResult.ignored;
    }
    final ltr = Directionality.of(context) == TextDirection.ltr;
    final target =
        (_remotePage?.index ?? index) + (ltr ? direction : -direction);
    if (target < 0 || target >= widget.items.length) {
      return _remotePage == null
          ? KeyEventResult.ignored
          : KeyEventResult.handled;
    }
    if (TvMode.reduceMotionOf(context)) {
      _remotePage = null;
      pages.jumpToPage(target);
    } else {
      final request = _remotePage = (index: target, token: Object());
      unawaited(
        pages
            .animateToPage(
              target,
              duration: tvScrollDuration,
              curve: tvScrollCurve,
            )
            .whenComplete(() {
              if (_remotePage == request) _remotePage = null;
            }),
      );
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    timer?.cancel();
    pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final size = MediaQuery.sizeOf(context);
    final tv = TvMode.of(context);
    final compact = size.width > size.height && size.height < 600;
    final item = widget.items[index];
    final app = AppScope.select(context, (s) => s.flag('showPreviewImage'))!;
    final api = app.api(widget.server);
    final metadata = [
      item.localizedSubtitle(context.strings),
      if (item.rating > 0) '★ ${item.rating.toStringAsFixed(1)}',
    ].where((s) => s.isNotEmpty).join('  ');
    final radius = tv ? 18.0 : 30.0;
    final dots = CarouselPageControl(
      count: widget.items.length,
      currentPage: index,
      controller: pages,
      backgroundStyle: tv
          ? PageControlBackgroundStyle.minimal
          : PageControlBackgroundStyle.automatic,
      interactive: !tv,
      activeColor: tv ? Colors.white : null,
      dotSize: tv ? 8.0 : 7.5,
      inactiveDotSize: 6.0,
      dotPitch: tv ? 15.0 : 16.0,
      onPageSelected: tv ? null : _goToPage,
      onInteractionChanged: tv
          ? null
          : (active) => interactingWithDots = active,
    );
    final previews = app.flag('showPreviewImage');
    final images = PageView.builder(
      controller: pages,
      itemCount: widget.items.length,
      onPageChanged: (i) {
        setState(() => index = i);
        widget.onChanged(widget.items[i]);
      },
      itemBuilder: (context, i) {
        final media = widget.items[i];
        if (tv && previews) return _TvHeroArtwork(api: api, item: media);
        return Artwork(url: previews ? homeHeroArtwork(api, media) : null);
      },
    );
    final artwork = tv
        ? _TvHeroPanel(
            title: item.localizedName(context.strings),
            metadata: metadata,
            images: images,
            dots: dots,
            radius: radius,
          )
        : ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: Stack(
              children: [
                Positioned.fill(child: images),
                const Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: [.18, .65, 1],
                          colors: [
                            Colors.transparent,
                            Color(0x5a101a2c),
                            Color(0xf0122031),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                IgnorePointer(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: compact
                          ? 170
                          : (size.height * .36).clamp(210.0, 420.0),
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: compact ? 16 : 20,
                        vertical: compact ? 8 : 14,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.tr('为你精选'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Padding(
                            padding: EdgeInsets.only(top: compact ? 4 : 18),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.localizedName(context.strings),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: compact ? 23 : 29,
                                    fontWeight: FontWeight.w600,
                                    height: 1.2,
                                  ),
                                ),
                                if (metadata.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text(
                                      metadata,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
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
    final card = TvAction(
      radius: radius,
      showFocus: !tv,
      onPressed: () => openMedia(context, widget.server, item),
      child: GestureDetector(
        onLongPress: () => mediaActions(context, widget.server, item),
        child: tv
            ? TvFocusArtwork(radius: radius, scale: 1.02, child: artwork)
            : artwork,
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (tv)
          Focus(
            canRequestFocus: false,
            onKeyEvent: handleDirection,
            onFocusChange: (focused) => focusedOnTv = focused,
            child: card,
          )
        else
          card,
        if (!tv)
          Padding(
            padding: EdgeInsets.only(top: compact ? 2 : 4),
            child: Center(child: dots),
          ),
      ],
    );
  }
}

class _TvHeroPanel extends StatelessWidget {
  const _TvHeroPanel({
    required this.title,
    required this.metadata,
    required this.images,
    required this.dots,
    required this.radius,
  });

  final String title, metadata;
  final Widget images, dots;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final screen = MediaQuery.sizeOf(context);
    final inset = (screen.shortestSide * .035).clamp(12.0, 36.0);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: screen.height * .60),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Stack(
          alignment: Alignment.bottomCenter,
          children: [
            Positioned.fill(child: images),
            IgnorePointer(
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0, .3, 1],
                    colors: [
                      Colors.transparent,
                      Color(0xb3101722),
                      Color(0xeb101722),
                    ],
                  ),
                ),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(inset, inset * 2, inset, inset),
                  child: Row(
                    textDirection: TextDirection.ltr,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        flex: 3,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          textDirection: TextDirection.ltr,
                          children: [
                            Text(
                              title,
                              textAlign: TextAlign.left,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.displaySmall?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                shadows: const [
                                  Shadow(blurRadius: 4, color: Colors.black87),
                                ],
                              ),
                            ),
                            if (metadata.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                metadata,
                                textAlign: TextAlign.left,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      SizedBox(width: inset),
                      Expanded(
                        child: Align(
                          alignment: Alignment.bottomRight,
                          child: FittedBox(fit: BoxFit.scaleDown, child: dots),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TvHeroArtwork extends StatelessWidget {
  const _TvHeroArtwork({required this.api, required this.item});
  final MediaApi api;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final urls = [
      api.artwork(item, 'Backdrop', 1920),
      // With no Thumb tag the API aliases this lookup to Backdrop or Primary.
      if (string(object(item.data['ImageTags'])['Thumb']).isNotEmpty)
        api.artwork(item, 'Thumb', 1920),
      api.artwork(item, 'Primary', 1200),
    ];
    Widget? fallback;
    for (final url in urls.reversed.nonNulls) {
      fallback = Artwork(
        api: api,
        url: url,
        fit: BoxFit.cover,
        fallback: fallback,
      );
    }
    return fallback ?? const Artwork();
  }
}

const _tvShelfGap = 20.0;
const _tvShelfFocusGutter = 10.0;

// Four landscape cards across a standard TV content pane, after the rail.
double _tvShelfCardWidth(double viewport, {bool portrait = false}) {
  final usable = viewport - 40;
  final columns = (usable / (portrait ? 145 : 190)).floor().clamp(
    1,
    portrait ? 6 : 4,
  );
  return (usable - (columns - 1) * _tvShelfGap) / columns;
}

class MediaSection extends StatefulWidget {
  final Server server;
  final String title;
  final MediaPager pager;
  final bool landscape, active, isLatest;
  const MediaSection({
    super.key,
    required this.server,
    required this.title,
    required this.pager,
    this.landscape = false,
    this.active = true,
    this.isLatest = false,
  });
  @override
  State<MediaSection> createState() => _MediaSectionState();
}

class _MediaSectionState extends State<MediaSection> {
  final scroll = ScrollController();
  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      if (widget.active &&
          scroll.position.extentAfter < 350 &&
          widget.pager.error == null &&
          (ModalRoute.of(context)?.isCurrent ?? true)) {
        widget.pager.load();
      }
    });
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.pager,
    builder: (context, _) => LayoutBuilder(builder: _section),
  );

  Widget _section(BuildContext context, BoxConstraints constraints) {
    final pager = widget.pager;
    final tv = TvMode.of(context);
    final cardWidth = tv
        ? _tvShelfCardWidth(constraints.maxWidth, portrait: !widget.landscape)
        : widget.landscape
        ? 235.0
        : 130.0;
    if (!pager.loading && pager.error == null && pager.items.isEmpty) {
      return const SizedBox.shrink();
    }
    void openSection() => Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => BrowsePage(
          server: widget.server,
          title: widget.title,
          isLatest: widget.isLatest,
          fetch: pager.fetch,
          pageSize: pager.batchSize,
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (tv)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Semantics(
                header: true,
                child: TextButton(
                  onPressed: openSection,
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.onSurface,
                    textStyle: Theme.of(context).textTheme.headlineSmall,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          widget.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Icon(Icons.chevron_right),
                    ],
                  ),
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: openSection,
                    child: Text(
                      context.tr('查看全部'),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          if (pager.items.isEmpty)
            SizedBox(
              height: 100,
              child: Center(
                child: pager.error == null
                    ? const CircularProgressIndicator(strokeWidth: 2)
                    : TextButton(
                        onPressed: () => pager.load(),
                        child: Text(context.tr('加载失败，点此重试')),
                      ),
              ),
            )
          else
            SizedBox(
              height:
                  mediaCardExtent(
                    context,
                    cardWidth,
                    landscape: widget.landscape,
                  ) +
                  (tv ? _tvShelfFocusGutter : 0),
              child: ListView.separated(
                key: PageStorageKey(widget.pager),
                scrollCacheExtent: tv
                    ? const ScrollCacheExtent.viewport(.5)
                    : null,
                controller: scroll,
                padding: EdgeInsets.fromLTRB(
                  20,
                  tv ? _tvShelfFocusGutter : 0,
                  20,
                  0,
                ),
                scrollDirection: Axis.horizontal,
                itemCount:
                    pager.items.length +
                    (pager.complete || pager.refreshing ? 0 : 1),
                separatorBuilder: (_, _) =>
                    SizedBox(width: tv ? _tvShelfGap : 13),
                itemBuilder: (context, i) => i == pager.items.length
                    ? SizedBox(width: 130, child: PagerFooter(pager: pager))
                    : SizedBox(
                        width: cardWidth,
                        child: MediaCard(
                          server: widget.server,
                          item: pager.items[i],
                          landscape: widget.landscape,
                          onTap: () =>
                              openMedia(context, widget.server, pager.items[i]),
                          onLongPress: () => mediaActions(
                            context,
                            widget.server,
                            pager.items[i],
                          ),
                        ),
                      ),
              ),
            ),
        ],
      ),
    );
  }
}

class LibraryTile extends StatelessWidget {
  final Server server;
  final MediaItem library;
  final List<MediaItem> items;
  final String? cover;
  final double width;
  final VoidCallback onTap;
  const LibraryTile({
    super.key,
    required this.server,
    this.width = 188,
    required this.library,
    required this.items,
    required this.cover,
    required this.onTap,
  });
  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(
      context,
      (s) => (
        s.flag('showPreviewImage'),
        s.libraryCoverSource,
        s.flag('thumbnailFill'),
      ),
    )!;
    final preview = app.flag('showPreviewImage');
    final useServerCover =
        preview && app.libraryCoverSource == 'server' && cover != null;
    final seen = <String>{};
    final posters = preview
        ? items
              .map((item) => app.api(server).artwork(item))
              .nonNulls
              .where(seen.add)
              .take(4)
              .toList()
        : <String>[];
    final hasImageBackdrop = useServerCover || posters.isNotEmpty;
    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark(context)
              ? const [Color(0xff24364f), Color(0xff35283d)]
              : const [Color(0xffe3edfa), Color(0xfff4e9f6)],
        ),
      ),
      child: posters.isNotEmpty
          ? LibraryCoverCollage(
              posters: posters,
              fit: app.flag('thumbnailFill') ? BoxFit.cover : BoxFit.contain,
            )
          : Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 14, top: 16),
                child: Icon(
                  library.collectionType == 'tvshows'
                      ? CupertinoIcons.tv
                      : CupertinoIcons.film,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
    );
    return Semantics(
      button: true,
      label: library.localizedName(context.strings),
      excludeSemantics: true,
      onTap: onTap,
      child: PressableCard(
        onTap: onTap,
        showTvFocus: false,
        child: SizedBox(
          width: width,
          child: TvFocusArtwork(
            radius: 22,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  MediaArtworkFrame(
                    radius: 22,
                    child: useServerCover
                        ? Artwork(
                            url: cover,
                            fit: app.flag('thumbnailFill')
                                ? BoxFit.cover
                                : BoxFit.contain,
                            fallback: fallback,
                          )
                        : fallback,
                  ),
                  if (hasImageBackdrop)
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Colors.black87],
                        ),
                      ),
                    ),
                  PositionedDirectional(
                    start: 14,
                    end: 14,
                    bottom: 10,
                    child: Text(
                      library.localizedName(context.strings),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: hasImageBackdrop
                            ? Colors.white
                            : Theme.of(context).colorScheme.onSurface,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
