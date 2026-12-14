import 'package:flutter/widgets.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// Opaque video surface handle decoupling upper layers from `media_kit_video`.
typedef PlayerVideoHandle = Object;

/// Minimal thin widget wrapping `media_kit_video` [Video] without leaking it
/// outside `core/player`.
class PlayerVideoSurface extends StatelessWidget {
  const PlayerVideoSurface({
    super.key,
    required this.handle,
    required this.fit,
    required this.fill,
  });

  final PlayerVideoHandle? handle;
  final BoxFit fit;
  final Color fill;

  @override
  Widget build(BuildContext context) {
    final controller = handle;
    if (controller is! VideoController) {
      return ColoredBox(color: fill);
    }
    return Video(
      controller: controller,
      controls: NoVideoControls,
      fit: fit,
      fill: fill,
    );
  }
}
