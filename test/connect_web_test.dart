import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/l10n/catalog.dart';

void main() {
  test('all Web remote labels have three translations', () {
    const words = messageCatalog;
    final script = File('assets/remote/connect.mjs').readAsStringSync();
    final labels = RegExp(r"""['"]([^'"\n]*[一-龥][^'"\n]*)['"]""")
        .allMatches(script)
        .map((match) => match[1]!)
        .toSet();
    expect(labels, containsAll(['遥控器', '正在播放', '播放队列']));
    for (final label in labels) {
      expect(words[label], hasLength(3), reason: label);
      for (final translation in words[label]!) {
        expect(translation.trim(), isNotEmpty, reason: label);
      }
    }
  });
}
