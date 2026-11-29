import 'dart:async';
import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../ui/components.dart';
import '../ui/playback_glass.dart';
import '../ui/detail.dart';
import 'danmaku.dart';
import 'session.dart';
import '../core/subscription/controller.dart';
import '../ui/subscription_scope.dart';
import 'queue.dart';
import 'brightness.dart';
import 'volume.dart';
import 'gesture_surface.dart';
import 'transport_controls.dart';
import 'playback_window.dart';

class PlayerPage extends StatefulWidget {
  final Server server;
  final MediaItem item;
  final String? sourceId;
  final bool restart;
  final List<MediaItem> queue;
  const PlayerPage({
    super.key,
    required this.server,
    required this.item,
    this.sourceId,
    this.restart = false,
    this.queue = const [],
  });
  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  ThemeData? _hostTheme;
  late ThemeData _playbackTheme;
  PlaybackSession? session;
  SubscriptionController? subscription;
  late MediaItem item = widget.item;
  PlaybackQueue? queue;
  final brightness = PlaybackBrightness();
  final volume = PlaybackVolume();
  late final PlaybackWindow playbackWindow;
  bool switching = false, gestureDragging = false;
  Timer? hide;
  bool controls = true,
      menuOpen = false,
      landscape = false,
      fill = false,
      exiting = false;
  double? drag, previousRate;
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
    volume.start();
    playbackWindow = PlaybackWindow(
      onTogglePlayback: () {
        final s = session;
        if (s != null && !s.closed && s.ready && !exiting && !switching) {
          s.player.playOrPause();
        }
      },
    )..addListener(windowChanged);
    playbackWindow.start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final host = Theme.of(context);
    if (!identical(host, _hostTheme)) {
      _hostTheme = host;
      _playbackTheme = playbackTheme(host);
    }

