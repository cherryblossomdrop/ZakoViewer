import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/config/app_settings_state.dart';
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
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_search_bar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../../../../shared/widgets/zako_video_card.dart';
import '../../../news/presentation/msn_bookmarks_and_history.dart';
import '../application/watch_history_view_notifier.dart';

/// Watch history page grouped by day bucket with search, multi-select, and Zygote menus.
class WatchHistoryPage extends ConsumerWidget {
  const WatchHistoryPage({super.key});

  void _syncHistoryQueue(WidgetRef ref) {
    final filtered = ref.read(filteredWatchHistoryEntriesProvider);
    final completed = ref.read(completedDownloadsProvider);
    ref.read(playbackQueueProvider.notifier).setVideoIds(
      'history',
      filtered.map((e) => e.videoId),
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
        .read(watchHistoryViewProvider.notifier)
        .addVideosToFolder(videoIds, targetId);
    ZakoToast.show(context, '已加入收藏夹');
  }

  void _addVideosToWatchLater(
    BuildContext context,
    WidgetRef ref,
    List<String> videoIds,
  ) {
    final added = ref
        .read(watchHistoryViewProvider.notifier)
        .addVideosToWatchLater(videoIds);
    ZakoToast.show(context, added > 0 ? '已加入稍后再看' : '已在稍后再看列表中');
  }

  Future<void> _confirmClearAll(BuildContext context, WidgetRef ref) async {
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: '确认清空历史',
      message: '确定要清空全部观看历史记录吗？此操作不可恢复。',
      cancelLabel: '取消操作',
      confirmLabel: '确认清空',
    );
    if (!confirmed || !context.mounted) return;
    ref.read(watchHistoryViewProvider.notifier).clearAll();
    ZakoToast.show(context, '已清空观看历史');
  }

