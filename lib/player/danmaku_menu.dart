import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../core/state.dart';
import '../l10n/strings.dart';
import '../ui/tv_mode.dart';
import '../ui/connect/input.dart';
import '../ui/connect/navigation.dart';
import 'playback_danmaku.dart';
import 'player_page_menu_sheet.dart';

// Only the ID and occurrence identify a row. Its last position is a fallback
// for the remote when a search removes that row.
class _ChoiceKey extends ValueKey<(String, int)> {
  const _ChoiceKey(super.value, this.position);

  final int position;
}

class DanmakuMenu extends StatelessWidget {
  const DanmakuMenu({
    super.key,
    required this.controller,
    required this.appleTv,
  });

  final PlaybackDanmaku controller;
  final bool appleTv;
  static const _searchKey = ValueKey('danmaku-search');

  Future<Uint8List?> _pickFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xml', 'json'],
      withData: true,
    );
    return result?.files.single.bytes;
  }

  void _revealTvFocus(BuildContext context) {
    if (!TvMode.of(context)) return;
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null ||
        !focused.mounted ||
        Scrollable.maybeOf(focused) != Scrollable.of(context)) {
      return;
    }
    Key? rowKey(BuildContext? row) =>
        row?.findAncestorWidgetOfExactType<ListTile>()?.key;
    final key = rowKey(focused);
    final count = controller.choices.length;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return;
      final current = FocusManager.instance.primaryFocus;
      if (focused.mounted) {
        // Keyed results can move without triggering a focus change.
        if (current?.context == focused) {
          focused.findRenderObject()?.showOnScreen();
        }
        return;
      }
      if (key is! _ChoiceKey ||
          (current != null && current is! FocusScopeNode)) {
        return;
      }
      final group = Focus.maybeOf(
        context,
        scopeOk: true,
        createDependency: false,
      );
      final position = count == 0 ? null : key.position.clamp(0, count - 1);
      final target = group?.traversalDescendants.where((node) {
        final candidate = rowKey(node.context);
        return position == null
            ? candidate == _searchKey
            : candidate is _ChoiceKey && candidate.position == position;
      }).firstOrNull;
      if (target != null) tvRequestFocus(target, alignment: .5);
    });
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    child: ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        _revealTvFocus(context);
        final selected = controller.selectedChoice;
        final manual = controller.requiresKeyword;
        final occurrences = <String, int>{};
        Key choiceKey(Json choice, int position) {
          final id = string(choice['id']);
          final occurrence = occurrences[id] ?? 0;
          occurrences[id] = occurrence + 1;
          return _ChoiceKey((id, occurrence), position);
        }

        return ConnectNavigationArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (controller.loading) const LinearProgressIndicator(),
              if (controller.error case final error?)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(switch (error) {
                    ApiException(status: 404) => context.tr(
                      '服务器未提供此视频的弹幕，可导入 XML 或更换来源。',
                    ),
                    PersistenceError() => context.tr('设置保存失败'),
                    _ => readableError(error, context.strings),
                  }),
                ),
              ListTile(
                title: Text(
                  context.tr('{0} 条弹幕', [controller.comments.length]),
                ),
                subtitle: Text(
                  selected == null
                      ? context.tr(manual ? '未匹配的文件不会自动搜索弹幕。' : '服务器插件 / 当前导入')
                      : '${selected['episode']} · ${selected['title']}',
                ),
              ),
              if (!manual || selected != null)
                ListTile(
                  key: const ValueKey('danmaku-reload'),
                  title: Text(context.tr('重新获取弹幕')),
                  leading: const Icon(CupertinoIcons.arrow_clockwise),
                  onTap: manual
                      ? () => controller.load(choice: selected)
                      : controller.load,
                ),
              ListTile(
                key: _searchKey,
                title: Text(context.tr('搜索自定义 API 来源')),
                leading: const Icon(CupertinoIcons.search),
                onTap: manual
                    ? () => controller.searchWithPrompt(() async {
                        final value = await showPlaybackDialog<String>(
                          context,
                          const _KeywordDialog(),
                        );
                        if (!context.mounted ||
                            ModalRoute.isCurrentOf(context) != true) {
                          return null;
                        }
                        return value;
                      })
                    : () => controller.load(search: true),
              ),
              if (!appleTv)
                ConnectPhysicalOnly(
                  child: ListTile(
                    key: const ValueKey('danmaku-import'),
                    title: Text(context.tr('导入 XML 文件')),
                    leading: const Icon(CupertinoIcons.folder),
                    onTap: () => controller.importFile(
                      _pickFile,
                      menuCurrent: () =>
                          context.mounted &&
                          ModalRoute.isCurrentOf(context) == true,
                    ),
                  ),
                ),
              for (final (position, choice) in controller.choices.indexed)
                ListTile(
                  key: choiceKey(choice, position),
                  title: Text(string(choice['episode'])),
                  subtitle: Text(string(choice['title'])),
                  trailing: choice['id'] == selected?['id']
                      ? const Icon(CupertinoIcons.checkmark)
                      : null,
                  onTap: () => controller.load(choice: choice),
                ),
            ],
          ),
        );
      },
    ),
  );
}

class _KeywordDialog extends StatefulWidget {
  const _KeywordDialog();

  @override
  State<_KeywordDialog> createState() => _KeywordDialogState();
}

class _KeywordDialogState extends State<_KeywordDialog> {
  final confirm = FocusNode();
  final cancel = FocusNode();
  final controller = TextEditingController();
  String keyword = '';

  @override
  void dispose() {
    controller.dispose();
    confirm.dispose();
    cancel.dispose();
    super.dispose();
  }

  void focusAction() {
    final target = keyword.isEmpty ? cancel : confirm;
    if (target.canRequestFocus) {
      target.requestFocus();
      return;
    }
    // A TV input method can send Done or Down together with its last edit.
    // Wait for the newly enabled confirmation button to join traversal.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        (keyword.isEmpty ? cancel : confirm).requestFocus();
      }
    });
  }

  @override
  Widget build(BuildContext context) => ConnectNavigationArea(
    child: AlertDialog(
      scrollable: true,
      title: Text(context.tr('搜索自定义 API 来源')),
      content: SizedBox(
        width: 420,
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.arrowDown): focusAction,
          },
          child: ConnectInputTarget(
            type: ConnectField.danmaku,
            controller: controller,
            label: context.tr('弹幕搜索关键词'),
            submit: (value) {
              if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
              controller.value = value;
              setState(() => keyword = value.text.trim());
              focusAction();
            },
            child: TextField(
              controller: controller,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: context.tr('弹幕搜索关键词'),
                helperText: context.tr('确认搜索后，关键词会发送至自定义弹幕 API。'),
                helperMaxLines: 4,
              ),
              onChanged: (text) => setState(() => keyword = text.trim()),
              onSubmitted: (_) => focusAction(),
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          focusNode: cancel,
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr('取消')),
        ),
        FilledButton(
          focusNode: confirm,
          onPressed: keyword.isEmpty
              ? null
              : () => Navigator.pop(context, keyword),
          child: Text(context.tr('搜索')),
        ),
      ],
    ),
  );
}
