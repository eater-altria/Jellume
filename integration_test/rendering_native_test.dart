import 'danmaku_native_test.dart' as danmaku;
import 'glass_native_test.dart' as glass;
import '../test/artwork_navigation_test.dart' as artwork;
import '../test/navigation_transition_test.dart' as navigation;

Future<void> main() async {
  await glass.main();
  danmaku.main();
  navigation.main();
  artwork.main();
}