  Future<void> _confirmDeleteSingle(
    BuildContext context,
    WidgetRef ref,
    WatchHistoryEntry entry,
  ) async {
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: '确认删除记录',
      message: '确定要将「${entry.title}」从观看历史中删除吗？',
      cancelLabel: '取消操作',
      confirmLabel: '确认删除',
    );
    if (!confirmed || !context.mounted) return;
    ref.read(watchHistoryViewProvider.notifier).deleteSingle(entry.videoId);
    ZakoToast.show(context, '已删除记录');
  }

  void _onEntryTap(
    BuildContext context,
    WidgetRef ref,
    WatchHistoryEntry entry,
    DownloadTask? cached, {
    required bool isSelectionMode,
  }) {
    if (isSelectionMode) {
      ref.read(watchHistoryViewProvider.notifier).toggleSelect(entry.videoId);
      return;
    }
    _syncHistoryQueue(ref);
    if (cached != null) {
      final encoded = Uri.encodeComponent(cached.savePath);
      context.push(
        '/player/${entry.videoId}?localPath=$encoded&forceOnline=false',
      );
    } else {
      context.push('/video/${entry.videoId}');
    }
  }

  Future<void> _openEntryMenu(
    BuildContext context,
    WidgetRef ref,
    WatchHistoryEntry entry,
    DownloadTask? cachedTask, {
    required bool isSelectionMode,
    Offset? globalPosition,
  }) async {
    final viewNotifier = ref.read(watchHistoryViewProvider.notifier);
    if (isSelectionMode) {
      viewNotifier.toggleSelect(entry.videoId);
      return;
    }
    final icons = AppIcons.of(context);
    final excluded = cachedTask == null
        ? const {BaseVideoMenuAction.fileInfo}
        : const <BaseVideoMenuAction>{};
    final destructiveAction = VideoMenuAction(
      id: 'delete_history',
      label: '删除记录',
      icon: icons.deleteFile,
      isDestructive: true,
      onSelected: () => _confirmDeleteSingle(context, ref, entry),
    );

    void onBaseAction(BaseVideoMenuAction action) {
      switch (action) {
        case BaseVideoMenuAction.batchSelect:
          viewNotifier.enterSelection(entry.videoId);
        case BaseVideoMenuAction.addToFavorite:
          _addVideosToFavorites(context, ref, [entry.videoId]);
        case BaseVideoMenuAction.watchLater:
          _addVideosToWatchLater(context, ref, [entry.videoId]);
        case BaseVideoMenuAction.videoDetail:
          _syncHistoryQueue(ref);
          context.push('/video/${entry.videoId}');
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
      title: entry.title,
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
      excluded: const {BatchMenuAction.offlineDownload},
      onToggleSelectAll: onToggleSelectAll,
      onAddToFavorite: () => _addVideosToFavorites(context, ref, ids),
      onAddToWatchLater: () => _addVideosToWatchLater(context, ref, ids),
      destructiveConfig: BatchDestructiveConfig(
        id: 'delete_history_batch',
        label: '删除记录',
        confirmTitle: '确认批量删除',
        confirmMessage: '确定要删除选中的 ${ids.length} 条观看历史记录吗？',
        onConfirmed: () {
          ref.read(watchHistoryViewProvider.notifier).deleteSelected();
          ZakoToast.show(context, '已删除所选记录');
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(isAppUnlockedProvider)) {
      return const MsnReadingHistoryView();
    }
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final viewState = ref.watch(watchHistoryViewProvider);
    final viewNotifier = ref.read(watchHistoryViewProvider.notifier);
    final hasAnyHistory = ref.watch(
      watchHistoryStoreProvider.select((list) => list.isNotEmpty),
    );
    final filtered = ref.watch(filteredWatchHistoryEntriesProvider);
    final grouped = ref.watch(groupedWatchHistoryProvider);
    final completedDownloads = ref.watch(completedDownloadsProvider);
    final videoMap = ref.watch(videosByIdProvider);
    final coverFallbacks = ref.watch(videoCoverFallbackMapProvider);

    final allIds = filtered.map((e) => e.videoId).toSet();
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
              : ZakoPageTopBar(
                  title: '历史记录',
                  actions: [
                    if (hasAnyHistory)
                      ZakoIconButton(
                        tooltip: '清空记录',
                        onPressed: () => _confirmClearAll(context, ref),
                        icon: icons.deleteFile,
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
                child: ZakoSearchBar(
                  value: viewState.searchQuery,
                  onChanged: viewNotifier.setSearchQuery,
                  placeholder: '搜索观看历史...',
                ),
              ),
              Expanded(
                child: filtered.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              icons.history,
                              size: tokens.iconEmptyState,
                              color: colorScheme.onSurfaceVariant.withValues(
                                alpha: 0.5,
                              ),
                            ),
                            SizedBox(height: tokens.md),
                            Text(
                              hasQuery ? '没有找到匹配的历史记录' : '暂无观看历史记录',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      )
                    : CustomScrollView(
                        scrollCacheExtent: ScrollCacheExtent.pixels(
                          tokens.scrollCacheExtent,
                        ),
                        slivers: [
                          SliverPadding(padding: EdgeInsets.only(top: tokens.xs)),
                          for (final group in grouped) ...[
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(
                                tokens.lg + tokens.xs,
                                tokens.sm,
                                tokens.lg,
                                tokens.sm,
                              ),
                              sliver: SliverToBoxAdapter(
                                child: Text(
                                  group.dayBucket,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.bold,
                                    color: colorScheme.primary,
                                  ),
                                ),
                              ),
                            ),
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(
                                tokens.lg,
                                0,
                                tokens.lg,
                                tokens.sm,
                              ),
                              sliver: SliverList.separated(
                                itemCount: group.entries.length,
                                separatorBuilder: (_, _) =>
                                    SizedBox(height: tokens.sm),
                                itemBuilder: (context, index) {
                                  final entry = group.entries[index];
                                  final completedTask =
                                      completedDownloads[entry.videoId];
                                  final video = videoMap[entry.videoId];
                                  final author = VideoMetadataResolver.firstValid(
                                    [
                                      video?.author,
                                      entry.author,
                                      completedTask?.author,
                                    ],
                                    sanitizer: VideoMetadataResolver.sanitizeAuthor,
                                  );
                                  final views = VideoMetadataResolver.firstValid(
                                    [
                                      video?.viewsLabel,
                                      entry.viewsLabel,
                                      completedTask?.viewsLabel,
                                    ],
                                    sanitizer: VideoMetadataResolver.sanitizeViews,
                                  );
                                  final sizeLabel =
                                      VideoMetadataResolver.resolveVideoSizeLabel(
                                    completedTask: completedTask,
                                    catalogSizeLabel: video?.sizeLabel,
                                  );
                                  final cover =
                                      VideoMetadataResolver.resolveCoverSource(
                                    videoId: entry.videoId,
                                    primaryCoverUrl: entry.coverUrl,
                                    catalogCoverUrl: video?.coverUrl,
                                    fallbackCovers: coverFallbacks,
                                  );
                                  void handleTap() => _onEntryTap(
                                    context,
                                    ref,
                                    entry,
                                    completedTask,
                                    isSelectionMode: viewState.isSelectionMode,
                                  );
                                  return ZakoSelectableListItem(
                                    isSelectionMode: viewState.isSelectionMode,
                                    isSelected: viewState.selectedIds.contains(
                                      entry.videoId,
                                    ),
                                    onToggleSelect: handleTap,
                                    child: ZakoVideoCard(
                                      data: ZakoVideoCardData(
                                        id: entry.videoId,
                                        title: entry.title,
                                        author: author,
                                        viewsLabel: views,
                                        dateLabel: entry.dayBucket,
                                        duration: entry.duration,
                                        sizeLabel: sizeLabel,
                                        category: video?.category ?? '历史',
                                        isLocalCached: completedTask != null,
                                        isVipEarlyAccess:
                                            video?.isVip ?? entry.isVip,
                                        posterSeed: entry.posterSeed,
                                        coverUrl: cover.coverUrl,
                                        localCoverPath: cover.localCoverPath,
                                        extraMetaSegments: [
                                          if (entry.progressLabel.trim().isNotEmpty)
                                            '已看至 ${entry.progressLabel.trim()}',
                                          if (entry.watchedAt.trim().isNotEmpty)
                                            entry.watchedAt.trim(),
                                        ],
                                      ),
                                      variant: ZakoVideoCardVariant.list,
                                      onTap: handleTap,
                                      onContextMenu: (pos) => _openEntryMenu(
                                        context,
                                        ref,
                                        entry,
                                        completedTask,
                                        isSelectionMode:
                                            viewState.isSelectionMode,
                                        globalPosition: pos,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                          SliverPadding(
                            padding: EdgeInsets.only(
                              bottom: bottomInset + tokens.xl,
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