    final next = SubscriptionScope.maybeOf(context);
    if (next != subscription) {
      subscription?.removeListener(subscriptionChanged);
      subscription = next;
      subscription?.addListener(subscriptionChanged);
    }
    if (subscription?.hasAccess == false) {
      subscriptionChanged();
      return;
    }
    if (session != null) return;
    final app = AppScope.of(context);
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
          )
          ..addListener(update)
          ..open();
    if (app.flag('autoFullscreenOnPlay')) fullscreen();
    if (app.flag('danmakuEnabled')) loadDanmaku();
    armHide();
  }

  void subscriptionChanged() {
    if (subscription?.hasAccess != false || exiting) return;
    exiting = true;
    hide?.cancel();
    final stopping = session?.stop();
    if (stopping != null) unawaited(stopping.catchError((Object _) {}));
    syncPlaybackWindow();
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

  void syncPlaybackWindow() {
    final s = session;
    final active =
        s != null &&
        !s.closed &&
        s.ready &&
        s.error == null &&
        !switching &&
        !exiting;
    if (s != null && !s.closed && playbackWindow.shouldPause) {
      if (s.player.state.playing) s.player.pause();
      releaseRate();
    }
    playbackWindow.configure(
      active: active,
      playing: active && s.player.state.playing,
      width: s?.player.state.width,
      height: s?.player.state.height,
    );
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
    if (state != AppLifecycleState.resumed) releaseRate();
  }

  void armHide() {
    hide?.cancel();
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

  Future<void> exit() async {
    if (exiting) return;
    exiting = true;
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
    await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (mounted) Navigator.pop(context);
  }

  Future<void> fullscreen() async {
    landscape = !landscape;
    await SystemChrome.setPreferredOrientations(
      landscape
          ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
          : [DeviceOrientation.portraitUp],
    );
    await SystemChrome.setEnabledSystemUIMode(
      landscape ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
    if (mounted) setState(() {});
  }

  Future<void> releaseRate() async {
    final rate = previousRate;
    previousRate = null;
    if (rate != null && session?.closed == false) {
      await session!.player.setRate(rate);
    }
  }

  Future<void> menu(String title, List<Widget> children) async {
    setState(() {
      menuOpen = true;
      controls = true;
    });
    hide?.cancel();
    await sheet(
      context,
      Theme(
        data: ThemeData.dark(useMaterial3: true).copyWith(
          colorScheme: ColorScheme.fromSeed(
            seedColor: Colors.white,
            brightness: Brightness.dark,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetHeader(title),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: children,
                ),
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
      dark: true,
      effect: GlassEffect.playback,
    );
    if (mounted) {
      setState(() => menuOpen = false);
      armHide();
    }
  }

  void speeds() => menu(context.tr('播放速度'), [
    for (final rate in [.5, .75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0])
      ListTile(
        title: Text('$rate×'),
        trailing: session!.player.state.rate == rate
            ? const Icon(CupertinoIcons.checkmark)
            : null,
        onTap: () {
          session!.player.setRate(rate);
          Navigator.pop(context);
        },
      ),
  ]);
  void audio() => menu(
    context.tr('音轨'),
    session!.player.state.tracks.audio
        .map(
          (track) => ListTile(
            title: Text(
              track.id == 'auto'
                  ? context.tr('自动选择')
                  : track.id == 'no'
                  ? context.tr('关闭音频')
                  : track.title ??
                        track.language ??
                        context.tr('音轨 {0}', [track.id]),
            ),
            subtitle: track.language == null ? null : Text(track.language!),
            trailing: session!.player.state.track.audio.id == track.id
                ? const Icon(CupertinoIcons.checkmark)
                : null,
            onTap: () {
              session!.player.setAudioTrack(track);
              if (session!.app.flag('rememberAudioTrack')) {
                session!.app.preferences.setString(
                  'audio/${widget.server.id}/${session!.source?['Id']}',
                  track.id,
                );
              }
              Navigator.pop(context);
            },
          ),
        )
        .toList(),
  );
  void subtitles() {
    final s = session!;
    final streams = s.externalSubtitles;
    subtitleError = null;
    menu(context.tr('字幕'), [
      StatefulBuilder(
        builder: (sheetContext, updateSheet) => Column(
          children: [
            if (subtitleLoading) const LinearProgressIndicator(),
            if (subtitleError != null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    readableError(subtitleError!, context.strings),
                    style: const TextStyle(color: Colors.redAccent),
                  ),
                ),
              ),
            ...s.player.state.tracks.subtitle
                .where(
                  (track) => !s.serverSubtitleIndices.containsKey(track.id),
                )
                .map(
                  (track) => ListTile(
                    title: Text(
                      track.id == 'auto'
                          ? context.tr('自动选择')
                          : track.id == 'no'
                          ? context.tr('关闭字幕')
                          : track.title ??
                                track.language ??
                                context.tr('字幕 {0}', [track.id]),
                    ),
                    subtitle: track.language == null
                        ? null
                        : Text(track.language!),
                    trailing: s.player.state.track.subtitle.id == track.id
                        ? const Icon(CupertinoIcons.checkmark)
                        : null,
                    onTap: subtitleLoading
                        ? null
                        : () => chooseSubtitle(
                            sheetContext,
                            updateSheet,
                            s,
                            () => s.selectSubtitle(track),
                          ),
                  ),
                ),
            for (final stream in streams)
              ListTile(
                title: Text(
                  stream.title.isEmpty ? context.tr('外挂字幕') : stream.title,
                ),
                subtitle: Text(context.tr('服务器外挂字幕')),
                trailing:
                    s.selectedServerSubtitle != null &&
                        s.selectedServerSubtitle == stream.index
                    ? const Icon(CupertinoIcons.checkmark)
                    : null,
                onTap: subtitleLoading
                    ? null
                    : () => chooseSubtitle(
                        sheetContext,
                        updateSheet,
                        s,
                        () => s.selectServerSubtitle(stream),
                      ),
              ),
            ListTile(
              title: Text(context.tr('导入字幕文件')),
              leading: const Icon(CupertinoIcons.folder),
              onTap: subtitleLoading
                  ? null
                  : () async {
                      final file = await FilePicker.platform.pickFiles(
                        type: FileType.custom,
                        allowedExtensions: ['srt', 'ass', 'ssa', 'vtt'],
                        withData: true,
                      );
                      if (file == null || !mounted || s.closed) return;
                      final data = file.files.single.bytes;
                      if (data == null) return;
                      await s.selectSubtitle(
                        SubtitleTrack.data(
                          utf8.decode(data),
                          title: file.files.single.name,
                        ),
                      );
                      if (mounted) Navigator.pop(context);
                    },
            ),
          ],
        ),
      ),
    ]);
  }

  bool subtitleLoading = false;
  Object? subtitleError;
  Future<void> chooseSubtitle(
    BuildContext sheetContext,
    StateSetter updateSheet,
    PlaybackSession s,
    Future<void> Function() select,
  ) async {
    if (subtitleLoading || s.closed || exiting || switching) return;
    updateSheet(() {
      subtitleLoading = true;
      subtitleError = null;
    });
    // Keep the exact sheet route: a late response must never pop the player or
    // a newer menu if the user already dismissed the subtitle list.
    final navigator = Navigator.of(sheetContext);
    final route = ModalRoute.of(sheetContext);
    try {
      await select();
      if (mounted &&
          identical(session, s) &&
          !s.closed &&
          route?.isCurrent == true) {
        navigator.pop();
      }
    } catch (error) {
      if (mounted && identical(session, s) && !s.closed && !exiting) {
        if (sheetContext.mounted && route?.isCurrent == true) {
          updateSheet(() => subtitleError = error);
        } else {
          toast(context, readableError(error, context.strings));
        }
      }
    } finally {
      subtitleLoading = false;
      if (sheetContext.mounted) updateSheet(() {});
    }
  }

  void chapters() => menu(context.tr('章节'), [
    for (final chapter in item.chapters)
      ListTile(
        leading: SizedBox(
          width: 88,
          height: 50,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Artwork(
              url: chapter['ImageTag'] != null
                  ? session!.app
                        .api(widget.server)
                        .image(
                          item.id,
                          'Chapter',
                          index: item.chapters.indexOf(chapter),
                          tag: chapter['ImageTag'],
                          width: 180,
                        )
                  : session!.app.api(widget.server).artwork(item, 'Thumb'),
            ),
          ),
        ),
        title: Text(
          string(
            chapter['Name'],
            context.tr('章节 {0}', [item.chapters.indexOf(chapter) + 1]),
          ),
        ),
        subtitle: Text(
          clockTime(
            Duration(
              microseconds: number(chapter['StartPositionTicks']).toInt() ~/ 10,
            ),
          ),
        ),
        onTap: () {
          session!.seek(
            Duration(
              microseconds: number(chapter['StartPositionTicks']).toInt() ~/ 10,
            ),
          );
          Navigator.pop(context);
        },
      ),
  ]);
  void versions() => menu(context.tr('媒体版本与码率'), [
    for (final source in item.sources)
      ListTile(
        title: Text(string(source['Name'], context.tr('原始版本'))),
        trailing: source['Id'] == session!.source?['Id']
            ? const Icon(CupertinoIcons.checkmark)
            : null,
        onTap: () {
          final position = session!.player.state.position;
          session!.open(sourceId: string(source['Id']), position: position);
          Navigator.pop(context);
        },
      ),
    const Divider(),
    for (final rate in [
      null,
      80000000,
      40000000,
      20000000,
      10000000,
      5000000,
      2000000,
    ])
      ListTile(
        title: Text(
          rate == null
              ? context.tr('原画 · 直接播放')
              : context.tr('{0} Mbps · 服务器转码', [rate ~/ 1000000]),
        ),
        trailing: session!.bitrate == rate
            ? const Icon(CupertinoIcons.checkmark)
            : null,
        onTap: () {
          session!.open(
            maxBitrate: rate,
            sourceId: string(session!.source?['Id']),
            position: session!.player.state.position,
          );
          Navigator.pop(context);
        },
      ),
  ]);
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
        result = parseDanmaku(xml);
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
            media.seriesName.isEmpty ? media.name : media.seriesName,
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

  Future<void> danmakuMenu() async {
    setState(() {
      menuOpen = true;
      controls = true;
    });
    hide?.cancel();
    await sheet(
      context,
      Theme(
        data: ThemeData.dark(useMaterial3: true),
        child: StatefulBuilder(
          builder: (context, local) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SheetHeader(context.tr('弹幕来源')),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (danmakuLoading) const LinearProgressIndicator(),
                      if (danmakuError != null)
                        Padding(
                          padding: const EdgeInsets.all(20),
                          child: Text(
                            danmakuError is AppMessage
                                ? (danmakuError as AppMessage).resolve(
                                    context.strings,
                                  )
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
                          local(() {});
                        },
                      ),
                      ListTile(
                        title: Text(context.tr('搜索自定义 API 来源')),
                        leading: const Icon(CupertinoIcons.search),
                        onTap: () async {
                          await loadDanmaku(search: true);
                          local(() {});
                        },
                      ),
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
                            comments = parseDanmaku(utf8.decode(bytes));
                            selectedChoice = null;
                            danmakuError = null;
                            session!.app.setSetting('danmakuEnabled', true);
                            setState(() {});
                            local(() {});
                          } catch (e) {
                            danmakuError = e;
                            local(() {});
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
                            local(() {});
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
      dark: true,
      effect: GlassEffect.playback,
    );
    if (mounted) {
      setState(() => menuOpen = false);
      armHide();
    }
  }

  Future<void> adjacent(int direction) async {
    final target = queue?.adjacent(direction);
    final old = session;
    if (target == null || old == null || switching || exiting) return;
    final rate = previousRate ?? old.player.state.rate;
    setState(() {
      switching = true;
      controls = true;
    });
    hide?.cancel();
    danmakuGeneration++;
    danmakuScope.cancel();
    danmakuService.close();
    old.removeListener(update);
    syncPlaybackWindow();
    try {
      await old.stop();
      if (!mounted || exiting) return;
      final app = old.app;
      final targetItem = app.current(widget.server, target);
      final replacement = PlaybackSession(
        app: app,
        server: widget.server,
        item: targetItem,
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
      setState(() {
        item = targetItem;
        drag = null;
        previousRate = null;
        gestureDragging = false;
        comments = [];
        choices = [];
        selectedChoice = null;
        danmakuError = null;
        danmakuLoading = false;
        danmakuService = DanmakuService();
        session = replacement..addListener(update);
        switching = false;
      });
      old.dispose();
      queue!.select(item);
      session!.open();
      if (app.flag('danmakuEnabled')) loadDanmaku();
      armHide();
    } catch (e) {
      if (mounted && !exiting) {
        setState(() => switching = false);
        toast(context, context.tr('视频切换失败，请关闭播放后重试'));
      }
    }
  }

  void more() => menu(context.tr('播放设置'), [
    ListTile(
      leading: const Icon(CupertinoIcons.speedometer),
      title: Text(context.tr('播放速度 · {0}×', [session!.player.state.rate])),
      onTap: () {
        Navigator.pop(context);
        speeds();
      },
    ),
    ListTile(
      leading: const Icon(CupertinoIcons.speaker_2),
      title: Text(context.tr('音轨')),
      onTap: () {
        Navigator.pop(context);
        audio();
      },
    ),
    ListTile(
      leading: const Icon(CupertinoIcons.captions_bubble),
      title: Text(context.tr('字幕')),
      onTap: () {
        Navigator.pop(context);
        subtitles();
      },
    ),
    ListTile(
      leading: const Icon(CupertinoIcons.rectangle_stack),
      title: Text(context.tr('媒体版本与码率')),
      onTap: () {
        Navigator.pop(context);
        versions();
      },
    ),
    if (item.chapters.isNotEmpty)
      ListTile(
        leading: const Icon(CupertinoIcons.list_bullet),
        title: Text(context.tr('章节')),
        onTap: () {
          Navigator.pop(context);
          chapters();
        },
      ),
    ListTile(
      leading: const Icon(CupertinoIcons.text_bubble),
      title: Text(context.tr('弹幕来源 / 导入')),
      onTap: () {
        Navigator.pop(context);
        danmakuMenu();
      },
    ),
    ListTile(
      leading: const Icon(CupertinoIcons.arrow_up_left_arrow_down_right),
      title: Text(fill ? context.tr('画面 · 裁切填充') : context.tr('画面 · 适应窗口')),
      onTap: () {
        setState(() => fill = !fill);
        Navigator.pop(context);
      },
    ),
    if (session!.app.flag('showScreenshotButton'))
      ListTile(
        leading: const Icon(CupertinoIcons.camera),
        title: Text(context.tr('视频截图')),
        onTap: () {
          Navigator.pop(context);
          screenshot();
        },
      ),
    ListTile(
      leading: const Icon(CupertinoIcons.info_circle),
      title: Text(context.tr('媒体信息')),
      onTap: () {
        Navigator.pop(context);
        menu(context.tr('媒体信息'), [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: SourceInformation(source: session!.source ?? {}),
          ),
        ]);
      },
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
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          const Icon(CupertinoIcons.speaker_1),
          Expanded(
            child: ListenableBuilder(
              listenable: volume,
              builder: (context, _) => Slider(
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
        ],
      ),
    ),
  ]);
  @override
  void dispose() {
    subscription?.removeListener(subscriptionChanged);
    hide?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    playbackWindow.removeListener(windowChanged);
    playbackWindow.dispose();
    danmakuGeneration++;
    danmakuScope.cancel();
    danmakuService.close();
    queue?.removeListener(update);
    queue?.dispose();
    volume.dispose();
    brightness.close().catchError((Object _) {});
    session?.removeListener(update);
    session?.dispose();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: _playbackTheme,
    child: Builder(builder: _buildPlayer),
  );

  Widget _buildPlayer(BuildContext context) {
    final s = session;
    final state = s?.player.state;
    final compact = playbackWindow.compact;
    return PopScope(
      onPopInvokedWithResult: (popped, _) {
        if (popped) session?.stop();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: s == null
            ? const Center(child: CircularProgressIndicator())
            : Stack(
                fit: StackFit.expand,
                children: [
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
                    fit: !compact && fill ? BoxFit.cover : BoxFit.contain,
                  ),
                  if (!compact &&
                      s.app.flag('danmakuEnabled') &&
                      comments.isNotEmpty)
                    DanmakuLayer(
                      comments: comments,
                      time:
                          (state?.position.inMilliseconds ?? 0) / 1000 +
                          s.app.value('danmakuOffset'),
                      duration: s.app.value('danmakuDuration') / .7,
                      fontSize: s.app.value('danmakuFontSize'),
                      area: s.app.value('danmakuArea'),
                      opacity: s.app.value('danmakuOpacity'),
                    ),
                  if (!compact)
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
                        onLongPressStart: (details) {
                          previousRate = state!.rate;
                          s.player.setRate(
                            details.localPosition.dx <
                                    MediaQuery.sizeOf(context).width / 2
                                ? s.app.value('longPressLeftRate')
                                : s.app.value('longPressRightRate'),
                          );
                        },
                        onLongPressEnd: (_) => releaseRate(),
                        onLongPressCancel: releaseRate,
                      ),
                    ),
                  if (!compact &&
                      (switching || s.loading || (state?.buffering ?? false)))
                    const Center(
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2,
                      ),
                    ),
                  if (!compact && s.error != null)
                    SafeArea(
                      child: FeedbackPane(
                        effect: GlassEffect.playback,
                        title: context.tr('播放失败'),
                        message: readableError(s.error!, context.strings),
                        retry: () => s.open(),
                      ),
                    ),
                  if (!compact && (controls || s.error != null || s.loading))
                    SafeArea(
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              Glass(
                                effect: GlassEffect.playback,
                                dark: true,
                                padding: EdgeInsets.zero,
                                radius: 24,
                                child: IconButton(
                                  tooltip: context.tr('关闭播放'),
                                  onPressed: exit,
                                  color: Colors.white,
                                  icon: const Icon(CupertinoIcons.xmark),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  item.localizedDisplayTitle(context.strings),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 14,
                                    shadows: [
                                      Shadow(
                                        color: Colors.black,
                                        blurRadius: 5,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (!compact && controls && !switching)
                    SafeArea(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Glass(
                            effect: GlassEffect.playback,
                            dark: true,
                            prominent: true,
                            radius: 26,
                            padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                            child: LayoutBuilder(
                              builder: (context, c) {
                                final duration = state!.duration.inMilliseconds
                                    .toDouble();
                                final progress =
                                    drag ??
                                    state.position.inMilliseconds.toDouble();
                                return Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Row(
                                      children: [
                                        Text(
                                          clockTime(
                                            Duration(
                                              milliseconds: progress.round(),
                                            ),
                                          ),
                                          style: const TextStyle(
                                            color: Colors.white70,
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
                                            child: Slider(
                                              value: duration <= 0
                                                  ? 0
                                                  : progress.clamp(0, duration),
                                              max: duration <= 0 ? 1 : duration,
                                              secondaryTrackValue: duration <= 0
                                                  ? 0
                                                  : state.buffer.inMilliseconds
                                                        .toDouble()
                                                        .clamp(0, duration),
                                              activeColor: Colors.white,
                                              secondaryActiveColor: Colors.white
                                                  .withValues(alpha: .38),
                                              inactiveColor: Colors.white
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
                                                    milliseconds: value.round(),
                                                  ),
                                                );
                                                setState(() => drag = null);
                                                armHide();
                                              },
                                            ),
                                          ),
                                        ),
                                        Text(
                                          clockTime(state.duration),
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ],
                                    ),
                                    PlaybackTransportControls(
                                      playing: state.playing,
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
                                              (s.app.flag('showSkipButtons') ||
                                                  c.maxWidth > 600)
                                          ? () {
                                              s.seek(
                                                state.position -
                                                    Duration(
                                                      seconds: s.app
                                                          .value(
                                                            'rewindSeconds',
                                                          )
                                                          .round(),
                                                    ),
                                              );
                                              activity();
                                            }
                                          : null,
                                      onForward:
                                          !switching &&
                                              (s.app.flag('showSkipButtons') ||
                                                  c.maxWidth > 600)
                                          ? () {
                                              s.seek(
                                                state.position +
                                                    Duration(
                                                      seconds: s.app
                                                          .value(
                                                            'forwardSeconds',
                                                          )
                                                          .round(),
                                                    ),
                                              );
                                              activity();
                                            }
                                          : null,
                                      actions: [
                                        if (playbackWindow.supported)
                                          IconButton(
                                            tooltip: context.tr('小窗播放'),
                                            onPressed:
                                                !s.ready ||
                                                    s.error != null ||
                                                    exiting
                                                ? null
                                                : enterPictureInPicture,
                                            color: Colors.white,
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
                                          color: Colors.white,
                                          icon: Icon(
                                            s.app.flag('danmakuEnabled')
                                                ? CupertinoIcons.text_bubble
                                                : CupertinoIcons.bubble_left,
                                          ),
                                        ),
                                        if (c.maxWidth > 500)
                                          IconButton(
                                            tooltip: context.tr('字幕'),
                                            onPressed: subtitles,
                                            color: Colors.white,
                                            icon: const Icon(
                                              CupertinoIcons.captions_bubble,
                                            ),
                                          ),
                                        IconButton(
                                          tooltip: context.tr('更多播放设置'),
                                          onPressed: more,
                                          color: Colors.white,
                                          icon: const Icon(
                                            CupertinoIcons.ellipsis,
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: context.tr('横竖屏切换'),
                                          onPressed: fullscreen,
                                          color: Colors.white,
                                          icon: const Icon(
                                            CupertinoIcons.fullscreen,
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
                ],
              ),
      ),
    );
  }
}
