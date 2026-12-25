import 'package:flutter/widgets.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:video_player/video_player.dart';

import 'system_player_kernel.dart';

/// Opaque video surface handle decoupling upper layers from `media_kit_video`
/// and `video_player`.
typedef PlayerVideoHandle = Object;

/// Surface-ready rendezvous between [PlayerVideoSurface] and the kernel
/// that owns the handle: the kernel defers decoder init until the surface
/// widget has mounted and painted, so MediaCodec never references a
/// missing surface. Keyed by handle identity; kernels unregister on
/// dispose so no stale callbacks survive.
class PlayerSurfaceReadyRegistry {
  static final Map<Object, void Function()> _callbacks = {};

  static void register(Object handle, void Function() onReady) {
    _callbacks[handle] = onReady;
  }

  static void unregister(Object handle) => _callbacks.remove(handle);

  static void markReady(Object handle) => _callbacks[handle]?.call();
}

/// Minimal thin widget wrapping `media_kit_video` [Video] and `video_player`
/// [VideoPlayer] without leaking either package outside `core/player`.
class PlayerVideoSurface extends StatefulWidget {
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
  State<PlayerVideoSurface> createState() => _PlayerVideoSurfaceState();
}

class _PlayerVideoSurfaceState extends State<PlayerVideoSurface> {
  PlayerVideoHandle? get handle => widget.handle;
  BoxFit get fit => widget.fit;
  Color get fill => widget.fill;

  @override
  void initState() {
    super.initState();
    _markSurfaceReadyAfterFrame();
  }

  @override
  void didUpdateWidget(covariant PlayerVideoSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.handle != widget.handle) _markSurfaceReadyAfterFrame();
  }

  /// The kernel defers decoder init until this surface has mounted and
  /// painted a frame, so MediaCodec never references a missing surface.
  void _markSurfaceReadyAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final controller = widget.handle;
      if (mounted && controller is VideoController) {
        PlayerSurfaceReadyRegistry.markReady(controller);
      }
    });
  }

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
