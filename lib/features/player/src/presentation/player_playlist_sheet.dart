import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_controls.dart';

/// Displays an adaptive episode playlist drawer (bottom sheet on compact
/// screens, width-bounded centered dialog on wide screens) with an inline
/// auto-play-next toggle.
Future<VideoPlaylistEntry?> showPlayerPlaylistSheet({
  required BuildContext context,
  required VideoPlaylist playlist,
  required String currentVideoId,
  ValueChanged<VideoPlaylistEntry>? onSelectEntry,
  VoidCallback? onBatchDownload,
}) {
  return showZakoAdaptiveOverlay<VideoPlaylistEntry>(
    context: context,
    builder: (sheetContext) => _PlayerPlaylistSheetBody(
      playlist: playlist,
      currentVideoId: currentVideoId,
      onSelectEntry: (entry) {
        Navigator.of(sheetContext).pop(entry);
        onSelectEntry?.call(entry);
      },
      onBatchDownload: onBatchDownload == null
          ? null
          : () {
              Navigator.of(sheetContext).pop();
              onBatchDownload();
            },
    ),
  );
}

class _PlayerPlaylistSheetBody extends ConsumerWidget {
  const _PlayerPlaylistSheetBody({
    required this.playlist,
    required this.currentVideoId,
    required this.onSelectEntry,
    this.onBatchDownload,
  });

