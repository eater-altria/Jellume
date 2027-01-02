import 'package:flutter/widgets.dart';

import '../../core/connect/connect.dart';

export '../../core/connect/connect.dart';

class ConnectScope extends InheritedWidget {
  const ConnectScope({
    super.key,
    required this.bus,
    this.browseLibrary,
    required super.child,
  });
  final ConnectBus bus;
  final VoidCallback? browseLibrary;

  static ConnectBus? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ConnectScope>()?.bus;
  static ConnectBus? read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ConnectScope>()?.bus;
  static ConnectBus of(BuildContext context) => maybeOf(context)!;

  @override
  bool updateShouldNotify(ConnectScope oldWidget) => oldWidget.bus != bus;
}
