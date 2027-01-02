part of 'servers.dart';

Future<void> _renameFileSource(
  BuildContext context,
  AppState app,
  Server server,
) async {
  final editor = _SourceRename(server.name);
  final name = TvMode.of(context)
      ? await Navigator.of(context)
            .push<String>(MaterialPageRoute(builder: (_) => editor))
      : await sheet<String>(context, editor, effect: GlassEffect.panel);
  if (name == null ||
      name == server.name ||
      !context.mounted ||
      !app.servers.contains(server)) {
    return;
  }
  try {
    await app.saveServers([
      for (final item in app.servers)
        if (item == server) item.renamed(name) else item,
    ]);
  } catch (_) {
    if (context.mounted) toast(context, context.tr('服务器连接保存失败'));
  }
}

class _SourceRename extends StatefulWidget {
  const _SourceRename(this.name);
  final String name;
  @override
  State<_SourceRename> createState() => _SourceRenameState();
}

class _SourceRenameState extends State<_SourceRename> {
  late final name = TextEditingController(text: widget.name);
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _ServerPanel(
    title: context.tr('重命名'),
    focusField: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SourceField(name, '名称'),
        ValueListenableBuilder(
          valueListenable: name,
          builder: (context, value, _) => FilledButton(
            onPressed: value.text.trim().isEmpty
                ? null
                : () => Navigator.pop(context, value.text.trim()),
            child: Text(context.tr('保存')),
          ),
        ),
      ],
    ),
  );
}

class _SourceField extends StatelessWidget {
  const _SourceField(
    this.controller,
    this.label, {
    this.enabled = true,
    this.hint,
    this.secret = false,
    this.type,
  });
  final TextEditingController controller;
  final String label;
  final String? hint;
  final bool enabled, secret;
  final TextInputType? type;
  @override
  Widget build(BuildContext context) {
    final title = context.tr(label);
    final input = TextField(
      enabled: enabled,
      controller: controller,
      keyboardType: type,
      obscureText: secret,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      decoration: InputDecoration(labelText: title, hintText: hint),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: TvMode.of(context)
          ? TvKeyboardTarget(
              label: title,
              controller: controller,
              enabled: enabled,
              keyboardType: type,
              obscureText: secret,
              sensitive: secret,
              child: input,
            )
          : input,
    );
  }
}

enum _Operation { shares, test, save }

class FileServerForm extends StatefulWidget {
  const FileServerForm({super.key, required this.smb, this.existing});
  final bool smb;
  final Server? existing;
  @override
  State<FileServerForm> createState() => _FileServerFormState();
}

class _FileServerFormState extends State<FileServerForm> {
  FileConnection? get old => widget.existing?.fileSource;
  late final name = TextEditingController(text: widget.existing?.name);
  late final address = TextEditingController(
    text: widget.smb ? old?.host : old?.address,
  );
  late final port = TextEditingController(
    text: widget.smb ? (old?.port ?? 445).toString() : '',
  );
  late final share = TextEditingController(text: old?.share);
  late final root = TextEditingController(text: old?.root);
  late final username = TextEditingController(text: old?.username);
  late final domain = TextEditingController(text: old?.domain);
  final password = TextEditingController();
  late final timeout = TextEditingController(
    text: (old?.timeoutSeconds ?? 20).toString(),
  );
  late bool guest = widget.smb && (old?.guest ?? false),
      signing = old?.signing ?? false,
      encryption = old?.encryption ?? false;
  late bool advanced =
      signing || encryption || (old?.timeoutSeconds ?? 20) != 20;
  late bool canReuse = old?.password.isNotEmpty == true && !guest;
  late bool reuse = canReuse;
  final focus = {for (final op in _Operation.values) op: FocusNode()};
  final statusKey = GlobalKey();
  _Operation? operation;
  RequestScope? pending;
  String? message;
  bool success = false;
  bool get busy => pending != null;
  late final identity = [address, port, share, root, username, domain];
  late final fields = [...identity, password, timeout, name];

