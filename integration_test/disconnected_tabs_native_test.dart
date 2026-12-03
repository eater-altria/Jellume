import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/ui/components.dart';

import '../test/disconnected_tabs_test.dart' as regression;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('native disconnected tab backgrounds and card positions', (
    tester,
  ) async {
    await Glass.initialize();
    var converted = false;
    await regression.checkDisconnectedTabs(
      tester,
      capture: (tab) async {
        if (Platform.isAndroid && !converted) {
          await binding.convertFlutterSurfaceToImage();
          converted = true;
        }
        await tester.pump(const Duration(milliseconds: 350));
        final name = {'首页': 'home', '服务器': 'servers', '搜索': 'search'}[tab]!;
        await binding.takeScreenshot('empty-${Platform.operatingSystem}-$name');
      },
    );
  });
}
