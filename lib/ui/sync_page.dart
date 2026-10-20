import 'package:flutter/material.dart';
import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../sync/server_sync.dart';
import 'components.dart';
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
  bool initialized = false, busy = false;
  String? status;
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
      status = '正在读取云端配置…';
      error = null;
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
      setState(() => status = '配置已读取，请确认预览');
      final confirm = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: Text(upload ? context.tr('确认上传？') : context.tr('确认恢复？')),
          content: SingleChildScrollView(
            child: Column(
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
                      '${s.name} · ${s.label} · ${s.userName}',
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
        if (mounted) setState(() => status = '已取消同步');
        return;
      }
      if (revision != app.revision) {
        throw const FormatException('本机服务器列表已改变，请重新预览');
      }
      if (upload) {
        setState(() => status = '正在加密并上传…');
        final encrypted = await encryptSnapshot(local, passphrase.text);
        if (!mounted || work.closed) return;
        await work.write(
          uri,
          user.text,
          password.text,
          encrypted,
          etag: remote.etag,
          create: remote.body == null,
        );
      } else {
        await app.saveServers(plan.servers);
      }
      if (mounted && !work.closed) {
        setState(() => status = upload ? '加密配置已上传' : '服务器连接已恢复，可直接浏览媒体');
      }
    } catch (e) {
      if (mounted && !work.closed) {
        setState(() => error = e);
      }
    } finally {
      if (mounted && identical(client, work)) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    client.close();
    directory.dispose();
    user.dispose();
    password.clear();
    password.dispose();
    passphrase.clear();
    passphrase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.transparent,
    body: Ambient(
      child: SafeArea(
        child: Column(
          children: [
            Row(
              children: [
                BackButton(),
                Expanded(
                  child: Text(
                    context.tr('WebDAV 服务器同步'),
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  Glass(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          context.tr('在设备之间，接续你的媒体世界'),
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          context.tr(
                            '与桌面客户端共用加密格式。目录须已存在；公网使用 HTTPS。密码和加密口令只保留在当前页面。',
                          ),
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.7,
                            color: secondaryText(context),
                          ),
                        ),
                        const SizedBox(height: 20),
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
                          decoration: InputDecoration(
                            labelText: context.tr('WebDAV 账号'),
                          ),
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: password,
                          enabled: !busy,
                          obscureText: true,
                          decoration: InputDecoration(
                            labelText: context.tr('WebDAV 密码'),
                          ),
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: passphrase,
                          enabled: !busy,
                          obscureText: true,
                          decoration: InputDecoration(
                            labelText: context.tr('加密口令（至少 10 字符）'),
                          ),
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
                        if (busy) ...[
                          const SizedBox(height: 16),
                          const LinearProgressIndicator(),
                          TextButton(
                            onPressed: () {
                              client.close();
                              client = WebDav();
                              setState(() {
                                busy = false;
                                status = '已取消同步';
                                error = null;
                              });
                            },
                            child: Text(context.tr('取消')),
                          ),
                        ],
                        if (status != null || error != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 18),
                            child: Semantics(
                              liveRegion: true,
                              child: Text(
                                error != null
                                    ? readableError(error!, context.strings)
                                    : context.tr(status!),
                                style: const TextStyle(height: 1.6),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