  @override
  void initState() {
    super.initState();
    for (final field in fields) {
      var text = field.text;
      field.addListener(() {
        if (text == field.text) return;
        text = field.text;
        if (identity.contains(field)) {
          canReuse = reuse = false;
          if (field == address ||
              field == port ||
              field == username ||
              field == domain) {
            password.clear();
          }
        }
        setState(() => message = null);
      });
    }
  }

  @override
  void dispose() {
    pending?.cancel();
    for (final field in fields) {
      field.dispose();
    }
    for (final node in focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  FileConnection connection() {
    FileConnection create(String secret) {
      final seconds = int.tryParse(timeout.text.trim()) ?? -1;
      if (seconds < 1 || seconds > 300) {
        throw const _InputError('超时应为 1 到 300 秒');
      }
      if (!widget.smb) {
        if (username.text.trim().isEmpty && secret.isNotEmpty) {
          throw const _InputError('请输入用户名');
        }
        return FileConnection.webDav(
          address: address.text.trim(),
          root: root.text.trim(),
          username: username.text.trim(),
          password: secret,
          timeoutSeconds: seconds,
        );
      }
      return FileConnection.smb(
        host: address.text.trim(),
        port: int.tryParse(port.text.trim()) ?? -1,
        share: share.text.trim(),
        root: root.text.trim(),
        username: guest ? '' : username.text.trim(),
        domain: guest ? '' : domain.text.trim(),
        password: guest ? '' : secret,
        guest: guest,
        signing: signing,
        encryption: encryption,
        timeoutSeconds: seconds,
      );
    }

    final draft = create(password.text);
    if (reuse && old != null) {
      if (!draft.sameLocation(old!) ||
          signing != old!.signing ||
          encryption != old!.encryption) {
        throw const _InputError('请重新输入密码');
      }
      return create(old!.password);
    }
    return draft;
  }

  Future<bool> confirmReplacement() async {
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return false;
    return await showDialog<bool>(
              context: context,
              animationStyle: TvMode.animationStyleOf(context),
              builder: (dialog) => GlassConfirmation(
                scrollAll:
                    MediaQuery.sizeOf(dialog).height <
                    MediaQuery.textScalerOf(dialog).scale(300),
                title: Text(context.tr('替换媒体源？')),
                content: Text(
                  context.tr(
                    '位置或账号已更改。保存后会清除原媒体源的本地媒体库和播放记录。共享图片缓存中属于原连接的图片也会一并清除。远程文件会保留。',
                  ),
                ),
                actions: [
                  GlassActionButton(
                    autofocus: true,
                    onPressed: () => Navigator.pop(dialog, false),
                    label: Text(context.tr('取消')),
                  ),
                  GlassActionButton(
                    onPressed: () => Navigator.pop(dialog, true),
                    label: Text(context.tr('替换媒体源')),
                  ),
                ],
              ),
            ) ==
            true &&
        mounted &&
        ModalRoute.isCurrentOf(context) == true;
  }

  Future<void> run(_Operation op) async {
    if (busy) return;
    final app = AppScope.read(context);
    final scope = RequestScope();
    bool current() =>
        mounted && !scope.cancelled && ModalRoute.isCurrentOf(context) == true;
    Future<bool> approve(String origin) async =>
        current() && await confirmHttp(context, origin) && current();
    setState(() {
      pending = scope;
      operation = op;
      message = null;
      success = false;
    });
    try {
      if (widget.existing != null && !app.servers.contains(widget.existing)) {
        throw const _InputError('本机服务器列表已改变，请重新预览');
      }
      if (widget.smb && !guest && username.text.trim().isEmpty) {
        throw const _InputError('请输入用户名');
      }
      final source = connection();
      if (widget.smb && op != _Operation.shares && source.share.isEmpty) {
        throw const _InputError('请输入共享名');
      }
      switch (op) {
        case _Operation.save:
          final saved = await app.saveFileServer(
            name: name.text.trim().isEmpty ? source.host : name.text.trim(),
            connection: source,
            scope: scope,
            existing: widget.existing,
            confirmHttp: approve,
            confirmReplace: confirmReplacement,
          );
          if (mounted && current()) Navigator.pop(context, saved);
        case _Operation.test:
          await app.testFileServer(source, scope, confirmHttp: approve);
          if (current()) {
            success = true;
            message = '连接成功';
          }
        case _Operation.shares:
          final choices = await app.listFileShares(source, scope);
          if (!mounted || !current()) return;
          if (choices.isEmpty) throw const _InputError('未找到共享，请手动输入共享名');
          final result = await sheet<String>(
            context,
            Builder(
              builder: (dialog) => SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SheetHeader(context.tr('选择共享')),
                    for (final choice in choices)
                      _serverAction(
                        dialog,
                        leading: const Icon(CupertinoIcons.folder),
                        title: Text(choice),
                        autofocus: choice == choices.first,
                        onTap: () => Navigator.pop(dialog, choice),
                      ),
                  ],
                ),
              ),
            ),
          );
          if (current() && result != null && result != share.text) {
            share.text = result;
            root.clear();
          }
      }
    } on Cancelled {
      // The user backed out of a prompt or closed the editor.
    } catch (error) {
      if (current()) {
        if (error is _InputError && error.key == '超时应为 1 到 300 秒') {
          advanced = true;
        }
        message = switch (error) {
          FileFailure() => error.message,
          _InputError() => error.key,
          PersistenceError() => '服务器连接保存失败',
          _ => '连接失败，请检查服务器地址和网络后重试',
        };
      }
    } finally {
      scope.cancel();
      if (mounted) {
        setState(() => pending = null);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || ModalRoute.isCurrentOf(context) != true || busy) {
            return;
          }
          if (TvMode.of(context)) tvRequestFocus(focus[op]!);
          final status = statusKey.currentContext;
          if (status != null && !TvMode.of(context)) {
            Scrollable.ensureVisible(status, alignment: .5);
          }
        });
      }
    }
  }

  Widget toggle(
    String label,
    bool value,
    ValueChanged<bool> change, {
    bool credentials = false,
  }) => CheckboxListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(context.tr(label)),
    value: value,
    onChanged: busy
        ? null
        : (v) => setState(() {
            message = null;
            if (!credentials) canReuse = reuse = false;
            change(v!);
          }),
  );

  Widget action(_Operation op, String label) {
    final active = operation == op;
    final cancel = busy && active;
    final child = Text(context.tr(cancel ? '取消' : label));
    final pressed = busy ? (active ? pending!.cancel : null) : () => run(op);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (active && (message != null || busy))
          Padding(
            key: statusKey,
            padding: const EdgeInsets.only(bottom: 12),
            child: Semantics(
              liveRegion: true,
              child: Text(
                context.tr(message ?? '正在测试连接…'),
                style: TextStyle(
                  color: busy || success
                      ? null
                      : Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          ),
        if (op == _Operation.save)
          FilledButton(focusNode: focus[op], onPressed: pressed, child: child)
        else
          OutlinedButton(
            focusNode: focus[op],
            onPressed: pressed,
            child: child,
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final kind = widget.smb ? 'SMB' : 'WebDAV';
    return PopScope<Server>(
      onPopInvokedWithResult: (popped, _) {
        if (popped) pending?.cancel();
      },
      child: _ServerPanel(
        title: widget.existing == null
            ? kind
            : '${context.tr('编辑服务器')} · $kind',
        focusField: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SourceField(name, '名称', enabled: !busy, hint: kind),
            _SourceField(
              address,
              widget.smb ? '主机' : '服务器地址',
              enabled: !busy,
              type: TextInputType.url,
              hint: widget.smb ? 'nas.local' : 'https://nas.example.com/dav/',
            ),
            if (widget.smb) ...[
              _SourceField(
                port,
                '端口',
                enabled: !busy,
                type: TextInputType.number,
              ),
              toggle('访客', guest, (value) {
                guest = value;
                if (guest) {
                  signing = false;
                  encryption = false;
                }
                password.clear();
              }),
              if (!guest) _SourceField(domain, '域（可选）', enabled: !busy),
            ],
            if (!guest) ...[
              _SourceField(username, '用户名', enabled: !busy),
              if (canReuse)
                toggle('使用已保存的密码', reuse, (v) {
                  reuse = v;
                  password.clear();
                }, credentials: true),
              if (!reuse)
                _SourceField(password, '密码', enabled: !busy, secret: true),
            ],
            if (widget.smb) ...[
              _SourceField(share, '共享名', enabled: !busy),
              action(_Operation.shares, '列出共享'),
              const SizedBox(height: 16),
            ],
            _SourceField(root, '根目录（可选）', hint: 'Movies/2024', enabled: !busy),
            Semantics(
              expanded: advanced,
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.tr('高级设置')),
                trailing: Icon(
                  advanced
                      ? CupertinoIcons.chevron_up
                      : CupertinoIcons.chevron_down,
                  size: 18,
                ),
                enabled: !busy,
                onTap: () => setState(() => advanced = !advanced),
              ),
            ),
            if (advanced) ...[
              if (widget.smb && !guest) ...[
                toggle('要求 SMB 签名', signing, (v) => signing = v),
                toggle('要求 SMB 加密', encryption, (v) => encryption = v),
                const SizedBox(height: 12),
              ],
              _SourceField(
                timeout,
                '超时（秒）',
                enabled: !busy,
                type: TextInputType.number,
              ),
            ],
            Text(
              context.tr('连接信息和凭据保存在本机安全存储中，不参与备份同步。'),
              style: TextStyle(color: secondaryText(context)),
            ),
            const SizedBox(height: 16),
            action(_Operation.test, '测试连接'),
            const SizedBox(height: 10),
            action(_Operation.save, '保存并连接'),
          ],
        ),
      ),
    );
  }
}

