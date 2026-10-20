import 'dart:async';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../core/models.dart';
import '../core/api.dart';
import '../core/pagination.dart';
import 'browse.dart';
import 'components.dart';
import 'page_visibility.dart';

class SearchHistoryPage extends StatefulWidget {
  final Server? server;
  final bool history, active;
  const SearchHistoryPage({
    super.key,
    this.server,
    this.history = false,
    this.active = true,
  });
  @override
  State<SearchHistoryPage> createState() => _SearchHistoryPageState();
}

class _SearchHistoryPageState extends State<SearchHistoryPage>
    with PageVisibility<SearchHistoryPage> {
  @override
  bool get pageEnabled => widget.active;
  String? submittedTerm;
  bool needsSearch = false;
  final inputFocus = FocusNode();
  final query = TextEditingController();
  final scroll = ScrollController();
  MediaPager? pager;
  Timer? debounce;
  bool initialized = false;
  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      if (scroll.position.extentAfter < 500 &&
          pager?.error == null &&
          isPageActive) {
        pager?.load();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!initialized) {
      initialized = true;
      if (widget.history) search();
    }
  }

  @override
  void visibilityChanged(bool active) {
    if (!initialized) return;
    if (!active) {
      debounce?.cancel();
      pager?.pause();
      if (inputFocus.hasFocus) inputFocus.unfocus();
    } else if (needsSearch ||
        (submittedTerm != null && submittedTerm != query.text.trim())) {
      search();
    } else {
      pager?.resume();
    }
  }

  void search() {
    debounce?.cancel();
    needsSearch = false;
    submittedTerm = query.text.trim();
    pager?.dispose();
    pager = null;
    final server = widget.server;
    if (server == null || (!widget.history && query.text.trim().isEmpty)) {
      setState(() {});
      return;
    }
    final api = AppScope.of(context).api(server);
    final term = query.text.trim();
    pager =
        MediaPager(
          (offset, scope) => api.query({
            'StartIndex': offset,
            'Limit': 36,
            'IncludeItemTypes': widget.history
                ? 'Movie,Episode'
                : 'Movie,Series,Episode,BoxSet,MusicAlbum',
            if (widget.history) ...{
              'Filters': 'IsPlayed',
              'SortBy': 'DatePlayed',
              'SortOrder': 'Descending',
            } else
              'SearchTerm': term,
          }, scope),
          batchSize: 36,
        )..addListener(() {
          if (mounted) setState(() {});
        });
    if (!isPageActive) pager!.pause();
    pager!.load();
    setState(() {});
  }

  @override
  void dispose() {
    debounce?.cancel();
    pager?.dispose();
    query.dispose();
    inputFocus.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      PageTitle(
        widget.history ? context.tr('观看记录') : context.tr('搜索'),
        subtitle: widget.server?.name ?? context.tr('请先连接服务器'),
      ),
      if (!widget.history)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
          child: Glass(
            padding: EdgeInsets.zero,
            radius: 24,
            child: ValueListenableBuilder<TextEditingValue>(
              valueListenable: query,
              builder: (context, value, _) => TextField(
                controller: query,
                focusNode: inputFocus,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: context.tr('电影、剧集、合集…'),
                  prefixIcon: const Icon(CupertinoIcons.search),
                  border: InputBorder.none,
                  filled: false,
                  suffixIcon: value.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: context.tr('清空搜索'),
                          icon: const Icon(CupertinoIcons.xmark_circle_fill),
                          onPressed: () {
                            query.clear();
                            search();
                          },
                        ),
                ),
                onSubmitted: (_) => search(),
                onChanged: (_) {
                  debounce?.cancel();
                  pager?.pause();
                  needsSearch = true;
                  debounce = Timer(const Duration(milliseconds: 450), () {
                    if (isPageActive) search();
                  });
                },
              ),
            ),
          ),
        ),
      Expanded(
        child: widget.server == null
            ? FeedbackPane(
                title: context.tr('还没有连接服务器'),
                message: context.tr('添加 Jellyfin 或 Emby 服务器后即可浏览媒体。'),
              )
            : pager == null
            ? FeedbackPane(
                title: context.tr('找一部想看的'),
                message: context.tr('搜索当前服务器中的电影、剧集与合集'),
                icon: CupertinoIcons.search,
              )
            : pager!.items.isEmpty && pager!.loading
            ? const Center(child: CircularProgressIndicator())
            : pager!.items.isEmpty
            ? FeedbackPane(
                title: pager!.error != null
                    ? context.tr('加载失败')
                    : widget.history
                    ? context.tr('还没有观看记录')
                    : context.tr('没有找到相关媒体'),
                message: pager!.error != null
                    ? readableError(pager!.error!, context.strings)
                    : context.tr('试试其他内容'),
                retry: pager!.error == null ? null : () => pager!.load(),
              )
            : RefreshIndicator(
                onRefresh: () => pager!.load(refresh: true),
                child: CustomScrollView(
                  controller: scroll,
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      sliver: SliverLayoutBuilder(
                        builder: (context, c) {
                          final columns = (c.crossAxisExtent / 150)
                              .floor()
                              .clamp(2, 6);
                          final width =
                              (c.crossAxisExtent - (columns - 1) * 14) /
                              columns;
                          return SliverGrid.builder(
                            itemCount: pager!.items.length,
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: (c.crossAxisExtent / 150)
                                      .floor()
                                      .clamp(2, 6),
                                  crossAxisSpacing: 14,
                                  mainAxisSpacing: 18,
                                  mainAxisExtent: mediaCardExtent(
                                    context,
                                    width,
                                  ),
                                ),
                            itemBuilder: (context, i) => MediaCard(
                              server: widget.server!,
                              item: pager!.items[i],
                              onTap: () => openMedia(
                                context,
                                widget.server!,
                                pager!.items[i],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    SliverToBoxAdapter(child: PagerFooter(pager: pager!)),
                    const SliverToBoxAdapter(child: SizedBox(height: 120)),
                  ],
                ),
              ),
      ),
    ],
  );
}
