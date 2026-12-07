import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/client_identity.dart';
import '../core/models.dart';
import '../core/state.dart';
import 'components.dart';
import 'disconnected_page.dart';
import 'theme.dart';
import 'tv_mode.dart';

class ServersPage extends StatelessWidget {
  final void Function(Server) open;
  final double bottomInset;
  const ServersPage({super.key, this.bottomInset = 0, required this.open});
  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(context, (s) => (s.active, s.revision))!;
    if (app.servers.isEmpty) {
      return DisconnectedPage(
        tab: DisconnectedTab.servers,
        bottomInset: bottomInset,
        onAdd: ServerForm.show,
      );
    }
    return Column(
      children: [
        serverPageTitle(context, app.servers.length, ServerForm.show),
        Expanded(
          child: ReorderableListView.builder(
            padding: EdgeInsets.fromLTRB(20, 4, 20, bottomInset + 12),
            itemCount: app.servers.length,
            onReorderItem: (oldIndex, newIndex) async {
              final next = [...app.servers];
              final server = next.removeAt(oldIndex);
              next.insert(newIndex, server);
              try {
                await app.saveServers(next);
              } catch (_) {
                if (context.mounted) {
                  toast(context, context.tr('保存排序失败，请重试'));
                }
              }
            },
            itemBuilder: (context, index) {
              final server = app.servers[index];
              return Padding(
                key: ValueKey(server.id),
                padding: const EdgeInsets.only(bottom: 16),
                child: Glass(
                  effect: GlassEffect.scrolling,
                  accentSurface: true,
                  padding: EdgeInsets.zero,
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
                    leading: ServerIcon(server.protocol),
                    title: Text(
                      server.name,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        '${server.label} · ${server.userName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    trailing: Builder(
                      builder: (trigger) => IconButton(
                        tooltip: context.tr('服务器操作'),
                        icon: const Icon(CupertinoIcons.ellipsis),
                        onPressed: () =>
                            serverMenu(context, app, server, trigger),
                      ),
                    ),
                    onTap: () {
                      app.select(server);
                      open(server);
                    },
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class ServerIcon extends StatelessWidget {
  final String protocol;
  const ServerIcon(this.protocol, {super.key});
  @override
  Widget build(BuildContext context) => Container(
    width: 48,
    height: 48,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(16),
      gradient: LinearGradient(
        colors: protocol == 'emby'
            ? [const Color(0xff72ce7b), const Color(0xff22a760)]
            : [const Color(0xff9676e8), const Color(0xff42a5e9)],
      ),
    ),
    child: Icon(
      protocol == 'emby' ? CupertinoIcons.play_fill : CupertinoIcons.triangle,
      color: Colors.white,
      size: 27,
    ),
  );
}

Future<void> serverMenu(
  BuildContext context,
  AppState app,
  Server server,
  BuildContext trigger,
) => sheet(
  context,
  Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      SheetHeader(server.name),
      Builder(
        builder: (editTrigger) => ListTile(
          leading: const Icon(CupertinoIcons.pencil),
          title: Text(context.tr('编辑服务器')),
          onTap: () {
            Navigator.pop(editTrigger);
            ServerForm.show(context, existing: server, trigger: editTrigger);
          },
        ),
      ),
      ListTile(
        leading: const Icon(CupertinoIcons.trash, color: Colors.red),
        title: Text(context.tr('删除连接'), style: TextStyle(color: Colors.red)),
        onTap: () async {
          Navigator.pop(context);
          final confirmed = await showDialog<bool>(
            context: context,
            animationStyle: TvMode.animationStyleOf(context),
            barrierDismissible: false,
            builder: (context) => GlassConfirmation(
              title: Text(context.tr('删除服务器连接？')),
              content: Text(
                context.tr('将从此设备移除「{0}」及其登录信息。服务器中的媒体会保留。', [server.name]),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(context.tr('取消')),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(
                    context.tr('删除'),
                    style: TextStyle(color: Colors.red),
                  ),
                ),
              ],
            ),
          );
          if (confirmed == true) {
            try {
              await app.saveServers(
                app.servers.where((s) => s.id != server.id).toList(),
              );
            } catch (_) {
              if (context.mounted) toast(context, context.tr('删除失败，请重试'));
            }
          }
        },
      ),
      const SizedBox(height: 18),
    ],
  ),
  trigger: trigger,
);

class ServerForm extends StatefulWidget {
  final Server? existing;
  final bool loginAsNewDevice;
  static Future<void> show(
    BuildContext context, {
    Server? existing,
    bool loginAsNewDevice = false,
    BuildContext? trigger,
  }) async {
    final editor = ServerForm(
      existing: existing,
      loginAsNewDevice: loginAsNewDevice,
    );
    if (TvMode.of(context)) {
      await Navigator.of(context)
          .push<void>(MaterialPageRoute(builder: (_) => editor));
    } else {
      await sheet<void>(
        context,
        editor,
        trigger: trigger,
        effect: GlassEffect.panel,
      );
    }
  }

  const ServerForm({super.key, this.existing, this.loginAsNewDevice = false});
  @override
  State<ServerForm> createState() => _ServerFormState();
}

class _ServerFormState extends State<ServerForm> {
  final form = GlobalKey<FormState>();
  late final name = TextEditingController(text: widget.existing?.name);
  late final address = TextEditingController(text: widget.existing?.address);
  late final username = TextEditingController(text: widget.existing?.userName);
  final password = TextEditingController();
  late String protocol = widget.existing?.protocol ?? 'jellyfin';
  bool busy = false, register = false, obscure = true;
  Object? error;
  final scope = RequestScope();
  @override
  void dispose() {
    scope.cancel();
    name.dispose();
    address.dispose();
    username.dispose();
    password.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (!form.currentState!.validate() || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await AppScope.of(context).connect(
        name: name.text,
        address: address.text,
        protocol: protocol,
        username: username.text.trim(),
        password: password.text,
        scope: scope,
        existing: widget.existing,
        registerDevice: register || widget.loginAsNewDevice,
      );
      if (mounted && !scope.cancelled) Navigator.pop(context);
    } catch (e) {
      if (mounted && !scope.cancelled) {
        setState(() {
          error = e;
          busy = false;
        });
      }
    }
  }

  Widget _field({
    required TextEditingController controller,
    required InputDecoration decoration,
    TextInputType? keyboardType,
    bool obscureText = false,
    FormFieldValidator<String>? validator,
    ValueChanged<String>? onSubmitted,
  }) {
    final tv = TvMode.of(context);
    final field = TextFormField(
      controller: controller,
      enabled: !busy,
      keyboardType: keyboardType,
      obscureText: obscureText,
      autocorrect: keyboardType != TextInputType.url && controller != username,
      decoration: decoration,
      validator: validator,
      onFieldSubmitted: onSubmitted,
    );
    if (!tv) return field;
    return TvKeyboardTarget(
      label: decoration.labelText!,
      controller: controller,
      enabled: !busy,
      keyboardType: keyboardType,
      obscureText: obscureText,
      child: field,
    );
  }

  String get _title =>
      widget.existing == null ? context.tr('添加服务器') : context.tr('编辑服务器');

  Widget _protocolSelector() => Row(
    children: [
      for (final entry in const {
        'jellyfin': 'Jellyfin',
        'emby': 'Emby',
      }.entries) ...[
        if (entry.key == 'emby') const SizedBox(width: 8),
        Expanded(
          child: GlassOptionButton(
            entry.value,
            selected: protocol == entry.key,
            autofocus: TvMode.of(context) && protocol == entry.key,
            onPressed: busy ? null : () => setState(() => protocol = entry.key),
          ),
        ),
      ],
    ],
  );

  Widget _connectionFields() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _field(
        controller: name,
        decoration: InputDecoration(
          prefixIcon: const Icon(CupertinoIcons.tag, size: 19),
          labelText: context.tr('名称'),
          hintText: context.tr('我的媒体服务器'),
        ),
      ),
      const SizedBox(height: 18),
      _field(
        controller: address,
        keyboardType: TextInputType.url,
        decoration: InputDecoration(
          prefixIcon: const Icon(CupertinoIcons.link, size: 19),
          labelText: context.tr('服务器地址'),
          hintText: 'https://media.example.com',
        ),
        validator: (s) {
          try {
            normalizeAddress(s ?? '');
            return null;
          } catch (_) {
            return context.tr('请输入有效的服务器地址');
          }
        },
      ),
      const SizedBox(height: 16),
      _field(
        controller: username,
        decoration: InputDecoration(
          prefixIcon: const Icon(CupertinoIcons.person, size: 19),
          labelText: context.tr('用户名'),
        ),
        validator: (s) =>
            s == null || s.trim().isEmpty ? context.tr('请输入用户名') : null,
      ),
      const SizedBox(height: 16),
      _field(
        controller: password,
        obscureText: obscure,
        decoration: InputDecoration(
          prefixIcon: const Icon(CupertinoIcons.lock, size: 19),
          labelText: context.tr('密码'),
          suffixIcon: TvMode.of(context)
              ? null
              : IconButton(
                  tooltip: obscure ? context.tr('显示密码') : context.tr('隐藏密码'),
                  icon: Icon(
                    obscure ? CupertinoIcons.eye : CupertinoIcons.eye_slash,
                  ),
                  onPressed: () => setState(() => obscure = !obscure),
                ),
        ),
        onSubmitted: (_) => submit(),
      ),
      if (widget.existing?.importedSession == true || widget.loginAsNewDevice)
        Text(context.tr('本次登录将为此设备创建独立会话。'))
      else if (widget.existing != null)
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: register,
          onChanged: busy ? null : (v) => setState(() => register = v!),
          title: Text(
            context.tr('重新登记此服务器的登录设备'),
            style: TextStyle(fontSize: 13),
          ),
        ),
      const SizedBox(height: 16),
      Text(
        context.tr('使用 {0} {1} 连接。密码仅用于本次登录，不会保存。', [
          ClientIdentity.name,
          ClientIdentity.version,
        ]),
        style: TextStyle(
          color: secondaryText(context),
          fontSize: 12,
          height: 1.6,
        ),
      ),
      if (error != null)
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Text(
            readableError(error!, context.strings),
            style: const TextStyle(color: Colors.red),
          ),
        ),
      const SizedBox(height: 22),
      if (TvMode.of(context))
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: _submitButton(),
        )
      else
        _submitButton(),
    ],
  );

  Widget _submitButton() => FilledButton(
    onPressed: busy ? null : submit,
    child: busy
        ? const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Text(
            widget.existing == null
                ? context.tr('连接服务器')
                : context.tr('重新登录并保存'),
          ),
  );

  Widget _tvLayout() => Scaffold(
    body: Ambient(
      child: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1280),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 600;
                final heading = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        _title,
                        style: Theme.of(context).textTheme.headlineLarge,
                      ),
                    ),
                    const SizedBox(height: 20),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 320),
                      child: _protocolSelector(),
                    ),
                  ],
                );
                final panel = Glass(
                  effect: GlassEffect.surface,
                  child: _connectionFields(),
                );
                return SingleChildScrollView(
                  padding: EdgeInsets.symmetric(
                    horizontal: (constraints.maxWidth * .05).clamp(16.0, 64.0),
                    vertical: wide ? 28 : 16,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextButton.icon(
                        onPressed: () => Navigator.maybePop(context),
                        icon: const BackButtonIcon(),
                        label: Text(
                          MaterialLocalizations.of(context).backButtonTooltip,
                        ),
                      ),
                      const SizedBox(height: 18),
                      if (wide)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 2, child: heading),
                            const SizedBox(width: 32),
                            Expanded(flex: 3, child: panel),
                          ],
                        )
                      else ...[
                        heading,
                        const SizedBox(height: 20),
                        panel,
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (TvMode.of(context)) {
      return Form(
        key: form,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) scope.cancel();
        },
        child: _tvLayout(),
      );
    }
    return SingleChildScrollView(
      child: Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetHeader(_title),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 0, 22, 22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _protocolSelector(),
                  const SizedBox(height: 18),
                  _connectionFields(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
