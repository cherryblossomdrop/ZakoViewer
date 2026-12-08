import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/player/playback_queue_provider.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../data/models/library_models.dart';
import '../../../../data/repositories/catalog_repository.dart';
import '../../../../data/repositories/library_notifiers.dart';
import '../../../../data/repositories/video_metadata_resolver.dart';
import '../../../../shared/widgets/batch_action_menu.dart';
import '../../../../shared/widgets/folder_tree_dialog.dart';
import '../../../../shared/widgets/local_file_info_dialog.dart';
import '../../../../shared/widgets/multi_select_top_bar.dart';
import '../../../../shared/widgets/video_action_menu.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../application/downloads_view_notifier.dart';
import 'download_dir_picker_helper.dart';
import 'download_task_items.dart';

/// Offline download manager screen with Completed and Active task tabs.
class DownloadsPage extends ConsumerWidget {
  const DownloadsPage({super.key});

  void _syncDownloadsQueue(WidgetRef ref) {
    final completedTasks = ref
        .read(downloadsStoreProvider)
        .tasks
        .where((t) => t.isCompleted);
    ref.read(playbackQueueProvider.notifier).setQueue(
      'downloads',
      completedTasks.map(
        (t) => PlaybackQueueItem(videoId: t.videoId, localPath: t.savePath),
      ),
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
        .read(downloadsViewProvider.notifier)
        .addVideosToFolder(videoIds, targetId);
    ZakoToast.show(context, '已加入收藏夹');
  }

  void _addVideosToWatchLater(
    BuildContext context,
    WidgetRef ref,
    List<String> videoIds,
  ) {
    final added = ref
        .read(downloadsViewProvider.notifier)
        .addVideosToWatchLater(videoIds);
    ZakoToast.show(context, added > 0 ? '已加入稍后再看' : '已在稍后再看列表中');
  }

  Future<void> _confirmDeleteSingle(
    BuildContext context,
    WidgetRef ref,
    DownloadTask task,
  ) async {
    final isCompleted = task.isCompleted;
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: isCompleted ? '确认删除视频' : '确认取消下载',
      message: isCompleted
          ? '确定要删除「${task.title}」及其本地视频文件吗？此操作不可恢复。'
          : '确定要取消并删除「${task.title}」的下载任务吗？',
      cancelLabel: '取消操作',
      confirmLabel: '确认删除',
    );
    if (!confirmed || !context.mounted) return;
    ref.read(downloadsViewProvider.notifier).deleteSingle(task.videoId);
    ZakoToast.show(context, isCompleted ? '已删除视频' : '已取消任务');
  }

  Future<void> _openTaskMenu(
    BuildContext context,
    WidgetRef ref,
    DownloadTask task, {
    required bool isSelectionMode,
    Offset? globalPosition,
  }) async {
    final viewNotifier = ref.read(downloadsViewProvider.notifier);
    if (isSelectionMode) {
      viewNotifier.toggleSelect(task.videoId);
      return;
    }
    final icons = AppIcons.of(context);
    final excluded = task.isCompleted
        ? const <BaseVideoMenuAction>{}
        : const {BaseVideoMenuAction.fileInfo};
    final destructiveAction = VideoMenuAction(
      id: 'delete',
      label: task.isCompleted ? '删除文件' : '删除任务',
      icon: icons.deleteFile,
      isDestructive: true,
      onSelected: () => _confirmDeleteSingle(context, ref, task),
    );

    void onBaseAction(BaseVideoMenuAction action) {
      switch (action) {
        case BaseVideoMenuAction.batchSelect:
          viewNotifier.enterSelection(task.videoId);
        case BaseVideoMenuAction.addToFavorite:
          _addVideosToFavorites(context, ref, [task.videoId]);
        case BaseVideoMenuAction.watchLater:
          _addVideosToWatchLater(context, ref, [task.videoId]);
        case BaseVideoMenuAction.videoDetail:
          _syncDownloadsQueue(ref);
          context.push('/video/${task.videoId}');
        case BaseVideoMenuAction.fileInfo:
          showLocalFileInfoDialog(
            context: context,
            data: LocalFileInfoData(
              title: task.title,
              filePath: task.savePath,
              sizeLabel: VideoMetadataResolver.resolveCompletedDownloadSize(task),
              resolution: task.resolution,
              duration: task.duration,
              statusLabel: task.isCompleted ? '已下载' : '下载中',
            ),
          );
      }
    }

    return showAdaptiveVideoActionMenu(
      context: context,
      globalPosition: globalPosition,
      title: task.title,
      excluded: excluded,
      onBaseAction: onBaseAction,
      destructiveAction: destructiveAction,
    );
  }

