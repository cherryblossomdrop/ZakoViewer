import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/batch_action_menu.dart';
import '../../../../shared/widgets/folder_tree_dialog.dart';
import '../../../../shared/widgets/local_file_info_dialog.dart';
import '../../../../shared/widgets/video_action_menu.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_empty_state.dart';
import '../../../../shared/widgets/zako_search_bar.dart';
import '../../../../shared/widgets/zako_selectable_page_scaffold.dart';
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
  ) {
    final favState = ref.read(favoritesStoreProvider);
    final favNotifier = ref.read(favoritesStoreProvider.notifier);
    return pickFavoriteFolderId(
      context: context,
      folders: favState.folders,
      onCreateFolder: (name, parentId) =>
          favNotifier.createFolder(name, parentId: parentId),
      onSelected: (targetId) => ref
          .read(watchLaterViewProvider.notifier)
          .addVideosToFolder(videoIds, targetId),
      successToast: '已加入收藏夹',
    );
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
              data: LocalFileInfoData.fromDownloadTask(cachedTask),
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
    final viewState = ref.watch(watchLaterViewProvider);
    final viewNotifier = ref.read(watchLaterViewProvider.notifier);
    final filtered = ref.watch(filteredWatchLaterVideosProvider);
    final completedDownloads = ref.watch(completedDownloadsProvider);
    final videoMap = ref.watch(videosByIdProvider);
    final coverFallbacks = ref.watch(videoCoverFallbackMapProvider);
    final dataSourceRegistry = ref.watch(dataSourceRegistryProvider);

    final allSelected = SingleIdSelectionHelper.isAllSelected(
      viewState.selectedIds,
      filtered.map((v) => v.id),
    );
    final bottomInset = ZakoShellInsets.bottomOf(context);
    final hasQuery = viewState.searchQuery.trim().isNotEmpty;

    return ZakoSelectablePageScaffold(
      title: '稍后再看',
      unfocusOnScroll: true,
      isSelectionMode: viewState.isSelectionMode,
      selectedCount: viewState.selectedIds.length,
      allSelected: allSelected,
      onExitSelection: viewNotifier.exitSelection,
      onToggleSelectAll: () => viewNotifier.toggleSelectAll(filtered),
      onOpenBatchMenu: (anchor) => _openBatchMenu(
        context,
        ref,
        viewState.selectedIds,
        allSelected,
        () => viewNotifier.toggleSelectAll(filtered),
        anchor,
      ),
      header: Padding(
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
      isEmpty: filtered.isEmpty,
      emptyState: ZakoEmptyState(
        icon: icons.watchLater,
        message: hasQuery ? '没有找到匹配的待看视频' : '稍后再看列表为空',
      ),
      body: ListView.separated(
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
          final meta = VideoMetadataResolver.resolveCardMetadata(
            videoId: video.id,
            primaryAuthor: video.subtitle,
            primaryViewsLabel: video.badges.isNotEmpty ? video.badges.first : '',
            primarySizeLabel: '',
            primaryCoverUrl: video.coverUrl,
            catalogVideo: catalogVideo,
            completedTask: cached,
            fallbackCovers: coverFallbacks,
          );
          // Cross-source list: prefer a non-empty catalog/item sourceId
          // (an empty catalog value must not shadow the item's), then
          // infer ownership from the registry.
          final catalogSourceId = catalogVideo?.sourceId.trim() ?? '';
          final itemSourceId = video.sourceId.trim();
          final resolvedSourceId = catalogSourceId.isNotEmpty
              ? catalogSourceId
              : itemSourceId.isNotEmpty
              ? itemSourceId
              : dataSourceRegistry.resolveSourceForVideoId(video.id)?.id ?? '';
          final resolvedCoverHeaders =
              (catalogVideo?.coverHeaders.isNotEmpty ?? false)
              ? catalogVideo!.coverHeaders
              : video.coverHeaders;
          void handleTap() {
            if (viewState.isSelectionMode) {
              viewNotifier.toggleSelect(video.id);
            } else {
              _syncWatchLaterQueue(ref);
              ref
                  .read(watchHistoryStoreProvider.notifier)
                  .recordWatch(catalogVideo ?? video);
              context.push('/video/${video.id}');
            }
          }
          return ZakoSelectableListItem(
            isSelectionMode: viewState.isSelectionMode,
            isSelected: viewState.selectedIds.contains(video.id),
            onToggleSelect: handleTap,
            child: ZakoVideoCard(
              data: ZakoVideoCardData(
                id: video.id,
                title: video.title,
                author: meta.author,
                viewsLabel: meta.viewsLabel,
                dateLabel: video.publishDate,
                duration: video.duration.isNotEmpty
                    ? video.duration
                    : (catalogVideo?.duration ?? ''),
                sizeLabel: meta.sizeLabel,
                subtitle: video.subtitle,
                badges: video.badges,
                isLocalCached: cached != null,
                accessLockBadge:
                    video.accessLock?.effectiveBadge ??
                    catalogVideo?.accessLock?.effectiveBadge,
                posterSeed: video.posterSeed,
                coverUrl: meta.coverUrl,
                sourceId: resolvedSourceId,
                sourceName: dataSourceRegistry.displayNameForVideo(
                  sourceId: resolvedSourceId,
                  videoId: video.id,
                ),
                coverHeaders: resolvedCoverHeaders,
                localCoverPath: meta.localCoverPath,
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
    );
  }
}
