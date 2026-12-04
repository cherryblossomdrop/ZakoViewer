import 'dart:ui' show ImageFilter;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/config/app_settings_state.dart';
import '../../../core/duration/video_duration_manager.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../data/models/library_models.dart';
import '../../../shared/widgets/zako_button.dart';
import '../../../shared/widgets/zako_card.dart';
import '../../../shared/widgets/zako_controls.dart';
import '../../../shared/widgets/zako_glass_surface.dart';
import '../../../shared/widgets/zako_video_card.dart';

/// Selectable wrapper around [ZakoVideoCard] for completed offline downloads.
/// Strictly omits any right-side delete or `⋮` buttons.
class CompletedDownloadItemCard extends StatelessWidget {
  const CompletedDownloadItemCard({
    super.key,
    required this.task,
    required this.isSelectionMode,
    required this.isSelected,
    required this.onTap,
    this.onContextMenu,
  });

  final DownloadTask task;
  final bool isSelectionMode;
  final bool isSelected;
  final VoidCallback onTap;
  final ZakoContextMenuCallback? onContextMenu;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final card = ZakoVideoCard(
      data: ZakoVideoCardData(
        id: task.videoId,
        title: task.title,
        author: task.resolution,
        viewsLabel: '离线缓存',
        dateLabel: task.resolution,
        duration: task.duration,
        sizeLabel: task.sizeLabel,
        category: '离线',
        isLocalCached: true,
        posterSeed: task.posterSeed,
        coverUrl: task.coverUrl,
      ),
      variant: ZakoVideoCardVariant.list,
      onTap: onTap,
      onContextMenu: onContextMenu,
    );

    if (!isSelectionMode) {
      return card;
    }

    return Row(
      children: [
        _SelectionBadge(selected: isSelected, onTap: onTap),
        SizedBox(width: tokens.sm),
        Expanded(child: card),
      ],
    );
  }
}

/// Active download task card backed by [ZakoCard] with progress bar,
/// speed/size stats, and ONLY the right-side Pause/Resume button.
class ActiveDownloadItemCard extends StatelessWidget {
  const ActiveDownloadItemCard({
    super.key,
    required this.task,
    required this.isSelectionMode,
    required this.isSelected,
    required this.onTap,
    required this.onTogglePause,
    this.onContextMenu,
  });

  final DownloadTask task;
  final bool isSelectionMode;
  final bool isSelected;
  final VoidCallback onTap;
  final VoidCallback onTogglePause;
  final ZakoContextMenuCallback? onContextMenu;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final percent = (task.progress * 100).round();

    final cardContent = ZakoCard(
      padding: EdgeInsets.all(tokens.sm),
      onTap: onTap,
      onContextMenu: onContextMenu,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              _ActiveDownloadThumb(task: task),
              SizedBox(width: tokens.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      task.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: tokens.xs),
                    Text(
                      task.isPaused
                          ? '已暂停 · 点击右侧继续'
                          : '并发拉取中 · ${task.resolution}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: task.isPaused
                            ? colorScheme.onSurfaceVariant
                            : colorScheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(width: tokens.xs),
              ZakoIconButton(
                tooltip: task.isPaused ? '继续下载' : '暂停下载',
                onPressed: onTogglePause,
                icon: task.isPaused ? icons.playCircle : icons.pauseCircle,
                iconSize: tokens.iconLg,
                iconColor: colorScheme.primary,
              ),
            ],
          ),
          SizedBox(height: tokens.sm),
          ZakoProgressBar(
            value: task.progress.clamp(0.0, 1.0),
          ),
          SizedBox(height: tokens.xs),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${task.sizeLabel} · ${task.speedLabel}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              SizedBox(width: tokens.sm),
              Text(
                '$percent%',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ],
      ),
    );

    if (!isSelectionMode) {
      return cardContent;
    }

    return Row(
      children: [
        _SelectionBadge(selected: isSelected, onTap: onTap),
        SizedBox(width: tokens.sm),
        Expanded(child: cardContent),
      ],
    );
  }
}

class _SelectionBadge extends StatelessWidget {
  const _SelectionBadge({
    required this.selected,
    required this.onTap,
  });

  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: AppMotion.fast,
        curve: AppMotion.standard,
        width: tokens.iconLg,
        height: tokens.iconLg,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: selected ? colorScheme.primary : tokens.controlFillColor,
          border: Border.all(
            color: selected ? colorScheme.primary : colorScheme.outline,
            width: tokens.borderWidth,
          ),
        ),
        alignment: Alignment.center,
        child: selected
            ? Icon(
                icons.check,
                size: tokens.iconSm,
                color: colorScheme.onPrimary,
              )
            : null,
      ),
    );
  }
}

