import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'scope.dart';

enum ConnectField { search, files, subtitle, danmaku, text }

/// Only explicitly approved, non-configuration fields belong in this subtree.
/// Remote edits remain a draft until submit, including while the local keyboard
/// is open. They never feed a query listener or replace local composition.
class ConnectInputTarget extends StatefulWidget {
  const ConnectInputTarget({
    super.key,
    required this.type,
    required this.label,
    required this.controller,
    required this.submit,
    required this.child,
    this.enabled,
    this.focus,
  });

  final ConnectField type;
  final String label;
  final TextEditingController controller;
  final ValueChanged<TextEditingValue> submit;
  final bool Function()? enabled;
  final FocusNode? focus;
  final Widget child;

  @override
  State<ConnectInputTarget> createState() => _TargetState();
}

class _TargetState extends State<ConnectInputTarget> {
  final draft = ValueNotifier<String?>(null);
  String? sessionId;

  @override
  void dispose() {
    draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: draft,
    child: widget.child,
    builder: (context, text, child) => Stack(
      alignment: AlignmentDirectional.centerStart,
      children: [
        child!,
        if (text != null)
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.primary,
                    width: 2,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

class ConnectInputs {
  ConnectInputs(this.bus, this.isCurrent) {
    _unbind = bus.bind('input', _handle, disconnected: _disconnect);
  }

  final ConnectBus bus;
  final bool Function(BuildContext) isCurrent;
  late final VoidCallback _unbind;
  static const _limit = 512;
  static String? sessionAt(FocusNode focus, TextEditingController controller) {
    final context = focus.context;
    if (!focus.hasPrimaryFocus || context == null || !context.mounted) {
      return null;
    }
    final target = context.findAncestorStateOfType<_TargetState>();
    if (target == null ||
        !identical(target.widget.controller, controller) ||
        target.widget.enabled?.call() == false) {
      return null;
    }
    return target.sessionId;
  }

  final _random = Random.secure();
  _TargetState? _target;
  TextEditingController? _controller;
  String? _id, _owner;
  int _revision = 0;
  late TextEditingValue _value;

  void dispose() {
    _unbind();
    expire();
  }

  void expire() {
    _controller?.removeListener(_local);
    _controller = null;
    final target = _target;
    _target = null;
    if (target != null && target.mounted) {
      target.sessionId = null;
      target.draft.value = null;
    }
    final published = _id != null;
    _id = _owner = null;
    if (published) bus.publish('input', null);
  }

  void _disconnect(String device) {
    if (_owner == device) refresh(force: true);
  }

  void _local() => refresh(force: true);

  _TargetState? _focused() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null || !context.mounted || !isCurrent(context)) return null;
    final target = context.findAncestorStateOfType<_TargetState>();
    if (target == null ||
        target.widget.focus?.hasPrimaryFocus == false ||
        target.widget.enabled?.call() == false) {
      return null;
    }
    return target;
  }

  void refresh({bool force = false}) {
    final target = _focused();
    if (!force &&
        target == _target &&
        target?.widget.controller == _controller) {
      return;
    }
    expire();
    if (target == null) return;
    _target = target;
    _controller = target.widget.controller..addListener(_local);
    final value = _controller!.value;
    if (!value.composing.isCollapsed ||
        !_safe(value.text) ||
        !_safe(target.widget.label)) {
      return;
    }
    target.sessionId = _id = List.generate(
      16,
      (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    _revision = 0;
    _value = value.selection.isValid && value.selection.end <= value.text.length
        ? value
        : value.copyWith(
            selection: TextSelection.collapsed(offset: value.text.length),
          );
    _publish();
  }

  void _publish() {
    final field = _target!.widget;
    bus.publish('input', {
      'inputSessionId': _id,
      'fieldType': field.type.name,
      'label': field.label,
      'currentText': _value.text,
      'selection': {
        'base': _value.selection.baseOffset,
        'extent': _value.selection.extentOffset,
      },
      'revision': _revision,
      'maxLength': _limit,
      'submitAction': field.type == ConnectField.text ? 'done' : 'search',
      'isSensitive': false,
      'owner': _owner,
    });
  }

  static bool _safe(String text) =>
      text.length <= _limit &&
      !RegExp(
        r'[\x00-\x1f\x7f]|://|^(?:/|[A-Za-z]:[\\/]|\\\\)|(?:api[_-]?key|token|password|authorization|cookie)\s*[:=]',
        caseSensitive: false,
      ).hasMatch(text) &&
      !text.runes.any((r) => r >= 0xd800 && r <= 0xdfff);

  static bool _offset(String text, Object? index) =>
      index is int &&
      index >= 0 &&
      index <= text.length &&
      (index == text.length || text.codeUnitAt(index) & 0xfc00 != 0xdc00);

  Json _handle(ConnectCommand command) {
    command.check();
    if (bus.blocked ||
        !command.permissions.contains(ConnectPermission.textInput)) {
      throw const ConnectFailure('forbidden');
    }
    final p = command.payload;
    if (command.action == 'input.request') {
      if (p.isNotEmpty) throw const ConnectFailure('invalid');
      refresh();
    }
    final target = _target;
    if (_id == null) throw const ConnectFailure('noInput');
    if (target == null ||
        _focused() != target ||
        target.widget.controller != _controller) {
      expire();
      throw const ConnectFailure('noInput');
    }
    if (!connectCanEdit(command.permissions, target.widget.type.name)) {
      throw const ConnectFailure('forbidden');
    }
    if (_owner != null && _owner != command.deviceId) {
      throw const ConnectFailure('inputBusy');
    }
    if (command.action == 'input.request') return {'revision': _revision};
    if (p['inputSessionId'] != _id ||
        p['revision'] is! int ||
        p['revision'] != _revision) {
      throw const ConnectFailure('stale');
    }
    final result = {'revision': _revision + 1};
    if (command.action == 'input.cancel') {
      if (p.length != 2) throw const ConnectFailure('invalid');
      expire();
      return result;
    }
    if (command.action != 'input.edit' && command.action != 'input.submit') {
      throw const ConnectFailure('unsupported');
    }
    final text = p['text'];
    final selection = p['selection'];
    if (p.length != 4 ||
        text is! String ||
        !_safe(text) ||
        selection is! Map ||
        selection.length != 2 ||
        !_offset(text, selection['base']) ||
        !_offset(text, selection['extent'])) {
      throw const ConnectFailure('invalid');
    }
    _owner = command.deviceId;
    _revision++;
    _value = TextEditingValue(
      text: text,
      selection: TextSelection(
        baseOffset: selection['base'] as int,
        extentOffset: selection['extent'] as int,
      ),
    );
    if (command.action == 'input.submit') {
      expire();
      target.widget.submit(_value);
    } else {
      target.draft.value = text;
      _publish();
    }
    return result;
  }
}
