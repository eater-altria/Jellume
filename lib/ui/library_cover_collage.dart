import 'package:material_ui/material_ui.dart';
import 'components.dart';

/// A full-bleed strip of distinct posters. Equal slots keep every cover visible
/// without overlapping it or stretching its source aspect ratio.
class LibraryCoverCollage extends StatelessWidget {
  final List<String> posters;
  final BoxFit fit;
  const LibraryCoverCollage({
    super.key,
    required this.posters,
    required this.fit,
  });

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var i = 0; i < posters.length; i++) ...[
        if (i > 0)
          const SizedBox(width: 1, child: ColoredBox(color: Color(0x29000000))),
        Expanded(
          child: Artwork(
            key: ValueKey(posters[i]),
            url: posters[i],
            fit: fit,
            // Let the shared card background show while a panel loads or fails.
            fallback: const SizedBox.expand(),
          ),
        ),
      ],
    ],
  );
}
