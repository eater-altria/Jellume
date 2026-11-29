import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';

void main() {
  testWidgets(
    'Android back keeps the current page still until the gesture commits',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = AppState(await SharedPreferences.getInstance());
      await tester.pumpWidget(JellumeApp(app: app));
      await tester.pumpAndSettle();
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (context) => Scaffold(
              body: Builder(
                builder: (context) => Text(
                  'live ${AppScope.of(context).value('rewindSeconds').toInt()}',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('live 15'), findsOneWidget);
      final route = ModalRoute.of(tester.element(find.text('live 15')))!;
      Future<void> gesture(
        String method, [
        Map<String, Object>? arguments,
      ]) async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/backgesture',
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, arguments),
          ),
          (_) {},
        );
        await tester.pump();
      }

      Future<void> start() async {
        await gesture('startBackGesture', {
          'touchOffset': [5.0, 300.0],
          'progress': 0.0,
          'swipeEdge': 0,
        });
        await gesture('updateBackGestureProgress', {
          'touchOffset': [100.0, 300.0],
          'progress': .35,
          'swipeEdge': 0,
        });
        expect(route.animation!.isCompleted, isTrue);
        expect(navigator.userGestureInProgress, isFalse);
      }

      await start();
      await gesture('cancelBackGesture');
      await tester.pumpAndSettle();
      expect(navigator.canPop(), isTrue);
      await app.setSetting('rewindSeconds', 27);
      await tester.pumpAndSettle();
      expect(find.text('live 27'), findsOneWidget);
      await start();
      await gesture('commitBackGesture');
      await tester.pumpAndSettle();
      expect(navigator.canPop(), isFalse);
      expect(find.text('live 27'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
