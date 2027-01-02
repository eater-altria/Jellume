import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../../core/api.dart';
import '../../core/connect/media_resolver.dart';
import '../../core/connect/queue_membership.dart';
import '../../core/models.dart';
import '../../core/pagination.dart';
import '../../core/presentation.dart';
import '../../l10n/strings.dart';
import '../browse.dart' show PagerFooter;
import '../components.dart';
import '../disconnected_page.dart' show MediaSearchField;
import '../page_visibility.dart';
import 'entry.dart' show browseConnectLibrary;
import 'media.dart' show ConnectWait;
import 'scope.dart';

part 'queue_picker_marks.dart';

typedef _Edit = ({MediaItem item, String? remove, bool quick, int query});

Future<void> pickConnectQueueMedia(BuildContext context) async {
  final bus = ConnectScope.read(context);
  if (bus == null ||
      bus.television ||
      ModalRoute.isCurrentOf(context) == false) {
    return;
  }
  final device = bus.client.device;
  if (!bus.client.connected ||
      device == null ||
      !connectAllows(bus.client.permissions, 'media.enqueue')) {
    toast(
      context,
      context.tr(
        connectErrorMessage(
          bus.client.connected ? 'forbidden' : 'disconnected',
        ),
      ),
    );
    return;
  }
  final focus = FocusManager.instance.primaryFocus;
  final server = bus.app.active;
  final route = MaterialPageRoute<void>(
    settings: const RouteSettings(name: '/connect/picker'),
    builder: (_) => _Picker(bus, device, server),
  );
  await Navigator.of(context).push(route);
  await route.completed;
  if (context.mounted &&
      ModalRoute.isCurrentOf(context) != false &&
      focus?.context != null &&
      focus!.canRequestFocus) {
    focus.requestFocus();
  }
}

