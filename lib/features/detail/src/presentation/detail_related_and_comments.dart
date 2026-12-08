import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/player/playback_queue_provider.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_motion.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../data/models/library_models.dart';
import '../../../../data/models/video_models.dart';
import '../../../../data/repositories/library_notifiers.dart';
import '../../../../data/repositories/video_metadata_resolver.dart';
import '../../../../shared/widgets/folder_tree_dialog.dart';
import '../../../../shared/widgets/local_file_info_dialog.dart';
import '../../../../shared/widgets/video_action_menu.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../../../../shared/widgets/zako_video_card.dart';
import '../application/video_detail_notifier.dart';

/// Collapsible comments section for [VideoDetailPage] backed by [videoDetailSessionProvider].
class DetailCommentsSection extends ConsumerWidget {
  const DetailCommentsSection({
    super.key,
    required this.videoId,
    required this.comments,
  });

  final String videoId;
  final List<CommentItem> comments;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final expanded = ref.watch(
      videoDetailSessionProvider(videoId).select((s) => s.areCommentsExpanded),
    );

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tokens.lg),
      child: ZakoCard(
        padding: EdgeInsets.all(tokens.md),
        onTap: () => ref
            .read(videoDetailSessionProvider(videoId).notifier)
            .toggleCommentsExpanded(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icons.comment, size: tokens.iconIntermediate),
                SizedBox(width: tokens.sm),
                Expanded(
                  child: Text(
                    '留言评论 (${comments.length})',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                AnimatedRotation(
                  turns: expanded ? 0.25 : 0.0,
                  duration: AppMotion.fast,
                  child: Icon(
                    icons.chevronRight,
                    size: tokens.iconMd,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            if (expanded) ...[
              SizedBox(height: tokens.md),
              if (comments.isEmpty)
                Text(
                  '暂无留言评论',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                )
              else
                for (var i = 0; i < comments.length; i++) ...[
                  if (i > 0) Divider(color: tokens.borderColor),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        comments[i].author,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        comments[i].date,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: tokens.xxs),
                  Text(
                    comments[i].content,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
            ],
          ],
        ),
      ),
    );
  }
}

/// Sliver-based related videos recommendation section lazily built on demand.
class DetailRelatedSliverSection extends StatelessWidget {
  const DetailRelatedSliverSection({
    super.key,
    required this.relatedVideos,
    this.currentVideoId = '',
    this.isLoading = false,
  });

  final List<VideoItem> relatedVideos;
  final String currentVideoId;
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    return _DetailVideoListSliver(
      title: '相关推荐 (${relatedVideos.length})',
      queueTag: 'related',
      currentVideoId: currentVideoId,
      videos: relatedVideos,
      isLoading: isLoading,
      loadingLabel: '正在加载相关推荐...',
      emptyLabel: '暂无相关推荐',
    );
  }
}

/// Sliver-based weekly trending section (`每周热门`) lazily built on demand.
class DetailTrendingSliverSection extends StatelessWidget {
  const DetailTrendingSliverSection({
    super.key,
    required this.trendingVideos,
    this.currentVideoId = '',
  });

  final List<VideoItem> trendingVideos;
  final String currentVideoId;

  @override
  Widget build(BuildContext context) {
    return _DetailVideoListSliver(
      title: '每周热门 (${trendingVideos.length})',
      queueTag: 'trending',
      currentVideoId: currentVideoId,
      videos: trendingVideos,
      prefixPlayViews: true,
      emptyLabel: '暂无每周热门',
    );
  }
}

class _DetailVideoListSliver extends ConsumerWidget {
  const _DetailVideoListSliver({
    required this.title,
    required this.queueTag,
    required this.currentVideoId,
    required this.videos,
    required this.emptyLabel,
    this.isLoading = false,
    this.loadingLabel = '',
    this.prefixPlayViews = false,
  });

  final String title;
  final String queueTag;
  final String currentVideoId;
  final List<VideoItem> videos;
  final String emptyLabel;
  final bool isLoading;
  final String loadingLabel;
  final bool prefixPlayViews;

  void _openVideoFromDetailList(
    BuildContext context,
    WidgetRef ref,
    VideoItem item,
  ) {
    final completed = ref.read(completedDownloadsProvider);
    ref.read(playbackQueueProvider.notifier).setVideoIds(
      queueTag,
      [
        if (currentVideoId.isNotEmpty) currentVideoId,
        ...videos.map((v) => v.id),
      ],
      completedDownloads: completed,
    );
    context.push('/video/${item.id}');
  }

