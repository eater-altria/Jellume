import '../l10n/strings.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

class PlaybackTransportControls extends StatelessWidget {
  final bool playing, showSwitch;
  final VoidCallback? onPlayPause, onPrevious, onNext, onRewind, onForward;
  final List<Widget> actions;
  const PlaybackTransportControls({
    super.key,
    required this.playing,
    required this.showSwitch,
    this.onPlayPause,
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
              _button(context.tr('后退'), CupertinoIcons.gobackward_15, onRewind),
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
            ),
            if (showSwitch)
              _button(
                context.tr('下一个视频'),
                CupertinoIcons.forward_end_fill,
                onNext,
              ),
            if (onForward != null)
              _button(context.tr('前进'), CupertinoIcons.goforward_15, onForward),
            ...actions,
          ],
        ),
      ),
    ),
  );

  Widget _button(String label, IconData icon, VoidCallback? action) =>
      IconButton(
        tooltip: label,
        onPressed: action,
        color: Colors.white,
        disabledColor: Colors.white24,
        icon: Icon(icon),
      );
}
