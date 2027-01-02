import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../player/next_episode_card.dart';
import '../../player/player_page.dart';
import '../../player/player_page_menu_sheet.dart';
import '../../player/subtitle_timing.dart';
import '../../player/transport_controls.dart';
import '../components.dart';
import '../detail.dart';
import '../disconnected_page.dart';
import '../home.dart';
import '../search_history.dart';
import '../settings.dart';
import '../trakt_resume.dart';
import '../tv_mode.dart';
import 'input.dart';
import 'scope.dart';

/// Deny activation even inside a navigable page, e.g. device management.
class ConnectPhysicalOnly extends StatelessWidget {
  const ConnectPhysicalOnly({
    super.key,
    required this.child,
    this.allowDirectionalHandlers = false,
  });
  final bool allowDirectionalHandlers;
  final Widget child;
  @override
  Widget build(BuildContext context) => child;
}

enum ConnectMenu { libraryView }

/// Explicit opt-in for safe controls in otherwise unrecognized sheets.
class ConnectNavigationArea extends StatelessWidget {
  const ConnectNavigationArea({
    super.key,
    required this.child,
    this.available,
    this.launch = false,
    this.playback = false,
  });
  const ConnectNavigationArea.media({
    super.key,
    required this.child,
    this.available,
  }) : launch = true,
       playback = false;
  const ConnectNavigationArea.play({
    super.key,
    required this.child,
    this.available,
  }) : launch = true,
       playback = true;
  final bool launch, playback;
  final bool Function()? available;
  final Widget child;
  @override
  Widget build(BuildContext context) => child;
}

class ConnectNavigation extends NavigatorObserver {
  ConnectNavigation(this.bus) {
    if (!bus.television) return;
    _instances[bus] = this;
    _account = bus.app.active;
    bus.app.addListener(_loginChanged);
    _inputs = ConnectInputs(
      bus,
      (context) => _current(context) && _allow(context),
    );
    _unbind = bus.bind('navigation', _handle);
    FocusManager.instance.addListener(_focusChanged);
  }

  // Read synchronously at confirmation. A TV-opened sheet can be confirmed
  // by a phone and a phone-opened sheet can be confirmed locally.
  static final _origin = Object();
  static bool get remoteActivation => Zone.current[_origin] == true;

  static void _activate(VoidCallback action) =>
      runZoned(action, zoneValues: {_origin: true});

  static final _instances = Expando<ConnectNavigation>();
  static ConnectNavigation? of(ConnectBus bus) => _instances[bus];

  final ConnectBus bus;
  Object? _account;
  ConnectInputs? _inputs;
  VoidCallback? _unbind;
  Route<dynamic>? _top;
  String _tab = 'home';
  void Function(String)? _switch;
  int _revision = 0;
  bool _busy = false, _changing = false, _disposed = false;
  FocusNode? _lastFocus, _keyboardTrigger;

  VoidCallback attachShell(String tab, void Function(String) select) {
    _switch = select;
    changedTab(tab);
    return () {
      if (identical(select, _switch)) _switch = null;
    };
  }

  void changedTab(String tab) {
    if (_tab == tab) return;
    _tab = tab;
    _change();
  }

