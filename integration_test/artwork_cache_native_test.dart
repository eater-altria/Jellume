import 'package:integration_test/integration_test.dart';
import '../test/artwork_image_test.dart' as regression;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Synthetic images and a disposable cache; no saved connections are read.
  regression.registerArtworkImageTests(
    capture: (name) async {
      await binding.takeScreenshot(name);
    },
  );
}
