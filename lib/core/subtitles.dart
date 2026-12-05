/// A server subtitle keeps its stream index separate from mpv's track IDs.
class ServerSubtitle {
  final int? index;
  final bool? isExternal;
  final String title, language;
  final Uri uri;
  const ServerSubtitle({
    required this.index,
    required this.isExternal,
    required this.title,
    required this.language,
    required this.uri,
  });
  String? get preference => index == null ? null : 'server:$index';
}

bool matchesExternalSubtitleRule(
  String videoPath,
  String subtitlePath,
  String rule,
) {
  if (rule == 'none') return false;
  if (videoPath.isEmpty || subtitlePath.isEmpty) return true;
  String normalize(String path) => path.replaceAll('\\', '/').toLowerCase();
  final video = normalize(videoPath), subtitle = normalize(subtitlePath);
  String folder(String path) => path.substring(0, path.lastIndexOf('/') + 1);
  if (folder(video) != folder(subtitle)) return false;
  if (rule == 'sameFolder') return true;
  String stem(String path) => path
      .substring(path.lastIndexOf('/') + 1)
      .replaceFirst(RegExp(r'\.[^.]+$'), '');
  final name = stem(video), subName = stem(subtitle);
  return subName == name || subName.startsWith('$name.');
}
