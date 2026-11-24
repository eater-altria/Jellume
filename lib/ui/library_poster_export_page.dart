import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import '../core/api.dart';
import '../core/library_poster_export.dart';
import '../core/models.dart';
import '../core/state.dart';
import '../core/presentation.dart';
import '../l10n/strings.dart';
import 'page_visibility.dart';
import 'poster_renderer.dart';
import 'components.dart';

class LibraryPosterExportPage extends StatefulWidget {
  final Server server;
  final MediaItem library;
  const LibraryPosterExportPage({
    super.key,
    required this.server,
    required this.library,
  });
  @override
  State<LibraryPosterExportPage> createState() =>
      _LibraryPosterExportPageState();
}

class _LibraryPosterExportPageState extends State<LibraryPosterExportPage>
    with PageVisibility<LibraryPosterExportPage> {
  RequestScope? _scope;
  PosterExportResult? _result;
  AppState? _app;
  bool _busy = false, _sharing = false, _shared = false, _validAccount = true;
  bool _reading = false, _countKnown = false;
  final _count = TextEditingController(
    text: '${PosterRenderer.defaultItemsPerFile}',
  );
  bool _allInOne = false;
  PosterExportFormat _format = PosterExportFormat.jpeg;
  int get _itemsPerFile =>
      _allInOne ? (_total > 0 ? _total : 1) : (int.tryParse(_count.text) ?? 0);
  int _loaded = 0, _completed = 0, _total = 0, _missing = 0;
  String? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.of(context);
    if (_app != app) {
      _app?.removeListener(_accountChanged);
      _app = app;
      app.addListener(_accountChanged);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _export(countOnly: true);
      });
    }
  }

  void _accountChanged() {
    final server = _app?.active;
    final valid =
        server?.id == widget.server.id &&
        server?.userId == widget.server.userId &&
        server?.address == widget.server.address &&
        server?.token == widget.server.token;
    if (valid || !_validAccount) return;
    _scope?.cancel();
    _discardResult();
    if (mounted) {
      setState(() {
        _validAccount = false;
        _error = context.tr('账号已改变，请返回影视库重新导出');
      });
    }
  }

  @override
  void visibilityChanged(bool active) {
    if (!active && _busy) _scope?.cancel();
  }

  void _discardResult() {
    final old = _result;
    _result = null;
    // Native recipients may still read files after the share sheet closes.
    // Shared exports live in the OS temporary directory; never delete them
    // while another application might still be copying them.
    if (old != null && !_shared) unawaited(old.delete().catchError((_) {}));
    _shared = false;
  }

  Future<void> _export({bool countOnly = false}) async {
    if (_busy || _sharing || !isPageActive || !_validAccount) return;
    if (!countOnly && _itemsPerFile <= 0) return;
    _discardResult();
    final scope = RequestScope();
    _scope = scope;
    final api = _app!.api(widget.server), strings = context.strings;
    setState(() {
      _busy = true;
      _reading = true;
      _error = null;
      _loaded = _completed = _missing = 0;
    });
    try {
      final items = await loadLibraryPosters(
        api,
        widget.library,
        scope,
        onProgress: (count) {
          if (mounted && !scope.cancelled) setState(() => _loaded = count);
        },
      );
      scope.check();
      setState(() {
        _total = items.length;
        _countKnown = true;
        _reading = false;
      });
      if (countOnly) return;
      if (items.isEmpty) throw const FormatException('影视库中没有可导出的影视资源');
      final result = await PosterRenderer(strings).export(
        api: api,
        title: widget.library.localizedName(strings),
        items: items,
        scope: scope,
        itemsPerFile: _itemsPerFile,
        format: _format,
        onProgress: (completed, missing) {
          if (mounted && !scope.cancelled) {
            setState(() {
              _completed = completed;
              _missing = missing;
            });
          }
        },
      );
      if (!mounted || scope.cancelled || !_validAccount) {
        await result.delete();
        throw const Cancelled();
      }
      setState(() => _result = result);
    } catch (error) {
      if (mounted && _validAccount) {
        setState(
          () => _error = scope.cancelled
              ? strings.text('导出已取消，可重新开始')
              : error is FileSystemException
              ? strings.text('无法写入长图，请检查剩余存储空间后重试')
              : readableError(error, strings),
        );
      }
    } finally {
      scope.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _share(BuildContext anchor, List<PosterExportFile> files) async {
    if (_sharing || !_validAccount) return;
    final box = anchor.findRenderObject() as RenderBox;
    final origin = box.localToGlobal(Offset.zero) & box.size;
    setState(() {
      _sharing = true;
      _shared = true;
    });
    try {
      await File(
        '${files.first.file.parent.path}/.shared',
      ).writeAsBytes(const []);
      await SharePlus.instance.share(
        ShareParams(
          files: files
              .map(
                (entry) =>
                    XFile(entry.file.path, mimeType: entry.format.mimeType),
              )
              .toList(),
          sharePositionOrigin: origin,
        ),
      );
    } catch (_) {
      if (mounted) _message(context.tr('无法打开分享，请尝试保存图片'));
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  Future<void> _save(PosterExportFile entry) async {
    if (_sharing || !_validAccount) return;
    setState(() => _sharing = true);
    try {
      final bytes = await entry.file.readAsBytes();
      if (!mounted || !_validAccount) return;
      final path = await FilePicker.platform.saveFile(
        fileName: entry.file.uri.pathSegments.last,
        type: FileType.custom,
        allowedExtensions: [entry.format.extension],
        bytes: bytes,
      );
      if (mounted && path != null) _message(context.tr('图片已保存'));
    } catch (_) {
      if (mounted) _message(context.tr('保存失败，请检查剩余存储空间后重试'));
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  @override
  void dispose() {
    _scope?.cancel();
    _count.dispose();
    _app?.removeListener(_accountChanged);
    _discardResult();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final previewRows = <(int, PosterExportFile, PosterExportPreview?)>[
      if (result != null)
        for (var i = 0; i < result.files.length; i++) ...[
          (i, result.files[i], null),
          for (final preview in result.files[i].previews)
            (i, result.files[i], preview),
        ],
    ];
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('导出海报长图'))),
      body: Ambient(
        child: SafeArea(
          child: CustomScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.library.localizedName(context.strings),
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        context.tr(
                          '导出整库影视，不受当前筛选影响；剧集每部一张。2160 像素宽，每行 3 张高清海报，可上下滑动查看。',
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(context.tr('清晰度取决于服务器原图。图片较大，分享时建议选择原图。')),
                      const SizedBox(height: 12),
                      Text(context.tr('客户端将海报压缩到不超过 720 像素宽，JPEG 质量 90。')),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          for (final format in PosterExportFormat.values)
                            ChoiceChip(
                              label: Text(
                                context.tr(
                                  format == PosterExportFormat.jpeg
                                      ? 'JPEG（推荐）'
                                      : 'PNG（较大）',
                                ),
                              ),
                              selected: _format == format,
                              onSelected: _busy || _sharing || !_validAccount
                                  ? null
                                  : (_) => setState(() {
                                      _format = format;
                                      _discardResult();
                                    }),
                            ),
                        ],
                      ),
                      if (_countKnown &&
                          _format == PosterExportFormat.jpeg &&
                          _itemsPerFile > 0 &&
                          PosterRenderer.heightForItems(
                                _total < _itemsPerFile ? _total : _itemsPerFile,
                              ) >
                              65535)
                        Text(context.tr('所选长图超过 JPEG 高度范围，将使用 PNG 保留完整尺寸。')),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            _countKnown
                                ? context.tr('影视库总部数：{0} 部', [_total])
                                : context.tr('正在统计影视库总部数…'),
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          IconButton(
                            tooltip: context.tr('重新统计'),
                            onPressed: _busy || _sharing || !_validAccount
                                ? null
                                : () => _export(countOnly: true),
                            icon: const Icon(Icons.refresh),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        key: const ValueKey('poster-count'),
                        controller: _count,
                        enabled:
                            !_busy && !_sharing && _validAccount && !_allInOne,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.done,
                        onTapOutside: (_) => FocusScope.of(context).unfocus(),
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        decoration: InputDecoration(
                          labelText: context.tr('每张长图包含'),
                          suffixText: context.tr('部'),
                          errorText: _itemsPerFile <= 0
                              ? context.tr('请输入大于 0 的整数')
                              : null,
                        ),
                        onChanged: (_) => setState(_discardResult),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          for (final count in [18, 30, 60])
                            ChoiceChip(
                              label: Text(context.tr('{0} 部', [count])),
                              selected: !_allInOne && _itemsPerFile == count,
                              onSelected: _busy || _sharing || !_validAccount
                                  ? null
                                  : (_) => setState(() {
                                      _allInOne = false;
                                      _count.text = '$count';
                                      _discardResult();
                                    }),
                            ),
                          ChoiceChip(
                            label: Text(context.tr('整库一张')),
                            selected: _allInOne,
                            onSelected: _busy || _sharing || !_validAccount
                                ? null
                                : (_) => setState(() {
                                    _allInOne = !_allInOne;
                                    _discardResult();
                                  }),
                          ),
                        ],
                      ),
                      if (_countKnown && _itemsPerFile > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Text(
                            context.tr('预计生成 {0} 张长图 · 最大 {1} × {2} 像素', [
                              (_total / _itemsPerFile).ceil(),
                              PosterRenderer.width,
                              PosterRenderer.heightForItems(
                                _total < _itemsPerFile ? _total : _itemsPerFile,
                              ),
                            ]),
                          ),
                        ),
                      if (_itemsPerFile > 18)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            context.tr(
                              '长图高度随部数增加，单张海报不缩小。部分看图或分享应用可能缩小显示，建议发送原图或文件。',
                            ),
                          ),
                        ),
                      const SizedBox(height: 20),
                      if (_busy) ...[
                        LinearProgressIndicator(
                          value: _reading || _total == 0
                              ? null
                              : _completed / _total,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _reading
                              ? context.tr('正在读取影视库 · 已找到 {0} 部', [_loaded])
                              : context.tr('正在生成长图 · {0}/{1} 部', [
                                  _completed,
                                  _total,
                                ]),
                        ),
                        TextButton(
                          onPressed: () => _scope?.cancel(),
                          child: Text(context.tr('取消')),
                        ),
                      ] else ...[
                        if (_error != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text(_error!),
                          ),
                        if (result != null) ...[
                          Text(
                            context.tr('图片总大小：{0}', [
                              formatSize(
                                result.files
                                    .fold<int>(
                                      0,
                                      (sum, file) => sum + file.bytes,
                                    )
                                    .toDouble(),
                              ),
                            ]),
                          ),
                          Text(
                            context.tr('已生成 {0} 张长图 · 共 {1} 部', [
                              result.files.length,
                              result.count,
                            ]),
                          ),
                          if (_missing > 0)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(
                                context.tr('{0} 部海报缺失或下载失败，已保留片名占位；可重新生成以重试。', [
                                  _missing,
                                ]),
                              ),
                            ),
                          const SizedBox(height: 12),
                        ],
                        Wrap(
                          spacing: 12,
                          runSpacing: 8,
                          children: [
                            FilledButton.icon(
                              onPressed:
                                  _validAccount &&
                                      !_sharing &&
                                      (!_countKnown ||
                                          (_total > 0 && _itemsPerFile > 0))
                                  ? () => _export(countOnly: !_countKnown)
                                  : null,
                              icon: const Icon(Icons.image_outlined),
                              label: Text(
                                context.tr(
                                  !_countKnown
                                      ? '重新读取'
                                      : result == null
                                      ? '开始导出'
                                      : '重新生成',
                                ),
                              ),
                            ),
                            if (result != null)
                              Builder(
                                builder: (anchor) => OutlinedButton.icon(
                                  onPressed: _sharing
                                      ? null
                                      : () => _share(anchor, result.files),
                                  icon: const Icon(Icons.ios_share),
                                  label: Text(context.tr('分享全部')),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (result != null)
                SliverList.builder(
                  itemCount: previewRows.length,
                  itemBuilder: (context, rowIndex) {
                    final (index, entry, preview) = previewRows[rowIndex];
                    if (preview != null) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: AspectRatio(
                          aspectRatio: preview.width / preview.height,
                          child: Image.file(
                            preview.file,
                            fit: BoxFit.fill,
                            cacheWidth: 720,
                            errorBuilder: (_, _, _) => Center(
                              child: Text(context.tr('预览加载失败，请尝试保存图片')),
                            ),
                          ),
                        ),
                      );
                    }
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                      child: Wrap(
                        spacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            context.tr('第 {0} 张 · {1}–{2}', [
                              index + 1,
                              entry.first,
                              entry.last,
                            ]),
                          ),
                          Builder(
                            builder: (anchor) => TextButton.icon(
                              onPressed: _sharing
                                  ? null
                                  : () => _share(anchor, [entry]),
                              icon: const Icon(Icons.ios_share),
                              label: Text(context.tr('分享')),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: _sharing ? null : () => _save(entry),
                            icon: const Icon(Icons.save_alt),
                            label: Text(context.tr('保存图片')),
                          ),
                        ],
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}
