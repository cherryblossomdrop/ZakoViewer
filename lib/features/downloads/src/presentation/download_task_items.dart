import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import '../../../../shared/widgets/batch_action_menu.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_video_card.dart';

/// Selectable wrapper around [ZakoVideoCard] for completed offline downloads.
/// Strictly omits any right-side delete or `⋮` buttons.
class CompletedDownloadItemCard extends StatelessWidget {
  const CompletedDownloadItemCard({
    super.key,
    required this.task,
    this.sourceId = '',
    this.sourceName = '',
    this.author = '',
    this.sizeLabel = '',
    this.coverUrl = '',
    this.localCoverPath = '',
    this.isMissingFile = false,
    required this.isSelectionMode,
    required this.isSelected,
    required this.onTap,
    this.onContextMenu,
  });

  final DownloadTask task;
  final String sourceId;
  final String sourceName;
  final String author;
  final String sizeLabel;
  final String coverUrl;
  final String localCoverPath;

  /// The completed record's physical file was found missing by the scan;
  /// renders a danger badge above the card without covering its title.
  final bool isMissingFile;
  final bool isSelectionMode;
  final bool isSelected;
  final VoidCallback onTap;
  final ZakoContextMenuCallback? onContextMenu;

  @override
  Widget build(BuildContext context) {
    final resolvedCoverUrl = coverUrl.isNotEmpty ? coverUrl : task.coverUrl;
    final resolvedSize = sizeLabel.isNotEmpty ? sizeLabel : task.sizeLabel;
    final resolvedAuthor = author.isNotEmpty ? author : task.author;
    final tokens = AppTokens.of(context);
    return ZakoSelectableListItem(
      isSelectionMode: isSelectionMode,
      isSelected: isSelected,
      onToggleSelect: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isMissingFile) ...[
            const Align(
              alignment: Alignment.centerLeft,
              child: _MissingFileBadge(),
            ),
            SizedBox(height: tokens.xs),
          ],
          ZakoVideoCard(
            data: ZakoVideoCardData(
              id: task.videoId,
              title: task.title,
              author: resolvedAuthor,
              viewsLabel: '',
              dateLabel: task.resolution,
              duration: task.duration,
              sizeLabel: resolvedSize,
              category: '离线',
              isLocalCached: true,
              posterSeed: task.posterSeed,
              coverUrl: resolvedCoverUrl,
              sourceId: sourceId.isNotEmpty ? sourceId : task.sourceId,
              sourceName: sourceName,
              localCoverPath: localCoverPath,
              extraMetaSegments: [
                if (task.resolution.trim().isNotEmpty) task.resolution.trim(),
              ],
            ),
            variant: ZakoVideoCardVariant.list,
            listConfig: const ZakoVideoCardListConfig(
              showDownloadedTag: false,
              showViews: false,
            ),
            onTap: onTap,
            onContextMenu: onContextMenu,
          ),
        ],
      ),
    );
  }
}