class _Picker extends StatefulWidget {
  const _Picker(this.bus, this.device, this.server, {this.series});
  final ConnectBus bus;
  final ConnectDevice device;
  final Server? server;
  final MediaItem? series;
  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> with PageVisibility<_Picker> {
  final _query = TextEditingController();
  final _scroll = ScrollController();
  Timer? _debounce;
  MediaPager? _pager;
  RequestScope? _selection;
  _PickerMarks? _marks;
  final _edits = <_Edit>[];
  final _clock = Stopwatch()..start();
  int _nextEdit = 0;
  int _queryEpoch = 0;
  ModalRoute<dynamic>? _sheet;
  String? _invalid;
  ConnectController get _client => widget.bus.client;
  Server get _server => widget.server!;

  String? _problem() {
    if (!_client.connected || _client.device?.id != widget.device.id) {
      return 'disconnected';
    }
    if (!connectAllows(_client.permissions, 'media.enqueue')) {
      return 'forbidden';
    }
    final active = widget.bus.app.active;
    if (widget.server == null
        ? active != null
        : !_server.sameLogin(active) ||
              _server.remoteServerId != active?.remoteServerId ||
              _server.isFileSource != active?.isFileSource ||
              _server.fileSource?.sameLocation(active!.fileSource!) == false) {
      return 'wrongAccount';
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    widget.bus.app.addListener(_validate);
    _client.addListener(_validate);
    _scroll.addListener(_prefetch);
    _invalid = _problem();
    if (_invalid == null && widget.server != null) {
      _marks = _PickerMarks(widget.bus, _server);
      _load();
    }
  }

  void _validate() {
    if (_invalid != null || !mounted) return;
    final error = _problem();
    if (error == null) {
      _marks?.sync();
      return;
    }
    _marks?.activate(false);
    _invalid = error;
    _debounce?.cancel();
    _cancelEdits();
    _pager?.dispose();
    _pager = null;
    scheduleMicrotask(() {
      if (!mounted) return;
      setState(() {});
    });
  }

  @override
  void visibilityChanged(bool active) {
    _marks?.activate(active && _invalid == null);
    if (active) {
      _pager?.resume();
    } else {
      final needsRefresh = _edits.isNotEmpty;
      _cancelEdits();
      _pager?.pause();
      if (needsRefresh) {
        scheduleMicrotask(() {
          if (mounted) setState(() {});
        });
      }
    }
  }

  @override
  void dispose() {
    _client.removeListener(_validate);
    widget.bus.app.removeListener(_validate);
    _debounce?.cancel();
    _pager?.dispose();
    _cancelEdits();
    _marks?.dispose();
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _prefetch() {
    if (_scroll.hasClients &&
        _scroll.position.extentAfter < 420 &&
        _pager?.canPrefetch == true) {
      _pager!.load();
    }
  }

  void _search({bool immediate = false}) {
    _debounce?.cancel();
    // A new search replaces results, not explicit edits already made by
    // tapping + or −. An old result cannot open a new version prompt.
    _queryEpoch++;
    _pager?.dispose();
    _pager = null;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {});
    if (immediate) {
      _load();
    } else {
      _debounce = Timer(const Duration(milliseconds: 300), _load);
    }
  }

  void _load() {
    if (!mounted || _invalid != null) return;
    final series = widget.series;
    final term = _query.text.trim();
    final api = widget.bus.app.api(_server);
    final pager = MediaPager((offset, scope) async {
      final page = series == null
          ? await api.query({
              'StartIndex': offset,
              'Limit': MediaApi.episodePageSize,
              'IncludeItemTypes': term.isEmpty
                  ? 'Movie,Series'
                  : 'Movie,Series,Episode',
              if (term.isNotEmpty) 'SearchTerm': term,
              if (term.isEmpty) ...{
                'SortBy': 'DateCreated',
                'SortOrder': 'Descending',
              },
            }, scope)
          : await api.episodes(series.id, null, offset, scope);
      scope.check();
      return MediaPage(
        page.items
            .where(
              (item) =>
                  item.id.isNotEmpty &&
                  (series == null && (item.type == 'Movie' || item.isSeries) ||
                      item.isAvailableEpisode &&
                          (series == null || item.seriesId == series.id)),
            )
            .toList(),
        page.total,
        rawCount: page.rawCount,
        hasMore: page.hasMore,
      );
    }, batchSize: MediaApi.episodePageSize);
    _pager = pager;
    pager.addListener(() {
      if (mounted && identical(_pager, pager)) setState(() {});
    });
    if (!isPageActive) pager.pause();
    pager.load();
  }

  bool get _current =>
      mounted &&
      isPageActive &&
      _invalid == null &&
      _problem() == null &&
      ModalRoute.isCurrentOf(context) == true;

  void _cancelEdits() {
    _selection?.cancel();
    _selection = null;
    _edits.clear();
    final route = _sheet;
    if (route != null) {
      scheduleMicrotask(() {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }
  }

  bool _bindSheet(BuildContext dialog, RequestScope scope) {
    final route = ModalRoute.of(dialog)!;
    if (mounted &&
        isPageActive &&
        _invalid == null &&
        _selection == scope &&
        !scope.cancelled &&
        _problem() == null) {
      _sheet = route;
      return true;
    }
    // The account or device can change between push and the first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
    return false;
  }

  Future<void> _pick(
    MediaItem item,
    String? remove, {
    required bool quick,
  }) async {
    if (!_current || _edits.any((e) => e.item.id == item.id)) return;
    if (item.isSeries) {
      if (_edits.isNotEmpty) {
        toast(context, context.tr('正在更新播放队列'));
        return;
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          settings: const RouteSettings(name: '/connect/picker'),
          builder: (_) =>
              _Picker(widget.bus, widget.device, _server, series: item),
        ),
      );
      return;
    }
    if (_edits.length >= 12) {
      toast(context, context.tr(connectErrorMessage('busy')));
      return;
    }
    if (_query.selection.isValid) FocusManager.instance.primaryFocus?.unfocus();
    setState(
      () => _edits.add((
        item: item,
        remove: remove,
        quick: quick,
        query: _queryEpoch,
      )),
    );
    if (_selection == null) await _drain();
  }

  // A tap captures a stable entry ID for removal, but the write revision
  // always comes from the latest TV event. Never replay a failed edit.
  Future<void> _drain() async {
    while (_current && _edits.isNotEmpty) {
      final edit = _edits.first;
      final scope = _selection = RequestScope();
      try {
        final delay = _nextEdit - _clock.elapsedMilliseconds;
        if (delay > 0) await scope.delay(Duration(milliseconds: delay));
        if (!mounted || !_current) return;
        if (!edit.quick && edit.query != _queryEpoch) continue;
        if (edit.remove case final String id) {
          await _remove(edit, id, scope);
        } else {
          await _enqueue(edit, scope);
        }
      } catch (error) {
        if (mounted && !scope.cancelled && _current) {
          final code = error is ConnectFailure ? error.code : 'unavailable';
          if (code == 'conflict' || code == 'stale') _marks?.sync(force: true);
          toast(context, context.tr(connectErrorMessage(code)));
        }
      } finally {
        final cancelled = scope.cancelled;
        scope.cancel();
        if (mounted && _selection == scope) {
          _marks?.edited(edit.item);
          setState(() {
            _selection = null;
            _edits.removeAt(0);
            if (cancelled || !_current) _edits.clear();
          });
        }
      }
      if (!mounted || _selection != null) return;
    }
  }

  int? get _revision {
    final state = _client.state;
    final revision = object(state['queue'])['revision'];
    if (revision is int && revision >= 0) return revision;
    return state['queue'] == null && object(state['playback']).isEmpty
        ? 0
        : null;
  }

  Future<void> _send(String action, Json fields, RequestScope scope) async {
    scope.check();
    if (!_current) return;
    final revision = _revision;
    if (revision == null) throw const ConnectFailure('conflict');
    _nextEdit = _clock.elapsedMilliseconds + 260;
    final wait = ConnectWait(context, scope);
    await wait.run(
      _client.sendScoped(action, {...fields, 'revision': revision}, scope),
    );
    // The result can overtake the state event. Do not submit the next tap
    // against the old revision or make this row actionable prematurely.
    if (mounted && _current && revision == _revision) {
      final changed = Completer<void>();
      void listen() {
        if (!changed.isCompleted && revision != _revision) changed.complete();
      }

      _client.addListener(listen);
      try {
        await Future.any([changed.future, scope.whenCancelled]).timeout(
          const Duration(seconds: 2),
          onTimeout: () => throw const ConnectFailure('conflict'),
        );
      } finally {
        _client.removeListener(listen);
      }
    }
    if (mounted &&
        _current &&
        !scope.cancelled &&
        (widget.bus.app.preferences.getBool('connect.haptics') ?? true)) {
      unawaited(HapticFeedback.selectionClick());
    }
  }

  Future<void> _remove(_Edit edit, String id, RequestScope scope) async {
    if (!edit.quick) {
      try {
        final confirmed = await sheet<bool>(
          context,
          Builder(
            builder: (dialog) {
              if (!_bindSheet(dialog, scope)) return const SizedBox.shrink();
              return ListView(
                shrinkWrap: true,
                padding: EdgeInsets.only(
                  bottom: 12 + MediaQuery.paddingOf(dialog).bottom,
                ),
                children: [
                  SheetHeader(edit.item.localizedDisplayTitle(dialog.strings)),
                  ListTile(
                    leading: const Icon(Icons.remove_circle_outline),
                    title: Text(dialog.tr('从电视播放队列移除')),
                    subtitle: Text(widget.device.name),
                    onTap: () => Navigator.pop(dialog, true),
                  ),
                ],
              );
            },
          ),
        );
        if (confirmed != true || !mounted || !_current) return;
      } finally {
        _sheet = null;
      }
    }
    final queue = object(_client.state['queue']);
    if (queue['currentId'] == id || queue['match'] != true) {
      throw const ConnectFailure('conflict');
    }
    await _send('queue.remove', {'id': id}, scope);
  }

  Future<void> _enqueue(_Edit edit, RequestScope scope) async {
    final item = edit.item;
    final app = widget.bus.app;
    final full = await app.api(_server).item(item.id, scope);
    scope.check();
    if (!mounted || !_current) return;
    if (full.id != item.id ||
        full.type != item.type ||
        full.isEpisode &&
            (!full.isAvailableEpisode ||
                item.seriesId.isNotEmpty && item.seriesId != full.seriesId ||
                item.seasonNumber != null &&
                    item.seasonNumber != full.seasonNumber ||
                item.episodeNumber != null &&
                    item.episodeNumber != full.episodeNumber)) {
      throw const ConnectFailure('stale');
    }
    final media = await completeConnectSources(app, _server, full, scope);
    scope.check();
    if (!mounted || !_current) return;
    final ids = media.sources.map((v) => v['Id']).toSet();
    if (ids.isEmpty ||
        ids.length != media.sources.length ||
        ids.any((id) => id is! String || id.trim().isEmpty)) {
      throw const ConnectFailure('notFound');
    }
    final direct = edit.quick && ids.length == 1;
    if (!direct && edit.query != _queryEpoch) {
      if (edit.quick) toast(context, context.tr('选择播放版本'));
      return;
    }
    final choice = direct
        ? (source: ids.single as String, next: false)
        : await _options(media, scope);
    scope.check();
    if (choice == null || !mounted || !_current) return;
    final reference = await describeMedia(
      app,
      _server,
      media,
      choice.source,
      scope,
    );
    if (!mounted || !_current) return;
    await _send('media.enqueue', {
      'reference': reference.data,
      'next': choice.next,
    }, scope);
  }

  Future<({String source, bool next})?> _options(
    MediaItem item,
    RequestScope scope,
  ) async {
    String? selected = item.sources.singleOrNull?['Id'] as String?;
    try {
      return await sheet<({String source, bool next})>(
        context,
        StatefulBuilder(
          builder: (dialog, update) {
            if (!_bindSheet(dialog, scope)) return const SizedBox.shrink();
            Widget version(Json source, int number) {
              final info = SourceSummary(source);
              final name = string(source['Name']).trim();
              final specs = [
                info.quality,
                info.range,
                info.audio,
                info.container,
                info.size,
                if (_server.isFileSource && source['Path'] != name)
                  string(source['Path']),
              ].where((s) => s.isNotEmpty).join(' · ');
              return ListTile(
                selected: selected == source['Id'],
                leading: Icon(
                  selected == source['Id']
                      ? Icons.check_circle
                      : Icons.radio_button_unchecked,
                ),
                title: Text(
                  '${name.isEmpty ? dialog.tr('原始版本') : name} #$number',
                ),
                subtitle: specs.isEmpty ? null : Text(specs),
                onTap: () => update(() => selected = source['Id']),
              );
            }

            Widget action(bool next) => ListTile(
              leading: Icon(next ? Icons.playlist_play : Icons.playlist_add),
              title: Text(dialog.tr(next ? '在电视下一部播放' : '添加到电视播放队列')),
              subtitle: Text(widget.device.name),
              enabled: selected != null,
              onTap: selected == null
                  ? null
                  : () =>
                        Navigator.pop(dialog, (source: selected!, next: next)),
            );
            return ListView(
              shrinkWrap: true,
              padding: EdgeInsets.only(
                bottom: 12 + MediaQuery.paddingOf(dialog).bottom,
              ),
              children: [
                SheetHeader(item.localizedDisplayTitle(dialog.strings)),
                if (item.sources.length > 1) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 8,
                    ),
                    child: Text(dialog.tr('选择播放版本')),
                  ),
                  for (final (i, source) in item.sources.indexed)
                    version(source, i + 1),
                  const Divider(),
                ],
                action(false),
                action(true),
              ],
            );
          },
        ),
      );
    } finally {
      _sheet = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final pager = _pager;
    final series = widget.series;
    final empty = pager != null && pager.complete && pager.items.isEmpty;
    return GlassRoutePage.withPinnedBackButton(
      contentBackground: true,
      child: CustomScrollView(
        controller: _scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          FadingHeaderSliver(
            fadeDistance: GlassNavigationButton.diameter + 12,
            child: GlassHeader(
              series?.localizedName(context.strings) ?? context.tr('从媒体库添加'),
              reserveBackButtonSpace: true,
            ),
          ),
          if (_invalid != null || widget.server == null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      context.tr(
                        _invalid == null
                            ? '请先添加媒体源'
                            : connectErrorMessage(_invalid!),
                      ),
                    ),
                    if (_invalid == null)
                      TextButton(
                        onPressed: () => browseConnectLibrary(context),
                        child: Text(
                          context.tr(
                            widget.bus.player == null ? '首页' : '返回播放器',
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            )
          else ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 10, 22, 18),
                child: Text(
                  '${_server.name}  →  ${widget.device.name}',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ),
            if (series == null)
              SliverToBoxAdapter(
                child: MediaSearchField(
                  controller: _query,
                  onClear: () {
                    _query.clear();
                    _search(immediate: true);
                  },
                  onSubmitted: (_) => _search(immediate: true),
                  onChanged: (_) => _search(),
                ),
              ),
            if (empty)
              SliverToBoxAdapter(
                child: Center(
                  child: Column(
                    children: [
                      Text(context.tr('没有找到相关媒体')),
                      if (_query.text.trim().isEmpty && series == null)
                        TextButton(
                          onPressed: () => browseConnectLibrary(context),
                          child: Text(
                            context.tr(
                              widget.bus.player == null ? '首页' : '返回播放器',
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            if (pager != null) ...[
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 18),
                sliver: SliverList.separated(
                  itemCount: pager.items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 14),
                  itemBuilder: (context, index) {
                    final item = pager.items[index];
                    return _PickRow(
                      key: ValueKey(('picker', item.id)),
                      marks: _marks!,
                      item: item,
                      inSeries: series != null,
                      pending: _edits.any((edit) => edit.item.id == item.id),
                      pick: _pick,
                    );
                  },
                ),
              ),
              SliverToBoxAdapter(child: PagerFooter(pager: pager)),
            ],
          ],
        ],
      ),
    );
  }
}
