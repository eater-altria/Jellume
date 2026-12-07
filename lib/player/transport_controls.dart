import '../l10n/strings.dart';
import '../ui/tv_mode.dart';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

class PlaybackTransportControls extends StatelessWidget {
  final bool playing, showSwitch;
  final int rewindSeconds, forwardSeconds;
  final VoidCallback? onPlayPause, onPrevious, onNext, onRewind, onForward;
  final FocusNode? playPauseFocusNode;
  final List<Widget> actions;
  final ValueChanged<BuildContext>? onSettings;
  const PlaybackTransportControls({
    super.key,
    required this.playing,
    required this.showSwitch,
    required this.rewindSeconds,
    required this.forwardSeconds,
    this.onPlayPause,
    this.playPauseFocusNode,
    this.onPrevious,
    this.onNext,
    this.onRewind,
    this.onForward,
    this.actions = const [],
    this.onSettings,
  });

  @override
  Widget build(BuildContext context) {
    if (TvMode.of(context)) return _tvControls(context);
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: constraints.hasBoundedWidth ? constraints.maxWidth : 0,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              if (onRewind != null)
                _seekButton(
                  context,
                  rewindSeconds,
                  forward: false,
                  action: onRewind!,
                ),
              if (showSwitch)
                _button(
                  context.tr('上一个视频'),
                  CupertinoIcons.backward_end_fill,
                  onPrevious,
                ),
              _button(
                playing ? context.tr('暂停') : context.tr('播放'),
                playing ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
                onPlayPause,
                focusNode: playPauseFocusNode,
              ),
              if (showSwitch)
                _button(
                  context.tr('下一个视频'),
                  CupertinoIcons.forward_end_fill,
                  onNext,
                ),
              if (onForward != null)
                _seekButton(
                  context,
                  forwardSeconds,
                  forward: true,
                  action: onForward!,
                ),
              ...actions,
            ],
          ),
        ),
      ),
    );
  }

  Widget _tvControls(BuildContext context) {
    final theme = Theme.of(context);
    final buttonStyle = OutlinedButton.styleFrom(
      minimumSize: const Size(0, 48),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      foregroundColor: theme.colorScheme.onSurface,
      backgroundColor: theme.colorScheme.onSurface.withValues(alpha: .08),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      textStyle: theme.textTheme.titleMedium,
    );
    Widget button(String label, VoidCallback? action, {FocusNode? focus}) =>
        OutlinedButton(
          focusNode: focus,
          onPressed: action,
          style: buttonStyle,
          child: Text(label, textAlign: TextAlign.center),
        );

    final buttons = [
      if (showSwitch) button(context.tr('上一个视频'), onPrevious),
      if (onRewind != null)
        button(context.tr('快退 {0} 秒', [rewindSeconds]), onRewind),
      button(
        playing ? context.tr('暂停') : context.tr('播放'),
        onPlayPause,
        focus: playPauseFocusNode,
      ),
      if (onForward != null)
        button(context.tr('快进 {0} 秒', [forwardSeconds]), onForward),
      if (showSwitch) button(context.tr('下一个视频'), onNext),
      if (onSettings != null)
        Builder(
          builder: (trigger) => Tooltip(
            message: context.tr('更多播放设置'),
            child: button(context.tr('播放设置'), () => onSettings!(trigger)),
          ),
        ),
      ...actions,
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 12.0;
        final minWidth = MediaQuery.textScalerOf(context).scale(88);
        final columns = ((constraints.maxWidth + gap) / (minWidth + gap))
            .floor()
            .clamp(1, buttons.length);
        final width = ((constraints.maxWidth - gap * (columns - 1)) / columns)
            .clamp(0.0, 168.0);
        return Wrap(
          alignment: WrapAlignment.center,
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final control in buttons)
              SizedBox(width: width, child: control),
          ],
        );
      },
    );
  }

  Widget _button(
    String label,
    IconData icon,
    VoidCallback? action, {
    FocusNode? focusNode,
  }) => IconButton(
    tooltip: label,
    onPressed: action,
    focusNode: focusNode,
    icon: Icon(icon),
  );

  Widget _seekButton(
    BuildContext context,
    int seconds, {
    required bool forward,
    required VoidCallback action,
  }) => IconButton(
    tooltip: context.tr(forward ? '快进 {0} 秒' : '快退 {0} 秒', [seconds]),
    onPressed: action,
    icon: SizedBox(
      width: 36,
      height: 32,
      child: Center(
        child: Icon(
          forward ? CupertinoIcons.forward_fill : CupertinoIcons.backward_fill,
          size: 18,
        ),
      ),
    ),
  );
}