class _InputError implements Exception {
  const _InputError(this.key);
  final String key;
}

class _SavedSourceTest extends StatefulWidget {
  const _SavedSourceTest(this.server);
  final Server server;
  @override
  State<_SavedSourceTest> createState() => _SavedSourceTestState();
}

class _SavedSourceTestState extends State<_SavedSourceTest> {
  RequestScope? pending;
  String? status;

  @override
  void dispose() {
    pending?.cancel();
    super.dispose();
  }

  Future<void> test() async {
    if (pending != null) return;
    final app = AppScope.read(context);
    if (!app.servers.contains(widget.server)) {
      setState(() => status = '本机服务器列表已改变，请重新预览');
      return;
    }
    final scope = RequestScope();
    setState(() {
      pending = scope;
      status = '正在测试连接…';
    });
    String? result;
    try {
      await app.testFileServer(
        widget.server.fileSource!,
        scope,
        confirmHttp: (origin) async =>
            mounted &&
            ModalRoute.isCurrentOf(context) == true &&
            await confirmHttp(context, origin),
      );
      result = '连接成功';
    } on Cancelled {
      result = null;
    } on FileFailure catch (error) {
      result = error.message;
    } catch (_) {
      result = '连接失败，请检查服务器地址和网络后重试';
    } finally {
      scope.cancel();
      if (mounted) {
        setState(() {
          pending = null;
          status = app.servers.contains(widget.server) ? result : null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => _serverAction(
    context,
    leading: const Icon(CupertinoIcons.arrow_clockwise),
    title: Text(context.tr(pending == null ? '测试连接' : '取消')),
    subtitle: status == null
        ? null
        : Semantics(liveRegion: true, child: Text(context.tr(status!))),
    onTap: pending?.cancel ?? test,
  );
}
