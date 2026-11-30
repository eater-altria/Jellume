import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
import 'package:flutter/rendering.dart' show ScrollDirection;

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/pagination.dart';
import 'components.dart';
import 'theme.dart';
import 'detail.dart';
import 'page_visibility.dart';
import 'library_poster_export_page.dart';

void openMedia(
  BuildContext context,
  Server server,
  MediaItem item, {
  bool libraryRoot = false,
}) {
  Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => libraryRoot || item.isContainer
          ? BrowsePage(
              server: server,
              title: item.localizedName(context.strings),
              container: item,
              libraryRoot: libraryRoot,
            )
          : DetailPage(server: server, initial: item),
    ),
  );
}

const librarySorts = {
  'SortName': '名称',
  'DateCreated': '添加日期',
  'ProductionYear': '年份',
  'PremiereDate': '首播日期',
  'CommunityRating': '评分',
  'CriticRating': '影评人评分',
  'DatePlayed': '播放日期',
  'PlayCount': '播放次数',
  'Runtime': '时长',
};
List<String> filterValues(Json json, String key) =>
    (json[key] is List ? json[key] as List : [])
        .map((value) => value is Map ? value['Name'] : value)
        .where((value) => value is String || value is num)
        .map((value) => '$value')
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();

class BrowsePage extends StatefulWidget {
  final Server server;
  final String title;
  final MediaItem? container;

  /// A /Views result is a library regardless of its server-provided Type.
  final bool libraryRoot;
  final bool isLatest;
  final Json params;
  final PageFetcher? fetch;
  final int pageSize;
  final String? backdrop;
  const BrowsePage({
    super.key,
    required this.server,
    required this.title,
    this.container,
    this.libraryRoot = false,
    this.isLatest = false,
    this.params = const {},
    this.fetch,
    this.pageSize = 36,
    this.backdrop,
  });
  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage>
    with SingleTickerProviderStateMixin, PageVisibility<BrowsePage> {
  late final _toolbar = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
    value: 1,
  );
  late final _toolbarFade = _toolbar.drive(CurveTween(curve: Curves.easeInOut));

