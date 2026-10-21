import 'package:integration_test/integration_test.dart';
import 'player_controls_native_test.dart' as player;
import '../test/swipe_seek_test.dart' as gestures;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Actual decoded frames while the pointer is held, using synthetic media.
  player.main();
  gestures.registerSwipeSeekWidgetTests(
    includeBackground: false,
    capture: (name) async {
      await binding.takeScreenshot(name);
    },
  );
}
