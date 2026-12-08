import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/player/playback_queue_provider.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../data/models/library_models.dart';
import '../../../../data/models/video_models.dart';
import '../../../../data/repositories/catalog_repository.dart';
import '../../../../data/repositories/library_notifiers.dart';
import '../../../../data/repositories/video_metadata_resolver.dart';
import '../../../../shared/widgets/batch_action_menu.dart';
import '../../../../shared/widgets/folder_tree_dialog.dart';
import '../../../../shared/widgets/local_file_info_dialog.dart';
import '../../../../shared/widgets/multi_select_top_bar.dart';
import '../../../../shared/widgets/video_action_menu.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_search_bar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../../../../shared/widgets/zako_video_card.dart';
import '../application/watch_later_view_notifier.dart';

/// Watch later queue page with search, multi-select, and Zygote action menus.
class WatchLaterPage extends ConsumerWidget {
  const WatchLaterPage({super.key});

  void _syncWatchLaterQueue(WidgetRef ref) {
    final filtered = ref.read(filteredWatchLaterVideosProvider);
    final completed = ref.read(completedDownloadsProvider);
    ref.read(playbackQueueProvider.notifier).setVideoIds(
      'watch_later',
      filtered.map((v) => v.id),
      completedDownloads: completed,
    );
  }

  Future<void> _addVideosToFavorites(
    BuildContext context,
    WidgetRef ref,
    List<String> videoIds,
  ) async {
    final favState = ref.read(favoritesStoreProvider);
    final favNotifier = ref.read(favoritesStoreProvider.notifier);
    final targetId = await showFolderTreeDialog(
      context: context,
      folders: favState.folders,
      onCreateFolder: (name, parentId) async =>
          favNotifier.createFolder(name, parentId: parentId),
    );
    if (targetId == null || !context.mounted) return;
    ref
        .read(watchLaterViewProvider.notifier)
        .addVideosToFolder(videoIds, targetId);
    ZakoToast.show(context, '已加入收藏夹');
  }

