import 'package:integration_test/integration_test.dart';
import 'package:jellume/ui/components.dart';

import '../test/distribution_test.dart' show registerFreeAccessTests;

Future<void> main() async {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  await Glass.initialize();
  registerFreeAccessTests();
}
