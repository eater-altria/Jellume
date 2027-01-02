part of 'mobile.dart';

const _statuses = [
  '未连接',
  '正在查找电视',
  '正在配对',
  '请在电视上核对验证码并允许连接',
  '正在连接',
  '已连接',
  '正在重新连接',
  '连接已挂起',
  '请重新扫码授权',
  '版本不兼容',
  '连接失败',
];

extension _Devices on _Remote {
  Future<void> savePreference(
    Future<bool> Function(SharedPreferences) write,
  ) async {
    final store = prefs;
    if (store == null) return;
    // Keep the active user's choice in memory. Legacy SharedPreferences can
    // return false or throw after updating its in-process value.
    try {
      if (await write(store)) return;
    } catch (_) {
      // Never display platform exception text.
    }
    if (mounted && visible && identical(store, prefs)) {
      toast(context, tr('设置保存失败'));
    }
  }

  Future<void> operation(Future<void> Function() task) async {
    if (busy) return;
    update(() => busy = true);
    await run(task);
    if (mounted) update(() => busy = false);
  }

  Future<void> scan() async {
    if (!visible || busy || pairPending) return;
    final client = c;
    final request = ++scanGeneration;
    final previous = device;
    final route = ModalRoute.of(context);
    bool active() =>
        mounted &&
        scanGeneration == request &&
        controller == client &&
        visible &&
        route?.isCurrent != false;
    update(() {
      busy = scanning = true;
    });
    try {
      final link = await ConnectPlatform.scan();
      if (!active() || link == null) return;
      // Scanner dismissal and route replacement may be queued in the same frame.
      final binding = WidgetsBinding.instance;
      await binding.endOfFrame;
      if (!active() ||
          (binding.lifecycleState != null &&
              binding.lifecycleState != AppLifecycleState.resumed) ||
          previous != device ||
          editing ||
          (online && panel != _devices)) {
        return;
      }
      scanning = false;
      await client.pair(link);
    } catch (e) {
      if (active()) error(e is ConnectFailure ? e.code : 'failed');
    } finally {
      if (mounted && scanGeneration == request) {
        update(() {
          busy = scanning = false;
          sync();
        });
        if (!online &&
            !pairPending &&
            c.status != ConnectStatus.unauthorized &&
            c.status != ConnectStatus.error) {
          resumePage();
        }
      }
    }
  }

