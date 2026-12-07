import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final appleTv in [false, true]) {
    testWidgets(
      'playback menu remote navigation and return (Apple TV: $appleTv)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(960, 540);
        addTearDown(tester.view.reset);
        final launcher = FocusNode();
        addTearDown(launcher.dispose);
        var selection = -1;

        void showMenu(BuildContext context, String title, Widget list) {
          showDialog<void>(
            context: context,
            useSafeArea: false,
            animationStyle: TvMode.animationStyleOf(context),
            builder: (_) => TvPlaybackMenuPanel(
              title: title,
              mediaTitle: 'A long synthetic title ' * 15,
              options: list,
            ),
          );
        }

        await tester.pumpWidget(
          TvMode(
            enabled: true,
            lightweightRendering: !appleTv,
            appleTv: appleTv,
            child: MaterialApp(
              scrollBehavior: const TvScrollBehavior(),
              theme: tvTheme(ThemeData.dark(), lightweightRendering: !appleTv),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(appleTv ? 1.42 : 1.12),
                ),
                child: child!,
              ),
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    focusNode: launcher,
                    autofocus: true,
                    onPressed: () => showMenu(
                      context,
                      'Settings',
                      ListView(
                        children: [
                          ListTile(title: const Text('Speed'), onTap: () {}),
                          Builder(
                            builder: (trigger) => ListTile(
                              title: const Text('Episodes'),
                              onTap: () => showMenu(
                                trigger,
                                'Queue',
                                ListView.builder(
                                  itemCount: 100,
                                  itemBuilder: (context, index) => ListTile(
                                    title: Text('Episode $index'),
                                    onTap: () {
                                      selection = index;
                                      Navigator.pop(context);
                                    },
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    child: const Text('Open settings'),
                  ),
                ),
              ),
            ),
          ),
        );
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key, platform: appleTv ? 'ios' : 'android');
          await tester.pumpAndSettle();
        }

        bool focused(String label) => find
            .ancestor(
              of: find.byElementPredicate(
                (e) =>
                    identical(e, FocusManager.instance.primaryFocus?.context),
              ),
              matching: find.widgetWithText(ListTile, label),
            )
            .evaluate()
            .isNotEmpty;

        await tester.pumpAndSettle();
        await press(LogicalKeyboardKey.select);
        expect(focused('Speed'), isTrue);
        expect(
          tester.getRect(find.text('Settings')).right,
          lessThan(tester.getRect(find.text('Speed')).left),
        );
        await press(LogicalKeyboardKey.arrowDown);
        expect(focused('Episodes'), isTrue);
        await press(LogicalKeyboardKey.select);
        expect(focused('Episode 0'), isTrue);
        for (var i = 1; i <= 12; i++) {
          await press(LogicalKeyboardKey.arrowDown);
          expect(focused('Episode $i'), isTrue);
        }
        expect(find.text('Episode 12').hitTestable(), findsOneWidget);
        await press(LogicalKeyboardKey.select);
        expect(selection, 12);
        expect(focused('Episodes'), isTrue);
        await press(LogicalKeyboardKey.select);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(focused('Episodes'), isTrue);
        await press(LogicalKeyboardKey.arrowLeft);
        await press(LogicalKeyboardKey.select);
        expect(launcher.hasPrimaryFocus, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
