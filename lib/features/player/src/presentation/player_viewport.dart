import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/network/network_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import 'player_buffering_pill.dart';

/// Returns `true` when [video] is marked VIP early-access and exposes no playable lines.
bool isVideoVipEarlyAccessLocked(VideoItem? video) =>
    video != null &&
    video.isVip &&
    PlaybackSourceCoordinator.collectCandidateLines(video).isEmpty;

/// Formats the secondary unlock hint for a VIP early-access locked video.
String formatVipEarlyAccessSubtitle(int? unlockDays) =>
    (unlockDays != null && unlockDays > 0)
        ? '$unlockDays 天后解锁观看'
        : '暂未开放免费观看';

/// Formats a single-line summary for VIP early-access locked state.
String formatVipEarlyAccessSummary(int? unlockDays) =>
    (unlockDays != null && unlockDays > 0)
        ? 'VIP 抢先看视频，$unlockDays 天后解锁观看'
        : 'VIP 抢先看视频，暂未开放免费观看';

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
    this.bufferingSpeedBytesPerSec,
    this.coverUrl = '',
    this.coverBlurEnabled = false,
    this.isVipLocked = false,
    this.vipUnlockDays,
    this.playbackError,
    this.onRetry,
    this.fillViewport = false,
    this.reserveTopBarSpace = false,
    this.useSafeArea = false,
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
  final PlayerVideoHandle? videoController;
  final BoxFit fit;
  final bool isBuffering;
  final int? bufferingSpeedBytesPerSec;
  final String coverUrl;
  final bool coverBlurEnabled;
  final bool isVipLocked;
  final int? vipUnlockDays;
  final String? playbackError;
  final VoidCallback? onRetry;
  final bool fillViewport;
  final bool reserveTopBarSpace;
  final bool useSafeArea;

  Widget _buildCoverFallback(
    BuildContext context,
    AppTokens tokens, {
    required bool hidePlaceholderGlyph,
  }) {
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
      child: hidePlaceholderGlyph
          ? const SizedBox.expand()
          : Center(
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

  Widget _buildStatusOverlay(
    BuildContext context,
    AppTokens tokens,
    ThemeData theme,
  ) {
    final icons = AppIcons.of(context);
    final effectiveUnlockDays = vipUnlockDays ?? video?.vipUnlockDays;
    final useAcrylic = tokens.usesAcrylicBlur && tokens.blurSigma > 0.15;

    final scrimDecoration = BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          opaqueBlack.withValues(alpha: 0.40),
          opaqueBlack.withValues(alpha: 0.62),
          opaqueBlack.withValues(alpha: 0.50),
        ],
      ),
    );

    final Widget statusColumn;
    if (isVipLocked) {
      final subtitle = formatVipEarlyAccessSubtitle(effectiveUnlockDays);
      statusColumn = Semantics(
        label: formatVipEarlyAccessSummary(effectiveUnlockDays),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.vipBadgeBg.withValues(alpha: 0.18),
                shape: BoxShape.circle,
              ),
              child: Padding(
                padding: EdgeInsets.all(tokens.sm),
                child: Icon(
                  icons.vip,
                  size: tokens.iconLg,
                  color: tokens.vipBadgeBg,
                ),
              ),
            ),
            SizedBox(height: tokens.xs),
            Text(
              'VIP 抢先看视频',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall?.copyWith(
                color: tokens.badgeFgColor,
                fontWeight: tokens.headingWeight,
              ),
            ),
            SizedBox(height: tokens.xxs),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.badgeFgColor.withValues(alpha: 0.84),
              ),
            ),
            if (onRetry != null) ...[
              SizedBox(height: tokens.sm),
              ZakoButton(
                label: '重新检测',
                icon: icons.refresh,
                variant: ZakoButtonVariant.ghost,
                compact: true,
                borderRadius: BorderRadius.circular(tokens.pillRadius),
                backgroundColor: tokens.badgeFgColor.withValues(alpha: 0.14),
                foregroundColor: tokens.badgeFgColor.withValues(alpha: 0.92),
                onPressed: onRetry,
              ),
            ],
          ],
        ),
      );
    } else {
      statusColumn = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.badgeFgColor.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Padding(
              padding: EdgeInsets.all(tokens.sm),
              child: Icon(
                icons.warning,
                size: tokens.iconLg,
                color: tokens.logWarnColor,
              ),
            ),
          ),
          SizedBox(height: tokens.xs),
          Text(
            playbackError!,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: tokens.badgeFgColor,
              fontWeight: tokens.emphasisWeight,
            ),
          ),
          if (onRetry != null) ...[
            SizedBox(height: tokens.sm),
            ZakoButton(
              label: '重试加载',
              icon: icons.refresh,
              variant: ZakoButtonVariant.ghost,
              compact: true,
              borderRadius: BorderRadius.circular(tokens.pillRadius),
              backgroundColor: tokens.badgeFgColor.withValues(alpha: 0.22),
              foregroundColor: tokens.badgeFgColor,
              onPressed: onRetry,
            ),
          ],
        ],
      );
    }

    final topClearance = reserveTopBarSpace ? tokens.minTapTarget + tokens.md : 0.0;
    final content = DecoratedBox(
      decoration: scrimDecoration,
      child: SafeArea(
        top: useSafeArea,
        bottom: useSafeArea,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.lg,
            topClearance + tokens.xs,
            tokens.lg,
            tokens.sm,
          ),
          child: LayoutBuilder(
            builder: (_, innerConstraints) {
              final contentMaxWidth = math.max(
                0.0,
                math.min(innerConstraints.maxWidth, tokens.dialogMaxWidth),
              );
              return Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: contentMaxWidth),
                    child: statusColumn,
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );

    if (!useAcrylic) return content;
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(
          sigmaX: tokens.blurSigma * 0.35,
          sigmaY: tokens.blurSigma * 0.35,
        ),
        child: content,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final controller = videoController;
    final showStatusOverlay = isVipLocked || playbackError != null;
    final showCoverLayer = controller == null || showStatusOverlay;

    Widget rawSurface;
    if (showCoverLayer) {
      rawSurface = _buildCoverFallback(
        context,
        tokens,
        hidePlaceholderGlyph: showStatusOverlay,
      );
      if (coverBlurEnabled || showStatusOverlay) {
        final sigma = coverBlurEnabled
            ? tokens.coverBlurSigma
            : tokens.coverBlurSigma * 0.55;
        rawSurface = ClipRect(
          child: ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
            child: rawSurface,
          ),
        );
      }
    } else {
      rawSurface = PlayerVideoSurface(
        handle: controller,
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
        if (isBuffering && !showStatusOverlay)
          IgnorePointer(
            child: Center(
              child: isLocalPlayback
                  ? CircularProgressIndicator(color: tokens.badgeFgColor)
                  : PlayerBufferingSpeedPill(
                      speedBytesPerSec: bufferingSpeedBytesPerSec,
                    ),
            ),
          ),
        if (showStatusOverlay)
          Positioned.fill(
            child: _buildStatusOverlay(context, tokens, theme),
          ),
      ],
    );
  }
}
