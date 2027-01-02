import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/l10n/connect_television.dart';

void main() {
  test('TV messages preserve placeholders in all three translations', () {
    final placeholder = RegExp(r'\{\d+\}');
    List<String> tokens(String text) =>
        placeholder.allMatches(text).map((m) => m[0]!).toList()..sort();
    for (final entry in connectTelevisionMessages.entries) {
      expect(entry.value, hasLength(3), reason: entry.key);
      for (final translation in entry.value) {
        expect(translation.trim(), isNotEmpty, reason: entry.key);
        expect(tokens(translation), tokens(entry.key), reason: translation);
      }
    }
  });
}
