import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/connect/security.dart' show connectName;
import '../../l10n/strings.dart';
import '../components.dart';
import '../link_qr.dart';
import '../remote_configuration.dart';
import '../tv_mode.dart';
import 'scope.dart';

String _name(String value) {
  try {
    return connectName(value);
  } on ConnectFailure {
    return '';
  }
}

Widget _button(
  BuildContext context,
  String label,
  VoidCallback action, {
  bool first = false,
  FocusNode? node,
  IconData? icon,
}) => FilledButton.tonal(
  key: node == null ? ValueKey(label) : ObjectKey(node),
  autofocus: first,
  focusNode: node,
  style: ButtonStyle(
    minimumSize: const WidgetStatePropertyAll(Size(104, 52)),
    side: WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.focused)
          ? BorderSide(color: tvFocusColor(Theme.of(context)), width: 3)
          : null,
    ),
  ),
  onPressed: action,
  child: Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (icon != null) ...[Icon(icon), const SizedBox(width: 10)],
      Flexible(child: Text(context.tr(label))),
    ],
  ),
);

Widget _buttons(List<Widget> children) =>
    Wrap(spacing: 12, runSpacing: 12, children: children);

Future<ConnectDecision> approveConnect(
  BuildContext context,
  ConnectApproval approval,
) async {
  final scope = approval.scope;
  if (scope.cancelled || _name(approval.device.name).isEmpty) {
    return ConnectDecision.deny;
  }
  final navigator = Navigator.of(context, rootNavigator: true);
  final device = approval.device;
  final route = DialogRoute<ConnectDecision>(
    context: context,
    barrierDismissible: false,
    animationStyle: TvMode.animationStyleOf(context),
    builder: (ctx) {
      Widget answer(String label, ConnectDecision result) => _button(
        ctx,
        label,
        () {
          if (ModalRoute.isCurrentOf(ctx) == true) {
            Navigator.pop(ctx, scope.cancelled ? ConnectDecision.deny : result);
          }
        },
        first: result == ConnectDecision.deny,
      );
      return AlertDialog(
        scrollable: true,
        title: Text(
          ctx.tr(
            approval.inputOnly ? '是否允许 {0} 在电视上输入文字？' : '是否允许 {0} 控制此电视？',
            ['\u2068${_name(device.name)}\u2069'],
          ),
        ),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(ctx.tr('配对码一致时才允许连接。')),
              const SizedBox(height: 12),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  approval.code,
                  style: Theme.of(ctx).textTheme.displayMedium
                      ?.copyWith(letterSpacing: 6, fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(height: 20),
              _buttons([
                answer('拒绝', ConnectDecision.deny),
                if (approval.inputOnly)
                  answer('仅允许本次输入', ConnectDecision.inputOnly)
                else ...[
                  answer('仅本次允许', ConnectDecision.once),
                  if (const {'ios', 'android'}.contains(device.type))
                    answer('始终允许此设备', ConnectDecision.always),
                ],
              ]),
            ],
          ),
        ),
      );
    },
  );
  final result = navigator.push(route);
  void deny() {
    if (route.isActive && navigator.mounted) {
      navigator.removeRoute(route, ConnectDecision.deny);
    }
  }

  final lifecycle = AppLifecycleListener(onHide: deny, onPause: deny);
  unawaited(
    scope.whenCancelled.then((_) {
      deny();
    }),
  );
  try {
    final choice = await result;
    return scope.cancelled
        ? ConnectDecision.deny
        : choice ?? ConnectDecision.deny;
  } finally {
    lifecycle.dispose();
  }
}

class TvConnectPage extends StatefulWidget {
  const TvConnectPage({super.key, this.inputOnly = false});
  final bool inputOnly;
  @override
  State<TvConnectPage> createState() => _TvConnectPageState();
}

