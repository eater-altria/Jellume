import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/client_identity.dart';
import '../core/models.dart';
import '../core/state.dart';
import 'components.dart';
import 'theme.dart';

class ServersPage extends StatelessWidget {
  final void Function(Server) open;
  const ServersPage({super.key, required this.open});
  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(context, (s) => (s.active, s.revision))!;
    return Column(
      children: [
        PageTitle(
          context.tr('服务器'),
          subtitle: context.tr('{0} 个连接 · 你的私人媒体世界', [app.servers.length]),
          actions: [
            IconButton(
              tooltip: context.tr('添加服务器'),
              onPressed: () => ServerForm.show(context),
              icon: const Icon(CupertinoIcons.plus_circle),
            ),
          ],
        ),
        Expanded(
          child: app.servers.isEmpty
              ? SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(22, 30, 22, 30),
                    child: Glass(
                      effect: GlassEffect.scrolling,
                      prominent: true,
                      child: Column(
                        children: [
                          Container(
                            width: 82,
                            height: 82,
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.surfaceTint
                                  .withValues(alpha: .09),
                              borderRadius: BorderRadius.circular(25),
                            ),
                            child: Icon(
                              CupertinoIcons.square_stack_3d_up,
                              size: 40,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                          const SizedBox(height: 26),
                          Text(
                            context.tr('连接你的媒体世界'),
                            style: TextStyle(
                              fontSize: 25,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            context.tr(
                              '添加 Jellyfin 或 Emby 服务器，\n让喜爱的电影与剧集，随时触手可及。',
                            ),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              height: 1.8,
                              color: secondaryText(context),
                            ),
                          ),
                          const SizedBox(height: 28),
                          FilledButton.icon(
                            onPressed: () => ServerForm.show(context),
                            icon: const Icon(CupertinoIcons.plus, size: 18),
                            label: Text(context.tr('添加服务器')),
                          ),
                          const SizedBox(height: 18),
                          Text(
                            context.tr('支持反向代理与多个账号'),
                            style: TextStyle(
                              fontSize: 12,
                              color: secondaryText(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : ReorderableListView.builder(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 120),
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
                          trailing: IconButton(
                            tooltip: context.tr('服务器操作'),
                            icon: const Icon(CupertinoIcons.ellipsis),
                            onPressed: () => serverMenu(context, app, server),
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

Future<void> serverMenu(BuildContext context, AppState app, Server server) =>
    sheet(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetHeader(server.name),
          ListTile(
            leading: const Icon(CupertinoIcons.pencil),
            title: Text(context.tr('编辑服务器')),
            onTap: () {
              Navigator.pop(context);
              ServerForm.show(context, existing: server);
            },
          ),
          ListTile(
            leading: const Icon(CupertinoIcons.trash, color: Colors.red),
            title: Text(
              context.tr('删除连接'),
              style: TextStyle(color: Colors.red),
            ),
            onTap: () async {
              Navigator.pop(context);
              final confirmed = await showDialog<bool>(
                context: context,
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
    );

class ServerForm extends StatefulWidget {
  final Server? existing;
  static Future<void> show(BuildContext context, {Server? existing}) =>
      sheet(context, ServerForm(existing: existing), effect: GlassEffect.panel);

  const ServerForm({super.key, this.existing});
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
        registerDevice: register,
      );
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted && !scope.cancelled) {
        setState(() {
          error = e;
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    child: Form(
      key: form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetHeader(
            widget.existing == null ? context.tr('添加服务器') : context.tr('编辑服务器'),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 0, 22, 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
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
                          onPressed: busy
                              ? null
                              : () => setState(() => protocol = entry.key),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 18),
                TextFormField(
                  controller: name,
                  enabled: !busy,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(CupertinoIcons.tag, size: 19),
                    labelText: context.tr('名称'),
                    hintText: context.tr('我的媒体服务器'),
                  ),
                ),
                const SizedBox(height: 18),
                TextFormField(
                  controller: address,
                  enabled: !busy,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  textCapitalization: TextCapitalization.none,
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
                TextFormField(
                  controller: username,
                  enabled: !busy,
                  autocorrect: false,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(CupertinoIcons.person, size: 19),
                    labelText: context.tr('用户名'),
                  ),
                  validator: (s) => s == null || s.trim().isEmpty
                      ? context.tr('请输入用户名')
                      : null,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: password,
                  enabled: !busy,
                  obscureText: obscure,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(CupertinoIcons.lock, size: 19),
                    labelText: context.tr('密码'),
                    suffixIcon: IconButton(
                      tooltip: obscure
                          ? context.tr('显示密码')
                          : context.tr('隐藏密码'),
                      icon: Icon(
                        obscure ? CupertinoIcons.eye : CupertinoIcons.eye_slash,
                      ),
                      onPressed: () => setState(() => obscure = !obscure),
                    ),
                  ),
                  onFieldSubmitted: (_) => submit(),
                ),
                if (widget.existing != null && protocol == 'emby')
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: register,
                    onChanged: busy
                        ? null
                        : (v) => setState(() => register = v!),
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
                FilledButton(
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
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
