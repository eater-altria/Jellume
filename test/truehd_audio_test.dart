import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/truehd_audio.dart';

void main() {
  final source = {
    'MediaStreams': [
      {'Type': 'Video', 'Codec': 'hevc', 'Index': 0},
      {
        'Type': 'Audio',
        'Codec': 'truehd',
        'Index': 2,
        'Language': 'ja',
        'IsDefault': true,
      },
      {'Type': 'Audio', 'Codec': 'ac3', 'Index': 3, 'Language': 'eng'},
      {
        'Type': 'Audio',
        'Codec': 'ac3',
        'Index': 4,
        'Language': 'jpn',
        'Title': 'Commentary',
      },
      {
        'Type': 'Audio',
        'Codec': 'aac',
        'Index': 5,
        'Language': 'jpn',
        'IsExternal': true,
      },
      {'Type': 'Audio', 'Codec': 'ac3', 'Index': 9, 'Language': 'jpn'},
    ],
  };
  test(
    'automatic recovery picks the same-language main audio by mpv ordinal',
    () {
      final route = TrueHdRecovery.forTrack(source, 'auto', explicit: false)!;
      expect(route.alternateTrack, '4');
      expect(TrueHdRecovery.forTrack(source, 'no', explicit: true), isNull);
      expect(TrueHdRecovery.forTrack(source, '2', explicit: true), isNull);
    },
  );

  test('explicit TrueHD selection never substitutes another track', () {
    final route = TrueHdRecovery.forTrack(source, '1', explicit: true)!;
    expect(route.alternateTrack, isNull);
  });
}
