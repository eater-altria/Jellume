import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/distribution.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> pumpClosedGate(
  WidgetTester tester, {
  bool androidTv = false,
  bool appleTv = false,
  Size size = const Size(1280, 720),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  SharedPreferences.setMockInitialValues({});
  final app = AppState(await SharedPreferences.getInstance())
    ..settings['language'] = 'en';
  addTearDown(app.dispose);
  await tester.pumpWidget(
    JellumeApp(
      app: app,
      television: androidTv,
      appleTv: appleTv,
      distribution: DistributionPolicy.resolve(
        platform: TargetPlatform.android,
        flavor: null,
        release: true,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final appleTv in [false, true]) {
    final platform = appleTv ? 'Apple TV' : 'Android TV';
    testWidgets('$platform presents a wide static notice', (tester) async {
      await pumpClosedGate(tester, appleTv: appleTv, androidTv: !appleTv);
      final card = tester.getRect(find.byType(Glass));
      final title = find.text('This build is not available');
      final body = find.textContaining('Please wait for the official release.');
      expect(card.center, const Offset(640, 360));
      expect(card.width, greaterThan(900));
      expect(tester.getTopLeft(title).dx, tester.getTopLeft(body).dx);
      expect(tester.widget<Text>(title).textAlign, TextAlign.start);
      expect(tester.widget<Text>(title).style!.fontSize, greaterThan(40));
      expect(
        tester.widget<Text>(body).style!.fontSize,
        greaterThanOrEqualTo(24),
      );
      expect(find.byIcon(CupertinoIcons.info_circle), findsNothing);
      for (final key in [
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.select,
      ]) {
        await tester.sendKeyEvent(key);
        await tester.pump();
      }
      await tester.binding.handlePopRoute();
      expect(title, findsOneWidget);
      expect(find.byType(MobileShell), findsNothing);
      expect(tester.takeException(), isNull);
    });
    testWidgets(
      '$platform remote can scroll the notice when large text overflows',
      (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await pumpClosedGate(
          tester,
          appleTv: appleTv,
          androidTv: !appleTv,
          size: const Size(640, 360),
        );
        final position = tester
            .state<ScrollableState>(find.byType(Scrollable))
            .position;
        expect(position.maxScrollExtent, greaterThan(0));
        for (var i = 0; i < 8; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
        }
        expect(position.pixels, position.maxScrollExtent);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(position.pixels, lessThan(position.maxScrollExtent));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a landscape tablet keeps the compact centered notice', (
    tester,
  ) async {
    await pumpClosedGate(tester);
    expect(find.byIcon(CupertinoIcons.info_circle), findsOneWidget);
    expect(tester.getSize(find.byType(Glass)).width, lessThanOrEqualTo(480));
    expect(
      tester.widget<Text>(find.text('This build is not available')).textAlign,
      TextAlign.center,
    );
  });
}
