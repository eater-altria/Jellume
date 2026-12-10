import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/state.dart';
import '../core/models.dart';
import '../core/playback_quality.dart';
import '../ui/components.dart';
import '../ui/playback_glass.dart';
import '../ui/detail.dart';
import '../ui/theme.dart';
import '../ui/tv_mode.dart';
import 'danmaku.dart';
import 'dlna.dart';
import 'dlna_widgets.dart';
import 'session.dart';
import 'queue.dart';
import 'battery.dart';
import 'brightness.dart';
import 'controls_area.dart';
import 'volume.dart';
import 'gesture_surface.dart';
import 'transport_controls.dart';
import 'playback_fullscreen.dart';
import 'playback_window.dart';
import 'playback_menus.dart';
import 'status_overlay.dart';

class PlayerPage extends StatefulWidget {
  final Server server;
  final MediaItem item;
  final String? sourceId;
  final bool restart;
  final List<MediaItem> queue;
  final DlnaDiscovery Function() discoverRenderers;
  final BatteryDevice? batteryDevice;
  const PlayerPage({
    super.key,
    required this.server,
    required this.item,
    this.sourceId,
    this.restart = false,
    this.queue = const [],
    this.discoverRenderers = DlnaDiscovery.new,
    this.batteryDevice,
  });
  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  ThemeData? _hostTheme;
  late ThemeData _playbackTheme;
  PlaybackSession? session;
  late MediaItem item = widget.item;
  PlaybackQueue? queue;
  DlnaRenderer? casting;
  final _castKey = GlobalKey<DlnaPlaybackState>();
  final brightness = PlaybackBrightness();
  final volume = PlaybackVolume();
  late final PlaybackBattery battery;
  late final PlaybackWindow playbackWindow;
  late final PlaybackFullscreen _fullscreen;
  int openMenus = 0;
  bool switching = false, gestureDragging = false;
  Timer? hide;
  final _tvScreenFocus = FocusNode(debugLabel: 'TV playback');
  final _tvTransportFocus = FocusNode(debugLabel: 'TV play/pause');
  bool _tv = false, _appleTv = false;
  bool _dlnaCastingEnabled = false;
  bool controls = true, menuOpen = false, fill = false, exiting = false;
  double? drag;
  double? _heldRate, _rateBeforeHold;
  DanmakuService danmakuService = DanmakuService();
  RequestScope danmakuScope = RequestScope();
  List<DanmakuComment> comments = [];
  List<Json> choices = [];
  Json? selectedChoice;
  Object? danmakuError;
  bool danmakuLoading = false;
  int danmakuGeneration = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    battery = PlaybackBattery(device: widget.batteryDevice);
    playbackWindow = PlaybackWindow(
      onTogglePlayback: () {
        final s = session;
        if (s != null &&
            !s.closed &&
            s.ready &&
            !exiting &&
            !switching &&
            casting == null) {
          s.player.playOrPause();
        }
      },
    )..addListener(windowChanged);
    playbackWindow.start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final television = TvMode.of(context);
    _dlnaCastingEnabled =
        !TvMode.isTelevision(context) &&
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    final host = Theme.of(context);
    if (!identical(host, _hostTheme)) {
      _hostTheme = host;
      final base = playbackTheme(host);
      _playbackTheme = television
          ? tvTheme(
              base,
              lightweightRendering: TvMode.usesLightweightRendering(context),
            )
          : base;
    }

