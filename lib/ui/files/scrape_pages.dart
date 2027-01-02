import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/files/file_media_service.dart';
import '../../core/files/file_source.dart';
import '../../core/files/media_parser.dart';
import '../../core/files/metadata_models.dart';
import '../../core/files/scrape_models.dart';
import '../../core/http_transport.dart';
import '../../core/models.dart';
import '../../l10n/strings.dart';
import '../components.dart';
import '../detail.dart';
import '../servers.dart';
import '../tv_mode.dart';

part 'scrape_tasks.dart';
part 'scrape_overlay.dart';
part 'tmdb_editor.dart';

Future<void> showScrapeSetup(
  BuildContext context,
  Server server,
  String root, {
  bool rescrape = false,
}) => _push(context, _Setup(server, root, rescrape));

Future<void> showScrapeTasks(BuildContext context, {String? taskId}) =>
    _push(context, _Tasks(taskId));

Future<void> showTmdbSettings(BuildContext context) =>
    _push(context, const _Token());

MaterialPageRoute<void> _routeFor(Widget page) => MaterialPageRoute<void>(
  settings: RouteSettings(
    name: '/scrape',
    arguments: page is _Tasks ? page : null,
  ),
  builder: (_) => page,
);

Future<void> _push(BuildContext context, Widget page) async {
  final trigger = TvMode.of(context)
      ? FocusManager.instance.primaryFocus
      : null;
  await Navigator.of(context).push<void>(_routeFor(page));
  if (trigger == null || !context.mounted) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (context.mounted &&
        ModalRoute.isCurrentOf(context) != false &&
        trigger.context?.mounted == true &&
        trigger.canRequestFocus &&
        ModalRoute.isCurrentOf(trigger.context!) == true) {
      tvRequestFocus(trigger);
    }
  });
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      animationStyle: TvMode.animationStyleOf(context),
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        actions: [
          TextButton(
            autofocus: TvMode.of(context),
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.tr(action)),
          ),
        ],
      ),
    ) ==
    true;

String _error(BuildContext context, Object e) => context.tr(switch (e) {
  FileFailure() => e.message,
  MetadataFailure() => e.message,
  Cancelled() => '操作已取消',
  FormatException(message: '此目录已有刮削任务，请先完成或取消该任务') => '此目录已有刮削任务，请先完成或取消该任务',
  _ => '操作失败，请重试',
});

String _kind(MediaKind k) => switch (k) {
  MediaKind.auto => '自动识别',
  MediaKind.movie => '电影',
  MediaKind.tv => '电视剧',
};

const _languages = {
  'zh-CN': '简体中文',
  'zh-TW': '繁體中文',
  'ja-JP': '日本語',
  'en-US': 'English',
};

abstract class _PageState<T extends StatefulWidget> extends State<T> {
  final scroll = ScrollController();
  final region = FocusNode(canRequestFocus: false);
  final scope = RequestScope();
  bool busy = false;
  String? failure;
  FileMediaService get files => AppScope.read(context).files;
  bool get current => mounted && ModalRoute.isCurrentOf(context) == true;

  @override
  void initState() {
    super.initState();
    restore();
  }

