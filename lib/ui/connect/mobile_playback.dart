part of 'mobile.dart';

String _clockText(int millis) {
  final d = Duration(milliseconds: millis);
  String pad(int v) => v.toString().padLeft(2, '0');
  return [
    if (d.inHours > 0) d.inHours,
    pad(d.inMinutes % 60),
    pad(d.inSeconds % 60),
  ].join(':');
}

String _join(Iterable<dynamic> list) =>
    list.where((v) => v != null && v != '').join(' · ');
const _menus = {
  'subtitleSearch': '搜索字幕',
  'subtitleSync': '字幕同步',
  'danmakuMatch': '匹配弹幕',
  'danmakuSync': '弹幕同步',
  'more': '电视播放菜单',
};
const _mode = '播放模式';
const _modes = {
  'sequential': '顺序播放',
  'single': '单集播放',
  'repeatOne': '单集循环',
  'repeatAll': '列表循环',
  'shuffle': '随机播放',
};
const _groups = {
  'subtitle': ('字幕', Icons.subtitles_outlined),
  'audio': ('音轨', Icons.headphones_outlined),
  'danmaku': ('弹幕', Icons.chat_bubble_outline),
  'rate': ('倍速', Icons.speed),
};

extension _Player on _Remote {
  int get position => p['positionMs'] ?? 0;
  int get duration => p['durationMs'] ?? 0;
  bool get seekable => can('seek') && p['seekable'] == true && duration > 0;
  VoidCallback get toggle {
    final target = p['playing'] != true;
    final shown = displayedPlayer;
    return () {
      if (displayedPlayer == shown) play('setPlaying', {'playing': target});
    };
  }

  Future<bool> seek(int ms) =>
      play('seek', {'positionMs': ms.clamp(0, duration)});
  String get status => tr(
    p['buffering'] == true
        ? '缓冲中'
        : p['completed'] == true
        ? '播放结束'
        : p['playing'] == true
        ? '正在播放'
        : '已暂停',
  );
  String get episode => (p['subtitle'] as String? ?? '').isNotEmpty
      ? p['subtitle']
      : _join([
          p['series'],
          if (p['season'] != null) 'S${p['season']}',
          if (p['episode'] != null) 'E${p['episode']}',
        ]);
  Widget cover() => _LibraryImage(
    hint: allowed(ConnectPermission.mediaLaunch) ? p['libraryArt'] : null,
    width: 1080,
    fallback: _tvCover(),
  );

  Widget _tvCover() {
    final image = section('artwork');
    final data = image['data'];
    final fallback = ColoredBox(
      color: surface,
      child: const Center(child: Icon(Icons.movie_outlined, size: 36)),
    );
    if (image['playbackId'] != p['playbackId'] ||
        data is! String ||
        data.length > 131072) {
      return fallback;
    }
    if (lastArt != data) {
      lastArt = data;
      try {
        art = base64Decode(data);
      } on FormatException {
        art = null;
      }
    }
    return art == null
        ? fallback
        : Image.memory(
            art!,
            fit: BoxFit.cover,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => fallback,
          );
  }

