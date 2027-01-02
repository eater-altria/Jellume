part of 'search_history.dart';

double _tvSearchInset(double width) => (width * .035).clamp(12.0, 48.0);

class _TvSearchHeader extends StatelessWidget {
  const _TvSearchHeader({
    required this.controller,
    required this.onSearch,
    required this.files,
    required this.focus,
    required this.enabled,
  });
  final bool files;
  final FocusNode focus;
  final bool Function() enabled;

  final TextEditingController controller;
  final VoidCallback onSearch;

  Future<void> _input(
    BuildContext context,
    ConnectTelevision host,
    bool online,
  ) async {
    void Function(String?)? resolve;
    if (host case final ConnectSearchPairing pairing when !online) {
      resolve = pairing.reserveSearch(files ? 'files' : 'search');
      if (resolve == null) return;
    }
    String? restored;
    try {
      if (!online) await openConnect(context, inputOnly: true);
      if (!context.mounted ||
          !enabled() ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      tvRequestFocus(focus);
      if (resolve == null) return;
      await WidgetsBinding.instance.endOfFrame;
      if (context.mounted &&
          enabled() &&
          ModalRoute.isCurrentOf(context) == true) {
        restored = ConnectInputs.sessionAt(focus, controller);
      }
    } finally {
      resolve?.call(restored);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bus = ConnectScope.maybeOf(context);
    final theme = Theme.of(context);
    final hint = context.tr('电影、剧集、合集…');
    final term = controller.text.trim();
    final spacing = (MediaQuery.sizeOf(context).height * .045).clamp(
      12.0,
      32.0,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final inset = _tvSearchInset(constraints.maxWidth);
        return Padding(
          padding: EdgeInsets.fromLTRB(inset, spacing, inset, spacing),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(
                  context.tr('搜索'),
                  style: theme.textTheme.headlineLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              SizedBox(height: spacing * .75),
              Glass(
                effect: GlassEffect.scrollOverlay,
                prominent: true,
                radius: 20,
                padding: EdgeInsets.zero,
                child: Row(
                  children: [
                    Expanded(
                      child: TvKeyboardTarget(
                        label: hint,
                        focusNode: focus,
                        connectField: files
                            ? ConnectField.files
                            : ConnectField.search,
                        connectEnabled: enabled,
                        controller: controller,
                        onSubmitted: (_) => onSearch(),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 16,
                          ),
                          child: Row(
                            children: [
                              const Icon(CupertinoIcons.search),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  hint,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleMedium,
                                ),
                              ),
                              if (term.isNotEmpty)
                                Expanded(
                                  child: Text(
                                    term,
                                    textAlign: TextAlign.end,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(
                                          color: theme.colorScheme.primary,
                                        ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (term.isNotEmpty)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 8),
                        child: IconButton(
                          tooltip: context.tr('清空搜索'),
                          icon: const Icon(CupertinoIcons.xmark_circle_fill),
                          onPressed: () {
                            // Restore focus before removing its clear button.
                            FocusManager.instance.primaryFocus
                                ?.focusInDirection(
                                  Directionality.of(context) ==
                                          TextDirection.ltr
                                      ? TraversalDirection.left
                                      : TraversalDirection.right,
                                );
                            controller.clear();
                            onSearch();
                          },
                        ),
                      ),
                    if (bus != null && bus.television)
                      ConnectPhysicalOnly(
                        child: ListenableBuilder(
                          listenable: bus.host,
                          builder: (context, _) {
                            final online = bus.host.devices.any(
                              (d) =>
                                  d.online &&
                                  d.permissions.contains(
                                    ConnectPermission.textInput,
                                  ),
                            );
                            return IconButton(
                              tooltip: context.tr(online ? '用手机输入' : '扫码输入'),
                              icon: Icon(
                                online
                                    ? Icons.keyboard_outlined
                                    : Icons.qr_code,
                              ),
                              onPressed: () =>
                                  _input(context, bus.host, online),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