  void restore({bool force = false, FocusNode? target}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!current || !TvMode.of(context) || (!force && region.hasFocus)) {
        return;
      }
      if (target?.context?.mounted == true &&
          target!.canRequestFocus &&
          target.ancestors.contains(region)) {
        tvRequestFocus(target);
        return;
      }
      final node = region.traversalDescendants
          .where((n) => n.canRequestFocus)
          .firstOrNull;
      if (node != null) tvRequestFocus(node);
    });
  }

  Future<void> run(Future<void> Function() operation) async {
    if (busy || !current) return;
    final origin = FocusManager.instance.primaryFocus;
    setState(() {
      busy = true;
      failure = null;
    });
    try {
      await operation();
    } catch (e) {
      if (mounted && current) {
        failure = _error(context, e);
      }
    } finally {
      if (mounted) {
        if (current && failure != null) toast(context, failure!);
        setState(() => busy = false);
        restore(target: origin);
      }
    }
  }

  @override
  void dispose() {
    scope.cancel();
    region.dispose();
    scroll.dispose();
    super.dispose();
  }

  Widget page(
    String title,
    List<Widget> children, {
    bool settings = false,
    Widget? tail,
  }) {
    final tv = TvMode.of(context);
    final body = SliverList.list(
      children: [
        for (final item in children)
          Padding(padding: const EdgeInsets.only(bottom: 12), child: item),
        if (busy && current) const LinearProgressIndicator(),
        if (failure != null)
          Text(
            failure!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    );
    const padding = EdgeInsets.fromLTRB(18, 8, 18, 32);
    final view = CustomScrollView(
      controller: scroll,
      slivers: [
        FadingHeaderSliver(
          fadeDistance: GlassNavigationButton.diameter + 12,
          child: GlassHeader(context.tr(title), reserveBackButtonSpace: true),
        ),
        SliverPadding(padding: padding, sliver: body),
        if (tail != null) SliverPadding(padding: padding, sliver: tail),
      ],
    );
    final route = settings && !tv
        ? SettingsRoutePage(
            title: context.tr(title),
            padding: padding,
            sliver: body,
          )
        : GlassRoutePage.withPinnedBackButton(
            settingsBackground: settings,
            child: tv
                ? TvScrollNavigation(controller: scroll, child: view)
                : view,
          );
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) scope.cancel();
      },
      child: Focus(focusNode: region, canRequestFocus: false, child: route),
    );
  }

  Widget panel(List<Widget> items) => Glass(
    effect: GlassEffect.scrolling,
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: items,
    ),
  );

  Widget heading(String text) =>
      Text(text, style: Theme.of(context).textTheme.titleMedium);

  Widget choices<V>(
    Map<V, String> labels,
    V value,
    ValueChanged<V> change, {
    bool literal = false,
  }) => Wrap(
    spacing: 6,
    runSpacing: 6,
    children: [
      for (final e in labels.entries)
        GlassOptionButton(
          literal ? e.value : context.tr(e.value),
          selected: e.key == value,
          onPressed: busy ? null : () => setState(() => change(e.key)),
        ),
    ],
  );

  Widget toggle(String label, bool value, ValueChanged<bool> change) =>
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(context.tr(label)),
        value: value,
        onChanged: busy ? null : (v) => setState(() => change(v)),
      );

  Widget field(
    String label,
    TextEditingController controller, {
    bool secret = false,
    bool numeric = false,
    VoidCallback? submit,
  }) {
    final type = numeric ? TextInputType.number : TextInputType.text;
    final text = TextField(
      controller: controller,
      enabled: !busy,
      obscureText: secret,
      enableSuggestions: !secret,
      autocorrect: false,
      keyboardType: type,
      onSubmitted: submit == null ? null : (_) => submit(),
      decoration: InputDecoration(labelText: context.tr(label)),
    );
    return TvMode.of(context)
        ? TvKeyboardTarget(
            label: context.tr(label),
            controller: controller,
            sensitive: secret,
            obscureText: secret,
            enabled: !busy,
            keyboardType: type,
            child: text,
          )
        : text;
  }
}

class _Setup extends StatefulWidget {
  const _Setup(this.server, this.root, this.rescrape);
  final Server server;
  final String root;
  final bool rescrape;
  @override
  State<_Setup> createState() => _SetupState();
}

class _SetupState extends _PageState<_Setup> {
  MediaKind kind = MediaKind.auto;
  late ScrapeMode mode = widget.rescrape
      ? ScrapeMode.all
      : ScrapeMode.unmatched;
  String? language;
  bool recursive = true, posters = true, backdrops = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    language ??= switch (context.strings.locale.languageCode) {
      'ja' => 'ja-JP',
      'en' => 'en-US',
      _ => context.strings.locale.scriptCode == 'Hant' ? 'zh-TW' : 'zh-CN',
    };
  }

  Future<void> start() => run(() async {
    final service = files;
    await service.ready();
    if (!mounted || !current) return;
    if (!service.hasToken) {
      await showTmdbSettings(context);
      if (!current || !service.hasToken) return;
    }
    final task = await service.enqueue(
      widget.server,
      widget.root,
      ScrapeOptions(
        kind: kind,
        mode: mode,
        language: language!,
        recursive: recursive,
        posters: posters,
        backdrops: backdrops,
      ),
    );
    if (!mounted || !current) return;
    Navigator.of(context)
        .pushReplacement<void, void>(_routeFor(_Tasks(task.id)));
  });

  @override
  Widget build(BuildContext context) =>
      page(widget.rescrape ? '重新刮削' : '刮削设置', [
        panel([
          heading(widget.server.name),
          Text('/${widget.root}'),
          heading(context.tr('媒体类型')),
          choices(
            {for (final k in MediaKind.values) k: _kind(k)},
            kind,
            (v) => kind = v,
          ),
          heading(context.tr('元数据语言')),
          choices(_languages, language!, (v) => language = v, literal: true),
        ]),
        panel([
          heading(context.tr('刮削范围')),
          choices(
            const {
              ScrapeMode.unmatched: '仅未匹配',
              ScrapeMode.incremental: '新增或变更',
              ScrapeMode.all: '全部未锁定',
            },
            mode,
            (v) => mode = v,
          ),
          toggle('包含子目录', recursive, (v) => recursive = v),
          toggle('缓存海报', posters, (v) => posters = v),
          toggle('缓存背景图', backdrops, (v) => backdrops = v),
        ]),
        Text(
          context.tr(
            'TMDB 会收到从文件名和文件夹名提取的片名、年份、作品编号及语言。请避开含私人信息的目录。不会发送视频或服务器凭据。',
          ),
        ),
        OutlinedButton(
          onPressed: busy ? null : () => showTmdbSettings(context),
          child: Text(context.tr('TMDB 设置')),
        ),
        FilledButton(
          onPressed: busy ? null : start,
          child: Text(context.tr('开始刮削')),
        ),
      ]);
}
