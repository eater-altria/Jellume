import 'package:integration_test/integration_test.dart';
import '../test/danmaku_rendering_test.dart' as regression;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  regression.main();
}