  void _loginChanged() {
    final login = bus.app.active;
    if (_account == login) return;
    _account = login;
    _change();
  }

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    if (_unbind == null) return;
    if (topRoute.settings.arguments is ConnectField) {
      _keyboardTrigger = FocusManager.instance.primaryFocus;
    } else if (previousTopRoute?.settings.arguments is! ConnectField) {
      _keyboardTrigger = null;
    }
    _top = topRoute;
    _change();
  }

  void _change() {
    _lastFocus = null;
    _inputs?.expire();
    _changing = true;
    final revision = ++_revision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || revision != _revision) return;
      _changing = false;
      _focusChanged();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _current(BuildContext context) =>
      !_disposed &&
      !_changing &&
      !bus.blocked &&
      _top?.isCurrent == true &&
      ModalRoute.of(context) == _top;

  bool get _moving {
    final route = _top;
    return route is TransitionRoute &&
        (route.animation?.isAnimating == true ||
            (route is ModalRoute &&
                route.secondaryAnimation?.isAnimating == true));
  }

  void _focusChanged() {
    if (_disposed || _changing) return;
    final node = FocusManager.instance.primaryFocus;
    if (node != _lastFocus) {
      _lastFocus = node;
      // Restoring focus to the field after its keyboard closes must not
      // reopen the phone editor after Submit or Cancel.
      if (node == null || node != _keyboardTrigger) {
        _inputs?.refresh();
      } else {
        _inputs?.expire();
      }
      if (_top?.settings.arguments is! ConnectField &&
          node != null &&
          node is! FocusScopeNode &&
          node.context != null &&
          _current(node.context!)) {
        _keyboardTrigger = null;
      }
    }
    _publish();
  }

  static const _keys = {
    'up': (LogicalKeyboardKey.arrowUp, PhysicalKeyboardKey.arrowUp),
    'down': (LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown),
    'left': (LogicalKeyboardKey.arrowLeft, PhysicalKeyboardKey.arrowLeft),
    'right': (LogicalKeyboardKey.arrowRight, PhysicalKeyboardKey.arrowRight),
    'select': (LogicalKeyboardKey.select, PhysicalKeyboardKey.select),
  };

  String _page(BuildContext? context) {
    if (_top is PopupRoute || _top?.settings.name == '/connect') {
      return 'dialog';
    }
    if (_top?.isFirst == true) return _tab;
    if (context?.findAncestorWidgetOfExactType<PlayerPage>() != null) {
      return 'player';
    }
    if (context?.findAncestorWidgetOfExactType<SettingsDetail>() != null) {
      return 'settings';
    }
    if (context?.findAncestorWidgetOfExactType<DetailPage>() != null) {
      return 'detail';
    }
    return 'library';
  }

  bool _allow(BuildContext context) {
    if (_top?.settings.name == '/connect' ||
        context.findAncestorWidgetOfExactType<ConnectPhysicalOnly>() != null ||
        context.findAncestorWidgetOfExactType<DisconnectedPage>() != null ||
        context.findAncestorWidgetOfExactType<SettingsDetail>() != null) {
      return false;
    }
    if (context.findAncestorWidgetOfExactType<TvKeyboardTarget>()
        case final target?) {
      return target.remoteField(context) != null;
    }
    final area = context.findAncestorWidgetOfExactType<ConnectNavigationArea>();
    if (area != null) {
      var allowed = true;
      context.visitAncestorElements((element) {
        if (element.widget case ConnectNavigationArea region) {
          allowed = region.available?.call() ?? true;
        }
        return allowed;
      });
      return allowed;
    }
    if (context.findAncestorWidgetOfExactType<ConnectInputTarget>() != null ||
        context.findAncestorWidgetOfExactType<TraktConflictSheet>() != null ||
        _top?.settings.arguments == ConnectMenu.libraryView ||
        _top?.settings.arguments is ConnectField) {
      return true;
    }
    if (_top?.settings.arguments is PlaybackMenuRoutes) {
      // The timing panel also offers a persistent season-wide override.
      // Only the temporary offset controls and sync commands are remote.
      if (context.findAncestorWidgetOfExactType<SubtitleTimingPanel>() !=
          null) {
        final button = context.findAncestorWidgetOfExactType<TextButton>();
        if (button == null || button.key != null) return true;
        return context.findAncestorWidgetOfExactType<Wrap>() != null ||
            context.findAncestorWidgetOfExactType<Row>() != null &&
                context.findAncestorWidgetOfExactType<Row>()!.children.contains(
                  button,
                );
      }
      return context.findAncestorWidgetOfExactType<FilledButton>()?.key ==
          const ValueKey('subtitle-sync-apply');
    }
    if (context.findAncestorWidgetOfExactType<PlayerPage>() != null) {
      // The direct quick-action button persists the danmaku preference.
      // The other TV quick action is a Builder opening the subtitle sheet.
      final controls = context
          .findAncestorWidgetOfExactType<PlaybackTransportControls>();
      final button = context.findAncestorWidgetOfExactType<IconButton>();
      return button == null ||
          controls == null ||
          !controls.actions.contains(button);
    }
    return context.findAncestorWidgetOfExactType<HomePage>() != null ||
        context.findAncestorWidgetOfExactType<SearchHistoryPage>() != null;
  }

  bool _inPlayback(BuildContext? context) =>
      _top?.settings.arguments is PlaybackMenuRoutes ||
      bus.player != null ||
      context?.findAncestorWidgetOfExactType<PlayerPage>() != null;

  static ({bool launch, bool playback}) _selectionRequirements(
    BuildContext? context, {
    required bool inPlayback,
  }) {
    if (context == null) return (launch: false, playback: inPlayback);
    final conflict =
        context.findAncestorWidgetOfExactType<TraktConflictSheet>() != null;
    var launch =
        conflict ||
        context.findAncestorWidgetOfExactType<MediaCard>() != null ||
        context.findAncestorWidgetOfExactType<HeroCarousel>() != null ||
        context.findAncestorWidgetOfExactType<NextEpisodeCard>() != null;
    var playback = inPlayback || conflict;
    context.visitAncestorElements((element) {
      if (element.widget case ConnectNavigationArea area) {
        launch |= area.launch;
        playback |= area.playback;
      }
      return true;
    });
    final transport = context
        .findAncestorWidgetOfExactType<PlaybackTransportControls>();
    final action = context
        .findAncestorWidgetOfExactType<IconButton>()
        ?.onPressed;
    if (transport != null &&
        action != null &&
        (action == transport.onPrevious || action == transport.onNext)) {
      launch = true;
    }
    return (launch: launch, playback: playback);
  }

  void _authorizeSelection(BuildContext context, ConnectCommand command) {
    final required = _selectionRequirements(
      context,
      inPlayback: _inPlayback(context),
    );
    if (required.launch && !command.canActivateMedia ||
        required.playback &&
            !command.permissions.contains(ConnectPermission.playbackControl)) {
      throw const ConnectFailure('forbidden');
    }
  }

  List<String> _actions(BuildContext? context) {
    if (_top?.settings.name == '/connect') return const [];
    final select = context != null && _allow(context);
    final menu =
        select && context.findAncestorWidgetOfExactType<TvLongPress>() != null;
    return [
      'up',
      'down',
      'left',
      'right',
      if (select) 'select',
      if (menu) ...['longSelect', 'menu'],
      'back',
      if (_switch != null) ...['home', 'search'],
    ];
  }

  void _publish() {
    final context = FocusManager.instance.primaryFocus?.context;
    final active =
        context != null && context.mounted && ModalRoute.of(context) == _top
        ? context
        : null;
    final inPlayback = _inPlayback(active);
    final required = _selectionRequirements(active, inPlayback: inPlayback);
    bus.publish('navigation', {
      'inPlayback': inPlayback,
      'requiresLaunch': required.launch,
      'requiresPlayback': required.playback,
      'page': _page(active),
      'actions': _actions(active),
      'revision': _revision,
    });
  }

  Future<Json> _handle(ConnectCommand command) async {
    command.check();
    if (bus.blocked ||
        !command.permissions.contains(ConnectPermission.navigation)) {
      throw const ConnectFailure('forbidden');
    }
    if (command.action != 'navigation.key') {
      throw const ConnectFailure('unsupported');
    }
    final key = command.payload['key'];
    final revision = command.payload['revision'];
    if (key is! String || revision is! int || command.payload.length != 2) {
      throw const ConnectFailure('invalid');
    }
    if (!_keys.containsKey(key) &&
        !const {'home', 'search', 'back', 'longSelect', 'menu'}.contains(key)) {
      throw const ConnectFailure('invalid');
    }
    if (revision != _revision) throw const ConnectFailure('stale');
    if (_top?.settings.name == '/connect') {
      throw const ConnectFailure('forbidden');
    }
    if (_busy || _moving || _changing || _top?.isCurrent != true) {
      throw const ConnectFailure('busy');
    }
    final focusContext = FocusManager.instance.primaryFocus?.context;
    final inPlayback = _inPlayback(
      focusContext?.mounted == true ? focusContext : null,
    );
    if (inPlayback &&
        !command.permissions.contains(ConnectPermission.playbackControl)) {
      throw const ConnectFailure('forbidden');
    }
    _busy = true;
    try {
      final node = FocusManager.instance.primaryFocus;
      final context = node?.context;
      if (key == 'back') {
        await navigator!.maybePop();
      } else if ((key == 'home' || key == 'search') && _switch != null) {
        await _toTab(command, key);
      } else if (context == null ||
          !context.mounted ||
          !_current(context) ||
          node is FocusScopeNode) {
        final scope = _top is ModalRoute
            ? (_top as ModalRoute).subtreeContext
            : null;
        final first = FocusManager.instance.rootScope.traversalDescendants
            .where((candidate) {
              final c = candidate.context;
              return c != null && c.mounted && scope != null && _current(c);
            })
            .firstOrNull;
        if (first == null) throw const ConnectFailure('busy');
        tvRequestFocus(first);
      } else {
        final actions = _actions(context);
        if (!actions.contains(key)) {
          throw const ConnectFailure('forbidden');
        }
        if (key == 'select' || key == 'longSelect' || key == 'menu') {
          _authorizeSelection(context, command);
        }
        if (key == 'longSelect' ||
            key == 'menu' ||
            key == 'select' &&
                context.findAncestorWidgetOfExactType<TvLongPress>() != null) {
          _activate(() => tvRemotePress(context, long: key != 'select'));
        } else {
          if (key != 'select' &&
              !actions.contains('select') &&
              context
                      .findAncestorWidgetOfExactType<ConnectPhysicalOnly>()
                      ?.allowDirectionalHandlers !=
                  true) {
            // A slider, radio group or editable can mutate settings on arrows.
            node!.focusInDirection(TraversalDirection.values.byName(key));
          } else {
            _activate(() => _dispatch(node!, key));
          }
        }
      }
      await WidgetsBinding.instance.endOfFrame;
      return {'revision': _revision};
    } finally {
      _busy = false;
    }
  }

  Future<void> _toTab(ConnectCommand command, String tab) async {
    final account = _account;
    for (var depth = 0; depth < 32; depth++) {
      command.check();
      if (_account != account || _top?.settings.name == '/connect') {
        throw const ConnectFailure('stale');
      }
      if (_disposed || bus.blocked || _top?.isCurrent != true) {
        throw const ConnectFailure('busy');
      }
      final current = _top!;
      if (current.isFirst) {
        _switch?.call(tab);
        return;
      }
      final player = bus.player;
      if (player != null &&
          !command.permissions.contains(ConnectPermission.playbackControl)) {
        throw const ConnectFailure('forbidden');
      }
      if (_page(FocusManager.instance.primaryFocus?.context) == 'player' &&
          player != null) {
        await player.close();
      } else {
        await navigator!.maybePop();
      }
      if (current.isActive || current == _top) {
        throw const ConnectFailure('busy');
      }
      await WidgetsBinding.instance.endOfFrame;
    }
    throw const ConnectFailure('busy');
  }

  // Dispatch along the same focus chain as an in-app remote. Never mutate
  // HardwareKeyboard's physical pressed set or send an event to the platform.
  void _dispatch(FocusNode node, String key) {
    final (logical, physical) = _keys[key]!;
    final event = KeyDownEvent(
      physicalKey: physical,
      logicalKey: logical,
      timeStamp: Duration.zero,
    );
    for (final focus in [node, ...node.ancestors]) {
      final callback = focus.onKeyEvent;
      if (callback == null) continue;
      if (callback(focus, event) != KeyEventResult.ignored) return;
      if (_changing || bus.blocked || !node.hasPrimaryFocus) return;
    }
    if (key == 'select') {
      Actions.maybeInvoke(node.context!, const ActivateIntent());
    } else {
      node.focusInDirection(TraversalDirection.values.byName(key));
    }
  }

  void dispose() {
    _disposed = true;
    if (_unbind == null) return;
    _instances[bus] = null;
    bus.app.removeListener(_loginChanged);
    FocusManager.instance.removeListener(_focusChanged);
    _unbind?.call();
    _unbind = null;
    _inputs?.dispose();
    _inputs = null;
    _switch = null;
  }
}
