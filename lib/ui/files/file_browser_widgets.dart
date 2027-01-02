part of 'file_browser.dart';

class _FileBrowserSwitch extends StatelessWidget {
  const _FileBrowserSwitch({required this.library, required this.onChanged});

  final bool library;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final tv = TvMode.of(context);
    final dark = isDark(context);
    final size = tv ? 18.0 : 15.0;
    final scaled = MediaQuery.textScalerOf(context).scale(size);
    final color = CupertinoColors.label.resolveFrom(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: SizedBox(
        width: math.max(tv ? 240.0 : 188.0, scaled * 10 + 36),
        height: math.max(tv ? 58.0 : 48.0, scaled * 1.4 + 26),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: color.withValues(alpha: dark ? .16 : .065),
                  shape: const StadiumBorder(),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: AnimatedAlign(
                    alignment: library
                        ? AlignmentDirectional.centerEnd
                        : AlignmentDirectional.centerStart,
                    duration: TvMode.reduceMotionOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    child: FractionallySizedBox(
                      widthFactor: .5,
                      heightFactor: 1,
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          color: dark ? const Color(0xff636366) : Colors.white,
                          shape: const StadiumBorder(),
                          shadows: const [
                            BoxShadow(
                              color: Color(0x14000000),
                              blurRadius: 7,
                              offset: Offset(0, 2),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Row(
              children: [
                for (final value in [false, true])
                  Expanded(
                    child: Semantics(
                      selected: library == value,
                      child: TvAction(
                        radius: 24,
                        onPressed: () => onChanged(value),
                        child: Center(
                          child: Text(
                            context.tr(value ? '媒体库' : '文件'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: color,
                              fontSize: size,
                              fontWeight: library == value
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PinnedFolders extends StatelessWidget {
  const _PinnedFolders({required this.paths, required this.onOpen});

  final List<String> paths;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final tv = TvMode.of(context);
    final size = tv ? 18.0 : 13.5;
    final blue = CupertinoColors.systemBlue.resolveFrom(context);
    final color = CupertinoColors.label.resolveFrom(context);
    return SizedBox(
      height: math.max(
        tv ? 54.0 : 44.0,
        MediaQuery.textScalerOf(context).scale(size) * 1.3 + 26,
      ),
      child: LayoutBuilder(
        builder: (context, bounds) => ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: tv ? 28 : 16),
          itemCount: paths.length,
          separatorBuilder: (_, _) => const SizedBox(width: 7),
          itemBuilder: (context, index) {
            final path = paths[index];
            return ConstrainedBox(
              constraints: BoxConstraints(maxWidth: bounds.maxWidth * .8),
              child: TvAction(
                key: ValueKey(('pin', path)),
                onPressed: () => onOpen(path),
                child: Center(
                  widthFactor: 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: blue.withValues(
                        alpha: isDark(context) ? .22 : .09,
                      ),
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: tv ? 14 : 10,
                        vertical: tv ? 9 : 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            CupertinoIcons.pin_fill,
                            semanticLabel: context.tr('媒体库根目录'),
                            size: size,
                            color: blue,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              path,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: color,
                                fontSize: size,
                                height: 1.3,
                                letterSpacing: -.15,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

// Both views use the same fixed row pitch for lazy building and focus recovery.
// Reserve two lines for long names, including when system text scaling is nonlinear.
class _EntryLayout {
  _EntryLayout({
    required double width,
    required TextScaler scale,
    required this.tv,
    required this.list,
    required bool hasStatus,
  }) {
    final minWidth = math.max(136.0, scale.scale(titleSize) * 6);
    columns = list || width < minWidth * 2 + columnGap
        ? 1
        : math.max(2, (width / math.max(minWidth, tv ? 265 : 196)).floor());
    final columnWidth = (width - columnGap * (columns - 1)) / columns;
    iconHeight = list
        ? (tv ? 46 : 34)
        : tv
        ? 76
        : (columnWidth * .32).clamp(52.0, 62.0);
    final lines =
        2 * (scale.scale(titleSize) * titleHeight).ceil() +
        (hasStatus ? 2 : 1) * (scale.scale(detailSize) * detailHeight).ceil();
    final padding = list ? (tv ? 16.0 : 6.0) : iconTop + iconHeight + iconGap;
    height = padding + lines + 2;
  }

  static const columnGap = 12.0;
  static const titleHeight = 1.17;
  static const detailHeight = 1.25;
  static const iconTop = 10.0;
  static const iconGap = 6.0;
  final bool tv, list;
  double get titleSize => tv ? 20 : 17;
  double get detailSize => tv ? 16 : 14;
  late final int columns;
  late final double iconHeight, height;
}

class _FolderLabel extends StatelessWidget {
  const _FolderLabel({
    required this.pinned,
    required this.name,
    required this.style,
    this.centered = false,
  });

  final bool pinned, centered;
  final String name;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final text = Text(
      name,
      textAlign: centered ? TextAlign.center : TextAlign.start,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
    if (!pinned) return text;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          CupertinoIcons.circle_fill,
          size: TvMode.of(context) ? 11 : 9,
          color: CupertinoColors.systemOrange.resolveFrom(context),
          semanticLabel: context.tr('媒体库根目录'),
        ),
        const SizedBox(width: 6),
        Flexible(child: text),
      ],
    );
  }
}

class _FileEntryContent extends StatelessWidget {
  const _FileEntryContent({
    required this.layout,
    required this.file,
    required this.pinned,
    required this.opening,
    required this.metadata,
    required this.status,
  });

  final _EntryLayout layout;
  final RemoteFile file;
  final bool pinned, opening;
  final String metadata;
  final String? status;

  @override
  Widget build(BuildContext context) {
    final label = CupertinoColors.label.resolveFrom(context);
    final secondary = MediaQuery.highContrastOf(context)
        ? label
        : isDark(context)
        ? const Color(0xffaeaeb2)
        : const Color(0xff68686d);
    final textStyle = TextStyle(
      fontSize: layout.detailSize,
      height: _EntryLayout.detailHeight,
      color: secondary,
    );
    final caption = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: layout.list
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        _FolderLabel(
          pinned: pinned,
          name: file.name,
          centered: !layout.list,
          style: TextStyle(
            color: label,
            fontSize: layout.titleSize,
            height: _EntryLayout.titleHeight,
            fontWeight: layout.list ? FontWeight.w600 : FontWeight.w700,
            letterSpacing: -.25,
          ),
        ),
        if (metadata.isNotEmpty || status != null) const SizedBox(height: 2),
        if (metadata.isNotEmpty)
          Text(
            metadata,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textStyle,
          ),
        if (status != null)
          Text(
            status!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textStyle.copyWith(
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
      ],
    );
    final icon = TvFocusArtwork(
      radius: 10,
      child: SizedBox(
        height: layout.iconHeight,
        width: layout.iconHeight * 78 / 62,
        child: opening
            ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
            : file.isDirectory
            ? const CustomPaint(painter: _FolderPainter())
            : Icon(
                file.isVideo
                    ? CupertinoIcons.play_rectangle_fill
                    : CupertinoIcons.doc_text_fill,
                size: layout.iconHeight,
                color: file.isVideo
                    ? CupertinoColors.systemBlue.resolveFrom(context)
                    : secondary,
              ),
      ),
    );
    if (layout.list) {
      return Padding(
        padding: EdgeInsetsDirectional.only(start: 6, end: layout.tv ? 0 : 48),
        child: Row(
          children: [
            icon,
            const SizedBox(width: 14),
            Expanded(child: caption),
          ],
        ),
      );
    }
    return Column(
      children: [
        const SizedBox(height: _EntryLayout.iconTop),
        icon,
        const SizedBox(height: _EntryLayout.iconGap),
        caption,
      ],
    );
  }
}

class _FolderPainter extends CustomPainter {
  const _FolderPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 78, size.height / 62);
    final back = Path()
      ..moveTo(0, 10)
      ..quadraticBezierTo(0, 0, 10, 0)
      ..lineTo(24, 0)
      ..cubicTo(32, 0, 31, 7.5, 39, 7.5)
      ..lineTo(69, 7.5)
      ..quadraticBezierTo(78, 7.5, 78, 17)
      ..lineTo(78, 30)
      ..lineTo(0, 30)
      ..close();
    final paint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xff86d9ff), Color(0xff39a8fc), Color(0xff2386e1)],
      ).createShader(const Rect.fromLTWH(0, 0, 78, 20));
    canvas.drawPath(back, paint);
    final front = RRect.fromRectAndRadius(
      const Rect.fromLTWH(0, 13, 78, 49),
      const Radius.circular(8),
    );
    paint.shader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Color(0xffc5efff),
        Color(0xff87d8ff),
        Color(0xff62bfff),
        Color(0xff49adff),
      ],
      stops: [0, .07, .52, 1],
    ).createShader(front.outerRect);
    canvas.drawRRect(front, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_FolderPainter oldDelegate) => false;
}
