import 'package:flutter/widgets.dart';

/// Kept routes retain their widgets/scroll offsets, while this observer limits
/// the retained page history to the same 20-page bound as the reference app.
class BrowseRouteObserver extends RouteObserver<PageRoute<dynamic>> {
  final List<PageRoute<dynamic>> _history = [];
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    if (route is! PageRoute<dynamic>) return;
    _history.add(route);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      while (_history.length > 20) {
        final oldest = _history.removeAt(1); // Keep the navigation shell.
        if (oldest.isActive) navigator?.removeRoute(oldest);
      }
    });
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    _history.remove(route);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didRemove(route, previousRoute);
    _history.remove(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    final index = _history.indexWhere((route) => identical(route, oldRoute));
    if (index >= 0) {
      if (newRoute is PageRoute<dynamic>) {
        _history[index] = newRoute;
      } else {
        _history.removeAt(index);
      }
    }
  }
}

class NavigationActivity extends InheritedWidget {
  final BrowseRouteObserver observer;
  const NavigationActivity({
    super.key,
    required this.observer,
    required super.child,
  });
  static BrowseRouteObserver? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<NavigationActivity>()
      ?.observer;
  @override
  bool updateShouldNotify(NavigationActivity old) => old.observer != observer;
}

/// Navigation, backgrounding and shell tabs all participate in activity. Dialog
/// overlays keep the underlying page active; pushed pages stop media queries.
mixin PageVisibility<T extends StatefulWidget> on State<T>
    implements RouteAware {
  late final _VisibilityBindingObserver _lifecycle = _VisibilityBindingObserver(
    (state) {
      if (state == AppLifecycleState.inactive) return;
      _foreground = state == AppLifecycleState.resumed;
      _notifyVisibility();
    },
  );
  BrowseRouteObserver? _observer;
  PageRoute<dynamic>? _route;
  bool _routeActive = true, _foreground = true;
  bool? _lastActive;
  bool get pageEnabled => true;
  bool get isPageActive => pageEnabled && _routeActive && _foreground;
  void visibilityChanged(bool active);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(_lifecycle);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = NavigationActivity.of(context);
    final route = ModalRoute.of(context);
    if (next != _observer || route != _route) {
      _observer?.unsubscribe(this);
      _observer = next;
      _route = route is PageRoute<dynamic> ? route : null;
      _routeActive = _route?.isCurrent ?? true;
      if (_route != null) _observer?.subscribe(this, _route!);
    }
    _notifyVisibility();
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    _notifyVisibility();
  }

  void _notifyVisibility() {
    final active = isPageActive;
    if (_lastActive == active) return;
    _lastActive = active;
    visibilityChanged(active);
  }

  @override
  void didPush() {
    _routeActive = true;
    _notifyVisibility();
  }

  @override
  void didPopNext() {
    _routeActive = true;
    _notifyVisibility();
  }

  @override
  void didPushNext() {
    _routeActive = false;
    _notifyVisibility();
  }

  @override
  void didPop() {
    _routeActive = false;
    _notifyVisibility();
  }

  @override
  void dispose() {
    _observer?.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(_lifecycle);
    super.dispose();
  }
}

class _VisibilityBindingObserver extends WidgetsBindingObserver {
  final void Function(AppLifecycleState) changed;
  _VisibilityBindingObserver(this.changed);
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => changed(state);
}
