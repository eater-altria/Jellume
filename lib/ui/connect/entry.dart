import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';

import '../../l10n/strings.dart';
import '../tv_mode.dart';
import 'mobile.dart';
import 'scope.dart';
import 'television.dart';

void browseConnectLibrary(BuildContext context) {
  final scope = context.getInheritedWidgetOfExactType<ConnectScope>();
  if (scope?.browseLibrary case final show?) {
    show();
  } else {
    Navigator.of(context).maybePop();
  }
}

Future<void> openConnect(BuildContext context, {bool inputOnly = false}) async {
  final bus = ConnectScope.read(context);
  if (bus == null || ModalRoute.isCurrentOf(context) == false) return;
  final trigger = FocusManager.instance.primaryFocus;
  final route = MaterialPageRoute<void>(
    settings: const RouteSettings(name: '/connect'),
    builder: (_) => bus.television
        ? TvConnectPage(inputOnly: inputOnly)
        : const ConnectPage(),
  );
  await Navigator.of(context).push(route);
  await route.completed;
  if (!context.mounted ||
      !bus.television ||
      ModalRoute.isCurrentOf(context) != true) {
    return;
  }
  if (trigger != null && trigger.context != null && trigger.canRequestFocus) {
    tvRequestFocus(trigger);
  }
}

Future<void> openConnectSettings(BuildContext context) async {
  if (TvMode.isTelevision(context)) return openConnect(context);
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      settings: const RouteSettings(name: '/connect/settings'),
      builder: (_) => const ConnectSettingsPage(),
    ),
  );
}

class ConnectButton extends StatefulWidget {
  const ConnectButton({super.key});

  @override
  State<ConnectButton> createState() => _ConnectButtonState();
}

class _ConnectButtonState extends State<ConnectButton> {
  ConnectBus? _bus;
  bool _connected = false;
  Listenable? get _source => _bus == null
      ? null
      : _bus!.television
      ? _bus!.host
      : _bus!.client;

  bool get _online =>
      _bus != null &&
      (_bus!.television ? _bus!.host.onlineCount > 0 : _bus!.client.connected);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = ConnectScope.maybeOf(context);
    if (identical(_bus, next)) return;
    _source?.removeListener(_changed);
    _bus = next;
    _source?.addListener(_changed);
    _connected = _online;
  }

  void _changed() {
    if (_online != _connected && mounted) setState(() => _connected = _online);
  }

  @override
  void dispose() {
    _source?.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _bus == null
      ? const SizedBox.shrink()
      : IconButton(
          tooltip: _connected
              ? context.tr('Jellume Connect 已连接')
              : 'Jellume Connect',
          onPressed: () => openConnect(context),
          icon: Icon(_connected ? CupertinoIcons.tv_fill : CupertinoIcons.tv),
        );
}
