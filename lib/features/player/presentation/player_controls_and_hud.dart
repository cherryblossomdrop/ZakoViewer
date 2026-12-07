import 'package:material_ui/material_ui.dart';

import '../../../core/player/player_kernel_adapter.dart' show PlayerHudKind;
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../shared/widgets/wavy_progress_slider.dart';
import '../../../shared/widgets/zako_button.dart';
import '../../../shared/widgets/zako_card.dart';
import '../../../shared/widgets/zako_controls.dart';
import 'player_more_menu.dart';

/// Translucent pill displaying active playback rate (e.g. `1.0x`).
class SpeedBadge extends StatelessWidget {
  const SpeedBadge({
    super.key,
    required this.speed,
    required this.onTap,
  });

  final double speed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final formatted =
        speed == speed.roundToDouble() ? '${speed.toInt()}.0x' : '${speed}x';

    return ZakoCard(
      borderRadius: BorderRadius.circular(tokens.controlRadius),
      backgroundColor: tokens.badgeBgColor,
      borderColor: tokens.badgeFgColor.withValues(alpha: 0.25),
      borderWidth: tokens.borderWidth,
      shadows: const [],
      padding: EdgeInsets.symmetric(
        horizontal: tokens.sm,
        vertical: tokens.xs,
      ),
      onTap: onTap,
      child: Text(
        formatted,
        style: theme.textTheme.labelMedium?.copyWith(
          color: tokens.badgeFgColor,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Left-center circular screen lock/unlock button shared by inline & fullscreen players.
class PlayerLockOverlayButton extends StatelessWidget {
  const PlayerLockOverlayButton({
    super.key,
    required this.isLocked,
    required this.onToggleLock,
  });

  final bool isLocked;
  final VoidCallback onToggleLock;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);

    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: EdgeInsets.only(left: tokens.lg),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: tokens.badgeBgColor,
            shape: BoxShape.circle,
          ),
          child: ZakoIconButton(
            tooltip: isLocked ? '解锁屏幕' : '锁定屏幕',
            onPressed: onToggleLock,
            icon: isLocked ? icons.lock : icons.unlock,
            iconSize: tokens.iconMd,
            iconColor: tokens.badgeFgColor,
          ),
        ),
      ),
    );
  }
}

/// Top overlay bar shared by inline detail & fullscreen [PlayerPage].
class PlayerTopBar extends StatelessWidget {
  const PlayerTopBar({
    super.key,
    required this.title,
    required this.sourceBadge,
    required this.aspectRatioLabel,
    required this.onBack,
    required this.onCycleAspectRatio,
    required this.moreMenuItems,
    required this.onMoreAction,
    this.isLocalPlayback = false,
    this.isFullscreen = true,
    this.useSafeArea = true,
    this.onMenuOpened,
    this.onMenuClosed,
  });

  final String title;
  final String sourceBadge;
  final String aspectRatioLabel;
  final VoidCallback onBack;
  final VoidCallback onCycleAspectRatio;
  final List<PlayerMoreMenuItem> moreMenuItems;
  final ValueChanged<String> onMoreAction;
  final bool isLocalPlayback;
  final bool isFullscreen;
  final bool useSafeArea;
  final VoidCallback? onMenuOpened;
  final VoidCallback? onMenuClosed;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);

    final content = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.sm,
        vertical: tokens.compact,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isNarrow = constraints.maxWidth < tokens.dialogMaxWidth;
          return Row(
            children: [
              ZakoIconButton(
                tooltip: isFullscreen ? '退出播放' : '返回',
                onPressed: onBack,
                icon: icons.arrowBack,
                iconSize: tokens.iconMd,
                iconColor: tokens.badgeFgColor,
              ),
              SizedBox(width: isNarrow ? tokens.xxs : tokens.xs),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: tokens.badgeFgColor,
                              fontWeight: tokens.headingWeight,
                            ),
                          ),
                        ),
                        if (isLocalPlayback) ...[
                          SizedBox(width: tokens.compact),
                          Icon(
                            icons.verified,
                            size: tokens.iconSm,
                            color: tokens.badgeFgColor,
                          ),
                        ],
                      ],
                    ),
                    Text(
                      sourceBadge,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: tokens.badgeFgColor.withValues(alpha: 0.78),
                      ),
                    ),
                  ],
                ),
              ),
              if (isNarrow)
                ZakoIconButton(
                  tooltip: '画面比例 ($aspectRatioLabel)',
                  onPressed: onCycleAspectRatio,
                  icon: icons.aspectRatio,
                  iconSize: tokens.iconMd,
                  iconColor: tokens.badgeFgColor,
                )
              else
                ZakoButton(
                  label: aspectRatioLabel,
                  icon: icons.aspectRatio,
                  variant: ZakoButtonVariant.ghost,
                  compact: true,
                  foregroundColor: tokens.badgeFgColor,
                  onPressed: onCycleAspectRatio,
                ),
              PlayerMoreMenuButton(
                items: moreMenuItems,
                onSelected: onMoreAction,
                onMenuOpened: onMenuOpened,
                onMenuClosed: onMenuClosed,
              ),
            ],
          );
        },
      ),
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            tokens.badgeBgColor.withValues(alpha: 0.88),
            tokens.badgeBgColor.withValues(alpha: 0),
          ],
        ),
      ),
      child: useSafeArea ? SafeArea(bottom: false, child: content) : content,
    );
  }
}

/// Bottom playback scrubber & action bar shared by inline & fullscreen players.
class PlayerBottomControls extends StatelessWidget {
  const PlayerBottomControls({
    super.key,
    required this.progress,
    required this.bufferedProgress,
    required this.isPlaying,
    required this.currentLabel,
    required this.durationLabel,
    required this.speed,
    required this.onTogglePlayPause,
    required this.onSeekChanged,
    required this.onSeekEnd,
    required this.onOpenSpeedDialog,
    required this.onToggleFullscreen,
    this.onSkipPrevious,
    this.onSkipNext,
    this.onRotateOrientation,
    this.isFullscreen = true,
    this.useSafeArea = true,
  });

