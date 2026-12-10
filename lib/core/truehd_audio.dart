import 'models.dart';
import 'tvos_media_compatibility.dart' show tvAudioLanguage;

/// mpv numbers embedded audio tracks from 1. PlaybackInfo uses container-wide
/// stream indices, which can include video, subtitles and attachments.
class TrueHdRecovery {
  final String? alternateTrack;

  const TrueHdRecovery(this.alternateTrack);

  static TrueHdRecovery? forTrack(
    Json source,
    String trackId, {
    required bool explicit,
  }) {
    final streams = objects(source['MediaStreams']);
    final audio = streams
        .where((s) => s['Type'] == 'Audio' && s['IsExternal'] != true)
        .toList();
    final ordinal = int.tryParse(trackId);
    final selected = ordinal != null && ordinal > 0
        ? audio.elementAtOrNull(ordinal - 1)
        : trackId == 'auto'
        ? audio.where((s) => s['IsDefault'] == true).firstOrNull ??
              audio.firstOrNull
        : null;
    if (selected == null ||
        string(selected['Codec']).toLowerCase() != 'truehd' ||
        selected['Index'] is! int) {
      return null;
    }

    final language = tvAudioLanguage(string(selected['Language']));
    final alternate = explicit || language.isEmpty
        ? -1
        : audio.indexWhere((s) {
            final title = '${s['Title'] ?? ''} ${s['DisplayTitle'] ?? ''}';
            return tvAudioLanguage(string(s['Language'])) == language &&
                const {
                  'ac3',
                  'eac3',
                  'aac',
                }.contains(string(s['Codec']).toLowerCase()) &&
                s['IsCommentary'] != true &&
                s['IsHearingImpaired'] != true &&
                !RegExp(
                  r'commentary|audio description|descriptive audio|评论|評論|解说|解説',
                  caseSensitive: false,
                ).hasMatch(title);
          });
    return TrueHdRecovery(alternate < 0 ? null : '${alternate + 1}');
  }
}