  Widget playing(bool wide, double height) {
    if (p.isEmpty) return idle(wide, height);
    final compact = height < 385;
    final short = wide && height < 190;
    final meta = _join([
      p['year'],
      if (duration > 0) context.tr('{0} 分钟', [duration ~/ 60000]),
      p['resolution'],
      if (p['playing'] != true || p['buffering'] == true) status,
    ]);
    final hero = ClipRRect(
      borderRadius: BorderRadius.circular(short ? 16 : 30),
      child: Stack(
        alignment: Alignment.bottomLeft,
        children: [
          Positioned.fill(child: cover()),
          Positioned.fill(
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Color(0x38081424),
                    Color(0xf2081424),
                  ],
                  stops: [0, .35, 1],
                ),
              ),
            ),
          ),
          Container(
            width: double.infinity,
            alignment: Alignment.bottomLeft,
            constraints: BoxConstraints(
              minHeight: short
                  ? (height - 62).clamp(62.0, 140.0)
                  : (height -
                            (wide
                                ? 14
                                : height >= 500
                                ? 276
                                : 298))
                        .clamp(
                          wide ? 120.0 : 126.0,
                          wide
                              ? 420.0
                              : math.min(
                                  576.0,
                                  MediaQuery.sizeOf(context).width * .8,
                                ),
                        ),
            ),
            padding: EdgeInsets.all(short ? 9 : 20),
            child: DefaultTextStyle(
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                color: Colors.white,
                fontSize: short ? 12 : 14,
                shadows: const [Shadow(blurRadius: 5)],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (episode.isNotEmpty && !short)
                    Text(episode, maxLines: 2, overflow: TextOverflow.ellipsis),
                  Text(
                    short ? _join([p['title'], episode]) : p['title'] ?? '',
                    maxLines: short ? 1 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: short ? 16 : 23,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (meta.isNotEmpty)
                    Text(
                      meta,
                      maxLines: short ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    final options = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final e in _groups.entries)
          Expanded(
            child: TextButton(
              style: TextButton.styleFrom(
                foregroundColor: ink,
                padding: EdgeInsets.symmetric(vertical: compact ? 0 : 12),
              ),
              onPressed: hasGroup(e.key) ? () => open(e.value.$1) : null,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(e.value.$2, size: short ? 22 : 28),
                  SizedBox(height: short ? 1 : 5),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final label = tr(e.value.$1);
                      final narrow =
                          constraints.maxWidth <
                          MediaQuery.textScalerOf(context).scale(83);
                      final compactAudio =
                          e.key == 'audio' && label.length > 4 && narrow;
                      return Text(
                        compactAudio ? tr('音频') : label,
                        semanticsLabel: label,
                        textAlign: TextAlign.center,
                        maxLines: short ? 1 : null,
                        overflow: short ? TextOverflow.ellipsis : null,
                        style: short || narrow
                            ? const TextStyle(fontSize: 12)
                            : null,
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
      ],
    );
    return split(
      short
          ? Column(children: [hero, const SizedBox(height: 4), options])
          : hero,
      Column(
        children: [
          SizedBox(height: compact ? 0 : 14),
          _Adjust(
            key: ValueKey((device, p['playbackId'])),
            value: position.toDouble(),
            min: 0,
            max: math.max(1, duration.toDouble()),
            commit: seekable && !editing && visible
                ? (n) => seek(n.round())
                : null,
            label: tr('播放进度'),
            timeline: true,
            rate:
                p['playing'] == true &&
                    p['buffering'] != true &&
                    p['completed'] != true &&
                    !MediaQuery.disableAnimationsOf(context) &&
                    !editing
                ? (p['rate'] as num? ?? 1).toDouble()
                : 0,
            color: ink,
          ),
          SizedBox(height: compact ? 0 : 18),
          LayoutBuilder(
            builder: (context, b) => Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: math.max(0, (b.maxWidth - 268) / 4),
              children: [
                button(
                  '上一集',
                  Icons.skip_previous,
                  can('previous') && p['hasPrevious'] != false
                      ? () => play('previous')
                      : null,
                  size: 29,
                ),
                jump(-1),
                IconButton.filled(
                  style: IconButton.styleFrom(
                    backgroundColor: ink,
                    foregroundColor: dark ? Colors.black : Colors.white,
                    minimumSize: Size.square(compact ? 52 : 66),
                  ),
                  tooltip: tr(p['playing'] == true ? '暂停' : '播放'),
                  onPressed: can('setPlaying') ? toggle : null,
                  icon: Icon(
                    p['playing'] == true
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: compact ? 34 : 40,
                  ),
                ),
                jump(1),
                button(
                  '下一集',
                  Icons.skip_next,
                  can('next') && p['hasNext'] != false
                      ? () => play('next')
                      : null,
                  size: 29,
                ),
              ],
            ),
          ),
          SizedBox(height: compact ? 0 : 24),
          if (!short) options,
        ],
      ),
      wide,
    );
  }

  Widget jump(int sign) => IconButton(
    tooltip: context.tr(sign < 0 ? '快退 {0} 秒' : '快进 {0} 秒', [skip]),
    onPressed: seekable ? () => seek(position + sign * skip * 1000) : null,
    padding: EdgeInsets.zero,
    icon: Stack(
      alignment: Alignment.center,
      children: [
        Transform.flip(
          flipX: sign > 0,
          child: const Icon(Icons.replay, size: 43),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            '$skip',
            textScaler: TextScaler.noScaling,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
          ),
        ),
      ],
    ),
  );
  Iterable<String> menus(String group) => _menus.keys.where(
    (m) =>
        can('menu') &&
        (p['menus'] as List? ?? []).contains(m) &&
        (group == 'more' ? m == 'more' : m.startsWith(group)),
  );
  Iterable<Json> settings(String group) => objects(p['settings']).where((s) {
    final prefix = s['id'].toString().split('.').first;
    return can('setting') &&
        (group == 'more' ? !_groups.containsKey(prefix) : prefix == group);
  });
  bool hasGroup(String group) =>
      can(group) ||
      can('${group}Delay') ||
      menus(group).isNotEmpty ||
      settings(group).isNotEmpty;
  Widget tools() {
    if (panel == _options) return options();
    if (panel == _info) return technical();
    if (panel == _mode) return modes();
    final group =
        _groups.entries.where((e) => e.value.$1 == panel).firstOrNull?.key ??
        'more';
    return Column(
      children: [
        if (group == 'more') ...[
          if (keyEnabled('search'))
            row('搜索', () {
              select(0);
              keyPress('search');
            }, icon: Icons.search),
          if (keyEnabled('menu'))
            row('菜单', () {
              select(0);
              keyPress('menu');
            }, icon: Icons.menu),
          row(_options, () => open(_options), icon: Icons.tune),
          row('播放队列', () => select(2), icon: Icons.queue_music),
          if (queueCanClear)
            row('清空队列', clearQueue, icon: Icons.clear_all_rounded),
          if (modeAvailable) row(_mode, () => open(_mode), icon: Icons.repeat),
          if (allowed(ConnectPermission.playbackInfo) && p.isNotEmpty)
            row(_info, () => open(_info), icon: Icons.info_outline),
          if (can('handoff') && connectAllows(c.permissions, 'media.current'))
            row(
              '在手机继续播放',
              () => handoffFromTv(context),
              icon: Icons.phone_android,
            ),
          if (seekable) row('跳转到时间', precise, subtitle: _clockText(position)),
          for (final e in {
            'skipIntro': '跳过片头',
            'skipOutro': '跳过片尾',
            'nextChapter': '下一章节',
            'stop': '停止播放',
          }.entries)
            if (can(e.key)) row(e.value, () => play(e.key)),
          if (can('volume'))
            adjust(
              p['volumeKind'] == 'system' ? '电视系统媒体音量' : '播放器音量',
              p['volume'],
              0,
              100,
              1,
              (v) => play('volume', {'volume': v}),
            ),
          if (can('mute'))
            SwitchListTile(
              title: Text(tr('静音')),
              value: p['muted'] == true,
              onChanged: (v) => play('mute', {'muted': v}),
            ),
          if (allowed(ConnectPermission.navigation))
            row('远程配置', () async {
              if (await command('config.open') && mounted) {
                select(0);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    duration: const Duration(seconds: 8),
                    content: Text(tr('如要用遥控手机扫码，请先用电视遥控器选择“用这部手机扫码”。')),
                  ),
                );
              }
            }, icon: Icons.qr_code),
          row('断开连接', () => run(c.disconnect), icon: Icons.link_off),
          if (seekable)
            for (final chapter in objects(p['chapters']))
              row(
                chapter['title'],
                () => seek(chapter['positionMs']),
                subtitle: _clockText(chapter['positionMs']),
              ),
        ],
        if (group == 'audio' || group == 'subtitle') ...[
          if (can(group))
            for (final t in objects(p['${group}Tracks']))
              row(
                t['label'],
                () => play(group, {'id': t['id']}),
                subtitle: _join([t['language'], t['codec'], t['channels']]),
                selected: t['id'] == p['${group}Id'],
              ),
          if (can('${group}Delay'))
            adjust(
              group == 'audio' ? '音频延迟 (ms)' : '字幕延迟 (ms)',
              p['${group}DelayMs'],
              -10000,
              10000,
              50,
              (v) => play('${group}Delay', {'delayMs': v.round()}),
            ),
        ],
        if (group == 'danmaku' && can(group))
          SwitchListTile(
            title: Text(tr('弹幕')),
            value: p['danmaku'] == true,
            onChanged: (v) => play(group, {'enabled': v}),
          ),
        if (group == 'rate' && can(group))
          for (final rate in p['rates'] ?? playbackRates)
            row(
              '$rate×',
              () => play('rate', {'rate': rate}),
              selected: rate == p['rate'],
            ),
        for (final setting in settings(group)) settingControl(setting),
        for (final m in menus(group))
          row(_menus[m]!, () async {
            if (await play('menu', {'menu': m}) && mounted) select(0);
          }),
      ],
    );
  }

  Widget settingControl(Json s) {
    Future<bool> set(Object v) => play('setting', {'id': s['id'], 'value': v});
    final value = s['value'];
    final label = s['label'] as String;
    if (value is bool) {
      return SwitchListTile(
        title: Text(tr(label)),
        value: value,
        onChanged: set,
      );
    }
    if (s['options'] != null) {
      return ExpansionTile(
        title: Text(tr(label)),
        children: [
          for (final choice in objects(s['options']))
            row(
              choice['label'],
              () => set(choice['id']),
              selected: value == choice['id'],
            ),
        ],
      );
    }
    return adjust(label, value, s['min'], s['max'], s['step'], set);
  }

  Widget adjust(
    String label,
    num? value,
    num min,
    num max,
    num step,
    Future<bool> Function(num) commit,
  ) => _Adjust(
    key: ValueKey((device, p['playbackId'], label)),
    label: tr(label),
    min: min.toDouble(),
    max: max.toDouble(),
    value: (value ?? 0).toDouble(),
    divisions: ((max - min) / step).round(),
    commit: commit,
    color: ink,
  );
  Future<void> precise() async {
    final before = (device, lastPlayback);
    final text = await ask('跳转到时间', _clockText(position), time: true);
    if (!mounted ||
        text == null ||
        before != (device, lastPlayback) ||
        !seekable) {
      return;
    }
    void invalid() {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.tr('请输入不超过 {0} 的时间', [_clockText(duration)])),
        ),
      );
    }

    final parts = text.split(':').map(int.tryParse).toList();
    if (!RegExp(r'^[0-9]+(:[0-9]{1,2}){0,2}$').hasMatch(text) ||
        parts.length > 3 ||
        parts.any((n) => n == null || n < 0) ||
        parts.skip(1).any((v) => v! >= 60)) {
      invalid();
      return;
    }
    final target = parts.fold<int>(0, (a, b) => 60 * a + b!) * 1000;
    if (target > duration) {
      invalid();
      return;
    }
    seek(target);
  }

  Widget technical() {
    final data = section('technical');
    return Column(
      children: [
        for (final e in {
          'source': '媒体源',
          'decoder': '实际解码',
          'output': '设备输出',
          'network': '网络',
        }.entries) ...[
          Text(tr(e.value), style: Theme.of(context).textTheme.titleLarge),
          if (data['playbackId'] != lastPlayback || object(data[e.key]).isEmpty)
            Text(tr('未知'))
          else
            for (final field in object(data[e.key]).entries)
              if (field.value is String || field.value is num)
                ListTile(
                  title: Text(tr(field.key)),
                  subtitle: Text('${field.value}'),
                ),
          const Divider(),
        ],
      ],
    );
  }
}