  Future<void> _handleBaseAction(
    BuildContext context,
    WidgetRef ref,
    BaseVideoMenuAction action,
    VideoItem item,
    DownloadTask? completedTask,
  ) async {
    switch (action) {
      case BaseVideoMenuAction.batchSelect:
        break;
      case BaseVideoMenuAction.addToFavorite:
        final folders = ref.read(favoritesStoreProvider).folders;
        final folderId = await showFolderTreeDialog(
          context: context,
          folders: folders,
          onCreateFolder: (name, parentId) async => ref
              .read(favoritesStoreProvider.notifier)
              .createFolder(name, parentId: parentId),
        );
        if (folderId != null && context.mounted) {
          ref
              .read(favoritesStoreProvider.notifier)
              .addVideoToFolder(item.id, folderId);
          ZakoToast.show(context, '已加入收藏夹');
        }
      case BaseVideoMenuAction.watchLater:
        ref.read(watchLaterStoreProvider.notifier).add(item);
        ZakoToast.show(context, '已加入稍后再看');
      case BaseVideoMenuAction.videoDetail:
        _openVideoFromDetailList(context, ref, item);
      case BaseVideoMenuAction.fileInfo:
        if (completedTask != null) {
          await showLocalFileInfoDialog(
            context: context,
            data: LocalFileInfoData(
              title: item.title,
              filePath: completedTask.savePath,
              sizeLabel: VideoMetadataResolver.resolveCompletedDownloadSize(
                completedTask,
              ),
              resolution: completedTask.resolution,
              duration: completedTask.duration,
              statusLabel: '已下载',
            ),
          );
        }
    }
  }

  VideoMenuAction? _deleteAction(
    BuildContext context,
    WidgetRef ref,
    VideoItem item,
    bool isCached,
  ) {
    if (!isCached) return null;
    return VideoMenuAction(
      id: 'delete_file',
      label: '删除文件',
      icon: AppIcons.of(context).deleteFile,
      isDestructive: true,
      onSelected: () async {
        final ok = await showZakoConfirmDialog(
          context: context,
          title: '删除文件',
          message: '确认删除「${item.title}」的本地缓存文件？',
          cancelLabel: '取消操作',
          confirmLabel: '确认删除',
        );
        if (ok && context.mounted) {
          ref.read(downloadsStoreProvider.notifier).deleteTasks({item.id});
          ZakoToast.show(context, '已删除本地缓存');
        }
      },
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final completedDownloads = ref.watch(completedDownloadsProvider);

    return SliverPadding(
      padding: EdgeInsets.all(tokens.lg),
      sliver: SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(bottom: tokens.md),
              child: Text(
                title,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
          if (videos.isEmpty)
            SliverToBoxAdapter(
              child: ZakoCard(
                padding: EdgeInsets.all(tokens.md),
                child: isLoading
                    ? Row(
                        children: [
                          SizedBox(
                            width: tokens.iconSm,
                            height: tokens.iconSm,
                            child: const CircularProgressIndicator(strokeWidth: 2),
                          ),
                          SizedBox(width: tokens.sm),
                          Text(
                            loadingLabel,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      )
                    : Text(
                        emptyLabel,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
              ),
            )
          else
            SliverList.separated(
              itemCount: videos.length,
              separatorBuilder: (_, _) => SizedBox(height: tokens.sm),
              itemBuilder: (context, index) {
                final item = videos[index];
                final completedTask = completedDownloads[item.id];
                final isCached = completedTask != null;
                final excluded = {
                  BaseVideoMenuAction.batchSelect,
                  if (!isCached) BaseVideoMenuAction.fileInfo,
                };
                final viewsLabel = (prefixPlayViews &&
                        VideoMetadataResolver.sanitizeViews(item.viewsLabel)
                            .isNotEmpty)
                    ? '播放 ${item.viewsLabel}'
                    : VideoMetadataResolver.sanitizeViews(item.viewsLabel);
                final sizeLabel = VideoMetadataResolver.resolveVideoSizeLabel(
                  completedTask: completedTask,
                  catalogSizeLabel: item.sizeLabel,
                );
                final cleanAuthor = VideoMetadataResolver.sanitizeAuthor(
                  item.author,
                );
                final menuSubtitleParts = [
                  if (cleanAuthor.isNotEmpty) cleanAuthor,
                  if (sizeLabel.isNotEmpty) sizeLabel,
                ];
                return ZakoVideoCard(
                  data: ZakoVideoCardData(
                    id: item.id,
                    title: item.title,
                    author: cleanAuthor,
                    viewsLabel: viewsLabel,
                    dateLabel: item.publishDate,
                    duration: item.duration,
                    sizeLabel: sizeLabel,
                    category: item.category,
                    isLocalCached: isCached,
                    isVipEarlyAccess: item.isVip,
                    posterSeed: item.posterSeed,
                    coverUrl: item.coverUrl,
                  ),
                  variant: ZakoVideoCardVariant.list,
                  onTap: () => _openVideoFromDetailList(context, ref, item),
                  onContextMenu: (globalPosition) =>
                      showAdaptiveVideoActionMenu(
                    context: context,
                    globalPosition: globalPosition,
                    title: item.title,
                    subtitle: menuSubtitleParts.isEmpty
                        ? null
                        : menuSubtitleParts.join(' · '),
                    excluded: excluded,
                    onBaseAction: (action) => _handleBaseAction(
                      context,
                      ref,
                      action,
                      item,
                      completedTask,
                    ),
                    destructiveAction: _deleteAction(
                      context,
                      ref,
                      item,
                      isCached,
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}