  final VideoPlaylist playlist;
  final String currentVideoId;
  final ValueChanged<VideoPlaylistEntry> onSelectEntry;
  final VoidCallback? onBatchDownload;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final autoPlayNext = ref.watch(
      settingsProvider.select((s) => s.autoPlayNextEpisode),
    );
    final currentIdx = playlist.resolveCurrentIndex(currentVideoId);
    final headerTitle = playlist.title.trim().isNotEmpty
        ? playlist.title.trim()
        : '选集列表';
    final progressLabel = currentIdx >= 0
        ? '${currentIdx + 1} / ${playlist.items.length}'
        : '共 ${playlist.items.length} 集';

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.78,
      ),
      child: Padding(
        padding: EdgeInsets.all(tokens.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  icons.listView,
                  size: tokens.iconMd,
                  color: colorScheme.primary,
                ),
                SizedBox(width: tokens.sm),
                Expanded(
                  child: Text(
                    headerTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: tokens.headingWeight,
                    ),
                  ),
                ),
                SizedBox(width: tokens.sm),
                Text(
                  progressLabel,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                if (onBatchDownload != null) ...[
                  SizedBox(width: tokens.xs),
                  ZakoButton(
                    label: '批量下载',
                    icon: icons.downloadOffline,
                    variant: ZakoButtonVariant.ghost,
                    compact: true,
                    onPressed: onBatchDownload,
                  ),
                ],
                SizedBox(width: tokens.xs),
                ZakoIconButton(
                  tooltip: '关闭',
                  icon: icons.close,
                  iconSize: tokens.iconSm,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            SizedBox(height: tokens.sm),
            ZakoCard(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.md,
                vertical: tokens.xs,
              ),
              backgroundColor: tokens.controlFillColor,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '自动连播下一集',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: tokens.emphasisWeight,
                      ),
                    ),
                  ),
                  ZakoSwitch(
                    value: autoPlayNext,
                    onChanged: (next) => ref
                        .read(settingsProvider.notifier)
                        .setAutoPlayNextEpisode(next),
                  ),
                ],
              ),
            ),
            SizedBox(height: tokens.md),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                scrollCacheExtent: ScrollCacheExtent.pixels(
                  tokens.scrollCacheExtent,
                ),
                itemCount: playlist.items.length,
                separatorBuilder: (_, _) => SizedBox(height: tokens.xs),
                itemBuilder: (context, index) {
                  final entry = playlist.items[index];
                  final isCurrent = currentIdx >= 0
                      ? index == currentIdx
                      : entry.id == currentVideoId;
                  return ZakoCard(
                    backgroundColor: isCurrent
                        ? tokens.heroCardColor
                        : tokens.controlFillColor,
                    borderColor: isCurrent
                        ? colorScheme.primary
                        : tokens.borderColor,
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.md,
                      vertical: tokens.sm,
                    ),
                    onTap: () => onSelectEntry(entry),
                    child: Row(
                      children: [
                        if (isCurrent) ...[
                          Icon(
                            icons.play,
                            size: tokens.iconSm,
                            color: colorScheme.primary,
                          ),
                          SizedBox(width: tokens.xs),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                entry.displayLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: isCurrent
                                      ? colorScheme.primary
                                      : colorScheme.onSurface,
                                  fontWeight: isCurrent
                                      ? tokens.headingWeight
                                      : tokens.emphasisWeight,
                                ),
                              ),
                              if (entry.label.trim().isNotEmpty &&
                                  entry.label.trim() != entry.title.trim()) ...[
                                SizedBox(height: tokens.xxs),
                                Text(
                                  entry.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (entry.duration.trim().isNotEmpty) ...[
                          SizedBox(width: tokens.sm),
                          Text(
                            entry.duration,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Cancelable 3-second countdown overlay shown when a playlist episode
/// finishes naturally and `autoPlayNextEpisode` is enabled.
class PlayerAutoNextBanner extends ConsumerStatefulWidget {
  const PlayerAutoNextBanner({
    super.key,
    required this.videoId,
    required this.completedSeq,
    required this.isPlaying,
    required this.nextEntry,
    required this.onTriggerNext,
  });

  final String videoId;
  final int completedSeq;
  final bool isPlaying;
  final VideoPlaylistEntry? nextEntry;
  final ValueChanged<VideoPlaylistEntry> onTriggerNext;

  @override
  ConsumerState<PlayerAutoNextBanner> createState() =>
      _PlayerAutoNextBannerState();
}

class _PlayerAutoNextBannerState extends ConsumerState<PlayerAutoNextBanner> {
  static const int _kCountdownSeconds = 3;

  Timer? _timer;
  int _remainingSeconds = 0;
  VideoPlaylistEntry? _pendingTarget;
  int _handledSeq = 0;

  @override
  void initState() {
    super.initState();
    _handledSeq = widget.completedSeq;
  }

  @override
  void didUpdateWidget(covariant PlayerAutoNextBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videoId != widget.videoId) {
      _cancelCountdown();
      _handledSeq = widget.completedSeq;
      return;
    }
    if (widget.isPlaying && _pendingTarget != null) {
      _cancelCountdown();
      return;
    }
    if (widget.completedSeq > _handledSeq) {
      _handledSeq = widget.completedSeq;
      final autoPlay = ref.read(settingsProvider).autoPlayNextEpisode;
      final next = widget.nextEntry;
      if (autoPlay && next != null && !widget.isPlaying) {
        _startCountdown(next);
      }
    }
  }

  void _startCountdown(VideoPlaylistEntry target) {
    _timer?.cancel();
    setState(() {
      _pendingTarget = target;
      _remainingSeconds = _kCountdownSeconds;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (!ref.read(settingsProvider).autoPlayNextEpisode || widget.isPlaying) {
        _cancelCountdown();
        return;
      }
      if (_remainingSeconds <= 1) {
        final chosen = _pendingTarget;
        _cancelCountdown();
        if (chosen != null && mounted) {
          widget.onTriggerNext(chosen);
        }
        return;
      }
      setState(() => _remainingSeconds -= 1);
    });
  }

  void _cancelCountdown() {
    _timer?.cancel();
    _timer = null;
    if (_pendingTarget != null || _remainingSeconds != 0) {
      if (mounted) {
        setState(() {
          _pendingTarget = null;
          _remainingSeconds = 0;
        });
      } else {
        _pendingTarget = null;
        _remainingSeconds = 0;
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final autoPlay = ref.watch(
      settingsProvider.select((s) => s.autoPlayNextEpisode),
    );
    final target = _pendingTarget;
    if (!autoPlay || target == null || _remainingSeconds <= 0) {
      return const SizedBox.shrink();
    }
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);

    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          tokens.lg,
          0,
          tokens.lg,
          tokens.xl * 3,
        ),
        child: ZakoCard(
          backgroundColor: tokens.badgeBgColor.withValues(alpha: 0.88),
          borderColor: tokens.badgeFgColor.withValues(alpha: 0.22),
          padding: EdgeInsets.symmetric(
            horizontal: tokens.md,
            vertical: tokens.sm,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  '即将播放下一集 ($_remainingSeconds s)：${target.displayLabel}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: tokens.badgeFgColor,
                    fontWeight: tokens.emphasisWeight,
                  ),
                ),
              ),
              SizedBox(width: tokens.sm),
              ZakoButton(
                label: '取消',
                variant: ZakoButtonVariant.ghost,
                compact: true,
                foregroundColor: tokens.badgeFgColor,
                onPressed: _cancelCountdown,
              ),
              SizedBox(width: tokens.xs),
              ZakoButton(
                label: '立即播放',
                variant: ZakoButtonVariant.filled,
                compact: true,
                onPressed: () {
                  final chosen = target;
                  _cancelCountdown();
                  widget.onTriggerNext(chosen);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
