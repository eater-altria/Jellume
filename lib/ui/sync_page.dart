import 'package:flutter/material.dart';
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
          title: Text(upload ? '确认上传？' : '确认恢复？'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  upload
                      ? '将使用本机 ${local.length} 个连接覆盖云端 ${incoming.length} 个连接。'
                      : '新增 ${plan.added} 个，更新 ${plan.updated} 个，保留本机 ${plan.retained} 个连接。',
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
                  '配置包含登录令牌，以加密形式保存。',
                  style: TextStyle(fontSize: 12, color: secondaryText(context)),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认'),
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
      if (mounted && !work.closed) setState(() => status = readableError(e));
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
            const Row(
              children: [
                BackButton(),
                Text(
                  'WebDAV 服务器同步',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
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
                        const Text(
                          '在设备之间，接续你的媒体世界',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '与桌面客户端共用加密格式。目录须已存在；公网使用 HTTPS。密码和加密口令只保留在当前页面。',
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
                          decoration: const InputDecoration(
                            labelText: 'WebDAV 目录',
                            hintText: 'https://dav.example.com/folder',
                          ),
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: user,
                          enabled: !busy,
                          decoration: const InputDecoration(
                            labelText: 'WebDAV 账号',
                          ),
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: password,
                          enabled: !busy,
                          obscureText: true,
                          decoration: const InputDecoration(
                            labelText: 'WebDAV 密码',
                          ),
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: passphrase,
                          enabled: !busy,
                          obscureText: true,
                          decoration: const InputDecoration(
                            labelText: '加密口令（至少 10 字符）',
                          ),
                        ),
                        const SizedBox(height: 22),
                        Wrap(
                          spacing: 12,
                          runSpacing: 10,
                          children: [
                            FilledButton(
                              onPressed: busy ? null : () => sync(true),
                              child: const Text('预览并上传'),
                            ),
                            OutlinedButton(
                              onPressed: busy ? null : () => sync(false),
                              child: const Text('预览并恢复'),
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
                              });
                            },
                            child: const Text('取消'),
                          ),
                        ],
                        if (status != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 18),
                            child: Semantics(
                              liveRegion: true,
                              child: Text(
                                status!,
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
