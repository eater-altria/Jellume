import 'dart:ui' as ui;
import 'package:integration_test/integration_test.dart';
import 'package:jellume/ui/components.dart';
import '../test/episode_number_test.dart' as regression;

Future<void> main() async {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  Glass.program = await ui.FragmentProgram.fromAsset(
    'shaders/liquid_glass.frag',
  );
  // In-memory synthetic media only; no saved accounts or settings are loaded.
  regression.registerEpisodeCardTests(
    capture: (name) async {
      await binding.takeScreenshot(name);
    },
  );
}
