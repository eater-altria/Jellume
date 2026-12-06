import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/pagination.dart';
import '../core/home_controller.dart';
import '../core/top_shelf.dart';
import 'page_visibility.dart';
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
    final appleTv = TvMode.isAppleTv(context);
    final tv = TvMode.of(context);
    final sections =
        controller?.sections.where((entry) => entry.key != 'resume').toList() ??
        [];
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
              child: PageTitle(
                context.tr('现在，开始放映'),
                subtitle: server.name,
                actions: [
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
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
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
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    SizedBox(
                      height: appleTv ? 150 : 116,
                      child: ListView.separated(
                        scrollCacheExtent: tv
                            ? const ScrollCacheExtent.viewport(.5)
                            : null,
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        scrollDirection: Axis.horizontal,
                        itemCount: libraries.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 12),
                        itemBuilder: (context, i) {
                          final lib = libraries[i];
                          final image = app.flag('showPreviewImage')
                              ? api.artwork(lib)
                              : null;
                          return LibraryTile(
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
  final pages = PageController();
  Timer? timer;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (mounted &&
          widget.active &&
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

  @override
  void didUpdateWidget(HeroCarousel old) {
    super.didUpdateWidget(old);
    final currentId = old.items.elementAtOrNull(index)?.id;
    final next = widget.items.indexWhere((i) => i.id == currentId);
    final target = next < 0 ? 0 : next;
    if (target != index) {
      index = target;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && pages.hasClients) pages.jumpToPage(target);
      });
    }
  }

  void move(int direction) {
    if (!pages.hasClients || widget.items.length < 2) return;
    final target = (index + direction) % widget.items.length;
    if (TvMode.usesLightweightRendering(context) ||
        MediaQuery.disableAnimationsOf(context)) {
      pages.jumpToPage(target);
    } else {
      pages.animateToPage(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    }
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
    final appleTv = TvMode.isAppleTv(context);
    final compact = size.width > size.height && size.height < 600;
    final item = widget.items[index];
    final app = AppScope.select(context, (s) => s.flag('showPreviewImage'))!;
    final api = app.api(widget.server);
    final metadata = [
      item.localizedSubtitle(context.strings),
      if (item.rating > 0) '★ ${item.rating.toStringAsFixed(1)}',
    ].where((s) => s.isNotEmpty).join('  ');
    return ClipRRect(
      borderRadius: BorderRadius.circular(30),
      child: Stack(
        children: [
          Positioned.fill(
            child: PageView.builder(
              controller: pages,
              itemCount: widget.items.length,
              onPageChanged: (i) {
                setState(() => index = i);
                widget.onChanged(widget.items[i]);
              },
              itemBuilder: (context, i) {
                final movie = widget.items[i];
                return GestureDetector(
                  onTap: () => openMedia(context, widget.server, movie),
                  onLongPress: () =>
                      mediaActions(context, widget.server, movie),
                  child: Artwork(
                    url: app.flag('showPreviewImage')
                        ? homeHeroArtwork(api, movie)
                        : null,
                  ),
                );
              },
            ),
          ),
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
          ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: compact
                  ? (appleTv ? 200 : 170)
                  : (size.height * (appleTv ? .43 : .36)).clamp(
                      210.0,
                      appleTv ? 500.0 : 420.0,
                    ),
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
                  Row(
                    children: [
                      Expanded(
                        child: IgnorePointer(
                          child: Text(
                            context.tr('为你精选'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      if (widget.items.length > 1)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: IgnorePointer(
                            child: Text(
                              '${index + 1} / ${widget.items.length}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                      ArtworkControlGlass(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: context.tr('上一张'),
                              onPressed: widget.items.length < 2
                                  ? null
                                  : () => move(-1),
                              color: ArtworkControlGlass.foreground(context),
                              icon: const Icon(
                                CupertinoIcons.chevron_left,
                                size: 18,
                              ),
                            ),
                            const SizedBox(
                              height: 18,
                              child: VerticalDivider(
                                width: 1,
                                thickness: .7,
                                color: Color(0x3817191c),
                              ),
                            ),
                            IconButton(
                              tooltip: context.tr('下一张'),
                              onPressed: widget.items.length < 2
                                  ? null
                                  : () => move(1),
                              color: ArtworkControlGlass.foreground(context),
                              icon: const Icon(
                                CupertinoIcons.chevron_right,
                                size: 18,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: EdgeInsets.only(top: compact ? 4 : 18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        IgnorePointer(
                          child: Text(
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
                        ),
                        if (metadata.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: IgnorePointer(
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
                          ),
                        SizedBox(height: compact ? 6 : 12),
                        ArtworkControlGlass(
                          child: TextButton.icon(
                            onPressed: () =>
                                openMedia(context, widget.server, item),
                            style: TextButton.styleFrom(
                              foregroundColor: ArtworkControlGlass.foreground(
                                context,
                              ),
                              minimumSize: const Size(48, 48),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 10,
                              ),
                            ),
                            icon: const Icon(
                              CupertinoIcons.play_fill,
                              size: 17,
                            ),
                            label: Text(
                              context.tr('查看详情'),
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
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
        ],
      ),
    );
  }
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
    builder: (context, _) => _section(context),
  );

  Widget _section(BuildContext context) {
    final pager = widget.pager;
    final tv = TvMode.of(context);
    final appleTv = TvMode.isAppleTv(context);
    final cardWidth = widget.landscape
        ? (appleTv ? 312.0 : (tv ? 252.0 : 235.0))
        : (appleTv ? 205.0 : (tv ? 160.0 : 130.0));
    if (!pager.loading && pager.error == null && pager.items.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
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
                  onPressed: () => Navigator.push(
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
                  ),
                  child: Text(
                    context.tr('查看全部'),
                    style: TextStyle(fontSize: 12),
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
              height: mediaCardExtent(
                context,
                cardWidth,
                landscape: widget.landscape,
              ),
              child: ListView.separated(
                key: PageStorageKey(widget.pager),
                scrollCacheExtent: tv
                    ? const ScrollCacheExtent.viewport(.5)
                    : null,
                controller: scroll,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                scrollDirection: Axis.horizontal,
                itemCount:
                    pager.items.length +
                    (pager.complete || pager.refreshing ? 0 : 1),
                separatorBuilder: (_, _) => const SizedBox(width: 13),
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
  final VoidCallback onTap;
  const LibraryTile({
    super.key,
    required this.server,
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
        child: SizedBox(
          width: TvMode.isAppleTv(context) ? 240 : 188,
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
    );
  }
}