  Future<void> _openBatchMenu(
    BuildContext context,
    WidgetRef ref,
    DownloadsViewState viewState,
    bool allSelected,
    VoidCallback onToggleSelectAll,
    Offset anchor,
  ) {
    final ids = viewState.selectedIds.toList();
    final isCompletedTab = viewState.selectedTab == 0;
    return showZakoBatchActionMenu(
      context: context,
      globalPosition: anchor,
      selectedCount: ids.length,
      allSelected: allSelected,
      excluded: const {BatchMenuAction.offlineDownload},
      onToggleSelectAll: onToggleSelectAll,
      onAddToFavorite: () => _addVideosToFavorites(context, ref, ids),
      onAddToWatchLater: () => _addVideosToWatchLater(context, ref, ids),
      destructiveConfig: BatchDestructiveConfig(
        id: 'delete_batch',
        label: isCompletedTab ? '删除文件' : '删除任务',
        confirmTitle: '确认批量删除',
        confirmMessage: isCompletedTab
            ? '确定要删除所选的 ${ids.length} 个本地视频文件吗？此操作不可恢复。'
            : '确定要取消并删除所选的 ${ids.length} 个下载任务吗？',
        onConfirmed: () {
          ref.read(downloadsViewProvider.notifier).deleteSelected();
          ZakoToast.show(context, '已删除所选项目');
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
    final viewState = ref.watch(downloadsViewProvider);
    final viewNotifier = ref.read(downloadsViewProvider.notifier);
    final completed = ref.watch(completedDownloadTasksProvider);
    final active = ref.watch(activeDownloadTasksProvider);
    final displayPath = ref.watch(resolvedDownloadDirProvider);
    final videoMap = ref.watch(videosByIdProvider);
    final coverFallbacks = ref.watch(videoCoverFallbackMapProvider);

    final currentList = viewState.selectedTab == 0 ? completed : active;
    final currentIds = currentList.map((t) => t.videoId).toSet();
    final allSelected =
        currentIds.isNotEmpty && currentIds.every(viewState.selectedIds.contains);
    final bottomInset = ZakoShellInsets.bottomOf(context);

    return ZakoSelectionEscapeScope(
      selectionMode: viewState.isSelectionMode,
      onExitSelection: viewNotifier.exitSelection,
      child: Scaffold(
        backgroundColor: tokens.surfaceColor,
        appBar: viewState.isSelectionMode
            ? MultiSelectTopBar(
                selectedCount: viewState.selectedIds.length,
                onExitSelection: viewNotifier.exitSelection,
                allSelected: allSelected,
                onToggleSelectAll: () =>
                    viewNotifier.toggleSelectAll(currentList),
                onOpenBatchMenu: (anchor) => _openBatchMenu(
                  context,
                  ref,
                  viewState,
                  allSelected,
                  () => viewNotifier.toggleSelectAll(currentList),
                  anchor,
                ),
              )
            : ZakoPageTopBar(
                title: '离线下载',
                actions: [
                  ZakoIconButton(
                    tooltip: '目录设置',
                    onPressed: () => context.push('/settings/download'),
                    icon: icons.folder,
                    iconSize: tokens.iconMd,
                  ),
                ],
              ),
        body: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                tokens.lg,
                tokens.sm,
                tokens.lg,
                tokens.sm,
              ),
              child: Column(
                children: [
                  ZakoGlassSurface(
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.md,
                      vertical: tokens.sm,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          icons.folderOpen,
                          size: tokens.iconMd,
                          color: colorScheme.primary,
                        ),
                        SizedBox(width: tokens.sm),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '当前下载目录',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                              Text(
                                displayPath,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                        SizedBox(width: tokens.sm),
                        ZakoButton(
                          label: '修改目录',
                          variant: ZakoButtonVariant.ghost,
                          compact: true,
                          onPressed: () => pickAndMigrateDownloadDirectory(
                            context,
                            ref,
                            currentPath: displayPath,
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(height: tokens.md),
                  DownloadTabSwitcher(
                    selectedIndex: viewState.selectedTab,
                    completedCount: completed.length,
                    activeCount: active.length,
                    onSelect: viewNotifier.selectTab,
                  ),
                ],
              ),
            ),
            Expanded(
              child: currentList.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            icons.download,
                            size: tokens.iconEmptyState,
                            color: colorScheme.onSurfaceVariant.withValues(
                              alpha: 0.5,
                            ),
                          ),
                          SizedBox(height: tokens.md),
                          Text(
                            viewState.selectedTab == 0
                                ? '暂无已完成的离线视频'
                                : '当前没有下载中的任务',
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
                      itemCount: currentList.length,
                      separatorBuilder: (_, _) => SizedBox(height: tokens.sm),
                      itemBuilder: (context, index) {
                        final task = currentList[index];
                        final catalogVideo = videoMap[task.videoId];
                        final cover = VideoMetadataResolver.resolveCoverSource(
                          videoId: task.videoId,
                          primaryCoverUrl: task.coverUrl,
                          catalogCoverUrl: catalogVideo?.coverUrl,
                          fallbackCovers: coverFallbacks,
                        );
                        final isSelected = viewState.selectedIds.contains(
                          task.videoId,
                        );
                        if (task.isCompleted) {
                          final author = VideoMetadataResolver.firstValid(
                            [catalogVideo?.author, task.author],
                            sanitizer: VideoMetadataResolver.sanitizeAuthor,
                          );
                          final sizeLabel =
                              VideoMetadataResolver.resolveCompletedDownloadSize(
                            task,
                          );
                          return CompletedDownloadItemCard(
                            task: task,
                            author: author,
                            sizeLabel: sizeLabel,
                            coverUrl: cover.coverUrl,
                            localCoverPath: cover.localCoverPath,
                            isSelectionMode: viewState.isSelectionMode,
                            isSelected: isSelected,
                            onTap: () {
                              if (viewState.isSelectionMode) {
                                viewNotifier.toggleSelect(task.videoId);
                              } else {
                                _syncDownloadsQueue(ref);
                                final encoded = Uri.encodeComponent(
                                  task.savePath,
                                );
                                context.push(
                                  '/player/${task.videoId}?localPath=$encoded&forceOnline=false',
                                );
                              }
                            },
                            onContextMenu: (globalPosition) => _openTaskMenu(
                              context,
                              ref,
                              task,
                              isSelectionMode: viewState.isSelectionMode,
                              globalPosition: globalPosition,
                            ),
                          );
                        }
                        return ActiveDownloadItemCard(
                          task: task,
                          coverUrl: cover.coverUrl,
                          localCoverPath: cover.localCoverPath,
                          isSelectionMode: viewState.isSelectionMode,
                          isSelected: isSelected,
                          onTap: () {
                            if (viewState.isSelectionMode) {
                              viewNotifier.toggleSelect(task.videoId);
                            } else {
                              ref
                                  .read(downloadsStoreProvider.notifier)
                                  .togglePause(task.videoId);
                            }
                          },
                          onTogglePause: () => ref
                              .read(downloadsStoreProvider.notifier)
                              .togglePause(task.videoId),
                          onContextMenu: (globalPosition) => _openTaskMenu(
                            context,
                            ref,
                            task,
                            isSelectionMode: viewState.isSelectionMode,
                            globalPosition: globalPosition,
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