class _ActiveDownloadThumb extends ConsumerWidget {
  const _ActiveDownloadThumb({required this.task});

  final DownloadTask task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final coverBlurEnabled = ref.watch(coverBlurEnabledProvider);

    final palettes = [
      [colorScheme.primary, colorScheme.tertiary],
      [colorScheme.secondary, colorScheme.primary],
      [colorScheme.tertiary, colorScheme.secondary],
      [colorScheme.primaryContainer, colorScheme.tertiaryContainer],
      [colorScheme.secondaryContainer, colorScheme.primary],
    ];
    final pair = palettes[task.posterSeed % palettes.length];

    final artwork = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            pair[0].withValues(alpha: 0.82),
            pair[1].withValues(alpha: 0.90),
          ],
        ),
      ),
      child: Center(
        child: Icon(
          icons.download,
          size: tokens.iconMd,
          color: tokens.badgeFgColor.withValues(alpha: 0.85),
        ),
      ),
    );

    return SizedBox(
      width: tokens.compactThumbWidth,
      height: tokens.compactThumbHeight,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (coverBlurEnabled)
              ClipRect(
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(
                    sigmaX: tokens.coverBlurSigma,
                    sigmaY: tokens.coverBlurSigma,
                  ),
                  child: artwork,
                ),
              )
            else
              artwork,
            if (DurationFormatter.format(task.duration).isNotEmpty)
              Positioned(
                right: tokens.xs,
                bottom: tokens.xs,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: tokens.badgeBgColor,
                    borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
                  ),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.xs,
                      vertical: tokens.xxs,
                    ),
                    child: Text(
                      DurationFormatter.format(task.duration),
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: tokens.badgeFgColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Two-tab segmented switcher for Completed vs Active downloads.
class DownloadTabSwitcher extends StatelessWidget {
  const DownloadTabSwitcher({
    super.key,
    required this.selectedIndex,
    required this.completedCount,
    required this.activeCount,
    required this.onSelect,
  });

  final int selectedIndex;
  final int completedCount;
  final int activeCount;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final labels = ['已完成 ($completedCount)', '下载中 ($activeCount)'];

    return ZakoGlassSurface(
      borderRadius: BorderRadius.circular(tokens.cardRadius),
      padding: EdgeInsets.all(tokens.xs),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++) ...[
            if (i > 0) SizedBox(width: tokens.xs),
            Expanded(
              child: _SegmentTabButton(
                label: labels[i],
                selected: selectedIndex == i,
                onTap: () => onSelect(i),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SegmentTabButton extends StatelessWidget {
  const _SegmentTabButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final radius = BorderRadius.circular(tokens.cardInnerRadius);
    final bgColor = selected
        ? (tokens.isFluent
            ? tokens.controlFillColor
            : colorScheme.secondaryContainer)
        : tokens.transparent;
    final fgColor = selected
        ? (tokens.isFluent
            ? colorScheme.onSurface
            : colorScheme.onSecondaryContainer)
        : colorScheme.onSurfaceVariant;

    return ZakoCard(
      selected: selected,
      borderRadius: radius,
      backgroundColor: bgColor,
      borderColor: tokens.isFluent && selected
          ? tokens.borderColor
          : tokens.transparent,
      borderWidth: tokens.isFluent && selected ? tokens.borderWidth : 0.0,
      shadows: const [],
      padding: EdgeInsets.symmetric(
        horizontal: tokens.md,
        vertical: tokens.sm,
      ),
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelLarge?.copyWith(
              color: fgColor,
              fontWeight: selected ? tokens.headingWeight : tokens.emphasisWeight,
            ),
          ),
          if (tokens.isFluent) ...[
            SizedBox(height: tokens.xxs),
            AnimatedContainer(
              duration: AppMotion.fast,
              curve: AppMotion.standard,
              width: selected ? tokens.pillIndicatorLength : 0.0,
              height: tokens.pillIndicatorThickness,
              decoration: BoxDecoration(
                color: selected ? colorScheme.primary : tokens.transparent,
                borderRadius: BorderRadius.circular(tokens.controlRadius),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
