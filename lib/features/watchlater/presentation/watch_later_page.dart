import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/player/playback_queue_provider.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../data/models/library_models.dart';
import '../../../data/models/video_models.dart';
import '../../../data/repositories/library_notifiers.dart';
import '../../../shared/widgets/folder_tree_dialog.dart';
import '../../../shared/widgets/local_file_info_dialog.dart';
import '../../../shared/widgets/multi_select_top_bar.dart';
import '../../../shared/widgets/video_action_menu.dart';
import '../../../shared/widgets/zako_card.dart';
import '../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../shared/widgets/zako_page_topbar.dart';
import '../../../shared/widgets/zako_search_bar.dart';
import '../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../shared/widgets/zako_toast.dart';
import '../../../shared/widgets/zako_video_card.dart';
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

  Future<void> _confirmRemoveSelected(
    BuildContext context,
    WidgetRef ref,
    int selectedCount,
  ) async {
    if (selectedCount == 0) return;
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: '确认批量移出',
      message: '确定要将选中的 $selectedCount 个视频从稍后再看列表中移除吗？',
      cancelLabel: '取消操作',
      confirmLabel: '确认移出',
    );
    if (!confirmed || !context.mounted) return;
    ref.read(watchLaterViewProvider.notifier).removeSelected();
    ZakoToast.show(context, '已移出所选视频');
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
                statusLabel: '本地已缓存',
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
    Offset anchor,
  ) async {
    final icons = AppIcons.of(context);
    final ids = selectedIds.toList();
    await showStandardVideoBatchMenu(
      context: context,
      globalPosition: anchor,
      excluded: const {BaseVideoMenuAction.watchLater},
      onAddToFavorite: () => _addVideosToFavorites(context, ref, ids),
      destructiveAction: VideoMenuAction(
        id: 'remove_watch_later_batch',
        label: '移出待看',
        icon: icons.deleteFile,
        isDestructive: true,
        onSelected: () => _confirmRemoveSelected(context, ref, ids.length),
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
                          final cached = completedDownloads[video.id];
                          return _SelectableWatchLaterRow(
                            video: video,
                            isLocalCached: cached != null,
                            isSelectionMode: viewState.isSelectionMode,
                            isSelected:
                                viewState.selectedIds.contains(video.id),
                            onTap: () {
                              if (viewState.isSelectionMode) {
                                viewNotifier.toggleSelect(video.id);
                              } else {
                                _syncWatchLaterQueue(ref);
                                context.push('/video/${video.id}');
                              }
                            },
                            onContextMenu: (globalPosition) => _openVideoMenu(
                              context,
                              ref,
                              video,
                              cached,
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
      ),
    );
  }
}

class _SelectableWatchLaterRow extends StatelessWidget {
  const _SelectableWatchLaterRow({
    required this.video,
    required this.isLocalCached,
    required this.isSelectionMode,
    required this.isSelected,
    required this.onTap,
    this.onContextMenu,
  });

  final VideoItem video;
  final bool isLocalCached;
  final bool isSelectionMode;
  final bool isSelected;
  final VoidCallback onTap;
  final ZakoContextMenuCallback? onContextMenu;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    final card = ZakoVideoCard(
      data: ZakoVideoCardData(
        id: video.id,
        title: video.title,
        author: video.author,
        viewsLabel: video.viewsLabel,
        dateLabel: video.publishDate,
        duration: video.duration,
        sizeLabel: video.sizeLabel,
        category: video.category,
        isLocalCached: isLocalCached,
        isVipEarlyAccess: video.isVip,
        posterSeed: video.posterSeed,
        coverUrl: video.coverUrl,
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
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: AppMotion.fast,
            curve: AppMotion.standard,
            width: tokens.iconLg,
            height: tokens.iconLg,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isSelected ? colorScheme.primary : tokens.controlFillColor,
              border: Border.all(
                color: isSelected ? colorScheme.primary : colorScheme.outline,
                width: tokens.borderWidth,
              ),
            ),
            alignment: Alignment.center,
            child: isSelected
                ? Icon(
                    icons.check,
                    size: tokens.iconSm,
                    color: colorScheme.onPrimary,
                  )
                : null,
          ),
        ),
        SizedBox(width: tokens.sm),
        Expanded(child: card),
      ],
    );
  }
}
