import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../core/network/network_client_provider.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../data/models/video_models.dart';
import '../../../shared/widgets/zako_button.dart';

/// Unified video surface canvas shared by inline detail & fullscreen players.
class PlayerViewportCanvas extends StatelessWidget {
  const PlayerViewportCanvas({
    super.key,
    required this.aspectRatio,
    required this.brightness,
    required this.isPlaying,
    required this.videoId,
    required this.video,
    required this.isLocalPlayback,
    required this.localPath,
    required this.opaqueBlack,
    this.softwareBrightnessVeil = false,
    this.videoController,
    this.fit = BoxFit.contain,
    this.isBuffering = false,
    this.coverUrl = '',
    this.coverBlurEnabled = false,
    this.playbackError,
    this.onRetry,
    this.fillViewport = false,
  });

  final double aspectRatio;
  final double brightness;
  final bool isPlaying;
  final String videoId;
  final VideoItem? video;
  final bool isLocalPlayback;
  final String localPath;
  final Color opaqueBlack;
  final bool softwareBrightnessVeil;
  final VideoController? videoController;
  final BoxFit fit;
  final bool isBuffering;
  final String coverUrl;
  final bool coverBlurEnabled;
  final String? playbackError;
  final VoidCallback? onRetry;
  final bool fillViewport;

  Widget _buildCoverFallback(BuildContext context, AppTokens tokens) {
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasHttpCover = isHttpUrl(coverUrl);

    final gradientBase = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            colorScheme.primaryContainer.withValues(alpha: 0.36 * brightness + 0.14),
            colorScheme.tertiaryContainer.withValues(alpha: 0.32 * brightness + 0.12),
            opaqueBlack,
          ],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isPlaying ? icons.playCircle : icons.pauseCircle,
              size: tokens.iconLargeAction * 1.8,
              color: tokens.badgeFgColor.withValues(alpha: 0.45),
            ),
            SizedBox(height: tokens.sm),
            Text(
              video?.barcode.isNotEmpty == true ? video!.barcode : videoId,
              style: theme.textTheme.labelLarge?.copyWith(
                color: tokens.badgeFgColor.withValues(alpha: 0.55),
              ),
            ),
            if (isLocalPlayback && localPath.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(top: tokens.xs),
                child: Text(
                  localPath,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.badgeFgColor.withValues(alpha: 0.42),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    if (!hasHttpCover) return gradientBase;
    return Stack(
      fit: StackFit.expand,
      children: [
        gradientBase,
        Image.network(
          coverUrl,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
        ColoredBox(color: opaqueBlack.withValues(alpha: 0.25)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final controller = videoController;
    final showCoverLayer =
        controller == null || playbackError != null || (coverBlurEnabled && !isPlaying);

    Widget rawSurface;
    if (showCoverLayer) {
      rawSurface = _buildCoverFallback(context, tokens);
      if (coverBlurEnabled && !isPlaying) {
        rawSurface = ClipRect(
          child: ImageFiltered(
            imageFilter: ImageFilter.blur(
              sigmaX: tokens.coverBlurSigma,
              sigmaY: tokens.coverBlurSigma,
            ),
            child: rawSurface,
          ),
        );
      }
    } else {
      rawSurface = Video(
        controller: controller,
        controls: NoVideoControls,
        fit: fit,
        fill: opaqueBlack,
      );
    }

    final useExplicitAspect = !fillViewport && fit == BoxFit.fill;
    final surface = ColoredBox(
      color: opaqueBlack,
      child: useExplicitAspect
          ? Center(child: AspectRatio(aspectRatio: aspectRatio, child: rawSurface))
          : SizedBox.expand(child: rawSurface),
    );

    return Stack(
      fit: StackFit.expand,
      children: [
        surface,
        if (softwareBrightnessVeil && brightness < 0.99)
          IgnorePointer(
            child: ColoredBox(
              color: opaqueBlack.withValues(
                alpha: ((1.0 - brightness) * 0.75).clamp(0.0, 0.75),
              ),
            ),
          ),
        if (isBuffering && playbackError == null)
          IgnorePointer(
            child: Center(child: CircularProgressIndicator(color: tokens.badgeFgColor)),
          ),
        if (playbackError != null)
          Center(
            child: Container(
              margin: EdgeInsets.symmetric(horizontal: tokens.lg),
              padding: EdgeInsets.symmetric(horizontal: tokens.lg, vertical: tokens.md),
              decoration: BoxDecoration(
                color: tokens.badgeBgColor.withValues(alpha: 0.86),
                borderRadius: BorderRadius.circular(tokens.cardRadius),
                border: Border.all(
                  color: tokens.badgeFgColor.withValues(alpha: 0.22),
                  width: tokens.borderWidth,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    playbackError!,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(color: tokens.badgeFgColor),
                  ),
                  if (onRetry != null) ...[
                    SizedBox(height: tokens.sm),
                    ZakoButton(
                      label: '重试加载',
                      variant: ZakoButtonVariant.tonal,
                      compact: true,
                      onPressed: onRetry,
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
  }
}