  Future<bool> confirm(String title, String detail) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr(title)),
          content: Text(detail),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('确认')),
            ),
          ],
        ),
      ) ??
      false;
  Future<String?> ask(String title, String initial, {bool time = false}) async {
    String value = initial;
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(title)),
        scrollable: true,
        content: TextFormField(
          initialValue: initial,
          decoration: InputDecoration(
            hintText: time ? '01:23:45' : null,
            labelText: tr(title),
          ),
          autofocus: true,
          maxLength: time ? 12 : 40,
          onChanged: (v) => value = v,
          onFieldSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, value.trim()),
            child: Text(tr('确认')),
          ),
        ],
      ),
    );
  }

  bool get pairPending => [
    ConnectStatus.pairing,
    ConnectStatus.awaitingApproval,
    ConnectStatus.connecting,
    ConnectStatus.reconnecting,
  ].contains(c.status);
  Widget devices() {
    final pending = pairPending;
    return Column(
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            tr(_statuses[c.status.index]),
            textAlign: TextAlign.center,
          ),
        ),
        if (c.code case final String code)
          Text(
            code,
            style: const TextStyle(
              letterSpacing: 5,
              fontSize: 32,
              fontWeight: FontWeight.w800,
            ),
          ),
        if (c case ConnectDiscoveryStatus(localNetworkDenied: true))
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              tr('本地网络访问受限。请在系统设置中允许 Jellume 访问本地网络，然后重试。'),
              textAlign: TextAlign.center,
            ),
          )
        else if (c.errorCode case final String e)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(tr(connectErrorMessage(e))),
          ),
        if (pending || online)
          row(
            online ? '断开连接' : '取消',
            () => run(c.disconnect),
            icon: Icons.link_off,
          ),
        if (!pending) ...[
          const SizedBox(height: 18),
          FilledButton.icon(
            onPressed: busy ? null : scan,
            icon: const Icon(Icons.qr_code_scanner),
            label: Text(tr('扫码连接')),
          ),
          TextButton.icon(
            onPressed: busy ? null : discover,
            icon: const Icon(Icons.refresh),
            label: Text(tr('重新查找')),
          ),
          Text(
            tr('请在同一局域网的电视上打开 Jellume Connect'),
            textAlign: TextAlign.center,
          ),
          for (final paired in [true, false]) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                tr(paired ? '已配对设备' : '附近的设备'),
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            for (final d in c.devices.where((d) => d.remembered == paired))
              deviceTile(d),
            if ((paired || c.status != ConnectStatus.discovering) &&
                !c.devices.any((d) => d.remembered == paired))
              Text(tr(paired ? '暂无已配对设备' : '未发现设备')),
          ],
        ],
      ],
    );
  }

  Widget deviceTile(ConnectDevice d) => ListTile(
    leading: Icon(
      online && d.id == device ? Icons.check_circle_outline : Icons.tv,
    ),
    title: Text(d.name),
    subtitle: Text(
      _join([
        d.type,
        tr(
          online && d.id == device
              ? '已连接'
              : !d.remembered
              ? '扫码配对'
              : d.online
              ? '在线'
              : '离线',
        ),
        if (d.lastSeen != null)
          MaterialLocalizations.of(context)
              .formatShortDate(d.lastSeen!.toLocal()),
        if (d.lastSeen != null)
          MaterialLocalizations.of(context)
              .formatTimeOfDay(TimeOfDay.fromDateTime(d.lastSeen!.toLocal())),
      ]),
    ),
    onTap: widget.settings || busy
        ? null
        : online && device == d.id
        ? () => open(null)
        : d.remembered
        ? () => operation(() => c.reconnect(d.id))
        : scan,
    trailing: d.remembered
        ? PopupMenuButton<String>(
            enabled: !busy,
            itemBuilder: (_) => [
              for (final key in ['重命名', '忘记设备'])
                PopupMenuItem(value: key, child: Text(tr(key))),
            ],
            onSelected: (key) async {
              if (key == '忘记设备') {
                if (await confirm(key, d.name) && mounted) {
                  await operation(() async {
                    await c.forget(d.id);
                    if (prefs?.getString('connect.preferredTarget') == d.id) {
                      await savePreference(
                        (store) => store.remove('connect.preferredTarget'),
                      );
                    }
                  });
                }
              } else {
                final name = await ask(key, d.name);
                if (mounted && name != null && name.isNotEmpty) {
                  await operation(() => c.rename(d.id, name));
                }
              }
            },
          )
        : null,
  );
  void changeMode(bool v) {
    cancelPad();
    update(() => directional = v);
    unawaited(savePreference((store) => store.setBool(_padKey, v)));
  }

  Widget options() {
    final saved = c.devices.where((d) => d.remembered).toList();
    final preferred = prefs?.getString('connect.preferredTarget') ?? '';
    final chosen = saved.where((d) => d.id == preferred).firstOrNull;
    return Column(
      children: [
        ExpansionTile(
          title: Text(tr('已配对设备')),
          children: [
            for (final d in saved) deviceTile(d),
            if (saved.isEmpty) Text(tr('暂无已配对设备')),
          ],
        ),
        for (final e in {
          'connect.autoDiscover': '自动发现',
          'connect.autoReconnect': '自动重连',
          'connect.haptics': '触觉反馈',
        }.entries)
          SwitchListTile(
            title: Text(tr(e.value)),
            value: prefs?.getBool(e.key) ?? true,
            onChanged: (v) {
              unawaited(savePreference((store) => store.setBool(e.key, v)));
              if (!v && e.key == 'connect.autoDiscover') {
                unawaited(run(c.stopDiscovery));
              }
              if (!v &&
                  e.key == 'connect.autoReconnect' &&
                  (c.status == ConnectStatus.reconnecting ||
                      c.status == ConnectStatus.error &&
                          c.errorCode == 'network')) {
                unawaited(run(c.disconnect));
              }
              update(() {
                if (e.key == 'connect.haptics') haptics = v;
              });
            },
          ),
        ExpansionTile(
          title: Text(tr('播放目标偏好')),
          subtitle: Text(chosen?.name ?? tr('在此设备播放')),
          children: [
            for (final e in {
              '': tr('在此设备播放'),
              for (final d in saved) d.id: d.name,
            }.entries)
              row(e.value, () {
                unawaited(
                  savePreference(
                    (store) =>
                        store.setString('connect.preferredTarget', e.key),
                  ),
                );
                update(() {});
              }, selected: e.key == (chosen?.id ?? '')),
          ],
        ),

        SwitchListTile(
          title: Text(tr('方向键模式')),
          value: directional,
          onChanged: prefs == null ? null : changeMode,
        ),
        if (!directional) ...[
          Text(tr('触控灵敏度')),
          Semantics(
            label: tr('触控灵敏度'),
            child: Slider(
              min: .5,
              max: 2,
              divisions: 6,
              label: '$sensitivity×',
              value: sensitivity,
              onChanged: prefs == null
                  ? null
                  : (v) => update(() => sensitivity = v),
              onChangeEnd: (v) =>
                  savePreference((store) => store.setDouble(_senseKey, v)),
            ),
          ),
        ],
        Text(tr('快进快退时长')),
        Wrap(
          spacing: 8,
          children: [
            for (final n in [5, 10, 15, 30, 60])
              ChoiceChip(
                label: Text(context.tr('{0} 秒', [n])),
                selected: skip == n,
                onSelected: prefs == null
                    ? null
                    : (_) {
                        update(() => skip = n);
                        unawaited(
                          savePreference((store) => store.setInt(_skipKey, n)),
                        );
                      },
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(tr('手机和电视需连接同一局域网。相机仅用于扫码，控制权限由电视授予，远程配置需单独授权。')),
        ),
      ],
    );
  }
}
