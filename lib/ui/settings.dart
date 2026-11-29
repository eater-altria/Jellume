import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import 'dart:async';
import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/strings.dart';
import '../core/models.dart';
import '../core/client_identity.dart';
import '../core/state.dart';
import 'components.dart';
import 'artwork_cache_settings.dart';
import 'subscription_scope.dart';
import 'subscription_page.dart';
import 'theme.dart';
import 'sync_page.dart';

const settingGroups = <String, (String, IconData)>{
  'general': ('通用', CupertinoIcons.slider_horizontal_3),
  'list': ('列表', CupertinoIcons.square_grid_2x2),
  'playback': ('播放', CupertinoIcons.play_circle),
  'interface': ('播放界面', CupertinoIcons.rectangle),
  'gesture': ('手势', CupertinoIcons.hand_draw),
  'video': ('视频', CupertinoIcons.film),
  'audio': ('音频', CupertinoIcons.speaker_2),
  'subtitle': ('字幕', CupertinoIcons.captions_bubble),
  'danmaku': ('弹幕', CupertinoIcons.text_bubble),
};

class _SettingField extends StatefulWidget {
  final String value;
  final String Function(String) normalize;
  final void Function(String) onCommit;
  final InputDecoration decoration;
  final TextInputType? keyboardType;
  const _SettingField({
    required this.value,
    required this.normalize,
    required this.onCommit,
    required this.decoration,
    this.keyboardType,
  });
  @override
  State<_SettingField> createState() => _SettingFieldState();
}

class _SettingFieldState extends State<_SettingField> {
  late final controller = TextEditingController(text: widget.value);
  late String committed = widget.value;
  final focus = FocusNode();
  @override
  void initState() {
    super.initState();
    focus.addListener(changedFocus);
  }

  void changedFocus() {
    if (!focus.hasFocus) commit();
  }

  void commit() {
    final next = widget.normalize(controller.text);
    controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    if (next == committed) return;
    committed = next;
    widget.onCommit(next);
  }

  @override
  void didUpdateWidget(_SettingField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value && !focus.hasFocus) {
      committed = widget.value;
      controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    final next = widget.normalize(controller.text), save = widget.onCommit;
    // A back gesture can remove the field before focus notifications run.
    // Save after this frame's unmounting, without notifying ancestors mid-build.
    if (next != committed) scheduleMicrotask(() => save(next));
    focus.removeListener(changedFocus);
    focus.dispose();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextFormField(
    controller: controller,
    focusNode: focus,
    keyboardType: widget.keyboardType,
    decoration: widget.decoration,
    onFieldSubmitted: (_) => commit(),
    onTapOutside: (_) => focus.unfocus(),
  );
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});
  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.only(bottom: 120),
    children: [
      PageTitle(context.tr('设置'), subtitle: context.tr('让观看，更合你的心意')),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Glass(
          effect: GlassEffect.surface,
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            children: [
              if (SubscriptionScope.maybeOf(context) case final subscription?)
                ListTile(
                  leading: const Icon(CupertinoIcons.creditcard),
                  title: Text(context.tr('购买')),
                  trailing: const Icon(CupertinoIcons.chevron_right, size: 16),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          SubscriptionPage(controller: subscription),
                    ),
                  ),
                ),
              for (final entry in settingGroups.entries)
                ListTile(
                  leading: Icon(
                    entry.value.$2,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  title: Text(context.tr(entry.value.$1)),
                  trailing: const Icon(CupertinoIcons.chevron_right, size: 16),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => SettingsDetail(group: entry.key),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 20),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Glass(
          effect: GlassEffect.surface,
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              for (final iptv in [false, true])
                ListTile(
                  leading: Icon(
                    iptv ? CupertinoIcons.tv : CupertinoIcons.folder,
                  ),
                  title: Text(iptv ? 'IPTV' : context.tr('文件')),
                  trailing: const Icon(CupertinoIcons.chevron_right, size: 16),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ComingSoonPage(iptv: iptv),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 30),
      Center(
        child: Text(
          context.tr('Jellume\n为你的私人影院而生'),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, height: 1.9, color: Color(0xff8c99af)),
        ),
      ),
    ],
  );
}

class SettingsDetail extends StatefulWidget {
  final String group;
  const SettingsDetail({super.key, required this.group});
  @override
  State<SettingsDetail> createState() => _SettingsDetailState();
}