class _TvConnectPageState extends State<TvConnectPage>
    with WidgetsBindingObserver {
  ConnectTelevision? _host;
  VoidCallback? _release;
  final _scroll = ScrollController();
  final _primary = FocusNode();
  bool _busy = false, _visible = true, _exit = false;
  bool _restorePairing = false, _wasPairing = false;
  int _revision = 0;
  String? _failure;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bus = ConnectScope.maybeOf(context);
    final host = bus?.host;
    if (host != _host) {
      _detach();
      _host = host;
      _exit = false;
      _failure = null;
      if (host != null) {
        _release = bus!.blockRemote();
        _revision = host.pairingRevision;
        host.addListener(_changed);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && host == _host && _visible) _run(() => _show(host));
        });
      }
    }
    if (ModalRoute.isCurrentOf(context) == true && _exit) _return();
  }

  Future<void> _show(ConnectTelevision host) =>
      host.showPairing(inputOnly: widget.inputOnly);
  void _changed() {
    if (!mounted) return;
    if (_revision != _host!.pairingRevision) {
      _exit = true;
      _return();
    }
    setState(() {});
    _recoverFocus();
  }

  void _recoverFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          ModalRoute.isCurrentOf(context) != true ||
          _primary.context == null) {
        return;
      }
      final focus = FocusManager.instance.primaryFocus;
      if (focus == null || focus is FocusScopeNode || focus.context == null) {
        tvRequestFocus(_primary);
      }
    });
  }

  void _return() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _exit &&
          ModalRoute.isCurrentOf(context) == true &&
          Navigator.canPop(context)) {
        _exit = false;
        Navigator.pop(context);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_visible) {
      setState(() => _visible = true);
      final host = _host;
      if (host != null && (host.enabled || _wasPairing) && host.accepting) {
        if (_busy) {
          _restorePairing = true;
        } else {
          _run(() => _show(host));
        }
      }
    } else if ((state == AppLifecycleState.inactive ||
            state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden) &&
        _visible) {
      setState(() => _visible = false);
      _restorePairing = false;
      _wasPairing = _host?.enabled == true && _host?.accepting == true;
      _host?.hidePairing();
    }
  }

  void _detach() {
    _host?.removeListener(_changed);
    _host?.hidePairing();
    _release?.call();
    _release = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _detach();
    _primary.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    final host = _host;
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await work();
    } catch (e) {
      if (mounted && host == _host) {
        _failure = e is ConnectFailure ? e.code : 'failed';
        if (_scroll.hasClients &&
            _scroll.offset > 100 &&
            ModalRoute.isCurrentOf(context) == true) {
          toast(context, context.tr(connectErrorMessage(_failure!)));
        }
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _recoverFocus();
        if (_restorePairing) {
          _restorePairing = false;
          if (host != null &&
              host == _host &&
              (host.enabled || _wasPairing) &&
              host.accepting &&
              host.link == null &&
              _visible) {
            unawaited(_run(() => _show(host)));
          }
        }
      }
    }
  }

  Future<bool> _confirm(String title) async =>
      await showDialog<bool>(
        context: context,
        animationStyle: TvMode.animationStyleOf(context),
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(ctx.tr(title)),
          actions: [
            _button(ctx, '取消', () => Navigator.pop(ctx, false), first: true),
            _button(ctx, '确认', () => Navigator.pop(ctx, true)),
          ],
        ),
      ) ??
      false;

  Future<void> _network(ConnectTelevision host) async {
    final addresses = List.of(host.addresses);
    if (addresses.isEmpty) return;
    final switching = host.listening;
    final selected = await showDialog<String>(
      context: context,
      animationStyle: TvMode.animationStyleOf(context),
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(ctx.tr(switching ? '切换网络地址' : '选择网络地址')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final address in addresses)
              _button(
                ctx,
                address,
                () => Navigator.pop(ctx, address),
                first: address == (host.address ?? addresses.first),
                icon: address == host.address
                    ? Icons.check
                    : Icons.lan_outlined,
              ),
            if (switching) Text(ctx.tr('切换地址会断开当前连接。')),
          ],
        ),
        actions: [_button(ctx, '取消', () => Navigator.pop(ctx))],
      ),
    );
    if (selected != null &&
        host.enabled &&
        mounted &&
        host == _host &&
        selected != host.address) {
      if (!host.addresses.contains(selected)) {
        throw const ConnectFailure('noNetwork');
      }
      await host.enable(address: selected);
      if (mounted && _visible && host == _host && host.accepting) {
        await _show(host);
      }
    }
  }

  Set<ConnectPermission> _available(ConnectDevice device) =>
      device.type == 'browser'
      ? connectPermissions.difference(const {ConnectPermission.mediaLaunch})
      : connectPermissions;

  Future<void> _permissions(
    ConnectTelevision host,
    ConnectDevice device,
  ) async {
    final available = _available(device);
    final chosen = device.permissions.intersection(available);
    final save = await showDialog<bool>(
      context: context,
      animationStyle: TvMode.animationStyleOf(context),
      builder: (_) => LayoutBuilder(
        builder: (ctx, constraints) {
          final compact = constraints.maxHeight < 600;
          return StatefulBuilder(
            builder: (ctx, update) => AlertDialog(
              title: Text(ctx.tr('管理授权范围')),
              scrollable: true,
              titlePadding: compact
                  ? const EdgeInsets.fromLTRB(24, 16, 24, 0)
                  : null,
              contentPadding: compact
                  ? const EdgeInsets.fromLTRB(24, 8, 24, 12)
                  : null,
              content: SizedBox(
                width: 420,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_name(device.name)),
                    for (final permission in available)
                      _GrantOption(
                        permission: permission,
                        first: permission == available.first,
                        last: permission == available.last,
                        compact: compact,
                        selected: chosen.contains(permission),
                        onChanged: (on) => update(() {
                          if (on == true) {
                            chosen.add(permission);
                          } else {
                            chosen.remove(permission);
                          }
                        }),
                      ),
                  ],
                ),
              ),
              actions: [
                _button(ctx, '取消', () => Navigator.pop(ctx)),
                if (chosen.isNotEmpty)
                  _button(ctx, '保存', () => Navigator.pop(ctx, true)),
              ],
            ),
          );
        },
      ),
    );
    if (save == true && mounted && host == _host) {
      final current = host.devices.where((d) => d.id == device.id).firstOrNull;
      if (current == null ||
          current.type != device.type ||
          !setEquals(current.permissions, device.permissions)) {
        throw const ConnectFailure('stale');
      }
      await host.grant(device.id, chosen);
    }
  }

  Widget _device(ConnectTelevision host, ConnectDevice device) {
    final seen = device.lastSeen?.toLocal();
    final material = MaterialLocalizations.of(context);
    final type = switch (device.type.toLowerCase()) {
      'web' || 'browser' => context.tr('浏览器'),
      'android' => 'Android',
      'ios' => 'iOS',
      _ => context.tr('手机应用'),
    };
    return Glass(
      key: ValueKey(device.id),
      effect: GlassEffect.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _name(device.name),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          Text(
            [
              type,
              context.tr(device.online ? '在线' : '离线'),
              context.tr(device.remembered ? '已授权设备' : '临时连接'),
            ].join(' · '),
          ),
          if (seen != null)
            Text(
              context.tr('最近连接时间 {0}', [
                '${material.formatShortDate(seen)} ${material.formatTimeOfDay(TimeOfDay.fromDateTime(seen), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context))}',
              ]),
            ),
          Text(
            [
              for (final p in _available(device))
                if (device.permissions.contains(p)) context.tr(_labels[p]!),
            ].join(' · '),
          ),
          const SizedBox(height: 14),
          _buttons([
            if (device.online)
              _button(
                context,
                '断开连接',
                () => _run(() async {
                  host.disconnect(device.id);
                }),
              ),
            if (!device.inputOnly)
              _button(
                context,
                '管理授权范围',
                () => _run(() => _permissions(host, device)),
              ),
            _Rename(
              name: device.name,
              onSave: (name) => _run(() => host.rename(device.id, name)),
            ),
            if (device.remembered)
              _button(
                context,
                '撤销配对',
                () => _run(() async {
                  if (await _confirm('撤销配对后，此设备需要重新扫码。') &&
                      mounted &&
                      host == _host) {
                    await host.revoke(device.id);
                  }
                }),
              ),
          ]),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final host = _host;
    if (host == null) {
      return GlassRoutePage(
        title: 'Jellume Connect',
        child: Text(context.tr('无法连接局域网')),
      );
    }
    final devices = host.devices;
    final link = _visible && host.enabled && host.accepting && host.listening
        ? host.link
        : null;
    final error = _failure ?? host.errorCode;
    final chooseNetwork =
        host.enabled &&
        host.accepting &&
        !host.listening &&
        host.errorCode == 'selectNetwork' &&
        host.addresses.isNotEmpty;
    final scale = TvMode.isAppleTv(context)
        ? (MediaQuery.sizeOf(context).width / 1152).clamp(1.0, 1.35)
        : 1.0;
    final text = Theme.of(context).textTheme.apply(fontSizeFactor: scale);
    return GlassRoutePage.withPinnedBackButton(
      maxWidth: 1440,
      settingsBackground: true,
      child: LayoutBuilder(
        builder: (ctx, box) {
          final narrow = box.maxWidth < 700;
          final size = math
              .min(
                narrow ? box.maxWidth * .7 : box.maxWidth * .35,
                box.maxHeight * .57,
              )
              .clamp(148.0, 500.0);
          final art = Center(
            child: Glass(
              effect: GlassEffect.surface,
              padding: const EdgeInsets.all(16),
              child: SizedBox.square(
                dimension: size,
                child: link == null
                    ? Icon(Icons.devices, size: size * .45)
                    : _Qr(link),
              ),
            ),
          );
          final detail = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FadingRailTitle(
                scroll: _scroll,
                child: Semantics(
                  header: true,
                  namesRoute: true,
                  child: Text(
                    'Jellume Connect',
                    style: text.headlineLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(_name(host.name), style: text.titleLarge),
              if (host.address case final address?) Text(address),
              if (narrow)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: art,
                ),
              const SizedBox(height: 12),
              if (link != null) ...[
                Text(
                  context.tr(
                    widget.inputOnly ? '扫码在电视上输入文字' : '用手机相机或 Jellume 扫码遥控',
                  ),
                  style: text.titleMedium,
                ),
                Text(context.tr('手机和电视需在同一局域网。浏览器通过 HTTP 加载，请仅在可信网络扫码。')),
                if (host.expiresAt case final date?)
                  _Expiry(date, () {
                    // A host-side rotation may have already replaced this link.
                    if (_busy ||
                        !_visible ||
                        _exit ||
                        ModalRoute.isCurrentOf(context) != true) {
                      return false;
                    }
                    if (host.link == link &&
                        host.expiresAt == date &&
                        host.accepting &&
                        host.enabled &&
                        host.listening) {
                      unawaited(_run(host.refreshPairing));
                    }
                    return true;
                  }),
              ] else
                Text(
                  context.tr(
                    !host.enabled
                        ? '已关闭'
                        : !host.accepting
                        ? '已暂停接受新连接'
                        : _busy
                        ? '正在启动…'
                        : chooseNetwork
                        ? connectErrorMessage('selectNetwork')
                        : '无法连接局域网',
                  ),
                ),
              if (host case ConnectDiscoveryStatus(localNetworkDenied: true))
                Semantics(
                  liveRegion: true,
                  child: Text(
                    context.tr('本地网络访问受限。请在系统设置中允许 Jellume 访问本地网络，然后重试。'),
                  ),
                )
              else if (error != null &&
                  !(chooseNetwork && error == 'selectNetwork'))
                Semantics(
                  liveRegion: true,
                  child: Text(
                    context.tr(connectErrorMessage(error)),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 16),
              _buttons([
                _button(
                  context,
                  !host.enabled
                      ? '开启 Jellume Connect'
                      : !host.accepting
                      ? '恢复接受新连接'
                      : chooseNetwork
                      ? '选择网络地址'
                      : link == null
                      ? '重新连接'
                      : '刷新二维码',
                  () {
                    _run(() async {
                      if (chooseNetwork) {
                        await _network(host);
                        return;
                      }
                      if (link != null) {
                        if (host case ConnectDiscoveryStatus(
                          localNetworkDenied: true,
                        )) {
                          await host.enable();
                        }
                        await host.refreshPairing();
                        return;
                      }
                      if (!host.enabled || !host.listening) await host.enable();
                      if (!host.accepting) await host.setAccepting(true);
                      if (mounted && _visible && host == _host) {
                        await _show(host);
                      }
                    });
                  },
                  first: true,
                  node: _primary,
                  icon: chooseNetwork
                      ? Icons.lan_outlined
                      : link != null
                      ? Icons.refresh
                      : Icons.power_settings_new,
                ),
                if (host.enabled && host.accepting)
                  _button(
                    context,
                    '暂停接受新连接',
                    () => _run(() => host.setAccepting(false)),
                  ),
                if (!chooseNetwork &&
                    host.enabled &&
                    (host.addresses.length > 1 ||
                        !host.listening && host.addresses.isNotEmpty))
                  _button(context, '切换网络地址', () => _run(() => _network(host))),
              ]),
              const SizedBox(height: 14),
              Text(
                context.tr('在线设备（{0}）', [host.onlineCount]),
                style: text.titleMedium,
              ),
              for (final d in devices.where((d) => d.online))
                Text(_name(d.name)),
            ],
          );
          return SingleChildScrollView(
            controller: _scroll,
            padding: EdgeInsets.fromLTRB(
              box.maxWidth * .065,
              64,
              box.maxWidth * .065,
              48,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (narrow)
                  detail
                else
                  Row(
                    children: [
                      Expanded(child: detail),
                      const SizedBox(width: 24),
                      art,
                    ],
                  ),
                const SizedBox(height: 20),
                _buttons([
                  _Rename(
                    name: host.name,
                    label: '重命名电视',
                    onSave: (name) => _run(() => host.setName(name)),
                  ),
                  _button(
                    context,
                    '远程配置',
                    () => _run(() async {
                      host.hidePairing();
                      await RemoteConfigurationPage.open(context);
                      if (mounted &&
                          host == _host &&
                          host.enabled &&
                          host.accepting &&
                          _visible) {
                        await _show(host);
                      }
                    }),
                    icon: Icons.settings_outlined,
                  ),
                  if (host.enabled)
                    _button(
                      context,
                      '关闭 Jellume Connect',
                      () => _run(() async {
                        if (await _confirm('关闭后，所有遥控设备将断开连接。') &&
                            mounted &&
                            host == _host) {
                          await host.disable();
                        }
                      }),
                    ),
                ]),
                const SizedBox(height: 22),
                Text(context.tr('设备与授权'), style: text.headlineSmall),
                for (final online in [true, false])
                  for (final device in devices.where((d) => d.online == online))
                    Padding(
                      key: ValueKey(device.id),
                      padding: const EdgeInsets.only(top: 14),
                      child: _device(host, device),
                    ),
                if (devices.isEmpty) Text(context.tr('暂无已授权设备')),
                if (devices.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: _button(
                      context,
                      '撤销全部授权',
                      () => _run(() async {
                        if (await _confirm('撤销所有设备的授权并断开连接？') &&
                            mounted &&
                            host == _host) {
                          await host.revokeAll();
                        }
                      }),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

const _labels = {
  ConnectPermission.navigation: '界面导航',
  ConnectPermission.textInput: '文字输入',
  ConnectPermission.playbackControl: '播放控制',
  ConnectPermission.playbackInfo: '播放信息',
  ConnectPermission.mediaLaunch: '选片播放',
  ConnectPermission.queueManagement: '管理播放队列',
};

class _GrantOption extends StatelessWidget {
  const _GrantOption({
    required this.permission,
    required this.first,
    required this.last,
    required this.compact,
    required this.selected,
    required this.onChanged,
  });

  final ConnectPermission permission;
  final bool first, last, compact, selected;
  final ValueChanged<bool?> onChanged;

  @override
  Widget build(BuildContext context) => Focus(
    // Follow the tile's focus even after touch input hides Material ink.
    canRequestFocus: false,
    includeSemantics: false,
    onFocusChange: (focused) {
      if (!focused || (!first && !last)) return;
      // A wrapped device name can push the initial focus below the fold.
      // At the other end reveal the separate configuration notice as well.
      unawaited(
        Scrollable.ensureVisible(
          context,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ),
      );
    },
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Builder(
          builder: (ctx) => DecoratedBox(
            key: ValueKey(permission),
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Focus.of(ctx).hasFocus
                  ? Border.all(color: tvFocusColor(Theme.of(ctx)), width: 3)
                  : null,
            ),
            child: CheckboxListTile(
              autofocus: first,
              minTileHeight: compact ? 48 : null,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              title: Text(ctx.tr(_labels[permission]!)),
              value: selected,
              onChanged: onChanged,
            ),
          ),
        ),
        if (last) Text(context.tr('远程配置需要单独扫码授权。')),
      ],
    ),
  );
}

class _Rename extends StatefulWidget {
  const _Rename({required this.name, required this.onSave, this.label = '重命名'});
  final String name, label;
  final ValueChanged<String> onSave;
  @override
  State<_Rename> createState() => _RenameState();
}

class _RenameState extends State<_Rename> {
  late final controller = TextEditingController(text: widget.name);
  @override
  void didUpdateWidget(_Rename oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (controller.text != widget.name) controller.text = widget.name;
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TvKeyboardTarget(
    label: context.tr(widget.label),
    controller: controller,
    sensitive: true,
    inputFormatters: [LengthLimitingTextInputFormatter(64)],
    validator: (value) => _name(value).isEmpty ? context.tr('请输入设备名称') : null,
    onSubmitted: (value) => widget.onSave(_name(value)),
    child: Container(
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 20),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(context.tr(widget.label)),
    ),
  );
}

class _Qr extends StatefulWidget {
  const _Qr(this.link);
  final Uri link;
  @override
  State<_Qr> createState() => _QrState();
}

class _QrState extends State<_Qr> {
  late LinkQr painter = LinkQr(widget.link.toString());
  @override
  void didUpdateWidget(_Qr oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.link != oldWidget.link) painter = LinkQr(widget.link.toString());
  }

  @override
  Widget build(BuildContext context) => Semantics(
    image: true,
    label: context.tr('配对二维码'),
    child: RepaintBoundary(child: CustomPaint(painter: painter)),
  );
}

class _Expiry extends StatefulWidget {
  const _Expiry(this.date, this.onExpired);
  final bool Function() onExpired;
  final DateTime date;
  @override
  State<_Expiry> createState() => _ExpiryState();
}

class _ExpiryState extends State<_Expiry> {
  late final Timer timer;
  DateTime? refreshed;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      final expiry = widget.date;
      if (expiry == refreshed) return;
      if (DateTime.now().isAfter(expiry) && widget.onExpired()) {
        refreshed = expiry;
      }
      setState(() {});
    });
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds = math.max(
      0,
      (widget.date.difference(DateTime.now()).inMilliseconds / 1000).ceil(),
    );
    return Text(
      context.tr('二维码剩余有效时间 {0}', [
        '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}',
      ]),
    );
  }
}
