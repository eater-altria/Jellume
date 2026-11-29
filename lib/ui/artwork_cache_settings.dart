import 'package:material_ui/material_ui.dart';
import '../core/artwork_cache.dart';
import '../l10n/strings.dart';

class ArtworkCacheSettings extends StatefulWidget {
  final ArtworkCache? cache;
  const ArtworkCacheSettings({super.key, this.cache});
  @override
  State<ArtworkCacheSettings> createState() => _ArtworkCacheSettingsState();
}

class _ArtworkCacheSettingsState extends State<ArtworkCacheSettings> {
  ArtworkCache get cache => widget.cache ?? ArtworkCache.instance;
  late Future<({int bytes, int count})> usage;
  bool clearing = false;
  @override
  void initState() {
    super.initState();
    usage = cache.stats();
  }

  Future<void> clear() async {
    setState(() => clearing = true);
    try {
      await cache.clear();
      PaintingBinding.instance.imageCache.clear();
      if (mounted) setState(() => usage = cache.stats());
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.tr('清理失败，请重试'))));
      }
    } finally {
      if (mounted) setState(() => clearing = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ListTile(
        title: Text(context.tr('本地图片缓存')),
        subtitle: FutureBuilder<({int bytes, int count})>(
          future: usage,
          builder: (context, snapshot) => Text(
            snapshot.hasData
                ? context.tr('已缓存 {0} 张图片 · {1} MB', [
                    snapshot.data!.count,
                    (snapshot.data!.bytes / (1024 * 1024)).toStringAsFixed(1),
                  ])
                : context.tr(snapshot.hasError ? '无法读取缓存，仍可在线加载图片' : '正在统计…'),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Text(
          context.tr(
            '海报、背景、演员头像、章节图和 LOGO 按需缓存。上限 {0} MB；{1} 天未使用自动清理，超限优先淘汰较少使用且较久未看的图片。',[cache.maxBytes ~/ (1024 * 1024),cache.unusedAge.inDays],
          ),
          style: const TextStyle(fontSize: 12, height: 1.6),
        ),
      ),
      Padding(
        padding: const EdgeInsets.all(16),
        child: Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            onPressed: clearing ? null : clear,
            child: Text(context.tr(clearing ? '正在清理…' : '清空图片缓存')),
          ),
        ),
      ),
    ],
  );
}
