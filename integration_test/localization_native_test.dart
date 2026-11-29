import 'package:integration_test/integration_test.dart';
import 'package:jellume/ui/components.dart';
import '../test/localization_test.dart' as regression;

Future<void> main() async {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  await Glass.initialize();
  // Dedicated simulator, in-memory settings and synthetic/empty data only.
  regression.registerLocalizedLayoutTests(
    capture: (name) async {
      // Let the raster thread present the settled iOS route before capture.
      await Future<void>.delayed(const Duration(seconds: 1));
      await binding.takeScreenshot(name);
    },
  );
}