/// Danger badge marking a completed record whose physical file is lost.
/// Sits in its own row above the card so it never covers the title.
class _MissingFileBadge extends StatelessWidget {
  const _MissingFileBadge();

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.dangerColor,
        borderRadius: BorderRadius.circular(tokens.pillRadius),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.sm,
          vertical: tokens.xxs,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icons.warning,
              size: tokens.iconSm,
              color: tokens.onDangerColor,
            ),
            SizedBox(width: tokens.xs),
            Text(
              '已丢失',
              maxLines: 1,
              style: theme.textTheme.labelMedium?.copyWith(
                color: tokens.onDangerColor,
                fontWeight: tokens.headingWeight,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Active download task card unified onto [ZakoVideoCard] with progress bar,
/// speed/size stats, and ONLY the right-side Pause/Resume button.
class ActiveDownloadItemCard extends StatelessWidget {
  const ActiveDownloadItemCard({
    super.key,
    required this.task,
    this.sourceId = '',
    this.sourceName = '',
    this.coverUrl = '',
    this.localCoverPath = '',
    required this.isSelectionMode,
    required this.isSelected,
    required this.onTap,
    required this.onTogglePause,
    this.onContextMenu,
  });

  final DownloadTask task;
  final String sourceId;
  final String sourceName;
  final String coverUrl;
  final String localCoverPath;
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
    final resolvedCoverUrl = coverUrl.isNotEmpty ? coverUrl : task.coverUrl;
    final isError = task.isError;
    final errorReason = task.errorMessage.isNotEmpty
        ? task.errorMessage
        : (task.speedLabel.isNotEmpty ? task.speedLabel : '下载失败');
    final (metaStatus, statusText) = _resolveActiveStatusText(
      task,
      errorReason,
    );

    return ZakoSelectableListItem(
      isSelectionMode: isSelectionMode,
      isSelected: isSelected,
      onToggleSelect: onTap,
      child: ZakoVideoCard(
        data: ZakoVideoCardData(
          id: task.videoId,
          title: task.title,
          author: '',
          viewsLabel: '',
          dateLabel: task.resolution,
          duration: task.duration,
          sizeLabel: '',
          category: isError ? '异常中断' : '下载中',
          isLocalCached: false,
          posterSeed: task.posterSeed,
          coverUrl: resolvedCoverUrl,
          sourceId: sourceId.isNotEmpty ? sourceId : task.sourceId,
          sourceName: sourceName,
          localCoverPath: localCoverPath,
          extraMetaSegments: [metaStatus],
        ),
        variant: ZakoVideoCardVariant.list,
        listConfig: const ZakoVideoCardListConfig(
          showDownloadedTag: false,
          showAuthor: false,
          showViews: false,
          showSize: false,
          titleMaxLines: 1,
        ),
        fallbackCoverIcon: icons.download,
        trailing: ZakoIconButton(
          tooltip: isError ? '重试下载' : (task.isPaused ? '继续下载' : '暂停下载'),
          onPressed: onTogglePause,
          icon: isError
              ? icons.refresh
              : (task.isPaused ? icons.playCircle : icons.pauseCircle),
          iconSize: tokens.iconLg,
          iconColor: isError ? colorScheme.error : colorScheme.primary,
        ),
        bottomSlot: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ZakoProgressBar(
              value: task.progress.clamp(0.0, 1.0),
            ),
            SizedBox(height: tokens.xs),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${task.sizeLabel} · $statusText',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: isError
                          ? colorScheme.error
                          : colorScheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                SizedBox(width: tokens.sm),
                Text(
                  '$percent%',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ],
        ),
        onTap: onTap,
        onContextMenu: onContextMenu,
      ),
    );
  }

  static (String metaStatus, String statusText) _resolveActiveStatusText(
    DownloadTask task,
    String errorReason,
  ) {
    if (task.isError || task.phase == DownloadTaskPhase.failed) {
      return ('点击右侧按钮重试', errorReason);
    }
    if (task.isPaused || task.phase == DownloadTaskPhase.paused) {
      return ('已暂停 · 点击右侧继续', '已暂停');
    }
    switch (task.phase) {
      case DownloadTaskPhase.queued:
        return ('排队等待 · ${task.resolution}', '排队等待');
      case DownloadTaskPhase.resolving:
        return ('正在解析下载地址… · ${task.resolution}', '正在解析下载地址…');
      case DownloadTaskPhase.connecting:
        // Resume verification reuses the connecting phase but carries its
        // own label so a long segment check is not shown as connecting.
        final label = task.speedLabel.trim().isNotEmpty
            ? task.speedLabel.trim()
            : '正在连接…';
        return ('$label · ${task.resolution}', label);
      case DownloadTaskPhase.downloading:
      case DownloadTaskPhase.completed:
        final label = task.speedBytesPerSec > 0
            ? task.speedLabel
            : (task.speedLabel.contains('/s') ? task.speedLabel : '0 KB/s');
        return ('并发拉取中 · ${task.resolution}', label);
      case DownloadTaskPhase.paused:
        return ('已暂停 · 点击右侧继续', '已暂停');
      case DownloadTaskPhase.failed:
        return ('点击右侧按钮重试', errorReason);
    }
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
            ? tokens.selectorSelectedFillColor
            : colorScheme.secondaryContainer)
        : tokens.transparent;
    final fgColor = selected
        ? (tokens.isFluent
            ? tokens.selectorSelectedFgColor
            : colorScheme.onSecondaryContainer)
        : colorScheme.onSurfaceVariant;

    return ZakoCard(
      selected: selected,
      borderRadius: radius,
      backgroundColor: bgColor,
      borderColor: tokens.isFluent && selected
          ? tokens.selectorSelectedBorderColor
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