class _SettingsDetailState extends State<SettingsDetail> {
  late final _version = PackageInfo.fromPlatform().then((info) => info.version);
  http.Client? client;
  bool checking = false;
  AppMessage? updateMessage;
  String? releaseVersion;
  @override
  void dispose() {
    client?.close();
    super.dispose();
  }

  Future<void> checkUpdate() async {
    if (checking) return;
    setState(() {
      checking = true;
      updateMessage = null;
      releaseVersion = null;
    });
    final work = http.Client();
    client = work;
    try {
      final response = await work
          .get(
            Uri.parse(
              'https://api.github.com/repos/eater-altria/MyJellyfinClient/releases/latest',
            ),
            headers: {'Accept': 'application/vnd.github+json'},
          )
          .timeout(const Duration(seconds: 15));
      if (!mounted) return;
      if (response.statusCode == 404) {
        updateMessage = AppMessage('上游项目尚无正式版本');
      } else if (response.statusCode == 403 || response.statusCode == 429) {
        updateMessage = AppMessage('GitHub 请求受限，请稍后重试');
      } else if (response.statusCode != 200) {
        updateMessage = AppMessage('检查失败（HTTP {0}）', [response.statusCode]);
      } else {
        final data = object(jsonDecode(response.body));
        final version = string(data['tag_name']);
        if (data['draft'] == true ||
            data['prerelease'] == true ||
            !RegExp(r'^v?\d+\.\d+\.\d+$').hasMatch(version)) {
          updateMessage = AppMessage('上游返回了无效的正式版本信息');
        } else {
          releaseVersion = version;
          updateMessage = AppMessage('桌面参考项目最新正式版本：{0}。移动版安装包尚未发布。', [version]);
        }
      }
    } on TimeoutException {
      if (mounted) updateMessage = AppMessage('检查超时，请重试');
    } catch (_) {
      if (mounted) updateMessage = AppMessage('无法连接 GitHub，请检查网络后重试');
    } finally {
      work.close();
      if (mounted) setState(() => checking = false);
    }
  }

  Widget toggle(AppState app, String key, String title, [String? subtitle]) {
    final value = app.flag(key);
    void change(bool next) => app.setSetting(key, next);
    final label = Text(title, style: const TextStyle(fontSize: 14));
    final description = subtitle == null
        ? null
        : Text(subtitle, style: const TextStyle(fontSize: 11, height: 1.6));
    if (MediaQuery.highContrastOf(context) ||
        MediaQuery.disableAnimationsOf(context)) {
      return SwitchListTile.adaptive(
        title: label,
        subtitle: description,
        value: value,
        onChanged: change,
      );
    }
    return MergeSemantics(
      child: ListTile(
        title: label,
        subtitle: description,
        onTap: () => change(!value),
        trailing: liquid.GlassSwitch(
          value: value,
          onChanged: change,
          activeColor: Theme.of(context).colorScheme.primary,
          quality: Glass.shadersReady
              ? liquid.GlassQuality.standard
              : liquid.GlassQuality.minimal,
        ),
      ),
    );
  }

