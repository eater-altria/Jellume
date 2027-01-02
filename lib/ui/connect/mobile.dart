import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/gestures.dart' show DragStartBehavior, GestureBinding;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/connect/artwork.dart';
import '../../core/connect/platform.dart';
import '../../core/models.dart' show objects, Server, MediaItem;
import '../../core/pagination.dart';
import '../home.dart' show MediaSection;
import '../page_visibility.dart' show PageVisibility;
import '../../core/playback_quality.dart' show playbackRates;
import '../../l10n/strings.dart';
import '../components.dart'
    show
        Ambient,
        AppScope,
        Artwork,
        Glass,
        GlassEffect,
        FadingHeaderSliver,
        PageTitle,
        SettingsRoutePage,
        toast;
import 'scope.dart';
import 'queue_picker.dart' show pickConnectQueueMedia;
import 'entry.dart' show browseConnectLibrary;
import 'tabs.dart';
import '../theme.dart' show secondaryText;
import 'media.dart' show handoffFromTv, chooseMediaTarget;

part 'mobile_queue.dart';
part 'mobile_queue_data.dart';
part 'mobile_pad.dart';
part 'mobile_input.dart';
part 'mobile_playback.dart';
part 'mobile_idle.dart';
part 'mobile_devices.dart';

class ConnectSettingsPage extends StatelessWidget {
  const ConnectSettingsPage({super.key});
  @override
  Widget build(BuildContext context) => const ConnectPage(settings: true);
}

class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key, this.settings = false});
  final bool settings;
  @override
  State<ConnectPage> createState() => _Remote();
}

const _tabs = ['遥控器', '正在播放', '播放队列'];
const _options = '遥控设置', _devices = '连接电视', _info = '播放技术信息', _more = '更多操作';
const _padKey = 'connect.directional',
    _senseKey = 'connect.sensitivity',
    _skipKey = 'connect.skipSeconds';

class _Remote extends State<ConnectPage> with WidgetsBindingObserver {
  RequestScope? resumeRequest;
  final images = _QueueImages();
  bool queueEditing = false;
  _QueueWindow? window;
  String? lastArt;
  Uint8List? art;
  bool haptics = true;
  static final _recent = Expando<(String?, int)>();
  int scanGeneration = 0;
  bool scanning = false, visible = true;
  void invalidateScan() {
    scanGeneration++;
    if (scanning) {
      busy = false;
      scanning = false;
    }
  }

  ConnectController? controller;
  ConnectController get c => controller!;
  bool get online => c.connected;
  bool allowed(ConnectPermission p) => online && c.permissions.contains(p);
  Json section(String key) {
    if (!online) return const {};
    final data = c.state[key];
    return data is Json ? data : object(data);
  }

  Json get p => section('playback');
  Json get nav => section('navigation');
  Json get queue => section('queue');
  Json get input {
    final v = section('input');
    return allowed(ConnectPermission.textInput) &&
            v['isSensitive'] == false &&
            v['inputSessionId'] is String
        ? v
        : {};
  }