  bool _onBodyScroll(UserScrollNotification notification) {
    if ((widget.fetch != null && !widget.isLatest) ||
        notification.depth != 0 ||
        notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (notification.direction == ScrollDirection.forward) {
      _toolbar.forward();
    } else if (notification.direction == ScrollDirection.reverse &&
        notification.metrics.maxScrollExtent >
            notification.metrics.minScrollExtent &&
        !notification.metrics.outOfRange) {
      _toolbar.reverse();
    }
    return false;
  }

  MediaPager? pager;
  final scroll = ScrollController();
  String sort = 'SortName',
      order = 'Ascending',
      view = 'items',
      facetSearch = '';
  Json filters = {};
  Json? facets;
  Object? facetError;
  bool facetLoading = false, _facetInterrupted = false;
  RequestScope facetScope = RequestScope();
  bool get facetMode => view == 'genres' || view == 'tags';
  bool get favorites =>
      view == 'favorites' || filters['Filters'] == 'IsFavorite';
  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      if (isPageActive &&
          !facetMode &&
          scroll.position.extentAfter < 600 &&
          pager?.error == null) {
        pager?.load();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (pager != null) {
      reconcileFavorites();
      return;
    }
    final preference = AppScope.read(context)
        .libraryPreference(widget.server, widget.container?.id ?? widget.title);
    sort = librarySorts.containsKey(preference['sort'])
        ? preference['sort']
        : 'SortName';
    order = preference['order'] == 'Descending' ? 'Descending' : 'Ascending';
    createPager();
  }

  @override
  void visibilityChanged(bool active) {
    if (active) {
      if (facetMode) {
        if (_facetInterrupted) loadFacets();
      } else {
        pager?.resume();
      }
    } else {
      pager?.pause();
      if (facetLoading) {
        _facetInterrupted = true;
        facetLoading = false;
        facetScope.cancel();
      }
    }
  }

  void reconcileFavorites() {
    if (!favorites) return;
    final app = AppScope.read(context);
    pager?.removeWhere((item) => !app.current(widget.server, item).favorite);
  }

  void createPager() {
    if (!facetMode) {
      facetScope.cancel();
      facetLoading = false;
      _facetInterrupted = false;
    }
    _toolbar.forward();
    pager?.dispose();
    final app = AppScope.read(context),
        api = AppScope.read(context).api(widget.server);
    final query = <String, dynamic>{
      'ParentId': widget.container?.id,
      'IncludeItemTypes': widget.container == null
          ? 'Movie,Series,Episode,BoxSet,MusicAlbum'
          : libraryTypes(widget.container!),
      'GroupItemsIntoCollections': false,
      'Limit': widget.pageSize,
      'SortBy': '${app.flag('sortFoldersSeparately') ? 'IsFolder,' : ''}$sort',
      'SortOrder': app.flag('sortFoldersSeparately')
          ? 'Descending,$order'
          : order,
      ...widget.params,
      ...filters,
      if (favorites) 'Filters': 'IsFavorite',
    };
    pager = MediaPager(
      (offset, scope) =>
          widget.fetch?.call(offset, scope) ??
          api.query({...query, 'StartIndex': offset}, scope),
      batchSize: widget.pageSize,
    )..addListener(update);
    if (!isPageActive || facetMode) pager!.pause();
    pager!.load();
  }

  void update() {
    if (!mounted) return;
    if (!facetMode && pager?.items.isEmpty == true) _toolbar.forward();
    setState(() {});
  }

  Future<void> loadFacets({bool refresh = false}) async {
    if (widget.container == null ||
        facetLoading ||
        (!refresh && facets != null && !_facetInterrupted)) {
      return;
    }
    if (!isPageActive) {
      _facetInterrupted = true;
      return;
    }
    facetScope.cancel();
    facetScope = RequestScope();
    final work = facetScope;
    setState(() {
      facetLoading = true;
      facetError = null;
      _facetInterrupted = false;
    });
    try {
      final result = await AppScope.read(context)
          .api(widget.server)
          .filters(widget.container!.id, libraryTypes(widget.container!), work);
      work.check();
      if (mounted) setState(() => facets = result);
    } catch (e) {
      if (mounted && !work.cancelled) setState(() => facetError = e);
    } finally {
      if (mounted && !work.cancelled) setState(() => facetLoading = false);
    }
  }

  void selectView(String next) {
    if (view == next) return;
    setState(() {
      view = next;
      facetSearch = '';
      filters = {...filters}..remove('Filters');
    });
    if (facetMode) {
      pager?.pause();
      loadFacets();
    } else {
      setState(createPager);
    }
  }

  Future<void> selectSort() async {
    var selectedSort = sort, selectedOrder = order;
    final applied = await sheet<bool>(
      context,
      StatefulBuilder(
        builder: (context, local) => SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SheetHeader(context.tr('排序方式')),
              RadioGroup<String>(
                groupValue: selectedSort,
                onChanged: (v) => local(() => selectedSort = v!),
                child: Column(
                  children: [
                    for (final entry in librarySorts.entries)
                      RadioListTile<String>(
                        title: Text(context.tr(entry.value)),
                        value: entry.key,
                      ),
                  ],
                ),
              ),
              const Divider(),
              RadioGroup<String>(
                groupValue: selectedOrder,
                onChanged: (v) => local(() => selectedOrder = v!),
                child: Column(
                  children: [
                    RadioListTile<String>(
                      title: Text(context.tr('升序')),
                      value: 'Ascending',
                    ),
                    RadioListTile<String>(
                      title: Text(context.tr('降序')),
                      value: 'Descending',
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(20),
                child: FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(context.tr('完成')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (applied != true || !mounted) return;
    await AppScope.read(context).saveLibraryPreference(
      widget.server,
      widget.container?.id ?? widget.title,
      {'sort': selectedSort, 'order': selectedOrder},
    );
    if (mounted) {
      setState(() {
        sort = selectedSort;
        order = selectedOrder;
        createPager();
      });
    }
  }

  Future<void> selectFilters() async {
    if (widget.container == null) return;
    final result = await sheet<Json>(
      context,
      FilterSheet(
        server: widget.server,
        container: widget.container!,
        initial: {...filters, if (favorites) 'Filters': 'IsFavorite'},
      ),
    );
    if (result != null && mounted) {
      setState(() {
        filters = result;
        view = 'items';
        createPager();
      });
    }
  }

  Future<void> refresh() async {
    if (facetMode) {
      await loadFacets(refresh: true);
    } else {
      await pager?.load(refresh: true);
    }
  }

  @override
  void dispose() {
    _toolbar.dispose();
    facetScope.cancel();
    pager?.dispose();
    scroll.dispose();
    super.dispose();
  }

  Widget facetBody() {
    if (facetLoading && facets == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (facetError != null) {
      return FeedbackPane(
        title: context.tr('分类加载失败'),
        message: readableError(facetError!, context.strings),
        retry: () => loadFacets(refresh: true),
      );
    }
    final values =
        filterValues(facets ?? {}, view == 'genres' ? 'Genres' : 'Tags')
            .where(
              (value) =>
                  value.toLowerCase().contains(facetSearch.toLowerCase()),
            )
            .toList();
    return values.isEmpty
        ? FeedbackPane(
            title: facetSearch.isEmpty
                ? context.tr('服务器暂无分类信息')
                : context.tr('没有匹配的分类'),
          )
        : GridView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(18),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 200,
              mainAxisExtent:
                  40 + MediaQuery.textScalerOf(context).scale(16) * 3,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
            ),
            itemCount: values.length,
            itemBuilder: (context, index) => PressableCard(
              onTap: () => setState(() {
                filters = {
                  ...filters,
                  view == 'genres' ? 'Genres' : 'Tags': values[index],
                };
                view = 'items';
                createPager();
              }),
              child: Semantics(
                button: true,
                child: Glass(
                  // Ambient has already blurred the library backdrop.
                  effect: GlassEffect.surface,
                  accentSurface: true,
                  padding: const EdgeInsets.all(16),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      values[index],
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ),
          );
  }

  @override
  Widget build(BuildContext context) {
    AppScope.select(context, (s) => favorites ? s.favoriteRevision : 0);
    final page = pager, items = pager?.items ?? <MediaItem>[];
    final summary = [
      for (final key in ['Genres', 'Tags', 'Years'])
        ...string(filters[key])
            .split(key == 'Years' ? ',' : '|')
            .where((s) => s.isNotEmpty),
      if (favorites) context.tr('仅看收藏'),
    ];
    final compactTools =
        MediaQuery.sizeOf(context).width < 520 ||
        MediaQuery.textScalerOf(context).scale(14) > 21;
    final canExport =
        widget.fetch == null &&
        widget.container != null &&
        (widget.libraryRoot || widget.container!.type == 'CollectionFolder') &&
        widget.container!.collectionType != 'music';
    final views = {
      'items': context.tr('全部媒体'),
      'favorites': context.tr('收藏'),
      if (widget.container != null) ...{
        'genres': context.tr('类型与风格'),
        'tags': context.tr('标签'),
      },
    };
    final canPop = ModalRoute.of(context)?.impliesAppBarDismissal == true;
    final topInset = widget.isLatest ? MediaQuery.paddingOf(context).top : 0.0;
    final surface = Theme.of(context).colorScheme.surface;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Ambient(
        image: widget.backdrop,
        child: SafeArea(
          top: !widget.isLatest,
          bottom: false,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Column(
                children: [
                  SizeTransition(
                    sizeFactor: _toolbarFade,
                    alignment: Alignment.topCenter,
                    child: FadeTransition(
                      opacity: _toolbarFade,
                      child: Column(
                        children: [
                          Padding(
                            padding: EdgeInsetsDirectional.fromSTEB(
                              canPop
                                  ? 14 + GlassNavigationButton.diameter + 12
                                  : 14,
                              topInset + 6,
                              14 +
                                  GlassNavigationButton.diameter +
                                  12 +
                                  (canExport
                                      ? GlassNavigationButton.diameter + 8
                                      : 0),
                              6,
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minHeight: GlassNavigationButton.diameter,
                              ),
                              child: Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: GlassHeaderTitle(widget.title),
                              ),
                            ),
                          ),
                          if (widget.fetch == null) ...[
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 6,
                              ),
                              child: Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: Wrap(
                                  spacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    if (widget.container != null)
                                      ActionChip(
                                        label: Text(context.tr('筛选')),
                                        avatar: summary.isEmpty
                                            ? null
                                            : FittedBox(
                                                fit: BoxFit.scaleDown,
                                                child: Text(
                                                  '${summary.length}',
                                                ),
                                              ),
                                        onPressed: selectFilters,
                                      ),
                                    if (compactTools)
                                      IconButton(
                                        tooltip: context.tr('排序方式'),
                                        icon: const Icon(
                                          CupertinoIcons.arrow_up_arrow_down,
                                        ),
                                        onPressed: selectSort,
                                      )
                                    else
                                      ActionChip(
                                        tooltip: context.tr('排序方式'),
                                        label: Text(
                                          "${order == 'Ascending' ? '↑' : '↓'} ${context.tr(librarySorts[sort]!)}",
                                        ),
                                        onPressed: selectSort,
                                      ),
                                    PopupMenuButton<String>(
                                      tooltip: context.tr('视图'),
                                      initialValue: view,
                                      onSelected: selectView,
                                      itemBuilder: (_) => [
                                        for (final entry in views.entries)
                                          CheckedPopupMenuItem(
                                            value: entry.key,
                                            checked: view == entry.key,
                                            child: Text(entry.value),
                                          ),
                                      ],
                                      icon: compactTools
                                          ? const Icon(
                                              CupertinoIcons.square_grid_2x2,
                                            )
                                          : null,
                                      child: compactTools
                                          ? null
                                          : Chip(
                                              label: Text(views[view]!),
                                              avatar: const Icon(
                                                CupertinoIcons.chevron_down,
                                                size: 14,
                                              ),
                                            ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                          if (!facetMode && page?.total != null)
                            Align(
                              alignment: Alignment.centerLeft,
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  22,
                                  8,
                                  22,
                                  8,
                                ),
                                child: Text(
                                  context.tr('{0} 项', [page!.total]),
                                  style: TextStyle(
                                    color: secondaryText(context),
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ),
                          if (facetMode &&
                              facetError == null &&
                              (!facetLoading || facets != null)) ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
                              child: TextField(
                                key: ValueKey(view),
                                decoration: InputDecoration(
                                  hintText: context.tr('搜索类型或标签'),
                                  prefixIcon: Icon(CupertinoIcons.search),
                                ),
                                onChanged: (v) =>
                                    setState(() => facetSearch = v),
                              ),
                            ),
                            if (facetLoading) const LinearProgressIndicator(),
                          ],
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: NotificationListener<UserScrollNotification>(
                      onNotification: _onBodyScroll,
                      child: facetMode
                          ? facetBody()
                          : items.isEmpty && page?.loading == true
                          ? const Center(child: CircularProgressIndicator())
                          : items.isEmpty
                          ? FeedbackPane(
                              title: page?.error != null
                                  ? context.tr('加载失败')
                                  : context.tr('没有符合条件的媒体'),
                              message: page?.error == null
                                  ? context.tr('试试调整筛选条件')
                                  : readableError(
                                      page!.error!,
                                      context.strings,
                                    ),
                              retry: page?.error == null
                                  ? null
                                  : () => page!.load(),
                            )
                          : RefreshIndicator(
                              onRefresh: () => page.load(refresh: true),
                              child: CustomScrollView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                controller: scroll,
                                key: PageStorageKey(
                                  'grid/${widget.server.id}/${widget.title}',
                                ),
                                slivers: [
                                  SliverPadding(
                                    padding: const EdgeInsets.all(18),
                                    sliver: SliverGrid.builder(
                                      itemCount: items.length,
                                      gridDelegate: MediaGridDelegate(context),
                                      itemBuilder: (context, i) => MediaCard(
                                        key: ValueKey(
                                          '$view/$filters/${items[i].id}',
                                        ),
                                        server: widget.server,
                                        item: items[i],
                                        onTap: () => openMedia(
                                          context,
                                          widget.server,
                                          items[i],
                                        ),
                                        onLongPress: () => mediaActions(
                                          context,
                                          widget.server,
                                          items[i],
                                        ),
                                      ),
                                    ),
                                  ),
                                  SliverToBoxAdapter(
                                    child: PagerFooter(pager: page!),
                                  ),
                                  const SliverToBoxAdapter(
                                    child: SizedBox(height: 30),
                                  ),
                                ],
                              ),
                            ),
                    ),
                  ),
                  if (summary.isNotEmpty)
                    SafeArea(
                      top: false,
                      left: false,
                      right: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                        child: Glass(
                          effect: GlassEffect.scrollOverlay,
                          padding: const EdgeInsetsDirectional.only(
                            start: 12,
                            end: 4,
                          ),
                          child: Row(
                            children: [
                              Text(
                                '${summary.length}',
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: TextButton(
                                  style: TextButton.styleFrom(
                                    alignment: AlignmentDirectional.centerStart,
                                  ),
                                  onPressed: widget.container == null
                                      ? null
                                      : selectFilters,
                                  child: Text(
                                    summary.join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(
                                          color: secondaryText(context),
                                        ),
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: context.tr('清除筛选'),
                                icon: const Icon(CupertinoIcons.clear_circled),
                                onPressed: () => setState(() {
                                  filters = {};
                                  view = 'items';
                                  createPager();
                                }),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              if (topInset > 0)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: topInset,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            surface.withValues(alpha: .85),
                            surface.withValues(alpha: .65),
                            surface.withValues(alpha: 0),
                          ],
                          stops: const [0, .55, 1],
                        ),
                      ),
                    ),
                  ),
                ),
              PositionedDirectional(
                start: 14,
                end: 14,
                top: topInset + 6,
                child: liquid.GlassBackdropGroup(
                  enabled:
                      canPop &&
                      Theme.of(context).platform == TargetPlatform.android,
                  child: Row(
                    children: [
                      if (canPop) const GlassBackButton(),
                      const Spacer(),
                      if (canExport) ...[
                        GlassNavigationButton(
                          child: PopupMenuButton<String>(
                            iconColor: glassControlForeground(
                              Theme.of(context).colorScheme,
                            ),
                            tooltip: context.tr('更多操作'),
                            icon: const Icon(CupertinoIcons.ellipsis),
                            itemBuilder: (_) => [
                              PopupMenuItem(
                                value: 'export',
                                child: Text(context.tr('导出海报长图')),
                              ),
                            ],
                            onSelected: (_) => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => LibraryPosterExportPage(
                                  server: widget.server,
                                  library: widget.container!,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      GlassNavigationButton(
                        child: IconButton(
                          tooltip: context.tr('刷新'),
                          onPressed: facetLoading || page?.refreshing == true
                              ? null
                              : refresh,
                          icon: const Icon(CupertinoIcons.arrow_clockwise),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class PagerFooter extends StatelessWidget {
  final MediaPager pager;
  const PagerFooter({super.key, required this.pager});
  @override
  Widget build(BuildContext context) => pager.refreshing
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.all(14),
          child: Center(
            child: pager.loading
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : pager.complete
                ? const SizedBox.shrink()
                : TextButton(
                    onPressed: pager.active ? () => pager.load() : null,
                    child: Text(
                      pager.error != null
                          ? context.tr('{0} · 重试', [
                              readableError(pager.error!, context.strings),
                            ])
                          : context.tr('加载更多'),
                    ),
                  ),
          ),
        );
}

class FilterSheet extends StatefulWidget {
  final Server server;
  final MediaItem container;
  final Json initial;
  const FilterSheet({
    super.key,
    required this.server,
    required this.container,
    required this.initial,
  });
  @override
  State<FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<FilterSheet> {
  final scope = RequestScope();
  Future<Json>? future;
  final Map<String, Set<String>> selected = {};
  String search = '';
  late bool favoritesOnly = widget.initial['Filters'] == 'IsFavorite';
  @override
  void initState() {
    super.initState();
    for (final key in ['Genres', 'Tags', 'Years']) {
      selected[key] = string(widget.initial[key])
          .split(key == 'Years' ? ',' : '|')
          .where((s) => s.isNotEmpty)
          .toSet();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    future ??= AppScope.read(context)
        .api(widget.server)
        .filters(widget.container.id, libraryTypes(widget.container), scope);
  }

  @override
  void dispose() {
    scope.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      SheetHeader(context.tr('筛选媒体')),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: TextField(
          decoration: InputDecoration(
            prefixIcon: Icon(CupertinoIcons.search),
            hintText: context.tr('搜索选项'),
          ),
          onChanged: (s) => setState(() => search = s),
        ),
      ),
      Flexible(
        child: FutureBuilder<Json>(
          future: future,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return FeedbackPane(
                title: context.tr('筛选加载失败'),
                message: readableError(snapshot.error!, context.strings),
                retry: () => setState(
                  () => future = AppScope.read(context)
                      .api(widget.server)
                      .filters(
                        widget.container.id,
                        libraryTypes(widget.container),
                        scope,
                      ),
                ),
              );
            }
            if (!snapshot.hasData) {
              return const Padding(
                padding: EdgeInsets.all(40),
                child: CircularProgressIndicator(),
              );
            }
            return SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: favoritesOnly,
                    title: Text(context.tr('仅看收藏')),
                    onChanged: (value) =>
                        setState(() => favoritesOnly = value!),
                  ),
                  for (final entry in {
                    'Genres': context.tr('类型与风格'),
                    'Tags': context.tr('标签'),
                    'Years': context.tr('年份'),
                  }.entries) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        entry.value,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: filterValues(snapshot.data!, entry.key)
                          .where(
                            (s) =>
                                s.toLowerCase().contains(search.toLowerCase()),
                          )
                          .map(
                            (value) => FilterChip(
                              label: Text(value),
                              selected: selected[entry.key]!.contains(value),
                              onSelected: (on) => setState(() {
                                if (on) {
                                  selected[entry.key]!.add(value);
                                } else {
                                  selected[entry.key]!.remove(value);
                                }
                              }),
                            ),
                          )
                          .toList(),
                    ),
                    if ((snapshot.data![entry.key] as List? ?? []).isEmpty)
                      Text(
                        context.tr('服务器未提供选项'),
                        style: TextStyle(color: secondaryText(context)),
                      ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
      Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          children: [
            TextButton(
              onPressed: () => setState(() {
                favoritesOnly = false;
                for (final s in selected.values) {
                  s.clear();
                }
              }),
              child: Text(context.tr('清空')),
            ),
            const Spacer(),
            FilledButton(
              onPressed: () => Navigator.pop(context, <String, dynamic>{
                if (favoritesOnly) 'Filters': 'IsFavorite',
                for (final e in selected.entries)
                  if (e.value.isNotEmpty)
                    e.key: e.value.join(e.key == 'Years' ? ',' : '|'),
              }),
              child: Text(context.tr('应用筛选')),
            ),
          ],
        ),
      ),
    ],
  );
}