  final double progress;
  final double bufferedProgress;
  final bool isPlaying;
  final String currentLabel;
  final String durationLabel;
  final double speed;
  final VoidCallback onTogglePlayPause;
  final ValueChanged<double> onSeekChanged;
  final ValueChanged<double> onSeekEnd;
  final VoidCallback onOpenSpeedDialog;
  final VoidCallback onToggleFullscreen;
  final VoidCallback? onSkipPrevious;
  final VoidCallback? onSkipNext;
  final VoidCallback? onRotateOrientation;
  final bool isFullscreen;
  final bool useSafeArea;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);

    final content = LayoutBuilder(
      builder: (context, constraints) {
        final isCompactBar = constraints.maxWidth < 420;
        final hPad = isCompactBar ? tokens.sm : tokens.md;
        final gap = isCompactBar ? tokens.xxs : tokens.xs;
        final btnSize = isCompactBar ? tokens.compactControlHeight : null;
        final actionIconSize = isCompactBar ? tokens.iconSm : tokens.iconMd;
        final playIconSize = isCompactBar ? tokens.iconMd : tokens.iconLg;

        return Padding(
          padding: EdgeInsets.fromLTRB(
            hPad,
            tokens.compact,
            hPad,
            tokens.sm,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              WavyProgressSlider(
                progress: progress,
                bufferedProgress: bufferedProgress,
                isPlaying: isPlaying,
                onChanged: onSeekChanged,
                onChangeEnd: onSeekEnd,
              ),
              Row(
                children: [
                  if (onSkipPrevious != null)
                    ZakoIconButton(
                      tooltip: '上一个视频',
                      onPressed: onSkipPrevious,
                      icon: icons.skipPrevious,
                      iconSize: actionIconSize,
                      iconColor: tokens.badgeFgColor,
                      buttonSize: btnSize,
                    ),
                  ZakoIconButton(
                    tooltip: isPlaying ? '暂停' : '播放',
                    onPressed: onTogglePlayPause,
                    icon: isPlaying ? icons.pause : icons.play,
                    iconSize: playIconSize,
                    iconColor: tokens.badgeFgColor,
                    buttonSize: btnSize,
                  ),
                  if (onSkipNext != null)
                    ZakoIconButton(
                      tooltip: '下一个视频',
                      onPressed: onSkipNext,
                      icon: icons.skipNext,
                      iconSize: actionIconSize,
                      iconColor: tokens.badgeFgColor,
                      buttonSize: btnSize,
                    ),
                  SizedBox(width: gap),
                  Expanded(
                    child: Text(
                      '$currentLabel / $durationLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: tokens.badgeFgColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  SizedBox(width: gap),
                  SpeedBadge(
                    speed: speed,
                    onTap: onOpenSpeedDialog,
                  ),
                  if (onRotateOrientation != null) ...[
                    SizedBox(width: gap),
                    ZakoIconButton(
                      tooltip: '旋转屏幕',
                      onPressed: onRotateOrientation,
                      icon: icons.screenRotate,
                      iconSize: actionIconSize,
                      iconColor: tokens.badgeFgColor,
                      buttonSize: btnSize,
                    ),
                  ],
                  SizedBox(width: isCompactBar ? gap : tokens.sm),
                  ZakoIconButton(
                    tooltip: isFullscreen ? '退出全屏' : '全屏播放',
                    onPressed: onToggleFullscreen,
                    icon: isFullscreen ? icons.exitFullscreen : icons.fullscreen,
                    iconSize: actionIconSize,
                    iconColor: tokens.badgeFgColor,
                    buttonSize: btnSize,
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            tokens.badgeBgColor.withValues(alpha: 0),
            tokens.badgeBgColor.withValues(alpha: 0.90),
          ],
        ),
      ),
      child: useSafeArea ? SafeArea(top: false, child: content) : content,
    );
  }
}

/// Center transient gesture HUD for brightness, volume, seek, or play/pause.
class GestureHudOverlay extends StatelessWidget {
  const GestureHudOverlay({
    super.key,
    required this.icon,
    required this.label,
    this.progress,
    this.kind,
  });

  final IconData icon;
  final String label;
  final double? progress;
  final PlayerHudKind? kind;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);

    return IgnorePointer(
      child: Center(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: tokens.badgeBgColor.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(tokens.cardRadius),
            border: Border.all(
              color: tokens.badgeFgColor.withValues(alpha: 0.16),
              width: tokens.borderWidth,
            ),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.lg,
              vertical: tokens.md,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedSwitcher(
                  duration: AppMotion.fast,
                  switchInCurve: AppMotion.emphasized,
                  transitionBuilder: (child, anim) => FadeTransition(
                    opacity: anim,
                    child: ScaleTransition(
                      scale: Tween<double>(begin: 0.82, end: 1.0).animate(anim),
                      child: child,
                    ),
                  ),
                  child: Icon(
                    icon,
                    key: ValueKey(kind ?? icon),
                    size: tokens.iconLargeAction,
                    color: tokens.badgeFgColor,
                  ),
                ),
                SizedBox(height: tokens.xs),
                Text(
                  label,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: tokens.badgeFgColor,
                    fontWeight: tokens.emphasisWeight,
                  ),
                ),
                if (progress != null) ...[
                  SizedBox(height: tokens.sm),
                  SizedBox(
                    width: tokens.compactThumbWidth,
                    child: ZakoProgressBar(
                      value: progress!.clamp(0.0, 1.0),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
