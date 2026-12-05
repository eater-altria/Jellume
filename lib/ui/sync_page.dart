import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../sync/server_sync.dart';
import 'components.dart';
import 'servers.dart';
import 'settings_material.dart';
import 'theme.dart';

class SyncPage extends StatefulWidget {
  const SyncPage({super.key});
  @override
  State<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<SyncPage> {
  final directory = TextEditingController(),
      user = TextEditingController(),
      password = TextEditingController(),
      passphrase = TextEditingController();
  WebDav client = WebDav();
  RequestScope? checks;
  Map<Server, Object> failures = {};
  bool saving = false;
  bool initialized = false, busy = false;
  bool hidePassword = true, hidePassphrase = true;
  (StatusKind, String)? status;
  Object? error;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!initialized) {
      initialized = true;
      final prefs = AppScope.of(context).preferences;
      directory.text = prefs.getString('webdav/directory') ?? '';
      user.text = prefs.getString('webdav/user') ?? '';
    }
  }

  Future<void> sync(bool upload) async {
    if (busy) return;
    final app = AppScope.of(context);
    final work = client;
    final revision = app.revision;
    final local = [...app.servers];
    setState(() {
      busy = true;
      status = (StatusKind.loading, '正在读取云端配置…');
      error = null;
      failures = {};
    });
    try {
      final uri = syncAddress(directory.text);
      if (passphrase.text.length < 10) {
        throw const FormatException('加密口令至少 10 个字符');
      }
      await app.preferences.setString(
        'webdav/directory',
        directory.text.trim(),
      );
      await app.preferences.setString('webdav/user', user.text);
      final remote = await work.read(uri, user.text, password.text);
      final incoming = remote.body == null
          ? <Server>[]
          : await decryptSnapshot(remote.body!, passphrase.text);
      if (!mounted || work.closed) return;
      final plan = planImport(local, incoming);
      if (!upload && remote.body == null) {
        throw const FormatException('云端尚无同步文件，请先从其他客户端上传');
      }
      setState(() => status = (StatusKind.info, '配置已读取，请确认预览'));
      final confirm = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => GlassConfirmation(
          title: Text(upload ? context.tr('确认上传？') : context.tr('确认恢复？')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                upload
                    ? context.tr('将使用本机 {0} 个连接覆盖云端 {1} 个连接。', [
                        local.length,
                        incoming.length,
                      ])
                    : context.tr('新增 {0} 个，更新 {1} 个，保留本机 {2} 个连接。', [
                        plan.added,
                        plan.updated,
                        plan.retained,
                      ]),
              ),
              const SizedBox(height: 14),
              ...((upload ? local : plan.servers).map(
                (s) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    '${s.name} · ${s.label} · ${s.userName}\n${s.address}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              )),
              const SizedBox(height: 10),
              Text(
                context.tr('配置包含登录令牌，以加密形式保存。'),
                style: TextStyle(fontSize: 12, color: secondaryText(context)),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.tr('取消')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.tr('确认')),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted || work.closed) {
        if (mounted && identical(client, work)) {
          setState(() => status = (StatusKind.info, '已取消同步'));
        }
        return;
      }
      if (revision != app.revision) {
        throw const FormatException('本机服务器列表已改变，请重新预览');
      }
      if (upload) {
        setState(() => status = (StatusKind.loading, '正在加密并上传…'));
        final encrypted = await encryptSnapshot(local, passphrase.text);
        if (!mounted || work.closed) return;
        if (revision != app.revision) {
          throw const FormatException('本机服务器列表已改变，请重新预览');
        }
        await work.write(
          uri,
          user.text,
          password.text,
          encrypted,
          etag: remote.etag,
          create: remote.body == null,
        );
      } else {
        setState(() => status = (StatusKind.loading, '正在验证媒体库登录…'));
        final scope = checks = RequestScope();
        final results = await checkRestoredSessions(
          plan.servers.take(plan.added + plan.updated),
          scope,
        );
        if (!mounted || work.closed) return;
        if (revision != app.revision) {
          throw const FormatException('本机服务器列表已改变，请重新预览');
        }
        setState(() => saving = true);
        await app.saveServers(plan.servers, expectedRevision: revision);
        if (!mounted || work.closed) return;
        failures = results;
      }
      if (mounted && !work.closed) {
        setState(
          () => status = (
            failures.isEmpty ? StatusKind.success : StatusKind.info,
            upload ? '加密配置已上传' : '服务器连接已恢复',
          ),
        );
      }
    } catch (e) {
      if (mounted && !work.closed) {
        setState(() => error = e);
      }
    } finally {
      if (mounted && identical(client, work)) {
        checks = null;
        setState(() {
          busy = false;
          saving = false;
        });
      }
    }
  }

  @override
  void dispose() {
    checks?.cancel();
    client.close();
    directory.dispose();
    user.dispose();
    password.clear();
    password.dispose();
    passphrase.clear();
    passphrase.dispose();
    super.dispose();
  }

  Widget secretField(
    TextEditingController controller,
    String label,
    bool hidden,
    VoidCallback toggle,
  ) => TextField(
    controller: controller,
    enabled: !busy,
    obscureText: hidden,
    autocorrect: false,
    enableSuggestions: false,
    decoration: InputDecoration(
      labelText: label,
      suffixIcon: IconButton(
        tooltip: hidden ? context.tr('显示密码') : context.tr('隐藏密码'),
        icon: Icon(hidden ? CupertinoIcons.eye : CupertinoIcons.eye_slash),
        onPressed: busy ? null : toggle,
      ),
    ),
  );

  Widget failedCheck(Server server, Object failure) {
    final expired = failure is ApiException && failure.status == 401;
    return ListTile(
      title: Text('${server.name} · ${server.userName}'),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            expired
                ? context.tr('登录凭据已失效（HTTP 401）')
                : context.tr('未能验证媒体库：{0}', [
                    failure is ApiException
                        ? 'HTTP ${failure.status}'
                        : readableError(failure, context.strings),
                  ]),
          ),
          if (expired)
            TextButton(
              onPressed: () => ServerForm.show(
                context,
                existing: server,
                loginAsNewDevice: true,
              ),
              child: Text(context.tr('登录为本机设备')),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => GlassRoutePage(
    title: context.tr('WebDAV 服务器同步'),
    settingsBackground: true,
    child: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(
          context.tr('在设备之间，接续你的媒体世界'),
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 12),
        Text(
          context.tr('与桌面客户端共用加密格式。目录须已存在；公网使用 HTTPS。密码和加密口令只保留在当前页面。'),
          style: TextStyle(
            fontSize: 13,
            height: 1.7,
            color: secondaryText(context),
          ),
        ),
        const SizedBox(height: 20),
        SettingsGroup(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: directory,
              enabled: !busy,
              decoration: InputDecoration(
                labelText: context.tr('WebDAV 目录'),
                hintText: 'https://dav.example.com/folder',
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: user,
              enabled: !busy,
              decoration: InputDecoration(labelText: context.tr('WebDAV 账号')),
            ),
            const SizedBox(height: 16),
            secretField(
              password,
              context.tr('WebDAV 密码'),
              hidePassword,
              () => setState(() => hidePassword = !hidePassword),
            ),
            const SizedBox(height: 16),
            secretField(
              passphrase,
              context.tr('加密口令（至少 10 字符）'),
              hidePassphrase,
              () => setState(() => hidePassphrase = !hidePassphrase),
            ),
          ],
        ),
        const SizedBox(height: 22),
        Wrap(
          spacing: 12,
          runSpacing: 10,
          children: [
            FilledButton(
              onPressed: busy ? null : () => sync(true),
              child: Text(context.tr('预览并上传')),
            ),
            OutlinedButton(
              onPressed: busy ? null : () => sync(false),
              child: Text(context.tr('预览并恢复')),
            ),
          ],
        ),
        if (busy && !saving) ...[
          const SizedBox(height: 16),
          TextButton(
            onPressed: () {
              checks?.cancel();
              checks = null;
              client.close();
              client = WebDav();
              setState(() {
                busy = false;
                status = (StatusKind.info, '已取消同步');
                error = null;
              });
            },
            child: Text(context.tr('取消')),
          ),
        ],
        if (status != null || error != null)
          Padding(
            padding: const EdgeInsets.only(top: 18),
            child: InlineStatus(
              error != null ? StatusKind.error : status!.$1,
              error != null
                  ? readableError(error!, context.strings)
                  : context.tr(status!.$2),
            ),
          ),
        for (final entry in failures.entries)
          if (AppScope.of(context).servers.contains(entry.key))
            failedCheck(entry.key, entry.value),
      ],
    ),
  );
}
