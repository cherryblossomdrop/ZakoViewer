import 'package:flutter/widgets.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:video_player/video_player.dart';

import 'system_player_kernel.dart';

/// Opaque video surface handle decoupling upper layers from `media_kit_video`
/// and `video_player`.
typedef PlayerVideoHandle = Object;

/// Minimal thin widget wrapping `media_kit_video` [Video] and `video_player`
/// [VideoPlayer] without leaking either package outside `core/player`.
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

  Widget _buildVideoPlayer(VideoPlayerController controller) {
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        if (!value.isInitialized) {
          return ColoredBox(color: fill);
        }
        final width = value.size.width > 0 ? value.size.width : 16.0;
        final height = value.size.height > 0 ? value.size.height : 9.0;
        return ColoredBox(
          color: fill,
          child: ClipRect(
            child: FittedBox(
              fit: fit,
              alignment: Alignment.center,
              child: SizedBox(
                width: width,
                height: height,
                child: VideoPlayer(controller),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = handle;
    if (controller is VideoController) {
      return Video(
        controller: controller,
        controls: NoVideoControls,
        fit: fit,
        fill: fill,
      );
    }
    if (controller is SystemPlayerVideoHandle) {
      return ValueListenableBuilder<VideoPlayerController?>(
        valueListenable: controller.controllerListenable,
        builder: (context, vpController, _) {
          if (vpController == null) {
            return ColoredBox(color: fill);
          }
          return _buildVideoPlayer(vpController);
        },
      );
    }
    if (controller is VideoPlayerController) {
      return _buildVideoPlayer(controller);
    }
    return ColoredBox(color: fill);
  }
}