  Widget choices(
    AppState app,
    String key,
    String title,
    List<String> options, {
    List<Object>? values,
  }) => ListTile(
    key: ValueKey('setting/$key'),
    title: Text(title, style: const TextStyle(fontSize: 14)),
    trailing: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 160),
      child: DropdownButton<Object>(
        value: (values ?? options).contains(app.settings[key])
            ? app.settings[key]
            : (values ?? options).contains(AppState.defaults[key])
            ? AppState.defaults[key]
            : (values ?? options).first,
        isExpanded: true,
        borderRadius: BorderRadius.circular(20),
        dropdownColor: Theme.of(context).colorScheme.surface,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        underline: const SizedBox.shrink(),
        items: List.generate(
          options.length,
          (i) => DropdownMenuItem(
            value: values?[i] ?? options[i],
            child: Text(
              options[i],
              style: const TextStyle(fontSize: 12),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        onChanged: (v) {
          if (v != null) app.setSetting(key, v);
        },
      ),
    ),
  );
  Widget slider(
    AppState app,
    String key,
    String title,
    double min,
    double max, {
    String unit = '',
    double scale = 1,
  }) {
    double? pending;
    return StatefulBuilder(
      builder: (context, local) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
        child: Column(
          children: [
            LayoutBuilder(
              builder: (context, constraints) => Row(
                children: [
                  Expanded(
                    child: Text(title, style: const TextStyle(fontSize: 14)),
                  ),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth * .5,
                    ),
                    child: Text(
                      '${((pending ?? app.value(key)) * scale).toStringAsFixed(unit == '%' ? 0 : 1)}$unit',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 12,
                        color: secondaryText(context),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Slider(
              value: (pending ?? app.value(key)).clamp(min, max),
              min: min,
              max: max,
              divisions: max - min >= 10 ? (max - min).round() : 20,
              onChanged: (v) => local(() => pending = v),
              onChangeEnd: (v) {
                local(() => pending = null);
                app.setSetting(key, v);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget group(String title, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 0, 10),
          child: Text(
            title,
            style: TextStyle(fontSize: 12, color: secondaryText(context)),
          ),
        ),
        Glass(
          effect: GlassEffect.surface,
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(children: children),
        ),
      ],
    ),
  );
  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(context, (s) => s.settings)!;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Ambient(
        child: SafeArea(
          child: Column(
            children: [
              GlassHeader(context.tr(settingGroups[widget.group]!.$1)),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: switch (widget.group) {
                    'general' => [
                      group(context.tr('个性化'), [
                        choices(app, 'language', context.tr('语言'), [
                          context.tr('跟随系统'),
                          ...appLanguageNames.skip(1),
                        ], values: appLanguageValues),
                        choices(
                          app,
                          'themeMode',
                          context.tr('外观'),
                          [
                            context.tr('跟随系统'),
                            context.tr('浅色'),
                            context.tr('深色'),
                          ],
                          values: ['system', 'light', 'dark'],
                        ),
                        ListTile(
                          title: Text(
                            context.tr('主题强调色'),
                            style: TextStyle(fontSize: 14),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                          child: Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            children:
                                [
                                      0xff0a84ff,
                                      0xff30b0c7,
                                      0xff34c759,
                                      0xffbf5af2,
                                      0xffff9f0a,
                                      0xffff6482,
                                      0xffff453a,
                                      0xff7d7aff,
                                    ]
                                    .map(
                                      (color) => Semantics(
                                        label: context.tr('强调色 {0}', [
                                          color.toRadixString(16),
                                        ]),
                                        selected:
                                            app.settings['accentColor'] ==
                                            color,
                                        button: true,
                                        child: GestureDetector(
                                          onTap: () => app.setSetting(
                                            'accentColor',
                                            color,
                                          ),
                                          child: CircleAvatar(
                                            radius: 19,
                                            backgroundColor: Color(color),
                                            child:
                                                app.settings['accentColor'] ==
                                                    color
                                                ? const Icon(
                                                    CupertinoIcons.checkmark,
                                                    color: Colors.white,
                                                    size: 18,
                                                  )
                                                : null,
                                          ),
                                        ),
                                      ),
                                    )
                                    .toList(),
                          ),
                        ),
                        choices(
                          app,
                          'defaultModule',
                          context.tr('默认打开'),
                          [
                            context.tr('首页'),
                            context.tr('服务器'),
                            context.tr('搜索'),
                            context.tr('观看记录'),
                            context.tr('设置'),
                          ],
                          values: [0, 1, 2, 3, 4],
                        ),
                      ]),
                      group(context.tr('客户端标识'), [
                        ListTile(
                          title: Text('Jellyfin / Emby'),
                          subtitle: Text(
                            context.tr('{0} / {1} · 设备名称：{2}（固定）', [
                              ClientIdentity.name,
                              ClientIdentity.version,
                              ClientIdentity.device,
                            ]),
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ]),
                      group(context.tr('设备之间'), [
                        ListTile(
                          leading: const Icon(CupertinoIcons.cloud),
                          title: Text(
                            context.tr('WebDAV 服务器同步'),
                            style: TextStyle(fontSize: 14),
                          ),
                          trailing: const Icon(
                            CupertinoIcons.chevron_right,
                            size: 16,
                          ),
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => const SyncPage()),
                          ),
                        ),
                      ]),
                      ListTile(
                        title: Text(context.tr('恢复默认设置')),
                        onTap: () async {
                          final confirm = await showDialog<bool>(
                            context: context,
                            builder: (dialog) => GlassConfirmation(
                              title: Text(dialog.tr('恢复默认设置')),
                              content: Text(dialog.tr('将恢复显示、播放和弹幕等设置。')),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(dialog, false),
                                  child: Text(dialog.tr('取消')),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(dialog, true),
                                  child: Text(dialog.tr('确认')),
                                ),
                              ],
                            ),
                          );
                          if (confirm == true) await app.resetSettings();
                        },
                      ),
                      group(context.tr('关于与更新'), [
                        ListTile(
                          title: Text('Jellume'),
                          subtitle: FutureBuilder<String>(
                            future: _version,
                            builder: (context, value) => Text(
                              context.tr('{0} · Flutter 移动版', [
                                value.data ?? '…',
                              ]),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              OutlinedButton(
                                onPressed: checking ? null : checkUpdate,
                                child: Text(
                                  checking
                                      ? context.tr('正在检查…')
                                      : context.tr('检查参考项目更新'),
                                ),
                              ),
                              if (updateMessage != null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 10),
                                  child: Text(
                                    updateMessage!.resolve(context.strings),
                                    style: const TextStyle(
                                      fontSize: 12,
                                      height: 1.6,
                                    ),
                                  ),
                                ),
                              if (releaseVersion != null)
                                TextButton(
                                  onPressed: () => launchUrl(
                                    Uri.parse(
                                      'https://github.com/eater-altria/MyJellyfinClient/releases',
                                    ),
                                    mode: LaunchMode.externalApplication,
                                  ),
                                  child: Text(context.tr('前往 GitHub Release')),
                                ),
                            ],
                          ),
                        ),
                      ]),
                    ],
                    'list' => [
                      group(context.tr('媒体库封面'), [
                        choices(
                          app,
                          'libraryCoverSource',
                          context.tr('封面来源'),
                          [context.tr('服务器封面'), context.tr('库内封面拼图')],
                          values: ['server', 'collage'],
                        ),
                        ListTile(
                          subtitle: Text(
                            context.tr(
                              '仅影响“我的媒体”中的媒体库入口。拼图使用库内最多 4 张可用影视封面；服务器封面加载失败时仍自动回退到拼图。',
                            ),
                            style: TextStyle(fontSize: 11, height: 1.6),
                          ),
                        ),
                      ]),
                      group(context.tr('图片缓存'), [const ArtworkCacheSettings()]),
                      group(context.tr('媒体展示'), [
                        toggle(app, 'thumbnailFill', context.tr('缩略图铺满')),
                        toggle(
                          app,
                          'showPreviewImage',
                          context.tr('显示预览图片'),
                          context.tr('关闭后不加载海报、详情背景和 LOGO'),
                        ),
                        toggle(app, 'showPlayProgress', context.tr('显示播放进度')),
                        toggle(app, 'showMediaDuration', context.tr('显示媒体时长')),
                        toggle(app, 'showResolution', context.tr('显示分辨率')),
                        toggle(app, 'simplifyResolution', context.tr('简化分辨率')),
                        toggle(app, 'showFileSize', context.tr('显示文件大小')),
                        toggle(app, 'showFrameRate', context.tr('显示帧率')),
                        toggle(app, 'showNewBadge', context.tr('最近添加标记')),
                        toggle(app, 'showHdrBadge', context.tr('HDR 标记')),
                        toggle(app, 'showFolderTime', context.tr('显示文件夹日期')),
                        toggle(
                          app,
                          'preferEmbeddedCover',
                          context.tr('优先使用媒体封面'),
                        ),
                        slider(
                          app,
                          'previewTimePercent',
                          context.tr('章节预览位置'),
                          0,
                          100,
                          unit: '%',
                        ),
                        toggle(
                          app,
                          'sortFoldersSeparately',
                          context.tr('文件夹优先排序'),
                          context.tr('下次查询列表时生效'),
                        ),
                      ]),
                    ],
                    'playback' => [
                      group(context.tr('进度与跳转'), [
                        toggle(
                          app,
                          'resumeFromLastPosition',
                          context.tr('从上次位置继续播放'),
                        ),
                        slider(
                          app,
                          'rewindSeconds',
                          context.tr('后退间隔'),
                          5,
                          120,
                          unit: context.tr(' 秒'),
                        ),
                        slider(
                          app,
                          'forwardSeconds',
                          context.tr('前进间隔'),
                          5,
                          120,
                          unit: context.tr(' 秒'),
                        ),
                      ]),
                      group(context.tr('缓存'), [
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: _SettingField(
                            value: '${app.value('playerCacheSizeMB').round()}',
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: context.tr('预读缓存上限'),
                              suffixText: 'MB',
                              helperText: context.tr('1–8192 MB，下次播放时生效'),
                            ),
                            normalize: (v) =>
                                '${(int.tryParse(v) ?? app.value('playerCacheSizeMB').round()).clamp(1, 8192)}',
                            onCommit: (v) => app.setSetting(
                              'playerCacheSizeMB',
                              int.parse(v),
                            ),
                          ),
                        ),
                      ]),
                    ],
                    'interface' => [
                      group(context.tr('播放控件'), [
                        slider(
                          app,
                          'autoHideControlsSeconds',
                          context.tr('自动隐藏控件'),
                          1,
                          15,
                          unit: context.tr(' 秒'),
                        ),
                        toggle(
                          app,
                          'autoFullscreenOnPlay',
                          context.tr('开始播放时横屏'),
                        ),
                        toggle(app, 'showSkipButtons', context.tr('显示快进快退按钮')),
                        toggle(
                          app,
                          'showSwitchMediaButton',
                          context.tr('显示上一个 / 下一个视频按钮'),
                        ),
                        toggle(
                          app,
                          'showScreenshotButton',
                          context.tr('显示截图入口'),
                        ),
                      ]),
                    ],
                    'gesture' => [
                      group(context.tr('触屏操作'), [
                        ListTile(
                          title: Text(
                            context.tr('轻点显示 / 隐藏控件'),
                            style: TextStyle(fontSize: 14),
                          ),
                          subtitle: Text(
                            context.tr(
                              '双击画面暂停 / 播放；长按左右两侧临时变速；左侧上下滑动调亮度，右侧调系统媒体音量，最高 100%；屏幕顶部为调节死区',
                            ),
                            style: TextStyle(fontSize: 11),
                          ),
                        ),
                        slider(
                          app,
                          'swipeSeekSecondsPerScreen',
                          context.tr('横向拖动灵敏度'),
                          30,
                          300,
                          unit: context.tr(' 秒/屏宽'),
                        ),
                        ListTile(
                          subtitle: Text(
                            context.tr(
                              '横向拖动实时快进 / 快退并预览画面，松手停在目标位置。数值越大越灵敏；按整屏宽度换算跳转秒数。',
                            ),
                            style: TextStyle(fontSize: 11, height: 1.6),
                          ),
                        ),
                        choices(
                          app,
                          'longPressLeftRate',
                          context.tr('长按左侧倍速'),
                          ['0.25×', '0.5×', '1×', '1.5×', '2×', '3×'],
                          values: [.25, .5, 1.0, 1.5, 2.0, 3.0],
                        ),
                        choices(
                          app,
                          'longPressRightRate',
                          context.tr('长按右侧倍速'),
                          ['0.5×', '1×', '1.5×', '2×', '3×'],
                          values: [.5, 1.0, 1.5, 2.0, 3.0],
                        ),
                      ]),
                    ],
                    'video' => [
                      group(context.tr('解码与截图'), [
                        toggle(
                          app,
                          'preferHwDecode',
                          context.tr('优先硬件加速'),
                          context.tr('下次播放时生效'),
                        ),
                        choices(
                          app,
                          'screenshotFormat',
                          context.tr('截图格式'),
                          ['JPEG', 'PNG'],
                          values: ['jpg', 'png'],
                        ),
                        ListTile(
                          subtitle: Text(
                            context.tr('HDR 显示和色彩准确性需在支持的真机上单独验证。'),
                            style: TextStyle(fontSize: 11, height: 1.6),
                          ),
                        ),
                      ]),
                    ],
                    'audio' => [
                      group(context.tr('音轨'), [
                        toggle(
                          app,
                          'rememberAudioTrack',
                          context.tr('记住选择的音轨'),
                        ),
                        choices(
                          app,
                          'preferredAudioLanguage',
                          context.tr('偏好音频语言'),
                          [
                            context.tr('默认'),
                            context.tr('中文'),
                            context.tr('英文'),
                            context.tr('日语'),
                          ],
                          values: ['auto', 'chi', 'eng', 'jpn'],
                        ),
                      ]),
                    ],
                    'subtitle' => [
                      group(context.tr('字幕偏好'), [
                        toggle(app, 'rememberSubtitle', context.tr('记住选择的字幕')),
                        choices(
                          app,
                          'preferredSubtitleLanguage',
                          context.tr('偏好字幕语言'),
                          [
                            context.tr('默认'),
                            context.tr('简体中文'),
                            context.tr('繁体中文'),
                            context.tr('英文'),
                            context.tr('关闭字幕'),
                          ],
                          values: ['auto', 'zh-Hans', 'zh-Hant', 'eng', 'off'],
                        ),
                        choices(
                          app,
                          'externalSubtitleRule',
                          context.tr('外挂字幕规则'),
                          [
                            context.tr('同目录同名'),
                            context.tr('同目录'),
                            context.tr('不加载'),
                          ],
                          values: ['sameFolderSameName', 'sameFolder', 'none'],
                        ),
                        ListTile(
                          subtitle: Text(
                            context.tr('播放设置中可选择音轨、字幕或导入本地字幕文件。'),
                            style: TextStyle(fontSize: 11),
                          ),
                        ),
                      ]),
                    ],
                    'danmaku' => [
                      group(context.tr('弹幕来源'), [
                        toggle(app, 'danmakuEnabled', context.tr('启用弹幕')),
                        choices(
                          app,
                          'danmakuSource',
                          context.tr('默认来源'),
                          [context.tr('服务器插件'), context.tr('自定义 API')],
                          values: ['server', 'api'],
                        ),
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: _SettingField(
                            value: app.text('danmakuApiUrl'),
                            normalize: (v) => v.trim(),
                            keyboardType: TextInputType.url,
                            decoration: InputDecoration(
                              labelText: context.tr('弹弹play 兼容 API 地址'),
                            ),
                            onCommit: (v) => app.setSetting('danmakuApiUrl', v),
                          ),
                        ),
                      ]),
                      group(context.tr('显示与同步'), [
                        slider(
                          app,
                          'danmakuOpacity',
                          context.tr('不透明度'),
                          .1,
                          1,
                          unit: '%',
                          scale: 100,
                        ),
                        slider(
                          app,
                          'danmakuFontSize',
                          context.tr('字号'),
                          12,
                          48,
                        ),
                        slider(
                          app,
                          'danmakuArea',
                          context.tr('显示区域'),
                          .25,
                          1,
                          unit: '%',
                          scale: 100,
                        ),
                        slider(
                          app,
                          'danmakuDuration',
                          context.tr('显示时长'),
                          4,
                          20,
                          unit: context.tr(' 秒'),
                          scale: AppState.danmakuDurationScale,
                        ),
                        slider(
                          app,
                          'danmakuOffset',
                          context.tr('时间偏移'),
                          -600,
                          600,
                          unit: context.tr(' 秒'),
                        ),
                      ]),
                    ],
                    _ => [],
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ComingSoonPage extends StatefulWidget {
  final bool iptv;
  const ComingSoonPage({super.key, this.iptv = false});
  @override
  State<ComingSoonPage> createState() => _ComingSoonPageState();
}

class _ComingSoonPageState extends State<ComingSoonPage> {
  bool network = false;
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.transparent,
    body: Ambient(
      child: SafeArea(
        child: Column(
          children: [
            GlassHeader(widget.iptv ? 'IPTV' : context.tr('文件')),
            if (!widget.iptv)
              Padding(
                padding: const EdgeInsets.all(20),
                child: SegmentedButton<bool>(
                  segments: [
                    ButtonSegment(
                      value: false,
                      label: Text(context.tr('本地文件')),
                    ),
                    ButtonSegment(value: true, label: Text(context.tr('网络链接'))),
                  ],
                  selected: {network},
                  onSelectionChanged: (s) => setState(() => network = s.first),
                ),
              ),
            Expanded(
              child: FeedbackPane(
                title: widget.iptv
                    ? context.tr('精彩，正在路上')
                    : network
                    ? context.tr('用链接发现更多内容')
                    : context.tr('你的本地放映室'),
                message: widget.iptv
                    ? context.tr('M3U 播放列表与直播电视即将推出。')
                    : network
                    ? context.tr('网络链接播放即将推出。')
                    : context.tr('本地文件与文件夹播放即将推出。\n现在可以连接服务器，开始观看。'),
                icon: widget.iptv ? CupertinoIcons.tv : CupertinoIcons.folder,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
