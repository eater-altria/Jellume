import '../l10n/strings.dart';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

class PlaybackTransportControls extends StatelessWidget {
  final bool playing, showSwitch;
  final int rewindSeconds, forwardSeconds;
  final VoidCallback? onPlayPause, onPrevious, onNext, onRewind, onForward;
  final FocusNode? playPauseFocusNode;
  final List<Widget> actions;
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
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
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
