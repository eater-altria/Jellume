import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

bool get captureConnectScreens =>
    Platform.environment['CONNECT_SCREENS'] == '1';

Future<void> loadConnectFonts(WidgetTester tester) async {
  final previous = debugDisableShadows;
  debugDisableShadows = false;
  addTearDown(() => debugDisableShadows = previous);
  await tester.runAsync(() async {
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    final cjk =
        Platform.environment['CONNECT_CJK_FONT'] ??
        (Platform.isMacOS
            ? '/System/Library/Fonts/Hiragino Sans GB.ttc'
            : '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc');
    await (FontLoader(
      'RemoteTest',
    )..addFont(File(cjk).readAsBytes().then(ByteData.sublistView))).load();
  });
}

Future<void> captureConnectScreen(
  WidgetTester tester,
  Key key,
  String name,
) async {
  await tester.pumpAndSettle();
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory('.tmp/connect/screens/flutter')
        ..createSync(recursive: true);
      File('${dir.path}/$name.png')
          .writeAsBytesSync(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}
