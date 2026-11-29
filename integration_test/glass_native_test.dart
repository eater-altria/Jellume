import 'package:integration_test/integration_test.dart';
import 'package:jellume/ui/components.dart';
import '../test/glass_rendering_test.dart' as regression;

Future<void> main() async {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  await Glass.initialize();
  if (!Glass.shadersReady) {
    throw StateError('Native glass shaders failed to initialize');
  }
  // Run the same pixel and lifecycle checks on the native rendering backend,
  // including refraction (unavailable in the host widget-test backend).
  regression.main();
}
