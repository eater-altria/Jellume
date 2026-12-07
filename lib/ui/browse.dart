import 'dart:ui' show DisplayFeatureState, DisplayFeatureType;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/pagination.dart';
import 'components.dart';
import 'theme.dart';
import 'tv_mode.dart';
import 'detail.dart';
import 'page_visibility.dart';
import 'library_poster_export_page.dart';

Widget _filterSearchField(
  BuildContext context, {
  Key? key,
  required TextEditingController controller,
  required String label,
  required ValueChanged<String> onChanged,
}) {
  final field = TextField(
    key: key,
    controller: controller,
    decoration: InputDecoration(
      hintText: label,
      prefixIcon: const Icon(CupertinoIcons.search),
    ),
    onChanged: onChanged,
  );
  return TvMode.of(context)
      ? TvKeyboardTarget(
          key: key,
          label: label,
          controller: controller,
          onSubmitted: onChanged,
          child: field,
        )
      : field;
}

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
    with PageVisibility<BrowsePage> {
  static const _gridPadding = 18.0;

  MediaPager? pager;
  final scroll = ScrollController();
  final facetSearch = TextEditingController();
  final _gridViewport = GlobalKey();
  Rect? _displayHinge;
  ({double left, double right})? _localHinge;
  bool _measuringHinge = false;
  String sort = 'SortName', order = 'Ascending', view = 'items';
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
      _measureGridHinge();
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

  Rect? _verticalDuoHinge(BuildContext context) {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.iOS ||
        TvMode.isTelevision(context) ||
        TvMode.isAppleTv(context)) {
      return null;
    }
    for (final feature in MediaQuery.displayFeaturesOf(context)) {
      if (feature.type == DisplayFeatureType.hinge &&
          feature.state == DisplayFeatureState.postureHalfOpened &&
          feature.bounds.height > feature.bounds.width) {
        return feature.bounds;
      }
    }
    return null;
  }

  void _measureGridHinge() {
    if (_measuringHinge || _displayHinge == null || !isPageActive) return;
    _measuringHinge = true;
    // Ancestor layout offsets are final after the frame. Recheck on rendered
    // frames while folded so position changes without a resize are covered.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measuringHinge = false;
      final hinge = _displayHinge;
      if (!mounted || hinge == null || !isPageActive) return;
      final route = ModalRoute.of(context);
      final box = _gridViewport.currentContext?.findRenderObject();
      if (box is RenderBox &&
          route?.animation?.isCompleted != false &&
          route?.secondaryAnimation?.isDismissed != false) {
        final local = (
          left: box.globalToLocal(hinge.centerLeft).dx - _gridPadding,
          right: box.globalToLocal(hinge.centerRight).dx - _gridPadding,
        );
        if (_localHinge != local) setState(() => _localHinge = local);
      }
      _measureGridHinge();
    });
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
    pager?.dispose();
    final app = AppScope.read(context),
        api = AppScope.read(context).api(widget.server);
    final query = <String, dynamic>{
      'ParentId': widget.container?.id,
      'IncludeItemTypes': widget.container == null
          ? 'Movie,Series,BoxSet,MusicAlbum'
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
    if (scroll.hasClients && scroll.offset != 0) scroll.jumpTo(0);
  }

  void update() {
    if (!mounted) return;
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
      facetSearch.clear();
      filters = {...filters}..remove('Filters');
    });
    if (facetMode) {
      pager?.pause();
      loadFacets();
    } else {
      setState(createPager);
    }
  }

  Future<void> selectSort(BuildContext trigger) async {
    var selectedSort = sort, selectedOrder = order;
    const orders = {'Ascending': '升序', 'Descending': '降序'};
    final tv = TvMode.of(context);

    Widget options(
      Map<String, String> labels,
      String choice,
      ValueChanged<String> select,
    ) => RadioGroup<String>(
      groupValue: choice,
      onChanged: (value) => select(value!),
      child: Column(
        children: [
          for (final entry in labels.entries)
            RadioListTile<String>(
              title: Text(context.tr(entry.value)),
              value: entry.key,
            ),
        ],
      ),
    );

    final applied = await _browseOptions<bool>(
      context,
      trigger,
      StatefulBuilder(
        builder: (context, local) {
          void chooseSort(String value) => local(() => selectedSort = value);
          void chooseOrder(String value) => local(() => selectedOrder = value);
          final done = FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.tr('完成')),
          );
          if (tv) {
            return _TvBrowsePanel(
              title: context.tr('排序方式'),
              subtitle: widget.title,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        children: [
                          for (final entry in librarySorts.entries)
                            _TvOptionSurface(
                              child: Builder(
                                builder: (row) => ListTile(
                                  autofocus: entry.key == sort,
                                  onFocusChange: (focused) {
                                    if (focused && entry.key == sort) {
                                      Scrollable.ensureVisible(
                                        row,
                                        alignment: .5,
                                      );
                                    }
                                  },
                                  selected: entry.key == selectedSort,
                                  title: Text(context.tr(entry.value)),
                                  trailing: entry.key == selectedSort
                                      ? Icon(
                                          selectedOrder == 'Ascending'
                                              ? CupertinoIcons.arrow_up
                                              : CupertinoIcons.arrow_down,
                                        )
                                      : null,
                                  onTap: () => chooseSort(entry.key),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final entry in orders.entries)
                        ChoiceChip(
                          selected: entry.key == selectedOrder,
                          label: Text(context.tr(entry.value)),
                          onSelected: (_) => chooseOrder(entry.key),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  done,
                ],
              ),
            );
          }
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SheetHeader(context.tr('排序方式')),
                options(librarySorts, selectedSort, chooseSort),
                const Divider(),
                options(orders, selectedOrder, chooseOrder),
                Padding(padding: const EdgeInsets.all(20), child: done),
              ],
            ),
          );
        },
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

  Future<void> selectFilters(BuildContext trigger) async {
    if (widget.container == null) return;
    final result = await _browseOptions<Json>(
      context,
      trigger,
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
    facetScope.cancel();
    pager?.dispose();
    scroll.dispose();
    facetSearch.dispose();
    super.dispose();
  }

  Widget facetBody({required double inset, required bool tv}) {
    if (facetLoading && facets == null) {
      return const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (facetError != null) {
      return SliverFillRemaining(
        child: FeedbackPane(
          title: context.tr('分类加载失败'),
          message: readableError(facetError!, context.strings),
          retry: () => loadFacets(refresh: true),
        ),
      );
    }
    final query = facetSearch.text.toLowerCase();
    final values = filterValues(
      facets ?? {},
      view == 'genres' ? 'Genres' : 'Tags',
    ).where((value) => value.toLowerCase().contains(query)).toList();
    return values.isEmpty
        ? SliverFillRemaining(
            child: FeedbackPane(
              title: query.isEmpty
                  ? context.tr('服务器暂无分类信息')
                  : context.tr('没有匹配的分类'),
            ),
          )
        : SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: inset, vertical: 18),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: tv ? 290 : 200,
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
                        style: tv
                            ? Theme.of(context).textTheme.titleMedium
                            : null,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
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
    final hinge = !facetMode && items.isNotEmpty
        ? _verticalDuoHinge(context)
        : null;
    if (_displayHinge != hinge) {
      _displayHinge = hinge;
      _localHinge = null;
    }
    final gridInset = hinge == null
        ? 0.0
        : MediaQuery.paddingOf(context).left + _gridPadding;
    _measureGridHinge();
    final localHinge = hinge == null
        ? null
        : _localHinge ??
              (left: hinge.left - gridInset, right: hinge.right - gridInset);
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
        !TvMode.isAppleTv(context) &&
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
    final tv = TvMode.of(context);
    final inset = tv
        ? (MediaQuery.sizeOf(context).width * .05).clamp(24.0, 96.0)
        : _gridPadding;
    Widget viewMenu(Widget? child, {Widget? icon}) => PopupMenuButton<String>(
      popUpAnimationStyle: TvMode.animationStyleOf(context),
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
      icon: icon,
      child: child,
    );
    final facetField =
        facetMode && facetError == null && (!facetLoading || facets != null)
        ? _filterSearchField(
            context,
            key: ValueKey(view),
            controller: facetSearch,
            label: context.tr('搜索类型或标签'),
            onChanged: (_) => setState(() {}),
          )
        : null;
    Widget tvHeader() => SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.fromLTRB(inset, 16, inset, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      widget.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.headlineLarge,
                    ),
                  ),
                ),
                if (!facetMode && page?.total != null) ...[
                  const SizedBox(width: 20),
                  Text(
                    context.tr('{0} 项', [page!.total]),
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(color: secondaryText(context)),
                  ),
                ],
              ],
            ),
            if (widget.fetch == null) ...[
              const SizedBox(height: 18),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Material(
                    color: Theme.of(context).colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(16),
                    child: viewMenu(
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              views[view]!,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(width: 8),
                            const Icon(CupertinoIcons.chevron_down, size: 16),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (widget.container != null)
                    Builder(
                      builder: (trigger) => OutlinedButton.icon(
                        icon: const Icon(CupertinoIcons.slider_horizontal_3),
                        label: Text(context.tr('筛选')),
                        onPressed: () => selectFilters(trigger),
                      ),
                    ),
                  Builder(
                    builder: (trigger) => Tooltip(
                      message: context.tr('排序方式'),
                      child: OutlinedButton.icon(
                        icon: Icon(
                          order == 'Ascending'
                              ? CupertinoIcons.arrow_up
                              : CupertinoIcons.arrow_down,
                        ),
                        label: Text(context.tr(librarySorts[sort]!)),
                        onPressed: () => selectSort(trigger),
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (facetField != null) ...[
              const SizedBox(height: 16),
              facetField,
              if (facetLoading) const LinearProgressIndicator(),
            ],
          ],
        ),
      ),
    );
    Widget mobileHeader() => FadingHeaderSliver(
      fadeDistance: topInset + GlassNavigationButton.diameter + 12,
      child: Column(
        children: [
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              canPop ? 14 + GlassNavigationButton.diameter + 12 : 14,
              topInset + 6,
              14 +
                  GlassNavigationButton.diameter +
                  12 +
                  (canExport ? GlassNavigationButton.diameter + 8 : 0),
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
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Wrap(
                  spacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (widget.container != null)
                      Builder(
                        builder: (trigger) => ActionChip(
                          label: Text(context.tr('筛选')),
                          avatar: summary.isEmpty
                              ? null
                              : FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text('${summary.length}'),
                                ),
                          onPressed: () => selectFilters(trigger),
                        ),
                      ),
                    Builder(
                      builder: (trigger) => compactTools
                          ? IconButton(
                              tooltip: context.tr('排序方式'),
                              icon: const Icon(
                                CupertinoIcons.arrow_up_arrow_down,
                              ),
                              onPressed: () => selectSort(trigger),
                            )
                          : ActionChip(
                              tooltip: context.tr('排序方式'),
                              label: Text(
                                "${order == 'Ascending' ? '↑' : '↓'} ${context.tr(librarySorts[sort]!)}",
                              ),
                              onPressed: () => selectSort(trigger),
                            ),
                    ),
                    viewMenu(
                      compactTools
                          ? null
                          : Chip(
                              label: Text(views[view]!),
                              avatar: const Icon(
                                CupertinoIcons.chevron_down,
                                size: 14,
                              ),
                            ),
                      icon: compactTools
                          ? const Icon(CupertinoIcons.square_grid_2x2)
                          : null,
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
                padding: const EdgeInsets.fromLTRB(22, 8, 22, 8),
                child: Text(
                  context.tr('{0} 项', [page!.total]),
                  style: TextStyle(color: secondaryText(context), fontSize: 12),
                ),
              ),
            ),
          if (facetField != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
              child: facetField,
            ),
            if (facetLoading) const LinearProgressIndicator(),
          ],
        ],
      ),
    );
    // Season endpoints and homogeneous episode collections share the row view.
    // Use the opening batch so later pagination cannot move the focused card.
    final episodeRows =
        tv &&
        (widget.container?.type == 'Season' ||
            (widget.fetch != null &&
                !widget.isLatest &&
                items.isNotEmpty &&
                items.take(widget.pageSize).every((item) => item.isEpisode)));
    Widget buildCard(BuildContext context, int i) => MediaCard(
      key: ValueKey('$view/$filters/${items[i].id}'),
      server: widget.server,
      item: items[i],
      horizontal: episodeRows,
      landscape: episodeRows,
      showEpisodeSeason: episodeRows,
      onTap: () => openMedia(context, widget.server, items[i]),
      onLongPress: () => mediaActions(context, widget.server, items[i]),
    );
    final viewport = CustomScrollView(
      key: PageStorageKey(
        'grid/${widget.server.id}/${widget.title}/${facetMode ? view : 'media'}',
      ),
      controller: scroll,
      scrollCacheExtent: TvMode.of(context)
          ? const ScrollCacheExtent.viewport(.75)
          : null,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        tv ? tvHeader() : mobileHeader(),
        if (facetMode)
          facetBody(inset: inset, tv: tv)
        else if (items.isEmpty && page?.loading == true)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: CircularProgressIndicator()),
          )
        else if (items.isEmpty)
          SliverFillRemaining(
            child: FeedbackPane(
              title: page?.error != null
                  ? context.tr('加载失败')
                  : context.tr('没有符合条件的媒体'),
              message: page?.error == null
                  ? context.tr('试试调整筛选条件')
                  : readableError(page!.error!, context.strings),
              retry: page?.error == null ? null : () => page!.load(),
            ),
          )
        else ...[
          SliverPadding(
            padding: EdgeInsets.symmetric(
              horizontal: inset,
              vertical: tv ? 24 : _gridPadding,
            ),
            sliver: episodeRows
                ? SliverList.separated(
                    itemCount: items.length,
                    itemBuilder: buildCard,
                    separatorBuilder: (_, _) => const SizedBox(height: 18),
                  )
                : tv
                ? SliverLayoutBuilder(
                    builder: (context, constraints) {
                      const gap = 24.0;
                      final width = constraints.crossAxisExtent;
                      final columns = (width / 200).floor().clamp(1, 5);
                      final cardWidth = (width - gap * (columns - 1)) / columns;
                      return SliverGrid.builder(
                        itemCount: items.length,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          crossAxisSpacing: gap,
                          mainAxisSpacing: 20,
                          mainAxisExtent: mediaCardExtent(context, cardWidth),
                        ),
                        itemBuilder: buildCard,
                      );
                    },
                  )
                : SliverGrid.builder(
                    itemCount: items.length,
                    gridDelegate: MediaGridDelegate(
                      context,
                      localHinge: localHinge,
                    ),
                    itemBuilder: buildCard,
                  ),
          ),
          SliverToBoxAdapter(child: PagerFooter(pager: page!)),
          const SliverToBoxAdapter(child: SizedBox(height: 30)),
        ],
      ],
    );
    final navigation = Row(
      children: [
        if (canPop)
          if (tv)
            TextButton.icon(
              autofocus: true,
              onPressed: () => Navigator.maybePop(context),
              icon: const BackButtonIcon(),
              label: Text(MaterialLocalizations.of(context).backButtonTooltip),
            )
          else
            const GlassBackButton(),
        const Spacer(),
        if (canExport) ...[
          GlassNavigationButton(
            child: PopupMenuButton<String>(
              popUpAnimationStyle: TvMode.animationStyleOf(context),
              iconColor: glassControlForeground(Theme.of(context).colorScheme),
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
            autofocus: tv && !canPop,
            tooltip: context.tr('刷新'),
            onPressed: facetLoading || page?.refreshing == true
                ? null
                : refresh,
            icon: const Icon(CupertinoIcons.arrow_clockwise),
          ),
        ),
      ],
    );
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Ambient(
        image: widget.backdrop,
        child: SafeArea(
          top: tv || !widget.isLatest,
          bottom: false,
          child: Stack(
            key: _gridViewport,
            fit: StackFit.expand,
            children: [
              Column(
                children: [
                  if (tv)
                    Padding(
                      padding: EdgeInsets.fromLTRB(inset, 14, inset, 0),
                      child: navigation,
                    ),
                  Expanded(
                    child: !tv && !facetMode && items.isNotEmpty
                        ? RefreshIndicator(
                            onRefresh: () => page!.load(refresh: true),
                            child: viewport,
                          )
                        : viewport,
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
                                child: Builder(
                                  builder: (trigger) => TextButton(
                                    style: TextButton.styleFrom(
                                      alignment:
                                          AlignmentDirectional.centerStart,
                                    ),
                                    onPressed: widget.container == null
                                        ? null
                                        : () => selectFilters(trigger),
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
              if (!tv && topInset > 0)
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
              if (!tv)
                PositionedDirectional(
                  start: 14,
                  end: 14,
                  top: topInset + 6,
                  child: liquid.GlassBackdropGroup(
                    enabled:
                        canPop &&
                        !TvMode.usesLightweightRendering(context) &&
                        Theme.of(context).platform == TargetPlatform.android,
                    child: navigation,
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

Future<T?> _browseOptions<T>(
  BuildContext context,
  BuildContext trigger,
  Widget child,
) => TvMode.of(context)
    ? showDialog<T>(
        context: context,
        useRootNavigator: false,
        useSafeArea: false,
        animationStyle: TvMode.animationStyleOf(context),
        builder: (_) => child,
      )
    : sheet<T>(context, child, trigger: trigger);

class _TvBrowsePanel extends StatelessWidget {
  const _TvBrowsePanel({
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final String title, subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Ambient(
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, bounds) {
            final heading = Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(color: secondaryText(context)),
                ),
              ],
            );
            final wide = bounds.maxWidth >= 640;
            return Padding(
              padding: EdgeInsets.symmetric(
                horizontal: bounds.maxWidth * .05,
                vertical: bounds.maxHeight * .035,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const GlassBackButton(),
                  const SizedBox(height: 10),
                  Expanded(
                    child: wide
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(flex: 2, child: heading),
                              const SizedBox(width: 24),
                              Expanded(flex: 3, child: child),
                            ],
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              heading,
                              const SizedBox(height: 12),
                              Expanded(child: child),
                            ],
                          ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    ),
  );
}

class _TvOptionSurface extends StatelessWidget {
  const _TvOptionSurface({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Glass(
      effect: GlassEffect.surface,
      radius: 12,
      padding: EdgeInsets.zero,
      child: child,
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
  final search = TextEditingController();
  late bool favoritesOnly = widget.initial['Filters'] == 'IsFavorite';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && TvMode.of(context)) {
        _searchRegion.traversalDescendants.firstOrNull?.requestFocus();
      }
    });
    for (final key in _categories.keys) {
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
    _searchRegion.dispose();
    search.dispose();
    super.dispose();
  }

  static const _categories = {'Genres': '类型与风格', 'Tags': '标签', 'Years': '年份'};
  final _searchRegion = FocusNode(canRequestFocus: false);
  String? expandedCategory;

  FilterChip _choice(String key, String value) => FilterChip(
    key: ValueKey((key, value)),
    label: Text(value),
    selected: selected[key]!.contains(value),
    onSelected: (on) => setState(() {
      if (on) {
        selected[key]!.add(value);
      } else {
        selected[key]!.remove(value);
      }
    }),
  );

  Widget _options(BuildContext context, AsyncSnapshot<Json> snapshot) {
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
    final tv = TvMode.of(context);
    final query = search.text.toLowerCase();
    final values = {
      for (final key in _categories.keys)
        key: filterValues(
          snapshot.data!,
          key,
        ).where((value) => value.toLowerCase().contains(query)).toList(),
    };
    final favorite = CheckboxListTile(
      contentPadding: tv ? null : EdgeInsets.zero,
      value: favoritesOnly,
      title: Text(context.tr('仅看收藏')),
      onChanged: (value) => setState(() => favoritesOnly = value!),
    );
    if (tv) {
      return CustomScrollView(
        shrinkWrap: true,
        slivers: [
          SliverToBoxAdapter(child: _TvOptionSurface(child: favorite)),
          for (final entry in _categories.entries)
            if (query.isEmpty || values[entry.key]!.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: _TvOptionSurface(
                  child: ListTile(
                    title: Text(context.tr(entry.value)),
                    subtitle: selected[entry.key]!.isEmpty
                        ? null
                        : Text(
                            selected[entry.key]!.join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                    trailing: query.isEmpty
                        ? Icon(
                            expandedCategory == entry.key
                                ? CupertinoIcons.chevron_up
                                : CupertinoIcons.chevron_down,
                          )
                        : null,
                    onTap: query.isNotEmpty
                        ? null
                        : () => setState(() {
                            expandedCategory = expandedCategory == entry.key
                                ? null
                                : entry.key;
                          }),
                  ),
                ),
              ),
              if (query.isNotEmpty || expandedCategory == entry.key)
                if (values[entry.key]!.isEmpty)
                  SliverToBoxAdapter(child: Text(context.tr('服务器未提供选项')))
                else
                  SliverPadding(
                    padding: const EdgeInsetsDirectional.only(
                      start: 16,
                      bottom: 8,
                    ),
                    sliver: SliverList.builder(
                      itemCount: values[entry.key]!.length,
                      itemBuilder: (_, index) => Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: _choice(entry.key, values[entry.key]![index]),
                      ),
                    ),
                  ),
            ],
          if (query.isNotEmpty &&
              values.values.every((options) => options.isEmpty))
            SliverToBoxAdapter(child: Text(context.tr('没有匹配的分类'))),
        ],
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          favorite,
          for (final entry in _categories.entries) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                context.tr(entry.value),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final value in values[entry.key]!)
                  _choice(entry.key, value),
              ],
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
  }

  @override
  Widget build(BuildContext context) {
    final searchField = _filterSearchField(
      context,
      controller: search,
      label: context.tr('搜索选项'),
      onChanged: (_) => setState(() {}),
    );
    final options = Flexible(
      child: FutureBuilder<Json>(future: future, builder: _options),
    );
    final clear = TextButton(
      onPressed: () => setState(() {
        favoritesOnly = false;
        for (final values in selected.values) {
          values.clear();
        }
      }),
      child: Text(context.tr('清空')),
    );
    final apply = FilledButton(
      onPressed: () => Navigator.pop(context, <String, dynamic>{
        if (favoritesOnly) 'Filters': 'IsFavorite',
        for (final e in selected.entries)
          if (e.value.isNotEmpty)
            e.key: e.value.join(e.key == 'Years' ? ',' : '|'),
      }),
      child: Text(context.tr('应用筛选')),
    );
    if (TvMode.of(context)) {
      return _TvBrowsePanel(
        title: context.tr('筛选媒体'),
        subtitle: widget.container.localizedName(context.strings),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Focus(focusNode: _searchRegion, child: searchField),
            const SizedBox(height: 8),
            options,
            const SizedBox(height: 8),
            Wrap(spacing: 12, children: [apply, clear]),
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetHeader(context.tr('筛选媒体')),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: searchField,
        ),
        options,
        Padding(
          padding: const EdgeInsets.all(20),
          child: Row(children: [clear, const Spacer(), apply]),
        ),
      ],
    );
  }
}
