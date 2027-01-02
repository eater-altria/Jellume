part of 'mobile.dart';

extension _IdlePlayer on _Remote {
  Future<void> resumeItem(Server server, MediaItem item) async {
    if (resumeRequest != null || !visible || !foreground || p.isNotEmpty) {
      return;
    }
    final scope = resumeRequest = RequestScope();
    try {
      await chooseMediaTarget(
        context,
        server,
        item,
        null,
        resumeOnTv: true,
        owner: scope,
      );
    } finally {
      scope.cancel();
      resumeRequest = null;
    }
  }

  Widget idle(bool wide, double height) {
    final bus = ConnectScope.of(context);
    final player = bus.player != null;
    final server = AppScope.select(context, (app) => app.active)?.active;
    final showResume =
        server != null && !player && allowed(ConnectPermission.mediaLaunch);
    final compact = height < 650;
    // Reserve space for both actions and the first landscape card, down to
    // a compact illustration. At large text sizes the whole view scrolls.
    final imageHeight = showResume && !wide
        ? (height - 380).clamp(105.0, 310.0)
        : (height * .53).clamp(118.0, 320.0);
    final image = ConstrainedBox(
      constraints: BoxConstraints(maxHeight: imageHeight),
      child: AspectRatio(
        aspectRatio: 1080 / 600,
        child: Image.asset(
          'assets/remote/connected.webp',
          fit: BoxFit.contain,
          excludeFromSemantics: true,
        ),
      ),
    );
    Widget action(
      String label,
      IconData icon,
      VoidCallback press, {
      bool primary = false,
    }) => FilledButton.icon(
      onPressed: press,
      style: FilledButton.styleFrom(
        foregroundColor: primary ? Theme.of(context).colorScheme.surface : ink,
        backgroundColor: primary ? ink : surface,
        iconColor: primary ? Theme.of(context).colorScheme.surface : ink,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        minimumSize: Size(
          MediaQuery.sizeOf(context).width < 350 ? 136 : 148,
          46,
        ),
        textStyle: Theme.of(context).textTheme.titleSmall
            ?.copyWith(fontSize: 15, fontWeight: FontWeight.w600),
      ),
      icon: Icon(icon, size: 22),
      label: Text(tr(label), textAlign: TextAlign.center),
    );
    final actions = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            tr('电视已连接'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: height < 470 ? 22 : 26,
              fontWeight: FontWeight.w800,
              color: ink,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            tr('选一部影片，在电视上播放'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w500,
              color: muted,
            ),
          ),
          SizedBox(height: compact ? 12 : 20),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 10,
            runSpacing: 8,
            children: [
              action(
                player ? '返回播放器' : '浏览媒体库',
                player ? Icons.play_circle_outline : Icons.layers_outlined,
                () => browseConnectLibrary(context),
                primary: true,
              ),
              action('使用遥控器', Icons.settings_remote_outlined, () => select(0)),
            ],
          ),
        ],
      ),
    );
    return Column(
      children: [
        if (wide)
          Row(
            children: [
              Expanded(child: image),
              Expanded(child: actions),
            ],
          )
        else ...[
          if (!compact) const SizedBox(height: 6),
          image,
          SizedBox(height: compact ? 2 : 14),
          actions,
        ],
        if (showResume) ...[
          SizedBox(height: compact ? 12 : 24),
          _IdleResume(
            key: ObjectKey(server),
            server: server,
            fetch: (offset, scope) => bus.app.resumePage(server, offset, scope),
            onResume: (item) => resumeItem(server, item),
          ),
        ],
      ],
    );
  }
}

class _IdleResume extends StatefulWidget {
  const _IdleResume({
    required super.key,
    required this.server,
    required this.fetch,
    required this.onResume,
  });
  final PageFetcher fetch;
  final ValueChanged<MediaItem> onResume;
  final Server server;
  @override
  State<_IdleResume> createState() => _IdleResumeState();
}

class _IdleResumeState extends State<_IdleResume>
    with PageVisibility<_IdleResume> {
  late final pager = MediaPager(widget.fetch);
  @override
  void visibilityChanged(bool active) {
    if (!active) {
      pager.pause();
      return;
    }
    final interrupted = pager.interrupted;
    unawaited(pager.resume());
    if (!interrupted) unawaited(pager.load(refresh: true));
  }

  @override
  void dispose() {
    pager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MediaSection(
    server: widget.server,
    title: context.tr('继续观看'),
    pager: pager,
    landscape: true,
    active: isPageActive,
    onResume: widget.onResume,
  );
}