  bool can(String action) =>
      online &&
      connectAllows(c.permissions, 'playback.$action') &&
      (p['actions'] as List? ?? []).contains('playback.$action');
  bool keyEnabled(String key) =>
      allowed(ConnectPermission.navigation) &&
      (nav['actions'] as List? ?? []).contains(key);
  int tab = 0, skip = 10;
  String? panel;
  Object? lastPlayback, lastInput, device;
  bool directional = false, busy = false, editing = false, wasOnline = false;
  double sensitivity = 1;
  SharedPreferences? prefs;
  String tr(String key) => context.tr(key);
  void update(VoidCallback f) => setState(f);
  bool foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) cancelPad();
    if (state == AppLifecycleState.inactive) return;
    final next = state == AppLifecycleState.resumed;
    if (next == foreground) return;
    foreground = next;
    if (controller == null || widget.settings || !visible) return;
    if (!foreground) {
      cancelSignal.value++;
      if (panel == _info && online) unsubscribe(c);
    } else if (!scanning) {
      resumePage();
    }
  }

  void resumePage() {
    if (!visible || !foreground || widget.settings) return;
    if (online && panel == _info) subscribe();
    if ((!online || panel == _devices) &&
        !pairPending &&
        (prefs?.getBool('connect.autoDiscover') ?? true)) {
      discover();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bus = ConnectScope.maybeOf(context);
    final next = bus?.client;
    final current = ModalRoute.isCurrentOf(context) ?? true;
    if (!current && visible) {
      cancelPad();
      if (scanning) invalidateScan();
      if (controller != null && panel == _info && online) unsubscribe(c);
    }
    final returned = current && !visible;
    visible = current;
    if (bus != null) {
      prefs = bus.app.preferences;
      directional = prefs!.getBool(_padKey) ?? false;
      sensitivity = (prefs!.getDouble(_senseKey) ?? 1).clamp(.5, 2);
      skip = prefs!.getInt(_skipKey) ?? 10;
      haptics = prefs!.getBool('connect.haptics') ?? true;
    }
    if (controller == next) {
      if (returned && next != null) {
        sync();
        resumePage();
      }
      return;
    }
    wasOnline = false;
    detach();
    controller = next;
    if (next == null) return;
    next.addListener(changed);
    sync();
    if ((c.status == ConnectStatus.disconnected ||
            c.status == ConnectStatus.error && c.errorCode == 'network') &&
        !widget.settings &&
        (prefs?.getBool('connect.autoDiscover') ?? true)) {
      discover();
    }
  }

  void discover() {
    final target = c;
    scheduleMicrotask(() {
      if (mounted &&
          visible &&
          foreground &&
          !scanning &&
          controller == target &&
          (!online || panel == _devices) &&
          !pairPending) {
        run(target.discover);
      }
    });
  }

  void detach() {
    cancelPad();
    invalidateScan();
    busy = false;
    final old = controller;
    if (old == null) return;
    old.removeListener(changed);
    if (panel == _info && old.connected) unsubscribe(old);
    if (!widget.settings) {
      unawaited(old.stopDiscovery().catchError((Object _) {}));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    detach();
    resumeRequest?.cancel();
    images.dispose();
    cancelSignal.dispose();
    super.dispose();
  }

  void changed() {
    if (mounted) setState(sync);
  }

  void sync() {
    final fresh = online && (!wasOnline || device != c.device?.id);
    if (scanning && device != c.device?.id) invalidateScan();
    if (!online || fresh) {
      resumeRequest?.cancel();
      cancelPad();
      lastArt = null;
      art = null;
      if (!scanning || panel != _devices) panel = null;
      editing = false;
      lastInput = null;
      lastPlayback = null;
      tab = 0;
      if (c.status == ConnectStatus.disconnected &&
          wasOnline &&
          !widget.settings &&
          (prefs?.getBool('connect.autoDiscover') ?? true)) {
        discover();
      }
      if (fresh && !widget.settings) {
        unawaited(c.stopDiscovery().catchError((Object _) {}));
      }
    }
    wasOnline = online;
    device = c.device?.id;
    final revision = queue['revision'];
    if (widget.settings ||
        revision is! int ||
        !allowed(ConnectPermission.playbackInfo)) {
      window = null;
    } else if (window?.client != controller ||
        window?.device != device ||
        window?.revision != revision ||
        window?.canLoadArt != allowed(ConnectPermission.mediaLaunch)) {
      window = _QueueWindow(c, device, revision, queue);
    }
    if (!queueCanClear || fresh) queueEditing = false;
    images.attach(window, visible && tab == 2 && !sub && !editing);
    final session = input['inputSessionId'];
    if (session == null || input['owner'] == 'other') editing = false;
    final id = p['playbackId'];
    if (id != lastPlayback) {
      if (panel != null &&
          panel != _devices &&
          panel != _options &&
          lastPlayback != null) {
        show(null);
      }
      if (id != null &&
          !editing &&
          panel == null &&
          tab != 2 &&
          padPointers.isEmpty) {
        tab = 1;
      }
      lastPlayback = id;
    }
    if (fresh && _recent[c]?.$1 == device) tab = _recent[c]!.$2;
    if (online && !widget.settings) _recent[c] = (c.device?.id, tab);
    if (widget.settings) return;
    if (session == null || input['owner'] == 'other') lastInput = null;
    if (visible &&
        !scanning &&
        session != null &&
        session != lastInput &&
        input['owner'] != 'other' &&
        panel == null) {
      editing = true;
      lastInput = session;
    }
    if (tab != 0 ||
        editing ||
        displayedNavigation != (device, nav['revision'])) {
      cancelPad();
    }
  }

  void unsubscribe(ConnectController client) {
    unawaited(
      client
          .send('info.subscribe', {'enabled': false})
          .then<void>((_) {}, onError: (Object _) {}),
    );
  }

  void show(String? value) {
    if (value != null) cancelPad();
    if (scanning && value != panel) invalidateScan();
    if (panel == _info && value != panel && online) unsubscribe(c);
    if (panel == _devices && value != panel && online) {
      unawaited(c.stopDiscovery().catchError((Object _) {}));
    }
    panel = value;
    if (value == _devices && (prefs?.getBool('connect.autoDiscover') ?? true)) {
      discover();
    }
    if (value == _info) subscribe();
  }

  void subscribe() {
    scheduleMicrotask(() {
      if (mounted && visible && foreground && panel == _info && online) {
        command('info.subscribe', {'enabled': true});
      }
    });
  }

  void open(String? value) => setState(() {
    show(value);
    if (value == null) sync();
  });
  void select(int index) => setState(() {
    show(null);
    tab = index;
    sync();
    _recent[c] = (c.device?.id, index);
  });
  void error(String code) {
    if (!mounted || !visible || code == 'cancelled') return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(tr(connectErrorMessage(code)))));
  }

  Future<bool> run(Future<void> Function() task) async {
    try {
      await task();
      return true;
    } catch (e) {
      error(e is ConnectFailure ? e.code : 'failed');
      return false;
    }
  }

  Future<bool> command(String action, [Json data = const {}]) => run(() async {
    await c.send(action, data);
  });
  (Object?, Object?)? displayedPlayer, displayedNavigation;
  Future<bool> play(String action, [Json data = const {}]) {
    final id = p['playbackId'];
    // A packet can arrive between the last paint and pointer-up. Do not
    // retarget an old button, track or seek to a new playback instance.
    if (!mounted ||
        !visible ||
        !foreground ||
        editing ||
        id == null ||
        displayedPlayer != (c.device?.id, id)) {
      return Future.value(false);
    }
    return command('playback.$action', {'playbackId': id, ...data});
  }

  void keyPress(String key) {
    if (!mounted ||
        !visible ||
        !foreground ||
        editing ||
        padPointers.length > 1 ||
        displayedNavigation != (c.device?.id, nav['revision']) ||
        !keyEnabled(key)) {
      return;
    }
    if (haptics) HapticFeedback.selectionClick();
    command('navigation.key', {'key': key, 'revision': nav['revision']});
  }

  final padPointers = <int, String>{};
  void cancelPad() {
    // Cancel only this pad's Flutter gesture arenas. This also disarms an
    // InkWell long press that has not yet reached the hold threshold.
    for (final pointer in padPointers.keys) {
      GestureBinding.instance.cancelPointer(pointer);
    }
    padPointers.clear();
  }

  bool get dark => Theme.of(context).brightness == Brightness.dark;
  Color get ink => Theme.of(context).colorScheme.onSurface;
  Color get muted => secondaryText(context);
  Color get surface => Color.alphaBlend(
    ink.withValues(alpha: dark ? .1 : .06),
    dark ? Theme.of(context).colorScheme.surface : Colors.white,
  );
  Widget button(
    String label,
    IconData icon,
    VoidCallback? tap, {
    double size = 25,
  }) => IconButton(
    tooltip: tr(label),
    icon: Icon(icon, size: size),
    onPressed: tap,
    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
  );
  Widget glass(Widget child) => Glass(
    radius: 26,
    effect: GlassEffect.soft,
    accentSurface: true,
    padding: EdgeInsets.zero,
    child: Material(type: MaterialType.transparency, child: child),
  );
  Widget row(
    String title,
    VoidCallback? tap, {
    IconData? icon,
    String? subtitle,
    Widget? trailing,
    bool? selected,
  }) => ListTile(
    enabled: tap != null,
    selected: selected ?? false,
    title: Text(tr(title)),
    leading: icon == null ? null : Icon(icon),
    subtitle: subtitle == null || subtitle.isEmpty ? null : Text(subtitle),
    trailing:
        trailing ??
        switch (selected) {
          true => const Icon(Icons.check),
          false => null,
          null => const Icon(Icons.chevron_right),
        },
    onTap: tap,
  );
  Widget tabs([JellumeStrip? strip]) => JellumeTabs(
    strip: strip,
    keyboardInset: strip == null ? 0 : MediaQuery.viewInsetsOf(context).bottom,
    tabs: [
      for (int i = 0; i < 3; i++)
        (
          icon: [
            Icons.settings_remote_outlined,
            Icons.play_circle_outline,
            Icons.format_list_bulleted_rounded,
          ][i],
          label: tr(_tabs[i]),
        ),
    ],
    selected: tab,
    onSelect: select,
    liveLens:
        Glass.shadersReady &&
        !MediaQuery.highContrastOf(context) &&
        !MediaQuery.disableAnimationsOf(context),
  );
  Widget heading(String title) {
    final subtitle = online && !sub
        ? c.device?.name ?? tr('已连接')
        : title == _devices
        ? tr('选择附近的 Jellume 设备')
        : null;
    final indicator = online && !sub
        ? Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: muted)
        : null;
    final header = MediaQuery.sizeOf(context).height < 460 && online && !sub
        ? Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 10, 12),
            child: Wrap(
              spacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  tr(title),
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: muted),
                      ),
                    ),
                    ?indicator,
                  ],
                ),
              ],
            ),
          )
        : PageTitle(
            tr(title),
            subtitle: subtitle,
            subtitleTrailing: indicator,
            bottomSpacing: online && !sub && tab == 1 && p.isEmpty
                ? 4
                : online && !sub && tab == 2
                ? 10
                : 20,
          );
    return online && !sub
        ? Semantics(
            button: true,
            hint: tr(_devices),
            value: tr('已连接'),
            child: InkWell(onTap: () => open(_devices), child: header),
          )
        : header;
  }

  bool get sub => panel != null;
  final cancelSignal = ValueNotifier<int>(0);
  void back() {
    if (scanning) invalidateScan();
    if (editing) {
      cancelInput();
    } else if (panel != null) {
      open(null);
    } else {
      Navigator.maybePop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    images.attach(window, visible && tab == 2 && !sub && !editing);
    if (controller == null) {
      return const Scaffold(appBar: null, body: SafeArea(child: BackButton()));
    }
    displayedPlayer = (c.device?.id, p['playbackId']);
    displayedNavigation = (c.device?.id, nav['revision']);
    if (widget.settings) {
      return SettingsRoutePage(
        title: 'Jellume Connect',
        padding: const EdgeInsets.all(16),
        sliver: SliverToBoxAdapter(child: options()),
      );
    }
    final title = !online ? _devices : panel ?? _tabs[tab];
    final actions = <Widget>[
      if (online && !sub && tab == 0 && allowed(ConnectPermission.textInput))
        button('键盘', Icons.keyboard_outlined, keyboard),
      if (online &&
          !sub &&
          tab == 0 &&
          !MediaQuery.accessibleNavigationOf(context))
        button(
          directional ? '触控板模式' : '方向键模式',
          directional ? Icons.touch_app_outlined : Icons.control_camera,
          () => changeMode(!directional),
        ),
      if (online && !sub && tab == 1)
        button(_devices, Icons.tv, () => open(_devices)),
      if (online && !sub && tab == 2 && modeAvailable)
        button(_mode, switch (queue['mode']) {
          'shuffle' => Icons.shuffle_rounded,
          'repeatOne' => Icons.repeat_one_rounded,
          _ => Icons.repeat_rounded,
        }, () => open(_mode)),
      if (online && !sub && tab != 0)
        button(_more, Icons.more_horiz, () => open(_more)),
      if ((!online || panel == _devices) && !widget.settings && !pairPending)
        button('扫码连接', Icons.qr_code_scanner, busy ? null : scan),
      if (!online || sub)
        button(
          sub ? '返回' : '收起',
          sub ? Icons.arrow_back : Icons.keyboard_arrow_down,
          back,
        ),
    ];
    return PopScope(
      canPop: !sub && !editing,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) back();
      },
      child: Scaffold(
        body: Ambient(
          contentBackground: true,
          child: withJellumeStrip(
            context,
            (strip) => Stack(
              fit: StackFit.expand,
              children: [
                SafeArea(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1100),
                      child: ExcludeFocus(
                        excluding: editing,
                        child: LayoutBuilder(
                          builder: (context, bounds) => _content(
                            context,
                            bounds,
                            title,
                            actions,
                            vertical: strip != null,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (online && !sub && strip != null)
                  Positioned.fill(
                    top: strip.top,
                    child: ExcludeFocus(
                      excluding: editing,
                      child: ClipRect(child: tabs(strip)),
                    ),
                  ),
                if (editing) ...[
                  ModalBarrier(
                    color: Colors.black38,
                    dismissible: true,
                    onDismiss: cancelInput,
                    semanticsLabel: tr('取消'),
                  ),
                  SafeArea(
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: Material(
                        borderRadius: BorderRadius.circular(28),
                        color: Theme.of(context).colorScheme.surface,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 600),
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(20),
                            child: editor(),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _content(
    BuildContext context,
    BoxConstraints b,
    String title,
    List<Widget> actions, {
    required bool vertical,
  }) {
    // A portrait tablet has space for a large pad above the shortcuts.
    // Splitting it like a landscape tablet strands both controls at the top.
    final portraitTablet =
        b.maxWidth >= 590 && b.maxHeight >= math.max(800, b.maxWidth * 1.1);
    final wide =
        !portraitTablet &&
        (b.maxWidth >= 590 || (b.maxWidth >= 464 && b.maxHeight < 440));
    final inset = portraitTablet ? math.max(0.0, (b.maxWidth - 700) / 2) : 0.0;
    final stacked =
        b.maxWidth < 310 || MediaQuery.textScalerOf(context).scale(28) > 34;
    final top = stacked && b.maxWidth < 590 && !wide ? 54.0 : 0.0;
    final onQueue = online && !sub && tab == 2;
    final headerActions = PositionedDirectional(
      top: 10,
      end: 16,
      child: glass(Row(mainAxisSize: MainAxisSize.min, children: actions)),
    );
    final caption = Padding(
      padding: EdgeInsets.only(
        top: top,
        right: top > 0 ? 0 : actions.length * 48 + 10,
      ),
      child: heading(title),
    );
    final main = CustomScrollView(
      key: PageStorageKey((title, device)),
      slivers: [
        FadingHeaderSliver(
          fadeDistance: 76,
          child: onQueue
              ? Stack(
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 66),
                      child: caption,
                    ),
                    headerActions,
                  ],
                )
              : caption,
        ),
        if (onQueue)
          queueLayout(wide && p.isNotEmpty)
        else
          SliverLayoutBuilder(
            builder: (ctx, metrics) {
              final height = math.max(
                0.0,
                metrics.viewportMainAxisExtent - metrics.precedingScrollExtent,
              );
              return SliverToBoxAdapter(
                child: Container(
                  alignment: const Alignment(0, -.25),
                  constraints: BoxConstraints(
                    minHeight: (portraitTablet || wide) && online && !sub
                        ? math.max(0.0, height - 6)
                        : 0,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: wide
                          ? 1040
                          : portraitTablet
                          ? 700
                          : 500,
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: online && !sub && tab == 1 && p.isEmpty
                            ? 0
                            : 20,
                      ),
                      child: !online || panel == _devices
                          ? devices()
                          : panel != null
                          ? tools()
                          : tab == 0
                          ? remote(wide, height)
                          : playing(wide, height),
                    ),
                  ),
                ),
              );
            },
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 6)),
      ],
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: inset, vertical: 6),
      child: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(child: main),
                if (online && !sub)
                  Positioned(
                    top: 0,
                    left: (b.maxWidth - 52) / 2 - inset,
                    child: GestureDetector(
                      onVerticalDragEnd: (details) {
                        if ((details.primaryVelocity ?? 0) > 250) {
                          back();
                        }
                      },
                      child: IconButton(
                        tooltip: tr('收起'),
                        onPressed: back,
                        alignment: Alignment.topCenter,
                        padding: const EdgeInsets.only(top: 2),
                        constraints: const BoxConstraints.tightFor(
                          width: 52,
                          height: 44,
                        ),
                        icon: Container(
                          width: 32,
                          height: 4,
                          decoration: BoxDecoration(
                            color: muted.withValues(alpha: .42),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (!onQueue) headerActions,
              ],
            ),
          ),
          if (online && !sub && b.maxHeight > 150 && !vertical)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: tabs(),
              ),
            ),
        ],
      ),
    );
  }
}
