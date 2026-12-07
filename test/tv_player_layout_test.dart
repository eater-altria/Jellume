import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/controls_area.dart';
import 'package:jellume/player/transport_controls.dart';
import 'package:jellume/ui/playback_glass.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final appleTv in [false, true]) {
    testWidgets('TV player layout and remote navigation (appleTv=$appleTv)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);
      final play = FocusNode();
      final timeline = FocusNode();
      addTearDown(play.dispose);
      addTearDown(timeline.dispose);
      final calls = <String>[];
      await tester.pumpWidget(
        TvMode(
          enabled: true,
          appleTv: appleTv,
          lightweightRendering: !appleTv,
          child: MaterialApp(
            theme: tvTheme(ThemeData.dark(), lightweightRendering: !appleTv),
            home: Scaffold(
              body: PlaybackControlsPanel(
                title: '远山来信',
                tvAccessories: [
                  IconButton(
                    icon: const Icon(Icons.subtitles),
                    onPressed: () {},
                  ),
                ],
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Builder(
                      builder: (context) => tvSliderNavigation(
                        context,
                        Slider(
                          focusNode: timeline,
                          value: .5,
                          onChanged: (_) => calls.add('seek'),
                        ),
                      ),
                    ),
                    PlaybackTransportControls(
                      playing: true,
                      showSwitch: true,
                      rewindSeconds: 5,
                      forwardSeconds: 10,
                      playPauseFocusNode: play,
                      onPlayPause: () => calls.add('pause'),
                      onPrevious: () => calls.add('previous'),
                      onRewind: () => calls.add('rewind'),
                      onForward: () => calls.add('forward'),
                      onSettings: (context) => showDialog<void>(
                        context: context,
                        builder: (_) => const AlertDialog(title: Text('menu')),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      play.requestFocus();
      await tester.pumpAndSettle();

      final dock = tester.getRect(find.byType(PlaybackGlass));
      expect(dock.left, 0);
      expect(dock.right, 1280);
      expect(dock.bottom, 720);
      expect(dock.top, greaterThan(360));
      expect(
        tester.getRect(find.text('远山来信')).bottom,
        lessThan(tester.getRect(find.byType(Slider)).top),
      );
      final labels = ['上一个视频', '快退 5 秒', '暂停', '快进 10 秒', '下一个视频', '播放设置'];
      final centers = labels
          .map((label) => tester.getCenter(find.text(label)))
          .toList();
      for (var i = 1; i < centers.length; i++) {
        expect(centers[i].dx, greaterThan(centers[i - 1].dx));
        expect(centers[i].dy, centers.first.dy);
      }
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.arrowLeft);
      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.arrowLeft);
      await press(LogicalKeyboardKey.select);
      expect(calls, ['pause', 'rewind', 'previous']);
      await press(LogicalKeyboardKey.arrowUp);
      expect(timeline.hasFocus, isTrue);
      await press(LogicalKeyboardKey.arrowRight);
      expect(calls.last, 'seek');
      await press(LogicalKeyboardKey.arrowDown);
      expect(timeline.hasFocus, isFalse);
      play.requestFocus();
      await tester.pump();
      await press(LogicalKeyboardKey.arrowRight);
      await press(LogicalKeyboardKey.select);
      expect(calls.last, 'forward');
      await press(LogicalKeyboardKey.arrowRight); // Skip disabled next video.
      final trigger = FocusManager.instance.primaryFocus;
      await press(LogicalKeyboardKey.select);
      expect(find.text('menu'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('menu'), findsNothing);
      expect(FocusManager.instance.primaryFocus, same(trigger));
      await press(LogicalKeyboardKey.arrowLeft);
      await press(LogicalKeyboardKey.arrowLeft);
      expect(play.hasFocus, isTrue);
    });
  }
}
