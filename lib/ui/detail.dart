import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/pagination.dart';
import '../player/player_page.dart';
import 'browse.dart';
import 'components.dart';
import 'theme.dart';

class DetailPage extends StatefulWidget {
  final Server server;
  final MediaItem initial;
  const DetailPage({super.key, required this.server, required this.initial});
  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  late MediaItem media = widget.initial;
  final scope = RequestScope();
  RequestScope episodeScope = RequestScope();
  bool initialized = false,
      loading = true,
      episodesLoading = false,
      overviewExpanded = false;
  Object? error, episodeError, similarError;
  List<MediaItem> seasons = [], episodes = [], similar = [];
  String? seasonId, sourceId;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!initialized) {
      initialized = true;
      load();
    }
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    final api = AppScope.of(context).api(widget.server);
    try {
      final item = await api.item(media.id, scope);
      if (!mounted || scope.cancelled) return;
      setState(() {
        media = item;
        loading = false;
        sourceId = item.sources.firstOrNull?['Id'];
      });
      if (item.isSeries) {
        final result = await api.seasons(item.id, scope);
        scope.check();
        if (!mounted) return;
        setState(() {
          seasons = result.items;
          seasonId = seasons.firstOrNull?.id;
        });
        if (seasonId != null) loadEpisodes();
      }
    } catch (e) {
      if (mounted && !scope.cancelled) {
        setState(() {
          error = e;
          loading = false;
        });
      }
    }
    try {
      final result = await api.similar(media.id, scope, limit: 12);
      scope.check();
      if (mounted) {
        setState(() {
          similar = result.items;
          similarError = null;
        });
      }
    } catch (e) {
      if (mounted && !scope.cancelled) setState(() => similarError = e);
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
      final result = await AppScope.of(
        context,
      ).api(widget.server).episodes(media.id, seasonId, work);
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
    var target = item ?? media;
    if (target.isSeries) {
      if (episodes.isEmpty) {
        toast(context, context.tr('请先选择一季并加载剧集'));
        return;
      }
      target = episodes.where((i) => !i.played).firstOrNull ?? episodes.first;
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

  @override
  void dispose() {
    scope.cancel();
    episodeScope.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final api = app.api(widget.server);
    final item = app.current(widget.server, media);
    final backdrop = app.flag('showPreviewImage')
        ? api.artwork(item, 'Backdrop', 1920)
        : null;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Ambient(
        image: backdrop,
        child: Stack(
          children: [
            CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: Stack(
                    children: [
                      SizedBox(
                        height: MediaQuery.sizeOf(context).width < 600
                            ? 340
                            : 440,
                        width: double.infinity,
                        child: ShaderMask(
                          shaderCallback: (rect) => const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: [.55, 1],
                            colors: [Colors.white, Colors.transparent],
                          ).createShader(rect),
                          blendMode: BlendMode.dstIn,
                          child: Artwork(url: backdrop),
                        ),
                      ),
                      if (app.flag('showPreviewImage') &&
                          api.artwork(item, 'Logo', 700) != null)
                        Positioned(
                          left: 24,
                          right: 24,
                          bottom: 40,
                          child: SizedBox(
                            height: 90,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Artwork(
                                url: api.artwork(item, 'Logo', 700),
                                fit: BoxFit.contain,
                                alignment: Alignment.centerLeft,
                                fallback: const SizedBox.shrink(),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                    child: Glass(
                      prominent: true,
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
                          SelectableText(
                            item.localizedName(context.strings),
                            style: const TextStyle(
                              fontSize: 29,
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
                                        : const Color(0xffbb8b28),
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              Text(
                                item.localizedSubtitle(context.strings),
                                style: TextStyle(color: secondaryText(context)),
                              ),
                              if (string(
                                item.data['OfficialRating'],
                              ).isNotEmpty)
                                Text(
                                  string(item.data['OfficialRating']),
                                  style: TextStyle(
                                    color: secondaryText(context),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 20),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              FilledButton.icon(
                                onPressed: loading ? null : () => play(),
                                icon: const Icon(
                                  CupertinoIcons.play_fill,
                                  size: 17,
                                ),
                                label: Text(
                                  !item.isSeries &&
                                          item.positionTicks > 0 &&
                                          app.flag('resumeFromLastPosition')
                                      ? context.tr('继续 {0}', [
                                          clockTime(
                                            Duration(
                                              microseconds:
                                                  item.positionTicks ~/ 10,
                                            ),
                                          ),
                                        ])
                                      : context.tr('播放'),
                                ),
                              ),
                              IconButton.filledTonal(
                                tooltip: item.favorite
                                    ? context.tr('取消收藏')
                                    : context.tr('收藏'),
                                onPressed: () =>
                                    mediaActions(context, widget.server, item),
                                icon: Icon(
                                  item.favorite
                                      ? CupertinoIcons.star_fill
                                      : CupertinoIcons.star,
                                ),
                              ),
                              IconButton.filledTonal(
                                tooltip: context.tr('更多操作'),
                                onPressed: () => sheet(
                                  context,
                                  Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      SheetHeader(context.tr('媒体操作')),
                                      ListTile(
                                        leading: const Icon(
                                          CupertinoIcons.restart,
                                        ),
                                        title: Text(context.tr('从头播放')),
                                        onTap: () {
                                          Navigator.pop(context);
                                          play(restart: true);
                                        },
                                      ),
                                      ListTile(
                                        leading: const Icon(
                                          CupertinoIcons.checkmark_circle,
                                        ),
                                        title: Text(context.tr('收藏与观看状态')),
                                        onTap: () {
                                          Navigator.pop(context);
                                          mediaActions(
                                            context,
                                            widget.server,
                                            item,
                                          );
                                        },
                                      ),
                                      const SizedBox(height: 18),
                                    ],
                                  ),
                                ),
                                icon: const Icon(CupertinoIcons.ellipsis),
                              ),
                            ],
                          ),
                          if (loading)
                            const Padding(
                              padding: EdgeInsets.only(top: 16),
                              child: LinearProgressIndicator(),
                            ),
                          if (error != null)
                            TextButton(
                              onPressed: load,
                              child: Text(
                                context.tr('{0} · 重试', [
                                  readableError(error!, context.strings),
                                ]),
                              ),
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
                                          string(
                                            s['Name'],
                                            string(s['Container']),
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    )
                                    .toList(),
                                onChanged: (v) => setState(() => sourceId = v),
                              ),
                            ),
                          if (item.genres.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 16),
                              child: Wrap(
                                spacing: 7,
                                runSpacing: 5,
                                children: item.genres
                                    .map(
                                      (g) => Chip(
                                        label: Text(
                                          g,
                                          style: const TextStyle(fontSize: 11),
                                        ),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                    )
                                    .toList(),
                              ),
                            ),
                          if (item.overview.isNotEmpty) ...[
                            const SizedBox(height: 15),
                            Text(
                              item.overview,
                              maxLines: overviewExpanded ? null : 4,
                              overflow: overviewExpanded
                                  ? null
                                  : TextOverflow.ellipsis,
                              style: TextStyle(
                                color: secondaryText(context),
                                height: 1.75,
                                fontSize: 13,
                              ),
                            ),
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
                        ],
                      ),
                    ),
                  ),
                ),
                if (item.isSeries)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                      child: Glass(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: DropdownButton<String>(
                                    value: seasonId,
                                    isExpanded: true,
                                    underline: const SizedBox.shrink(),
                                    hint: Text(context.tr('选择季')),
                                    items: seasons
                                        .map(
                                          (s) => DropdownMenuItem(
                                            value: s.id,
                                            child: Text(
                                              s.localizedName(context.strings),
                                            ),
                                          ),
                                        )
                                        .toList(),
                                    onChanged: (s) {
                                      setState(() => seasonId = s);
                                      loadEpisodes();
                                    },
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
                                                  '${item.localizedName(context.strings)} · ${seasons.where((s) => s.id == seasonId).firstOrNull?.name ?? context.tr('剧集')}',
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
                            if (episodesLoading)
                              const Padding(
                                padding: EdgeInsets.all(32),
                                child: Center(
                                  child: CircularProgressIndicator(),
                                ),
                              ),
                            if (episodeError != null)
                              TextButton(
                                onPressed: loadEpisodes,
                                child: Text(context.tr('剧集加载失败，重试')),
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
                                  235,
                                  landscape: true,
                                ),
                                child: ListView.separated(
                                  key: ValueKey(seasonId),
                                  scrollDirection: Axis.horizontal,
                                  itemCount: episodes.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(width: 12),
                                  itemBuilder: (context, i) => SizedBox(
                                    width: 235,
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
                  SliverToBoxAdapter(
                    child: _DetailSection(
                      title: context.tr('演职人员'),
                      onAll: () =>
                          showPeople(context, item.people, widget.server),
                      child: SizedBox(
                        height: 154,
                        child: ListView.separated(
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          scrollDirection: Axis.horizontal,
                          itemCount: item.people.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 14),
                          itemBuilder: (context, i) => PersonCard(
                            person: item.people[i],
                            server: widget.server,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (similar.isNotEmpty)
                  SliverToBoxAdapter(
                    child: _DetailSection(
                      title: context.tr('类似作品'),
                      onAll: () => Navigator.push(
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
                        height: mediaCardExtent(context, 130),
                        child: ListView.separated(
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          scrollDirection: Axis.horizontal,
                          itemCount: similar.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 13),
                          itemBuilder: (context, i) => SizedBox(
                            width: 130,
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
                if (similarError != null)
                  SliverToBoxAdapter(
                    child: TextButton(
                      onPressed: load,
                      child: Text(context.tr('类似作品加载失败，重试')),
                    ),
                  ),
                if (item.sources.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                      child: Glass(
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
                            ...item.sources.map(
                              (source) => SourceInformation(source: source),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 40)),
              ],
            ),
            Positioned(
              top: MediaQuery.paddingOf(context).top + 8,
              left: 14,
              child: Glass(
                padding: EdgeInsets.zero,
                radius: 28,
                child: const BackButton(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailSection extends StatelessWidget {
  final String title;
  final Widget child;
  final VoidCallback onAll;
  const _DetailSection({
    required this.title,
    required this.child,
    required this.onAll,
  });
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
    child: Glass(
      prominent: true,
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 8, 8),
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
                TextButton(onPressed: onAll, child: Text(context.tr('查看全部'))),
              ],
            ),
          ),
          child,
        ],
      ),
    ),
  );
}

class PersonCard extends StatelessWidget {
  final Json person;
  final Server server;
  const PersonCard({super.key, required this.person, required this.server});
  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => BrowsePage(
            server: server,
            title: string(person['Name']),
            backdrop: context.findAncestorWidgetOfExactType<Ambient>()?.image,
            params: {'PersonIds': person['Id']},
          ),
        ),
      ),
      child: SizedBox(
        width: 88,
        child: Column(
          children: [
            SizedBox(
              width: 78,
              height: 78,
              child: ClipOval(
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
                              width: 180,
                            )
                      : null,
                  fallback: ColoredBox(
                    color: Theme.of(
                      context,
                    ).colorScheme.surfaceContainerHighest,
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
              textAlign: TextAlign.center,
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
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 120,
                mainAxisExtent: 155,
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
  final Json source;
  const SourceInformation({super.key, required this.source});
  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: Text(
      string(source['Name'], context.tr('媒体文件')),
      style: const TextStyle(fontSize: 14),
    ),
    children: [
      for (final key in ['Path', 'Container', 'Size', 'Bitrate', 'Protocol'])
        if (source[key] != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 64,
                  child: Text(
                    {
                      'Path': context.tr('路径'),
                      'Container': context.tr('封装'),
                      'Size': context.tr('大小'),
                      'Bitrate': context.tr('码率'),
                      'Protocol': context.tr('协议'),
                    }[key]!,
                    style: TextStyle(
                      color: secondaryText(context),
                      fontSize: 12,
                    ),
                  ),
                ),
                Expanded(
                  child: SelectableText(
                    key == 'Size'
                        ? '${(number(source[key]) / 1073741824).toStringAsFixed(2)} GB'
                        : '${source[key]}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
      ...objects(source['MediaStreams']).map(
        (stream) => ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(
            '${{'Video': context.tr('视频'), 'Audio': context.tr('音频'), 'Subtitle': context.tr('字幕')}[stream['Type']] ?? stream['Type']} · ${string(stream['DisplayTitle'], string(stream['Codec']))}',
            style: const TextStyle(fontSize: 12),
          ),
          children: [
            for (final entry in stream.entries)
              if (entry.value != null &&
                  entry.value is! Map &&
                  entry.value is! List)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 110,
                        child: Text(
                          entry.key,
                          style: TextStyle(
                            fontSize: 11,
                            color: secondaryText(context),
                          ),
                        ),
                      ),
                      Expanded(
                        child: SelectableText(
                          '${entry.value}',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                    ],
                  ),
                ),
          ],
        ),
      ),
    ],
  );
}
