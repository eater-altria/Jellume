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
      expect(route.serverIndex, 2);
      expect(TrueHdRecovery.forTrack(source, 'no', explicit: true), isNull);
      expect(TrueHdRecovery.forTrack(source, '2', explicit: true), isNull);
    },
  );

  test('explicit TrueHD selection only accepts compatible indexed AAC HLS', () {
    final route = TrueHdRecovery.forTrack(source, '1', explicit: true)!;
    expect(route.alternateTrack, isNull);
    const base =
        'https://example.test/media/master.m3u8?AudioStreamIndex=2&AudioCodec=aac&VideoCodec=hevc';
    expect(
      route.accepts(Uri.parse('$base&TranscodeReasons=AudioCodecNotSupported')),
      isTrue,
    );
    // Jellyfin 10.11 uses DirectPlayError when direct play is disabled.
    expect(
      route.accepts(
        Uri.parse(
          '$base&TranscodeReasons=DirectPlayError&allowAudioStreamCopy=false',
        ),
      ),
      isTrue,
    );
    for (final url in [
      base.replaceFirst('Index=2', 'Index=1'),
      base.replaceFirst('aac', 'copy'),
      base.replaceFirst('hevc', 'h264'),
      '$base&AllowVideoStreamCopy=false',
      '$base&SubtitleStreamIndex=3&SubtitleMethod=Encode',
      '$base&TranscodeReasons=VideoProfileNotSupported',
    ]) {
      expect(route.accepts(Uri.parse(url)), isFalse, reason: url);
    }
  });
}
