part of 'browse.dart';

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
            Wrap(
              spacing: 12,
              children: [
                apply,
                clear,
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(context.tr('取消')),
                ),
              ],
            ),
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
