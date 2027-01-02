part of 'mobile.dart';

extension _Input on _Remote {
  void keyboard() {
    if (input.isEmpty) {
      command('input.request');
      return;
    }
    if (input['owner'] == 'other') {
      error('inputBusy');
      return;
    }
    update(() => editing = true);
  }

  void cancelInput() => cancelSignal.value++;
  Widget editor() => _Editor(
    key: ValueKey((device, input['inputSessionId'])),
    snapshot: input,
    client: c,
    cancel: cancelSignal,
    error: error,
    done: () {
      if (mounted) update(() => editing = false);
    },
  );
}

class _Editor extends StatefulWidget {
  const _Editor({
    super.key,
    required this.snapshot,
    required this.client,
    required this.error,
    required this.cancel,
    required this.done,
  });
  final Json snapshot;
  final ConnectController client;
  final ValueChanged<String> error;
  final VoidCallback done;
  final ValueNotifier<int> cancel;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  final field = TextEditingController();
  final focus = FocusNode();
  Timer? debounce;
  bool cancelled = false;
  bool applying = false, sending = false, dirty = false, submit = false;
  bool visible = true;
  String? rejected;
  int revision = 0, generation = 0;
  Json get v => widget.snapshot;
  // Both the host limit and selection offsets count UTF-16 code units.
  // Keep an oversized paste intact for correction, including emoji clusters.
  int get limit => v['maxLength'] as int;
  String? get problem {
    if (composing) return null;
    if (field.text.length > limit) return '文字过长，请缩短后再发送。';
    if (field.text == rejected) return '请移除网址、文件路径或敏感信息后重试。';
    return null;
  }

  bool get composing =>
      field.value.isComposingRangeValid && !field.value.composing.isCollapsed;
  void receive() {
    generation++;
    debounce?.cancel();
    applying = true;
    dirty = submit = false;
    rejected = null;
    revision = v['revision'];
    final text = v['currentText'] as String;
    final selection = object(v['selection']);
    int offset(String key) =>
        ((selection[key] as int?) ?? text.length).clamp(0, text.length);
    field.value = TextEditingValue(
      text: text,
      selection: TextSelection(
        baseOffset: offset('base'),
        extentOffset: offset('extent'),
      ),
    );
    applying = false;
  }

  @override
  void initState() {
    super.initState();
    receive();
    field.addListener(edit);
    widget.cancel.addListener(cancel);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = ModalRoute.isCurrentOf(context) ?? true;
    if (!current && visible) {
      debounce?.cancel();
      scheduleMicrotask(() {
        if (mounted && !visible) cancel();
      });
    }
    visible = current;
  }

  @override
  void didUpdateWidget(_Editor old) {
    super.didUpdateWidget(old);
    if (v['revision'] > revision) {
      if (v['owner'] == 'mine' && (sending || dirty)) {
        revision = v['revision'];
      } else {
        receive();
      }
    }
  }

  void cancel() {
    if (cancelled) return;
    cancelled = true;
    debounce?.cancel();
    if (!sending) flush();
  }

  void edit() {
    if (applying || cancelled || !visible || submit) return;
    debounce?.cancel();
    dirty = true;
    if (field.text != rejected) rejected = null;
    if (!composing && problem == null) {
      debounce = Timer(const Duration(milliseconds: 160), flush);
    }
  }

  void finish() {
    if (composing || cancelled || submit || !visible || problem != null) return;
    debounce?.cancel();
    setState(() => submit = true);
    flush();
  }

  Future<void> flush() async {
    if (!mounted ||
        sending ||
        (!cancelled &&
            (!visible ||
                composing ||
                problem != null ||
                (!dirty && !submit)))) {
      return;
    }
    final n = generation;
    final finalEdit = submit;
    final closing = cancelled;
    final id = v['inputSessionId'];
    final current = object(widget.client.state['input']);
    if (!widget.client.connected ||
        !widget.client.permissions.contains(ConnectPermission.textInput) ||
        current['inputSessionId'] != id ||
        current['owner'] == 'other' ||
        current['isSensitive'] != false) {
      return;
    }
    final sel = field.selection;
    final text = field.text;
    dirty = false;
    sending = true;
    try {
      final result = await widget.client.send(
        closing
            ? 'input.cancel'
            : finalEdit
            ? 'input.submit'
            : 'input.edit',
        {
          'inputSessionId': id,
          'revision': revision,
          if (!closing) 'text': text,
          if (!closing)
            'selection': {
              'base': sel.isValid ? sel.baseOffset : field.text.length,
              'extent': sel.isValid ? sel.extentOffset : field.text.length,
            },
        },
      );
      if (!mounted || generation != n) return;
      revision = math.max(revision, result['revision'] as int? ?? revision);
      if (finalEdit || closing) {
        cancelled = false;
        submit = false;
        widget.done();
      }
    } catch (e) {
      if (!mounted || generation != n) return;
      final latest = object(widget.client.state['input']);
      if (!widget.client.connected ||
          latest['inputSessionId'] != id ||
          latest['owner'] == 'other' ||
          latest['isSensitive'] != false) {
        return;
      }
      final code = e is ConnectFailure ? e.code : 'failed';
      final invalid = code == 'invalid' && !closing;
      // A rejection does not release the existing lease. Keep the draft and
      // selection editable. A cancel queued behind a failed edit still wins.
      setState(() {
        revision = math.max(revision, latest['revision'] as int? ?? revision);
        if (closing) cancelled = false;
        if (finalEdit) submit = false;
        if (invalid && field.text == text) {
          rejected = text;
          submit = false;
        }
      });
      if (!invalid && !cancelled) widget.error(code);
    } finally {
      sending = false;
      if (mounted &&
          (cancelled || submit || dirty && debounce?.isActive != true)) {
        scheduleMicrotask(flush);
      }
    }
  }

  @override
  void dispose() {
    debounce?.cancel();
    widget.cancel.removeListener(cancel);
    field.dispose();
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final search = v['submitAction'] == 'search';
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: field,
      builder: (context, value, _) => Column(
        children: [
          Text(
            _join([context.tr('电视输入'), widget.client.device?.name]),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 20),
          TextField(
            autofocus: true,
            focusNode: focus,
            controller: field,
            readOnly: submit,
            textInputAction: search
                ? TextInputAction.search
                : TextInputAction.done,
            onEditingComplete: finish,
            decoration: InputDecoration(
              labelText: context.tr(v['label'] ?? '电视输入'),
              counterText: '${value.text.length}/$limit',
              errorText: problem == null ? null : context.tr(problem!),
              errorMaxLines: 4,
              suffixIcon: IconButton(
                tooltip: context.tr('清空'),
                onPressed: submit ? null : field.clear,
                icon: const Icon(Icons.clear),
              ),
            ),
          ),
          Wrap(
            spacing: 20,
            children: [
              TextButton(onPressed: cancel, child: Text(context.tr("取消"))),
              FilledButton(
                onPressed: submit || problem != null ? null : finish,
                child: Text(context.tr(search ? '搜索' : '完成')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
