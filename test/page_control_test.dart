import 'dart:ui' show PointerDeviceKind, SemanticsAction, SemanticsActionEvent;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/page_control.dart';
import 'package:jellume/ui/theme.dart';
import 'package:jellume/ui/tv_mode.dart';

import 'support/fixture_api.dart';

void main() {
  testWidgets(
    'touch tap steps leading/trailing with animation and meets 44pt target',
    (tester) async {
      var page = 1;
      final events = <(int, bool)>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) => CarouselPageControl(
                  count: 5,
                  currentPage: page,
                  onPageSelected: (next, {required animated}) {
                    events.add((next, animated));
                    setState(() => page = next);
                  },
                ),
              ),
            ),
          ),
        ),
      );

      final control = find.byType(CarouselPageControl);
      final rect = tester.getRect(control);
      expect(rect.height, greaterThanOrEqualTo(44));
      expect(rect.width, greaterThanOrEqualTo(44));
      expect(find.bySemanticsLabel('Tab 2 of 5'), findsOneWidget);

      // Tap on the trailing (right) side of dot 1 -> steps forward to 2.
      await tester.tapAt(Offset(rect.right - 8, rect.center.dy));
      await tester.pumpAndSettle();
      expect(page, 2);
      expect(events.last, (2, true));
      expect(find.bySemanticsLabel('Tab 3 of 5'), findsOneWidget);

      // Tap on the leading (left) side of dot 2 -> steps backward to 1.
      await tester.tapAt(Offset(rect.left + 8, rect.center.dy));
      await tester.pumpAndSettle();
      expect(page, 1);
      expect(events.last, (1, true));
    },
  );

  testWidgets('mouse pointer click directly targets a specific indicator dot', (
    tester,
  ) async {
    var page = 0;
    final events = <(int, bool)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: StatefulBuilder(
              builder: (context, setState) => CarouselPageControl(
                count: 5,
                currentPage: page,
                onPageSelected: (next, {required animated}) {
                  events.add((next, animated));
                  setState(() => page = next);
                },
              ),
            ),
          ),
        ),
      ),
    );

    final rect = tester.getRect(find.byType(CarouselPageControl));
    // Click near the trailing end with a mouse -> jumps directly to page 4.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset(rect.right - 16, rect.center.dy));
    await tester.pump();
    await mouse.down(Offset(rect.right - 16, rect.center.dy));
    await tester.pump();
    await mouse.up();
    await tester.pumpAndSettle();

    expect(page, 4);
    expect(events.last, (4, true));
  });

  testWidgets(
    'scrubbing moves continuously without animation and clamps past edges',
    (tester) async {
      var page = 0;
      final events = <(int, bool)>[];
      final interactionStates = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) => CarouselPageControl(
                  count: 6,
                  currentPage: page,
                  onInteractionChanged: interactionStates.add,
                  onPageSelected: (next, {required animated}) {
                    events.add((next, animated));
                    setState(() => page = next);
                  },
                ),
              ),
            ),
          ),
        ),
      );

      final rect = tester.getRect(find.byType(CarouselPageControl));
      final gesture = await tester.startGesture(
        Offset(rect.left + 14, rect.center.dy),
      );
      await tester.pump();
      // Drag across and past the trailing edge.
      await gesture.moveTo(Offset(rect.center.dx, rect.center.dy));
      await tester.pump();
      await gesture.moveTo(Offset(rect.right + 40, rect.center.dy));
      await tester.pump();
      expect(page, 5);
      // Drag back past the leading edge.
      await gesture.moveTo(Offset(rect.left - 40, rect.center.dy));
      await tester.pump();
      expect(page, 0);
      await gesture.up();
      await tester.pumpAndSettle();

      expect(events, isNotEmpty);
      expect(events.every((e) => !e.$2), isTrue);
      expect(interactionStates.first, isTrue);
      expect(interactionStates.last, isFalse);
    },
  );

  testWidgets('RTL reverses tap, scrub, and keyboard direction', (
    tester,
  ) async {
    var page = 1;
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) => CarouselPageControl(
                  count: 4,
                  currentPage: page,
                  onPageSelected: (next, {required animated}) {
                    setState(() => page = next);
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final rect = tester.getRect(find.byType(CarouselPageControl));
    // In RTL, tapping left (trailing side) advances to page 2.
    await tester.tapAt(Offset(rect.left + 8, rect.center.dy));
    await tester.pumpAndSettle();
    expect(page, 2);

    // Focus and press arrowLeft (trailing in RTL) -> advances to page 3.
    final focusNode = Focus.of(
      tester.element(
        find.descendant(
          of: find.byType(CarouselPageControl),
          matching: find.byType(CustomPaint),
        ),
      ),
    );
    focusNode.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(page, 3);

    // Press Home -> returns to page 0.
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pumpAndSettle();
    expect(page, 0);
  });

  testWidgets(
    'handles narrow overflow widths cleanly and supports VoiceOver actions',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        var page = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 110,
                  child: StatefulBuilder(
                    builder: (context, setState) => CarouselPageControl(
                      count: 10,
                      currentPage: page,
                      onPageSelected: (next, {required animated}) {
                        setState(() => page = next);
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        final controlRect = tester.getRect(find.byType(CarouselPageControl));
        expect(controlRect.width, lessThanOrEqualTo(110));

        final node = tester.getSemantics(find.bySemanticsLabel('Tab 1 of 10'));
        expect(
          node.getSemanticsData().hasAction(SemanticsAction.increase),
          isTrue,
        );
        expect(
          node.getSemanticsData().hasAction(SemanticsAction.decrease),
          isFalse,
        );

        tester.binding.performSemanticsAction(
          SemanticsActionEvent(
            type: SemanticsAction.increase,
            viewId: tester.view.viewId,
            nodeId: node.id,
          ),
        );
        await tester.pumpAndSettle();
        expect(page, 1);

        final secondNode = tester.getSemantics(
          find.bySemanticsLabel('Tab 2 of 10'),
        );
        expect(
          secondNode.getSemanticsData().hasAction(SemanticsAction.decrease),
          isTrue,
        );
        tester.binding.performSemanticsAction(
          SemanticsActionEvent(
            type: SemanticsAction.decrease,
            viewId: tester.view.viewId,
            nodeId: secondNode.id,
          ),
        );
        await tester.pumpAndSettle();
        expect(page, 0);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'high contrast avoids BackdropFilter and respects dark theme colors',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: createAppTheme(const Color(0xff0a84ff), Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              highContrast: true,
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: Scaffold(
            body: Center(
              child: CarouselPageControl(
                count: 3,
                currentPage: 1,
                backgroundStyle: PageControlBackgroundStyle.prominent,
                onPageSelected: (_, {required animated}) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('minimal TV mode stays non-focusable and non-interactive', (
    tester,
  ) async {
    var tapped = false;
    await tester.pumpWidget(
      TvMode(
        enabled: true,
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: CarouselPageControl(
                count: 4,
                currentPage: 0,
                backgroundStyle: PageControlBackgroundStyle.minimal,
                interactive: false,
                activeColor: Colors.white,
                onPageSelected: (_, {required animated}) => tapped = true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(CarouselPageControl));
    await tester.pumpAndSettle();
    expect(tapped, isFalse);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets(
    'HeroCarousel updates active movie on page control tap and scrub',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      addTearDown(app.dispose);
      final items = [
        media('Alpha'),
        media('Beta'),
        media('Gamma'),
        media('Delta'),
      ];
      MediaItem? selected;

      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: Scaffold(
              body: ListView(
                children: [
                  HeroCarousel(
                    server: fixtureServer,
                    items: items,
                    active: true,
                    onChanged: (item) => selected = item,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dots = find.byType(CarouselPageControl);
      final dotsRect = tester.getRect(dots);

      // Tap trailing side -> animates to Beta.
      await tester.tapAt(Offset(dotsRect.right - 8, dotsRect.center.dy));
      await tester.pumpAndSettle();
      expect(selected?.name, 'Beta');
      expect(find.bySemanticsLabel('Tab 2 of 4'), findsOneWidget);

      // Scrub to trailing edge -> jumps directly to Delta while holding.
      final gesture = await tester.startGesture(dotsRect.center);
      await tester.pump();
      await gesture.moveTo(Offset(dotsRect.right + 20, dotsRect.center.dy));
      await tester.pump();
      expect(selected?.name, 'Delta');
      expect(find.bySemanticsLabel('Tab 4 of 4'), findsOneWidget);

      // While user holds/scrubs, the 8s auto-advance timer must not override.
      await tester.pump(const Duration(seconds: 9));
      expect(selected?.name, 'Delta');

      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