class _Adjust extends StatefulWidget {
  const _Adjust({
    super.key,
    required this.label,
    required this.min,
    required this.max,
    required this.value,
    required this.commit,
    required this.color,
    this.divisions,
    this.timeline = false,
    this.rate = 0,
  });
  final String label;
  final double min, max, value, rate;
  final int? divisions;
  final bool timeline;
  final Color color;
  final Future<bool> Function(double)? commit;
  @override
  State<_Adjust> createState() => _AdjustState();
}

class _AdjustState extends State<_Adjust> with SingleTickerProviderStateMixin {
  // Interpolate for one reporting interval, then hold during network stalls.
  late final _clock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );
  @override
  void initState() {
    super.initState();
    _clock.addListener(tick);
    restart();
  }

  void tick() {
    if (pending == null) setState(() {});
  }

  void restart() {
    if (widget.rate > 0 && widget.value < widget.max) {
      _clock.forward(from: 0);
    } else {
      _clock.stop();
    }
  }

  @override
  void didUpdateWidget(_Adjust old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value || old.rate != widget.rate) restart();
    if (old.commit != null && widget.commit == null) {
      serial++;
      cancelled = true;
      if (pointer case final int id) GestureBinding.instance.cancelPointer(id);
      pending = null;
    }
  }

  double? pending;
  int serial = 0;
  int? pointer;
  bool cancelled = false;
  Timer? release;
  @override
  void dispose() {
    _clock.dispose();
    release?.cancel();
    super.dispose();
  }

  Future<void> end(double v) async {
    final n = ++serial;
    // Slider also calls onChangeEnd when its recognizer loses to scrolling
    // or receives a pointer cancel. Only commit a release or a keyboard edit.
    if (cancelled || pointer != null) {
      if (mounted) setState(() => pending = null);
      return;
    }
    final success = await widget.commit?.call(v);
    if (!mounted || n != serial) return;
    release?.cancel();
    if (success == true && widget.value != v) {
      release = Timer(const Duration(milliseconds: 800), () {
        if (mounted && n == serial) setState(() => pending = null);
      });
    } else {
      setState(() => pending = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final offset = MediaQuery.disableAnimationsOf(context)
        ? 0
        : _clock.value * 1200 * widget.rate;
    final v = (pending ?? (widget.value + offset)).clamp(
      widget.min,
      widget.max,
    );
    return Column(
      children: [
        if (!widget.timeline)
          Text('${widget.label}  ${double.parse(v.toStringAsFixed(2))}'),
        Semantics(
          label: widget.label,
          child: Listener(
            onPointerDown: (event) {
              cancelled = pointer != null;
              pointer ??= event.pointer;
            },
            onPointerUp: (event) {
              if (pointer == event.pointer) pointer = null;
            },
            onPointerCancel: (event) {
              if (pointer != event.pointer) return;
              pointer = null;
              cancelled = true;
              setState(() {
                serial++;
                pending = null;
              });
            },
            child: Slider(
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
              activeColor: widget.color,
              inactiveColor: widget.color.withValues(alpha: .16),
              divisions: widget.divisions,
              min: widget.min,
              max: widget.max,
              value: v,
              onChangeStart: (_) {
                if (pointer == null) cancelled = false;
              },
              semanticFormatterCallback: widget.timeline
                  ? (v) => _clockText(v.round())
                  : null,
              onChanged: widget.commit == null
                  ? null
                  : (v) => setState(() {
                      serial++;
                      pending = v;
                    }),
              onChangeEnd: end,
            ),
          ),
        ),
        if (widget.timeline)
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              children: [
                Text(_clockText(v.round())),
                if (widget.max > 1)
                  Text(
                    '-${_clockText(widget.max.round() - v.round() ~/ 1000 * 1000)}',
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
