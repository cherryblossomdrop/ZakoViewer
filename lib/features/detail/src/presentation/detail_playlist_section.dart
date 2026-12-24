import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import '../../../../core/player/player_api.dart' show PlayerSessionArgs;
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../player/player_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';

/// Compact horizontal episode strip rendered on [VideoDetailPage] when a
/// playlist contains more than one entry, with multi-select batch download.
class DetailPlaylistSection extends ConsumerWidget {
  const DetailPlaylistSection({
    super.key,
    required this.video,
    required this.sessionVideoId,
    this.playlist,
  });

  final VideoItem video;
  final String sessionVideoId;
  final VideoPlaylist? playlist;

  void _openEpisode(
    BuildContext context,
    WidgetRef ref,
    VideoPlaylistEntry entry,
  ) {
    if (entry.id == sessionVideoId || entry.id == video.id) return;
    final nextVideo = ref.read(videosByIdProvider)[entry.id];
    if (nextVideo != null && !ref.read(settingsProvider).incognitoMode) {
      ref.read(watchHistoryStoreProvider.notifier).recordWatch(nextVideo);
    }
    context.pushReplacement('/video/${entry.id}');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activePlaylist = playlist ?? video.playlist;
    if (activePlaylist == null || !activePlaylist.hasMultiple) {
      return const SizedBox.shrink();
    }

    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final currentIdx = activePlaylist.resolveCurrentIndex(sessionVideoId);
    final title = activePlaylist.title.trim().isNotEmpty
        ? activePlaylist.title.trim()
        : '选集列表';
    final progressLabel = currentIdx >= 0
        ? '${currentIdx + 1} / ${activePlaylist.items.length}'
        : '共 ${activePlaylist.items.length} 集';

    void openBatchDownload() {
      final session = ref.read(
        playerSessionProvider(PlayerSessionArgs(videoId: sessionVideoId)),
      );
      showPlaylistBatchDownloadDialog(
        context: context,
        ref: ref,
        playlist: activePlaylist,
        parentVideo: video,
        qualityLabels: [
          for (final q in session.availableQualities)
            if (!q.isAuto) q.label,
        ],
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(tokens.lg, 0, tokens.lg, tokens.md),
      child: ZakoCard(
        padding: EdgeInsets.all(tokens.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  icons.listView,
                  size: tokens.iconIntermediate,
                  color: colorScheme.primary,
                ),
                SizedBox(width: tokens.sm),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: tokens.headingWeight,
                    ),
                  ),
                ),
                SizedBox(width: tokens.sm),
                Text(
                  progressLabel,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                SizedBox(width: tokens.xs),
                ZakoButton(
                  label: '批量下载',
                  icon: icons.downloadOffline,
                  variant: ZakoButtonVariant.ghost,
                  compact: true,
                  onPressed: openBatchDownload,
                ),
                if (activePlaylist.items.length > 4) ...[
                  SizedBox(width: tokens.xxs),
                  ZakoButton(
                    label: '全部选集',
                    variant: ZakoButtonVariant.ghost,
                    compact: true,
                    onPressed: () => showPlayerPlaylistSheet(
                      context: context,
                      playlist: activePlaylist,
                      currentVideoId: sessionVideoId,
                      onSelectEntry: (entry) =>
                          _openEpisode(context, ref, entry),
                      onBatchDownload: openBatchDownload,
                    ),
                  ),
                ],
              ],
            ),
            SizedBox(height: tokens.sm),
            SizedBox(
              height: tokens.compactControlHeight + tokens.xl,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                scrollCacheExtent: ScrollCacheExtent.pixels(
                  tokens.scrollCacheExtent,
                ),
                itemCount: activePlaylist.items.length,
                separatorBuilder: (_, _) => SizedBox(width: tokens.sm),
                itemBuilder: (context, index) {
                  final entry = activePlaylist.items[index];
                  final isCurrent = currentIdx >= 0
                      ? index == currentIdx
                      : entry.id == sessionVideoId;
                  return ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: tokens.compactControlHeight * 2.5,
                      maxWidth: tokens.compactControlHeight * 5.5,
                    ),
                    child: ZakoCard(
                      backgroundColor: isCurrent
                          ? tokens.heroCardColor
                          : tokens.controlFillColor,
                      borderColor: isCurrent
                          ? colorScheme.primary
                          : tokens.borderColor,
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.md,
                        vertical: tokens.xs,
                      ),
                      onTap: () => _openEpisode(context, ref, entry),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isCurrent) ...[
                                Icon(
                                  icons.play,
                                  size: tokens.iconXs,
                                  color: colorScheme.primary,
                                ),
                                SizedBox(width: tokens.xxs),
                              ],
                              Flexible(
                                child: Text(
                                  entry.displayLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: isCurrent
                                        ? colorScheme.primary
                                        : colorScheme.onSurface,
                                    fontWeight: isCurrent
                                        ? tokens.headingWeight
                                        : tokens.emphasisWeight,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (entry.duration.trim().isNotEmpty) ...[
                            SizedBox(height: tokens.xxs),
                            Text(
                              entry.duration,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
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