  Future<void> _confirmRemoveSingle(
    BuildContext context,
    WidgetRef ref,
    VideoItem video,
  ) async {
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: '确认移出待看',
      message: '确定要将「${video.title}」从稍后再看列表中移除吗？',
      cancelLabel: '取消操作',
      confirmLabel: '确认移出',
    );
    if (!confirmed || !context.mounted) return;
    ref.read(watchLaterViewProvider.notifier).removeSingle(video.id);
    ZakoToast.show(context, '已移出稍后再看');
  }

  Future<void> _openVideoMenu(
    BuildContext context,
    WidgetRef ref,
    VideoItem video,
    DownloadTask? cachedTask, {
    required bool isSelectionMode,
    Offset? globalPosition,
  }) async {
    final viewNotifier = ref.read(watchLaterViewProvider.notifier);
    if (isSelectionMode) {
      viewNotifier.toggleSelect(video.id);
      return;
    }
    final icons = AppIcons.of(context);
    final excluded = {
      BaseVideoMenuAction.watchLater,
      if (cachedTask == null) BaseVideoMenuAction.fileInfo,
    };
    final destructiveAction = VideoMenuAction(
      id: 'remove_watch_later',
      label: '移出待看',
      icon: icons.deleteFile,
      isDestructive: true,
      onSelected: () => _confirmRemoveSingle(context, ref, video),
    );

    void onBaseAction(BaseVideoMenuAction action) {
      switch (action) {
        case BaseVideoMenuAction.batchSelect:
          viewNotifier.enterSelection(video.id);
        case BaseVideoMenuAction.addToFavorite:
          _addVideosToFavorites(context, ref, [video.id]);
        case BaseVideoMenuAction.watchLater:
          break;
        case BaseVideoMenuAction.videoDetail:
          _syncWatchLaterQueue(ref);
          context.push('/video/${video.id}');
        case BaseVideoMenuAction.fileInfo:
          if (cachedTask != null) {
            showLocalFileInfoDialog(
              context: context,
              data: LocalFileInfoData(
                title: cachedTask.title,
                filePath: cachedTask.savePath,
                sizeLabel: cachedTask.sizeLabel,
                resolution: cachedTask.resolution,
                duration: cachedTask.duration,
                statusLabel: '已下载',
              ),
            );
          }
      }
    }

    return showAdaptiveVideoActionMenu(
      context: context,
      globalPosition: globalPosition,
      title: video.title,
      excluded: excluded,
      onBaseAction: onBaseAction,
      destructiveAction: destructiveAction,
    );
  }

  Future<void> _openBatchMenu(
    BuildContext context,
    WidgetRef ref,
    Set<String> selectedIds,
    bool allSelected,
    VoidCallback onToggleSelectAll,
    Offset anchor,
  ) {
    final ids = selectedIds.toList();
    return showZakoBatchActionMenu(
      context: context,
      globalPosition: anchor,
      selectedCount: ids.length,
      allSelected: allSelected,
      excluded: const {
        BatchMenuAction.watchLater,
        BatchMenuAction.offlineDownload,
      },
      onToggleSelectAll: onToggleSelectAll,
      onAddToFavorite: () => _addVideosToFavorites(context, ref, ids),
      destructiveConfig: BatchDestructiveConfig(
        id: 'remove_watch_later_batch',
        label: '移出待看',
        confirmTitle: '确认批量移出',
        confirmMessage: '确定要将选中的 ${ids.length} 个视频从稍后再看列表中移除吗？',
        confirmLabel: '确认移出',
        onConfirmed: () {
          ref.read(watchLaterViewProvider.notifier).removeSelected();
          ZakoToast.show(context, '已移出所选视频');
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final viewState = ref.watch(watchLaterViewProvider);
    final viewNotifier = ref.read(watchLaterViewProvider.notifier);
    final filtered = ref.watch(filteredWatchLaterVideosProvider);
    final completedDownloads = ref.watch(completedDownloadsProvider);
    final videoMap = ref.watch(videosByIdProvider);
    final coverFallbacks = ref.watch(videoCoverFallbackMapProvider);

    final allIds = filtered.map((v) => v.id).toSet();
    final allSelected =
        allIds.isNotEmpty && allIds.every(viewState.selectedIds.contains);
    final bottomInset = ZakoShellInsets.bottomOf(context);
    final hasQuery = viewState.searchQuery.trim().isNotEmpty;

    return ZakoSelectionEscapeScope(
      selectionMode: viewState.isSelectionMode,
      onExitSelection: viewNotifier.exitSelection,
      child: ZakoScrollUnfocusScope(
        child: Scaffold(
          backgroundColor: tokens.surfaceColor,
          appBar: viewState.isSelectionMode
              ? MultiSelectTopBar(
                  selectedCount: viewState.selectedIds.length,
                  onExitSelection: viewNotifier.exitSelection,
                  allSelected: allSelected,
                  onToggleSelectAll: () =>
                      viewNotifier.toggleSelectAll(filtered),
                  onOpenBatchMenu: (anchor) => _openBatchMenu(
                    context,
                    ref,
                    viewState.selectedIds,
                    allSelected,
                    () => viewNotifier.toggleSelectAll(filtered),
                    anchor,
                  ),
                )
              : const ZakoPageTopBar(title: '稍后再看'),
          body: Column(
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  tokens.lg,
                  tokens.sm,
                  tokens.lg,
                  tokens.sm,
                ),
                child: ZakoSearchBar(
                  value: viewState.searchQuery,
                  onChanged: viewNotifier.setSearchQuery,
                  placeholder: '搜索稍后再看...',
                ),
              ),
              Expanded(
                child: filtered.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              icons.watchLater,
                              size: tokens.iconEmptyState,
                              color: colorScheme.onSurfaceVariant.withValues(
                                alpha: 0.5,
                              ),
                            ),
                            SizedBox(height: tokens.md),
                            Text(
                              hasQuery ? '没有找到匹配的待看视频' : '稍后再看列表为空',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      )
                    : ListView.separated(
                        scrollCacheExtent: ScrollCacheExtent.pixels(
                          tokens.scrollCacheExtent,
                        ),
                        padding: EdgeInsets.fromLTRB(
                          tokens.lg,
                          tokens.xs,
                          tokens.lg,
                          bottomInset + tokens.xl,
                        ),
                        itemCount: filtered.length,
                        separatorBuilder: (_, _) => SizedBox(height: tokens.sm),
                        itemBuilder: (context, index) {
                          final video = filtered[index];
                          final catalogVideo = videoMap[video.id];
                          final cached = completedDownloads[video.id];
                          final author = VideoMetadataResolver.firstValid(
                            [
                              catalogVideo?.author,
                              video.author,
                              cached?.author,
                            ],
                            sanitizer: VideoMetadataResolver.sanitizeAuthor,
                          );
                          final views = VideoMetadataResolver.firstValid(
                            [
                              catalogVideo?.viewsLabel,
                              video.viewsLabel,
                              cached?.viewsLabel,
                            ],
                            sanitizer: VideoMetadataResolver.sanitizeViews,
                          );
                          final sizeLabel =
                              VideoMetadataResolver.resolveVideoSizeLabel(
                            completedTask: cached,
                            catalogSizeLabel: catalogVideo?.sizeLabel ?? video.sizeLabel,
                          );
                          final cover = VideoMetadataResolver.resolveCoverSource(
                            videoId: video.id,
                            primaryCoverUrl: video.coverUrl,
                            catalogCoverUrl: catalogVideo?.coverUrl,
                            fallbackCovers: coverFallbacks,
                          );
                          void handleTap() {
                            if (viewState.isSelectionMode) {
                              viewNotifier.toggleSelect(video.id);
                            } else {
                              _syncWatchLaterQueue(ref);
                              context.push('/video/${video.id}');
                            }
                          }
                          return ZakoSelectableListItem(
                            isSelectionMode: viewState.isSelectionMode,
                            isSelected:
                                viewState.selectedIds.contains(video.id),
                            onToggleSelect: handleTap,
                            child: ZakoVideoCard(
                              data: ZakoVideoCardData(
                                id: video.id,
                                title: video.title,
                                author: author,
                                viewsLabel: views,
                                dateLabel: video.publishDate,
                                duration: video.duration.isNotEmpty
                                    ? video.duration
                                    : (catalogVideo?.duration ?? ''),
                                sizeLabel: sizeLabel,
                                category: video.category,
                                isLocalCached: cached != null,
                                isVipEarlyAccess:
                                    video.isVip || (catalogVideo?.isVip ?? false),
                                posterSeed: video.posterSeed,
                                coverUrl: cover.coverUrl,
                                localCoverPath: cover.localCoverPath,
                              ),
                              variant: ZakoVideoCardVariant.list,
                              onTap: handleTap,
                              onContextMenu: (globalPosition) => _openVideoMenu(
                                context,
                                ref,
                                video,
                                cached,
                                isSelectionMode: viewState.isSelectionMode,
                                globalPosition: globalPosition,
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
