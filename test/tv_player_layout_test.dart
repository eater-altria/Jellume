import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/transport_controls.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final appleTv in [false, true]) {
    testWidgets('TV transport uses the shared icon row (appleTv=$appleTv)', (
      tester,
    ) async {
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
              body: Builder(
                builder: (context) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    tvSliderNavigation(
                      context,
                      Slider(
                        focusNode: timeline,
                        value: .5,
                        onChanged: (_) => calls.add('seek'),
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
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final row = find.byType(PlaybackTransportControls);
      expect(
        find.descendant(of: row, matching: find.byType(IconButton)),
        findsNWidgets(5),
      );
      expect(
        find.descendant(of: row, matching: find.byType(Text)),
        findsNothing,
      );
      final labels = ['快退 5 秒', '上一个视频', '暂停', '下一个视频', '快进 10 秒'];
      final centers = labels
          .map((label) => tester.getCenter(find.byTooltip(label)))
          .toList();
      for (var i = 1; i < centers.length; i++) {
        expect(centers[i].dx, greaterThan(centers[i - 1].dx));
        expect(centers[i].dy, centers.first.dy);
      }

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      play.requestFocus();
      await tester.pumpAndSettle();
      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.arrowLeft);
      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.arrowLeft);
      await press(LogicalKeyboardKey.select);
      expect(calls, ['pause', 'previous', 'rewind']);
      await press(LogicalKeyboardKey.arrowRight);
      await press(LogicalKeyboardKey.arrowRight);
      expect(play.hasFocus, isTrue);
      await press(LogicalKeyboardKey.arrowUp);
      expect(timeline.hasFocus, isTrue);
      await press(LogicalKeyboardKey.arrowRight);
      expect(calls.last, 'seek');
      await press(LogicalKeyboardKey.arrowDown);
      expect(play.hasFocus, isTrue);
      await press(LogicalKeyboardKey.arrowRight); // Skip disabled next video.
      await press(LogicalKeyboardKey.select);
      expect(calls.last, 'forward');
    });
  }
}