    if (session != null) return;
    _tv = television;
    _appleTv = TvMode.isAppleTv(context);
    _fullscreen = PlaybackFullscreen(television: TvMode.isTelevision(context))
      ..addListener(_fullscreenChanged);
    if (!_appleTv) {
      volume.start();
      battery.start();
    }
    if (_tv) controls = false;
    final app = AppScope.select(context, (s) => s.settings)!;
    queue = PlaybackQueue(app.api(widget.server), item, widget.queue)
      ..addListener(update)
      ..load();
    session =
        PlaybackSession(
            app: app,
            server: widget.server,
            item: item,
            requestedSource: widget.sourceId,
            restart: widget.restart,
            strings: context.strings,
            appleTv: _appleTv,
          )
          ..addListener(update)
          ..open(
            useBitratePreset: supportsDefaultPlaybackBitrate(
              television: TvMode.isTelevision(context),
            ),
          );
    if (app.flag('autoFullscreenOnPlay')) {
      unawaited(_fullscreen.toggle(enter: true));
    } else {
      unawaited(_fullscreen.refresh());
    }
    if (app.flag('danmakuEnabled')) loadDanmaku();
    armHide();
  }

  void update() {
    syncPlaybackWindow();
    if (mounted) setState(() {});
  }

  void windowChanged() {
    if (!mounted) return;
    if (playbackWindow.compact) gestureDragging = false;
    syncPlaybackWindow();
    setState(() {});
  }

  void _fullscreenChanged() {
    if (mounted && !exiting) setState(() {});
  }

  void syncPlaybackWindow() {
    final s = session;
    final active =
        s != null &&
        !s.closed &&
        s.ready &&
        s.error == null &&
        casting == null &&
        !switching &&
        !exiting;
    if (s != null && !s.closed && playbackWindow.shouldPause) {
      if (s.player.state.playing) s.player.pause();
    }
    if (!active || playbackWindow.compact || playbackWindow.shouldPause) {
      unawaited(releaseRate());
    }
    playbackWindow.configure(
      active: active,
      playing: active && s.player.state.playing,
      width: s?.player.state.width,
      height: s?.player.state.height,
    );
  }

  Future<void> cast([BuildContext? trigger]) async {
    final current = session;
    if (!_dlnaCastingEnabled ||
        current == null ||
        !current.ready ||
        menuOpen ||
        switching ||
        exiting) {
      return;
    }
    final account = current.app.activeId;
    unawaited(releaseRate());
    hide?.cancel();
    setState(() => menuOpen = true);
    try {
      final tv = await sheet<DlnaRenderer>(
        context,
        DlnaPicker(discovery: widget.discoverRenderers),
        trigger: trigger,
        dark: true,
        effect: GlassEffect.playback,
      );
      if (mounted &&
          _dlnaCastingEnabled &&
          tv != null &&
          session == current &&
          current.app.activeId == account &&
          current.ready &&
          !current.closed &&
          !switching &&
          !exiting) {
        setState(() => casting = tv);
        syncPlaybackWindow();
      }
    } finally {
      if (mounted) {
        setState(() => menuOpen = false);
        if (casting == null) armHide();
      }
    }
  }

  Future<void> enterPictureInPicture() async {
    if (switching || exiting || session?.ready != true) return;
    await releaseRate();
    syncPlaybackWindow();
    final entered = await playbackWindow.enter();
    if (!entered && mounted && !exiting) {
      toast(context, context.tr('无法进入小窗，请检查系统是否允许此应用使用画中画'));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (session != null && !exiting) unawaited(_fullscreen.refresh());
    } else {
      releaseRate();
    }
  }

  @override
  void didChangeMetrics() {
    if (session != null && !exiting) unawaited(_fullscreen.refresh());
  }

  void armHide() {
    hide?.cancel();
    if (_tv) return;
    final seconds = session?.app.value('autoHideControlsSeconds') ?? 3;
    if (seconds <= 0) return;
    hide = Timer(Duration(milliseconds: (seconds * 1000).round()), () {
      if (mounted &&
          !menuOpen &&
          drag == null &&
          !gestureDragging &&
          !switching) {
        setState(() => controls = false);
      }
    });
  }

  void activity() {
    setState(() => controls = true);
    armHide();
  }

  bool get _canControlPlayback =>
      session != null &&
      session!.ready &&
      !session!.closed &&
      session!.error == null &&
      !switching &&
      !exiting &&
      casting == null;

  void _hideTvControls() {
    setState(() => controls = false);
    _tvScreenFocus.requestFocus();
  }

  KeyEventResult _handleTvKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final mediaKey =
        key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause;
    final select =
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.gameButtonA;
    final surfaceKey =
        node.hasPrimaryFocus &&
        (select ||
            key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight ||
            key == LogicalKeyboardKey.arrowUp ||
            key == LogicalKeyboardKey.arrowDown);
    if (session?.error is FormatException &&
        node.hasPrimaryFocus &&
        select &&
        !menuOpen) {
      if (event is KeyDownEvent) more(node.context);
      return KeyEventResult.handled;
    }
    if (!_canControlPlayback || (!mediaKey && !surfaceKey)) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.handled;
    }

    final s = session!;
    if (mediaKey || select) {
      if (event is KeyDownEvent) {
        if (key == LogicalKeyboardKey.mediaPlay) {
          unawaited(s.player.play());
        } else if (key == LogicalKeyboardKey.mediaPause) {
          unawaited(s.player.pause());
        } else {
          unawaited(s.player.playOrPause());
        }
      }
    } else if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      final forward = key == LogicalKeyboardKey.arrowRight;
      final seconds = s.app.value(forward ? 'forwardSeconds' : 'rewindSeconds');
      final offset = Duration(milliseconds: (seconds * 1000).round());
      unawaited(s.seek(s.player.state.position + (forward ? offset : -offset)));
    } else if (event is KeyDownEvent) {
      setState(() => controls = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && controls && _canControlPlayback) {
          _tvTransportFocus.requestFocus();
        }
      });
    }
    return KeyEventResult.handled;
  }

  Future<void> exit() async {
    if (exiting) return;
    exiting = true;
    if (casting != null) await _castKey.currentState?.finish();
    if (!mounted) return;
    syncPlaybackWindow();
    hide?.cancel();
    try {
      await session?.stop();
    } catch (_) {
      // Keep the close action usable even if a native player fails to dispose.
    }
    try {
      await brightness.close();
    } catch (_) {}
    await _fullscreen.restore().catchError((Object _) {});
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route?.isCurrent == true) {
      Navigator.pop(context);
    } else if (route?.isActive == true) {
      Navigator.of(context).removeRoute(route!);
    }
  }

  Future<void> fullscreen() => _fullscreen.toggle();

  Future<void> _holdRate(PlaybackSession s, double rate) async {
    if (!_canControlPlayback ||
        !identical(session, s) ||
        menuOpen ||
        playbackWindow.compact ||
        playbackWindow.shouldPause ||
        _rateBeforeHold != null) {
      return;
    }
    _rateBeforeHold = s.player.state.rate;
    setState(() => _heldRate = rate);
    try {
      await s.player.setRate(rate);
    } catch (_) {
      if (!mounted || _heldRate == null || !identical(session, s)) return;
      unawaited(releaseRate());
      toast(context, context.tr('调节失败，请重试'));
    }
  }

  Future<void> releaseRate() async {
    final s = session;
    final rate = _rateBeforeHold;
    if (_heldRate == null || rate == null) return;
    setState(() => _heldRate = null);
    try {
      if (s != null && !s.closed) await s.player.setRate(rate);
    } catch (error) {
      debugPrint('Failed to restore playback rate: ${error.runtimeType}');
    } finally {
      _rateBeforeHold = null;
    }
  }

  Future<void> menu(
    String title,
    List<Widget> children, [
    BuildContext? trigger,
  ]) => _presentMenu(
    title,
    SingleChildScrollView(
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    ),
    trigger,
  );

  Future<void> _presentMenu(
    String title,
    Widget options,
    BuildContext? trigger, {
    double bottomSpacing = 16,
  }) async {
    unawaited(releaseRate());
    setState(() {
      openMenus++;
      menuOpen = true;
      controls = true;
    });
    hide?.cancel();
    try {
      await showPlaybackMenuSheet(
        context,
        title: title,
        options: options,
        trigger: trigger,
        bottomSpacing: bottomSpacing,
      );
    } finally {
      if (mounted) {
        setState(() => menuOpen = --openMenus > 0);
        armHide();
      }
    }
  }

  PlaybackMenus? _menus;
  PlaybackMenus get menus {
    final current = session!;
    if (_menus?.session != current) {
      _menus = PlaybackMenus(
        context,
        current,
        menu,
        () => mounted && !exiting && !switching && identical(session, current),
      );
    }
    return _menus!;
  }

  void subtitles([BuildContext? trigger]) => menus.subtitles(trigger);
  bool get subtitleLoading => _menus?.subtitleLoading ?? false;

  Future<void> screenshot() async {
    try {
      final s = session!;
      final png = s.app.text('screenshotFormat') == 'png';
      final bytes = await s.player.screenshot(
        format: png ? 'image/png' : 'image/jpeg',
      );
      if (bytes == null || !mounted) throw const FormatException('当前视频无法截图');
      await FilePicker.platform.saveFile(
        dialogTitle: context.tr('保存视频截图'),
        fileName:
            'Jellume-${DateTime.now().millisecondsSinceEpoch}.${png ? 'png' : 'jpg'}',
        bytes: bytes,
      );
    } catch (e) {
      if (mounted) toast(context, readableError(e, context.strings));
    }
  }

  Future<void> loadDanmaku({Json? choice, bool search = false}) async {
    final s = session!;
    final service = danmakuService;
    final media = item;
    final generation = ++danmakuGeneration;
    danmakuScope.cancel();
    danmakuScope = RequestScope();
    final work = danmakuScope;
    setState(() {
      danmakuLoading = true;
      danmakuError = null;
    });
    try {
      List<DanmakuComment>? result;
      List<Json>? foundChoices;
      Json? foundChoice;
      if (s.app.text('danmakuSource') == 'server' &&
          !search &&
          choice == null) {
        final xml = await s.app
            .api(widget.server)
            .request(
              'GET',
              '/api/danmu/${Uri.encodeComponent(media.id)}/raw',
              scope: work,
              redirects: false,
              maxBytes: 16 * 1024 * 1024,
            );
        result = await parseBoundedDanmaku(xml);
      } else {
        final base = s.app.text('danmakuApiUrl');
        if (base.isEmpty) throw const FormatException('请先在设置 → 弹幕中填写 API 地址');
        final selected =
            choice ?? (search ? null : await service.match(base, media));
        if (selected != null) {
          result = await service.load(base, string(selected['id']));
          foundChoice = selected;
        } else {
          foundChoices = await service.search(
            base,
            media.seriesName.isEmpty
                ? string(media.data['Name'])
                : media.seriesName,
          );
        }
      }
      if (mounted && !work.cancelled && generation == danmakuGeneration) {
        setState(() {
          if (result != null) comments = result;
          if (foundChoice != null) selectedChoice = foundChoice;
          if (foundChoices != null) choices = foundChoices;
          danmakuLoading = false;
        });
      }
    } catch (e) {
      if (mounted && !work.cancelled && generation == danmakuGeneration) {
        setState(() {
          danmakuLoading = false;
          danmakuError = e is ApiException && e.status == 404
              ? const AppMessage('服务器未提供此视频的弹幕，可导入 XML 或更换来源。')
              : e;
        });
      }
    }
  }

  Future<void> danmakuMenu([BuildContext? trigger]) => _presentMenu(
    context.tr('弹幕来源'),
    SingleChildScrollView(
      child: StatefulBuilder(
        builder: (context, local) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (danmakuLoading) const LinearProgressIndicator(),
            if (danmakuError != null)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Text(
                  danmakuError is AppMessage
                      ? (danmakuError as AppMessage).resolve(context.strings)
                      : readableError(danmakuError!, context.strings),
                ),
              ),
            ListTile(
              title: Text(context.tr('{0} 条弹幕', [comments.length])),
              subtitle: Text(
                selectedChoice == null
                    ? context.tr('服务器插件 / 当前导入')
                    : '${selectedChoice!['episode']} · ${selectedChoice!['title']}',
              ),
            ),
            ListTile(
              title: Text(context.tr('重新获取弹幕')),
              leading: const Icon(CupertinoIcons.arrow_clockwise),
              onTap: () async {
                await loadDanmaku();
                if (context.mounted) local(() {});
              },
            ),
            ListTile(
              title: Text(context.tr('搜索自定义 API 来源')),
              leading: const Icon(CupertinoIcons.search),
              onTap: () async {
                await loadDanmaku(search: true);
                if (context.mounted) local(() {});
              },
            ),
            if (!_appleTv)
              ListTile(
                title: Text(context.tr('导入 XML 文件')),
                leading: const Icon(CupertinoIcons.folder),
                onTap: () async {
                  final result = await FilePicker.platform.pickFiles(
                    type: FileType.custom,
                    allowedExtensions: ['xml', 'json'],
                    withData: true,
                  );
                  if (result == null || !mounted) return;
                  try {
                    final bytes = result.files.single.bytes;
                    if (bytes == null) return;
                    final owner = session;
                    final parsed = await parseDanmakuFile(bytes);
                    if (!mounted ||
                        !context.mounted ||
                        owner != session ||
                        exiting ||
                        switching) {
                      return;
                    }
                    comments = parsed;
                    selectedChoice = null;
                    danmakuError = null;
                    session!.app.setSetting('danmakuEnabled', true);
                    setState(() {});
                    if (context.mounted) local(() {});
                  } catch (e) {
                    danmakuError = e;
                    if (context.mounted) local(() {});
                  }
                },
              ),
            ...choices.map(
              (choice) => ListTile(
                title: Text(string(choice['episode'])),
                subtitle: Text(string(choice['title'])),
                trailing: choice['id'] == selectedChoice?['id']
                    ? const Icon(CupertinoIcons.checkmark)
                    : null,
                onTap: () async {
                  await loadDanmaku(choice: choice);
                  if (context.mounted) local(() {});
                },
              ),
            ),
          ],
        ),
      ),
    ),
    trigger,
    bottomSpacing: 12,
  );

  Future<void> adjacent(int direction) async {
    final target = queue?.adjacent(direction);
    if (target != null) await _switchTo(target);
  }

  Future<void> _switchTo(MediaItem target) async {
    final old = session;
    if (target.id == item.id || old == null || switching || exiting) return;
    final rate = _rateBeforeHold ?? old.player.state.rate;
    setState(() {
      switching = true;
      controls = true;
    });
    hide?.cancel();
    syncPlaybackWindow();
    try {
      final app = old.app;
      final full = target.sources.isEmpty
          ? await app.api(widget.server).item(target.id, old.scope)
          : target;
      if (!mounted || exiting) return;
      final targetItem = app.current(widget.server, full);
      final replacement = PlaybackSession(
        app: app,
        server: widget.server,
        item: targetItem,
        strings: context.strings,
        appleTv: _appleTv,
      );
      try {
        await replacement.player.setRate(rate);
      } catch (_) {
        replacement.dispose();
        rethrow;
      }
      if (!mounted || exiting) {
        replacement.dispose();
        return;
      }
      danmakuGeneration++;
      danmakuScope.cancel();
      danmakuService.close();
      old.removeListener(update);
      setState(() {
        item = targetItem;
        drag = null;
        gestureDragging = false;
        comments = [];
        choices = [];
        selectedChoice = null;
        danmakuError = null;
        danmakuLoading = false;
        danmakuService = DanmakuService();
        session = replacement..addListener(update);
      });
      try {
        await old.stop();
      } catch (_) {
        // The replacement owns the controls even if native teardown fails.
      } finally {
        old.dispose();
      }
      if (!mounted || exiting) return;
      setState(() => switching = false);
      queue!.select(item);
      replacement.open(
        useBitratePreset: supportsDefaultPlaybackBitrate(
          television: TvMode.isTelevision(context),
        ),
      );
      if (app.flag('danmakuEnabled')) loadDanmaku();
      armHide();
    } catch (e) {
      if (mounted && !exiting) {
        setState(() => switching = false);
        toast(context, context.tr('视频切换失败，请关闭播放后重试'));
      }
    }
  }

  void _tvEpisodes(BuildContext trigger) {
    final episodes = queue!.items;
    final playerRoute = ModalRoute.of(context);
    _presentMenu(
      context.tr('剧集'),
      SizedBox(
        height: MediaQuery.sizeOf(context).height * .58,
        child: ListView.builder(
          padding: EdgeInsets.zero,
          itemCount: episodes.length,
          itemBuilder: (context, index) {
            final episode = episodes[index];
            return ListTile(
              title: Text(episode.localizedDisplayTitle(context.strings)),
              trailing: episode.id == item.id
                  ? const Icon(CupertinoIcons.checkmark)
                  : null,
              onTap: () {
                Navigator.of(context).popUntil((r) => r == playerRoute);
                unawaited(_switchTo(episode));
              },
            );
          },
        ),
      ),
      trigger,
    );
  }

  Widget playbackSubmenu(
    IconData icon,
    String title,
    void Function(BuildContext) open, {
    Key? key,
  }) => Builder(
    key: key ?? ValueKey(title),
    builder: (trigger) => ListTile(
      leading: Icon(icon),
      title: Text(title),
      onTap: () {
        if (!_tv) Navigator.pop(trigger);
        open(trigger);
      },
    ),
  );

  void more([BuildContext? trigger]) {
    final title = context.tr('播放设置');
    if (!_tv) {
      menu(title, _moreOptions(), trigger);
      return;
    }
    final s = session!;
    _presentMenu(
      title,
      StreamBuilder(
        stream: s.player.stream.rate,
        builder: (_, _) => ListenableBuilder(
          listenable: Listenable.merge([s, queue]),
          builder: (_, _) => SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: _moreOptions(),
            ),
          ),
        ),
      ),
      trigger,
    );
  }

  List<Widget> _moreOptions() {
    final s = session!;
    final state = s.player.state;
    return [
      playbackSubmenu(
        CupertinoIcons.speedometer,
        context.tr('播放速度 · {0}×', [state.rate]),
        (trigger) => menus.speeds(trigger),
        key: const ValueKey('playback-speed'),
      ),
      if (!_appleTv ||
          s.audioTracks.any(
            (track) =>
                track.id.startsWith('av:') || track.id.startsWith('server:'),
          ))
        playbackSubmenu(
          CupertinoIcons.speaker_2,
          context.tr('音轨'),
          (trigger) => menus.audio(trigger),
        ),
      playbackSubmenu(
        CupertinoIcons.captions_bubble,
        context.tr('字幕'),
        subtitles,
      ),
      if (_tv && (queue?.items.length ?? 0) > 1)
        playbackSubmenu(
          CupertinoIcons.list_bullet,
          context.tr('剧集'),
          _tvEpisodes,
        ),
      playbackSubmenu(
        CupertinoIcons.rectangle_stack,
        context.tr('媒体版本与码率'),
        (trigger) => menus.versions(trigger),
      ),
      if (item.chapters.isNotEmpty)
        playbackSubmenu(
          CupertinoIcons.list_bullet,
          context.tr('章节'),
          (trigger) => menus.chapters(trigger),
        ),
      playbackSubmenu(
        CupertinoIcons.text_bubble,
        context.tr('弹幕来源 / 导入'),
        danmakuMenu,
      ),
      ListTile(
        leading: const Icon(CupertinoIcons.arrow_up_left_arrow_down_right),
        title: Text(fill ? context.tr('画面 · 裁切填充') : context.tr('画面 · 适应窗口')),
        onTap: () {
          setState(() => fill = !fill);
          Navigator.pop(context);
        },
      ),
      if (!_appleTv && session!.app.flag('showScreenshotButton'))
        ListTile(
          leading: const Icon(CupertinoIcons.camera),
          title: Text(context.tr('视频截图')),
          onTap: () {
            Navigator.pop(context);
            screenshot();
          },
        ),
      playbackSubmenu(
        CupertinoIcons.info_circle,
        context.tr('媒体信息'),
        (trigger) => menu(context.tr('媒体信息'), [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: SourceInformation(source: session!.source ?? {}),
          ),
        ], trigger),
      ),
      if (session!.app.flag('showSwitchMediaButton') &&
          queue?.hasContext == true) ...[
        if (queue!.loading) ListTile(title: Text(context.tr('正在加载剧集列表…'))),
        if (queue!.error != null)
          ListTile(
            title: Text(context.tr('剧集列表加载失败，点击重试')),
            onTap: () {
              Navigator.pop(context);
              queue!.load();
            },
          ),
        ListTile(
          title: Text(context.tr('上一个视频')),
          enabled: !switching && queue!.adjacent(-1) != null,
          onTap: () {
            Navigator.pop(context);
            adjacent(-1);
          },
        ),
        ListTile(
          title: Text(context.tr('下一个视频')),
          enabled: !switching && queue!.adjacent(1) != null,
          onTap: () {
            Navigator.pop(context);
            adjacent(1);
          },
        ),
      ],
      if (!_appleTv)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              const Icon(CupertinoIcons.speaker_1),
              Expanded(
                child: ListenableBuilder(
                  listenable: volume,
                  builder: (context, _) => tvSliderNavigation(
                    context,
                    Slider(
                      key: const ValueKey('system-volume-slider'),
                      value: volume.value ?? 0,
                      max: 100,
                      label: '${(volume.value ?? 0).round()}%',
                      onChanged: volume.value == null
                          ? null
                          : (v) {
                              volume.set(v).catchError((Object _) {
                                if (context.mounted && !exiting) {
                                  toast(context, context.tr('调节失败，请重试'));
                                }
                              });
                            },
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
    ];
  }

  @override
  void dispose() {
    hide?.cancel();
    _tvScreenFocus.dispose();
    _tvTransportFocus.dispose();
    WidgetsBinding.instance.removeObserver(this);
    playbackWindow.removeListener(windowChanged);
    playbackWindow.dispose();
    danmakuGeneration++;
    danmakuScope.cancel();
    danmakuService.close();
    queue?.removeListener(update);
    queue?.dispose();
    battery.dispose();
    volume.dispose();
    brightness.close().catchError((Object _) {});
    session?.removeListener(update);
    session?.dispose();
    if (session != null) {
      _fullscreen.removeListener(_fullscreenChanged);
      unawaited(_fullscreen.restore().catchError((Object _) {}));
      _fullscreen.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: _playbackTheme,
    child: _tv
        ? Focus(
            autofocus: true,
            focusNode: _tvScreenFocus,
            onKeyEvent: _handleTvKey,
            child: Builder(builder: _buildPlayer),
          )
        : Builder(builder: _buildPlayer),
  );

  Widget _titleLogo(BuildContext context, PlaybackSession session) {
    final api = session.app.api(session.server);
    final logo = session.app.flag('showPreviewImage')
        ? api.artwork(session.item, 'Logo', 600)
        : null;
    return Semantics(
      label: session.item.localizedDisplayTitle(context.strings),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 168, maxHeight: 40),
        child: SizedBox(
          height: 40,
          child: logo == null
              ? null
              : Artwork(
                  api: api,
                  url: logo,
                  fit: BoxFit.contain,
                  alignment: Alignment.centerLeft,
                  fallback: const SizedBox.shrink(),
                ),
        ),
      ),
    );
  }

  Widget _buildPlayer(BuildContext context) {
    final s = session;
    final state = s?.player.state;
    final compact = playbackWindow.compact;
    final localControls = !compact && casting == null;
    final touchControls =
        localControls && !_tv && !TvMode.isTelevision(context);
    final fit = !compact && fill ? BoxFit.cover : BoxFit.contain;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (_tv && controls && _canControlPlayback) {
          _hideTvControls();
        } else {
          unawaited(exit());
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: s == null
            ? const Center(child: CircularProgressIndicator())
            : Stack(
                fit: StackFit.expand,
                children: [
                  if (s.appleTvPlayer case final player?)
                    KeyedSubtree(key: ObjectKey(s), child: player.video(fit))
                  else
                    Video(
                      key: ObjectKey(s),
                      controller: s.video,
                      controls: NoVideoControls,
                      subtitleViewConfiguration: SubtitleViewConfiguration(
                        style: const SubtitleViewConfiguration().style.copyWith(
                          fontSize: 48,
                          backgroundColor: Colors.transparent,
                          shadows: const [
                            Shadow(color: Colors.black87, blurRadius: 2),
                          ],
                        ),
                      ),
                      // This page owns lifecycle policy, including visible PiP.
                      pauseUponEnteringBackgroundMode: false,
                      fit: fit,
                    ),
                  if (localControls &&
                      s.app.flag('danmakuEnabled') &&
                      comments.isNotEmpty)
                    ListenableBuilder(
                      listenable: s.progress,
                      builder: (_, _) => DanmakuLayer(
                        comments: comments,
                        time:
                            s.player.state.position.inMilliseconds / 1000 +
                            s.app.value('danmakuOffset'),
                        duration:
                            s.app.value('danmakuDuration') *
                            AppState.danmakuDurationScale,
                        fontSize: s.app.value('danmakuFontSize'),
                        area: s.app.value('danmakuArea'),
                        opacity: s.app.value('danmakuOpacity'),
                      ),
                    ),
                  if (touchControls)
                    IgnorePointer(
                      ignoring: switching || exiting,
                      child: PlaybackGestureSurface(
                        key: ObjectKey(s),
                        readPosition: () => s.player.state.position,
                        readDuration: () => s.player.state.duration,
                        seekSecondsPerScreen: s.app.value(
                          'swipeSeekSecondsPerScreen',
                        ),
                        seekEnabled:
                            s.ready &&
                            !s.closed &&
                            s.error == null &&
                            !switching &&
                            !exiting &&
                            !menuOpen &&
                            !playbackWindow.shouldPause,
                        seek: (target) async {
                          if (!mounted ||
                              exiting ||
                              switching ||
                              menuOpen ||
                              playbackWindow.shouldPause ||
                              !identical(session, s) ||
                              s.closed ||
                              !s.ready) {
                            return;
                          }
                          await s.seek(target);
                        },
                        brightness: brightness,
                        readVolume: volume.read,
                        setVolume: volume.set,
                        onStart: () {
                          gestureDragging = true;
                          hide?.cancel();
                          releaseRate();
                        },
                        onEnd: () {
                          gestureDragging = false;
                          armHide();
                        },
                        onError: (_) => toast(context, context.tr('调节失败，请重试')),
                        onTap: () {
                          setState(() => controls = !controls);
                          if (controls) armHide();
                        },
                        onDoubleTap: () => s.player.playOrPause(),
                        onLongPressStart: (details) => _holdRate(
                          s,
                          details.localPosition.dx <
                                  MediaQuery.sizeOf(context).width / 2
                              ? s.app.value('longPressLeftRate')
                              : s.app.value('longPressRightRate'),
                        ),
                        onLongPressEnd: (_) => releaseRate(),
                        onLongPressCancel: releaseRate,
                      ),
                    ),
                  if (localControls &&
                      (switching || s.loading || (state?.buffering ?? false)))
                    Center(
                      child: PlaybackLoadingIndicator(cacheSpeed: s.cacheSpeed),
                    ),
                  if (_heldRate case final double rate when touchControls)
                    IgnorePointer(
                      child: SafeArea(
                        left: false,
                        right: false,
                        child: Align(
                          alignment: const Alignment(0, -.32),
                          child: PlaybackGlass.controls(
                            radius: 20,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 18,
                              vertical: 8,
                            ),
                            child: Semantics(
                              liveRegion: true,
                              child: Text(
                                '${rate}x',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 20,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (localControls && s.error != null)
                    SafeArea(
                      child: FeedbackPane(
                        effect: GlassEffect.playback,
                        title: context.tr('播放失败'),
                        message: readableError(s.error!, context.strings),
                        retry: s.error is FormatException ? null : s.retry,
                        actionLabel: s.error is FormatException
                            ? context.tr('播放设置')
                            : null,
                        onAction: s.error is FormatException ? more : null,
                      ),
                    ),
                  if (localControls &&
                      (controls || s.error != null || s.loading))
                    PlaybackTopBar(
                      onClose: exit,
                      titleLogo: _titleLogo(context, s),
                      cacheSpeed: s.cacheSpeed,
                      battery: battery,
                    ),
                  if (localControls && controls && !switching)
                    PlaybackControlsArea(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Padding(
                          padding: EdgeInsets.all(_tv ? 28 : 12),
                          child: PlaybackGlass.controls(
                            radius: 26,
                            padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                            child: LayoutBuilder(
                              builder: (context, c) {
                                final rewindSeconds = s.app
                                    .value('rewindSeconds')
                                    .round();
                                final forwardSeconds = s.app
                                    .value('forwardSeconds')
                                    .round();
                                return Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    ListenableBuilder(
                                      listenable: s.progress,
                                      builder: (context, _) {
                                        final state = s.player.state;
                                        final accent = glassControlForeground(
                                          Theme.of(context).colorScheme,
                                        );
                                        final duration = state
                                            .duration
                                            .inMilliseconds
                                            .toDouble();
                                        final progress =
                                            drag ??
                                            state.position.inMilliseconds
                                                .toDouble();
                                        return Row(
                                          children: [
                                            Text(
                                              clockTime(
                                                Duration(
                                                  milliseconds: progress
                                                      .round(),
                                                ),
                                              ),
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 11,
                                              ),
                                            ),
                                            Expanded(
                                              child: SliderTheme(
                                                data: SliderTheme.of(context).copyWith(
                                                  trackHeight: 3,
                                                  thumbShape:
                                                      const RoundSliderThumbShape(
                                                        enabledThumbRadius: 5,
                                                      ),
                                                  overlayShape:
                                                      const RoundSliderOverlayShape(
                                                        overlayRadius: 14,
                                                      ),
                                                ),
                                                child: tvSliderNavigation(
                                                  context,
                                                  Slider(
                                                    value: duration <= 0
                                                        ? 0
                                                        : progress.clamp(
                                                            0,
                                                            duration,
                                                          ),
                                                    max: duration <= 0
                                                        ? 1
                                                        : duration,
                                                    secondaryTrackValue:
                                                        duration <= 0
                                                        ? 0
                                                        : state
                                                              .buffer
                                                              .inMilliseconds
                                                              .toDouble()
                                                              .clamp(
                                                                0,
                                                                duration,
                                                              ),
                                                    activeColor: accent,
                                                    secondaryActiveColor: accent
                                                        .withValues(alpha: .38),
                                                    inactiveColor: accent
                                                        .withValues(alpha: .18),
                                                    onChangeStart: (_) {
                                                      hide?.cancel();
                                                    },
                                                    onChanged: duration <= 0
                                                        ? null
                                                        : (value) => setState(
                                                            () => drag = value,
                                                          ),
                                                    onChangeEnd: (value) {
                                                      s.seek(
                                                        Duration(
                                                          milliseconds: value
                                                              .round(),
                                                        ),
                                                      );
                                                      setState(
                                                        () => drag = null,
                                                      );
                                                      armHide();
                                                    },
                                                  ),
                                                ),
                                              ),
                                            ),
                                            Text(
                                              clockTime(state.duration),
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 11,
                                              ),
                                            ),
                                          ],
                                        );
                                      },
                                    ),
                                    PlaybackTransportControls(
                                      playPauseFocusNode: _tv
                                          ? _tvTransportFocus
                                          : null,
                                      playing: state!.playing,
                                      rewindSeconds: rewindSeconds,
                                      forwardSeconds: forwardSeconds,
                                      showSwitch:
                                          s.app.flag('showSwitchMediaButton') &&
                                          queue?.hasContext == true,
                                      onPrevious:
                                          !switching &&
                                              queue?.adjacent(-1) != null
                                          ? () => adjacent(-1)
                                          : null,
                                      onNext:
                                          !switching &&
                                              queue?.adjacent(1) != null
                                          ? () => adjacent(1)
                                          : null,
                                      onPlayPause:
                                          switching ||
                                              s.loading ||
                                              s.error != null
                                          ? null
                                          : () {
                                              s.player.playOrPause();
                                              activity();
                                            },
                                      onRewind:
                                          !switching &&
                                              (_tv ||
                                                  s.app.flag(
                                                    'showSkipButtons',
                                                  ) ||
                                                  c.maxWidth > 600)
                                          ? () {
                                              s.seek(
                                                s.player.state.position -
                                                    Duration(
                                                      seconds: rewindSeconds,
                                                    ),
                                              );
                                              activity();
                                            }
                                          : null,
                                      onForward:
                                          !switching &&
                                              (_tv ||
                                                  s.app.flag(
                                                    'showSkipButtons',
                                                  ) ||
                                                  c.maxWidth > 600)
                                          ? () {
                                              s.seek(
                                                s.player.state.position +
                                                    Duration(
                                                      seconds: forwardSeconds,
                                                    ),
                                              );
                                              activity();
                                            }
                                          : null,
                                      actions: [
                                        if (!_tv && playbackWindow.supported)
                                          IconButton(
                                            tooltip: context.tr('小窗播放'),
                                            onPressed:
                                                !s.ready ||
                                                    s.error != null ||
                                                    exiting
                                                ? null
                                                : enterPictureInPicture,
                                            icon: const Icon(
                                              Icons.picture_in_picture_alt,
                                            ),
                                          ),
                                        IconButton(
                                          tooltip: context.tr('弹幕'),
                                          onPressed: () {
                                            s.app.setSetting(
                                              'danmakuEnabled',
                                              !s.app.flag('danmakuEnabled'),
                                            );
                                            if (comments.isEmpty &&
                                                s.app.flag('danmakuEnabled')) {
                                              loadDanmaku();
                                            }
                                            activity();
                                          },
                                          icon: Icon(
                                            s.app.flag('danmakuEnabled')
                                                ? CupertinoIcons.text_bubble
                                                : CupertinoIcons.bubble_left,
                                          ),
                                        ),
                                        if (_tv || c.maxWidth > 500)
                                          Builder(
                                            builder: (trigger) => IconButton(
                                              tooltip: context.tr('字幕'),
                                              onPressed: () =>
                                                  subtitles(trigger),
                                              icon: const Icon(
                                                CupertinoIcons.captions_bubble,
                                              ),
                                            ),
                                          ),
                                        Builder(
                                          builder: (trigger) => IconButton(
                                            tooltip: context.tr('更多播放设置'),
                                            onPressed: () => more(trigger),
                                            icon: const Icon(
                                              CupertinoIcons.ellipsis,
                                            ),
                                          ),
                                        ),
                                        if (_dlnaCastingEnabled &&
                                            MediaQuery.orientationOf(context) ==
                                                Orientation.landscape)
                                          Builder(
                                            builder: (trigger) => IconButton(
                                              tooltip: context.tr('DLNA 投屏'),
                                              onPressed:
                                                  s.ready && s.error == null
                                                  ? () => cast(trigger)
                                                  : null,
                                              icon: const Icon(Icons.cast),
                                            ),
                                          ),
                                        if (!_tv)
                                          IconButton(
                                            tooltip: context.tr(
                                              _fullscreen.tooltipKey,
                                            ),
                                            onPressed: exiting
                                                ? null
                                                : fullscreen,
                                            icon: Icon(
                                              _fullscreen.showExitIcon
                                                  ? CupertinoIcons
                                                        .fullscreen_exit
                                                  : CupertinoIcons.fullscreen,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (casting case final tv?)
                    DlnaPlayback(
                      key: _castKey,
                      session: s,
                      renderer: tv,
                      onEnd: () {
                        setState(() {
                          casting = null;
                          controls = true;
                        });
                        syncPlaybackWindow();
                        if (!exiting) armHide();
                      },
                    ),
                ],
              ),
      ),
    );
  }
}

Future<void> showPlaybackMenuSheet(
  BuildContext context, {
  required String title,
  required Widget options,
  BuildContext? trigger,
  double bottomSpacing = 16,
}) async {
  final tv = TvMode.of(context);
  final owner =
      tv && trigger != null && ModalRoute.of(trigger) is ModalBottomSheetRoute
      ? trigger
      : context;
  await sheet<void>(
    owner,
    _PlaybackMenuSheetBody(
      title: title,
      options: options,
      bottomSpacing: bottomSpacing,
    ),
    trigger: trigger,
    dark: true,
    effect: GlassEffect.playback,
  );
}

class _PlaybackMenuSheetBody extends StatefulWidget {
  const _PlaybackMenuSheetBody({
    required this.title,
    required this.options,
    required this.bottomSpacing,
  });

  final String title;
  final Widget options;
  final double bottomSpacing;

  @override
  State<_PlaybackMenuSheetBody> createState() => _PlaybackMenuSheetBodyState();
}

class _PlaybackMenuSheetBodyState extends State<_PlaybackMenuSheetBody> {
  final _options = FocusNode(skipTraversal: true);
  final _header = FocusNode(skipTraversal: true);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !TvMode.of(context) ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      (_options.traversalDescendants.firstOrNull ??
              _header.traversalDescendants.firstOrNull)
          ?.requestFocus();
    });
  }

  @override
  void dispose() {
    _options.dispose();
    _header.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Focus(focusNode: _header, child: SheetHeader(widget.title)),
        Flexible(
          child: Focus(focusNode: _options, child: widget.options),
        ),
        SizedBox(height: widget.bottomSpacing),
      ],
    );
    if (!TvMode.of(context)) return body;

    // Keep the parent scroll position and focused row behind the submenu.
    // Only the active glass sheet and the original route's scrim are visible.
    final theme = Theme.of(context);
    return Offstage(
      offstage: ModalRoute.isCurrentOf(context) == false,
      child: Theme(
        data: theme.copyWith(
          bottomSheetTheme: theme.bottomSheetTheme.copyWith(
            modalBarrierColor: Colors.transparent,
          ),
        ),
        child: body,
      ),
    );
  }
}
