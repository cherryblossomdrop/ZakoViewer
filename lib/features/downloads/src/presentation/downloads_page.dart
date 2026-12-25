import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/batch_action_menu.dart';
import '../../../../shared/widgets/folder_tree_dialog.dart';
import '../../../../shared/widgets/local_file_info_dialog.dart';
import '../../../../shared/widgets/video_action_menu.dart';
import '../../../../shared/widgets/web_challenge_dialog.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_empty_state.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_selectable_page_scaffold.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../application/downloads_view_notifier.dart';
import 'download_dir_picker_helper.dart';
import 'download_legacy_rename_dialog.dart';
import 'download_task_items.dart';

/// Offline download manager screen with Completed and Active task tabs.
class DownloadsPage extends ConsumerStatefulWidget {
  const DownloadsPage({super.key});

  @override
  ConsumerState<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends ConsumerState<DownloadsPage> {
  bool _challengeDialogOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final pending = ref.read(downloadsStoreProvider).pendingChallenge;
      if (pending != null) {
        unawaited(_presentDownloadChallenge(pending));
      }
    });
  }

  Future<void> _presentDownloadChallenge(
    DownloadPendingChallenge challenge,
  ) async {
    if (_challengeDialogOpen || !mounted) return;
    _challengeDialogOpen = true;
    try {
      final result = await showWebChallengeDialog(
        context: context,
        ref: ref,
        sourceId: challenge.sourceId,
        initialUrl: challenge.targetUrl,
        allowedDomains: challenge.allowedDomains,
      );
      if (!mounted) return;
      final store = ref.read(downloadsStoreProvider.notifier);
      store.clearPendingChallenge(seq: challenge.seq);
      if (result != null && result.hasClearance) {
        await ref
            .read(jsPluginManagerProvider.notifier)
            .applyWebChallengeResult(
              challenge.sourceId,
              result,
              targetUrl: challenge.targetUrl,
            );
        if (!mounted) return;
        store.retryTaskAfterChallenge(challenge.videoId);
        ZakoToast.show(context, '验证通过，正在重试下载');
      }
    } finally {
      _challengeDialogOpen = false;
    }
  }

  String _resolveTaskSourceId(DownloadTask task) =>
      task.sourceId.trim().isNotEmpty
          ? task.sourceId.trim()
          : (ref
                    .read(dataSourceRegistryProvider)
                    .resolveSourceForVideoId(task.videoId)
                    ?.id ??
                '');

  String _resolveTaskSourceName(DownloadTask task) => ref
      .read(dataSourceRegistryProvider)
      .displayNameForVideo(
        sourceId: _resolveTaskSourceId(task),
        videoId: task.videoId,
      );

  /// Completed record whose physical file is gone: explain honestly and
  /// offer the detail page (online playback / re-download) instead of
  /// blindly pushing the player. Long-press still offers file info and
  /// deleting the stale record.
  Future<void> _showMissingLocalFileDialog(DownloadTask task) async {
    final goDetail = await showZakoConfirmDialog(
      context: context,
      title: '本地文件缺失',
      message:
          '本地离线文件不存在或已被移除，可进入详情页在线播放或重新下载；也可长按查看文件信息或删除失效记录。',
      cancelLabel: '取消操作',
      confirmLabel: '查看详情',
    );
    if (!goDetail || !mounted) return;
    _syncDownloadsQueue(ref);
    context.push('/video/${task.videoId}');
  }

  /// Scans completed downloads for lost physical files; when some are
  /// missing, asks before re-enqueueing them through the repair chain.
  /// Either way, legacy numeric-named downloads are then offered a
  /// confirmed batch rename to their title name.
  Future<void> _scanAndRepairMissing() async {
    final scanNotifier = ref.read(missingDownloadScanProvider.notifier);
    final scanState = ref.read(missingDownloadScanProvider);
    if (scanState.isScanning || scanState.isRenaming) return;
    final missing = await scanNotifier.scan();
    if (!mounted) return;
    final repairingCount =
        ref.read(missingDownloadScanProvider).repairingVideoIds.length;
    if (missing.isEmpty) {
      final offered = await offerLegacyDownloadRename(
        context,
        ref,
        repairingCount: repairingCount,
      );
      if (!mounted || offered) return;
      // Repairing outranks all-intact in the summary toast.
      ZakoToast.show(
        context,
        missingScanToastMessage(
          missingCount: 0,
          repairingCount: repairingCount,
        )!,
      );
      return;
    }
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: '发现丢失文件',
      message:
          '共 ${missing.length} 个已完成文件已丢失，是否重新下载修复？'
          '${repairingCount > 0 ? '另有 $repairingCount 个文件正在修复中。' : ''}'
          '修复期间将保留原有标题、封面与画质信息。',
      cancelLabel: '取消操作',
      confirmLabel: '立即修复',
      isDestructive: false,
    );
    if (confirmed && mounted) {
      final repaired = scanNotifier.repairMissingDownloads();
      if (!mounted) return;
      if (repaired > 0) {
        ref.read(downloadsViewProvider.notifier).selectTab(1);
        ZakoToast.show(context, '已开始修复 $repaired 个丢失文件');
      } else {
        ZakoToast.show(context, '暂无可修复的丢失文件');
      }
    }
    if (!mounted) return;
    await offerLegacyDownloadRename(
      context,
      ref,
      repairingCount: repairingCount,
    );
  }

  void _syncDownloadsQueue(WidgetRef ref) {
    final sfwOnly = ref.read(sfwOnlyEnabledProvider);
    final completedTasks = ref
        .read(downloadsStoreProvider)
        .tasks
        .where((t) => t.isCompleted && (!sfwOnly || !t.isNsfw));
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
  ) {
    final favState = ref.read(favoritesStoreProvider);
    final favNotifier = ref.read(favoritesStoreProvider.notifier);
    return pickFavoriteFolderId(
      context: context,
      folders: favState.folders,
      onCreateFolder: (name, parentId) =>
          favNotifier.createFolder(name, parentId: parentId),
      onSelected: (targetId) => ref
          .read(downloadsViewProvider.notifier)
          .addVideosToFolder(videoIds, targetId),
      successToast: '已加入收藏夹',
    );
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
            data: LocalFileInfoData.fromDownloadTask(
              task,
              sizeLabel: VideoMetadataResolver.resolveCompletedDownloadSize(
                task,
              ),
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
  Widget build(BuildContext context) {
    ref.listen<DownloadPendingChallenge?>(
      downloadsStoreProvider.select((s) => s.pendingChallenge),
      (_, next) {
        if (next != null) {
          unawaited(_presentDownloadChallenge(next));
        }
      },
    );
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final viewState = ref.watch(downloadsViewProvider);
    final viewNotifier = ref.read(downloadsViewProvider.notifier);
    final missingScan = ref.watch(missingDownloadScanProvider);
    final completed = ref.watch(completedDownloadTasksProvider);
    final active = ref.watch(activeDownloadTasksProvider);
    final displayPath = ref.watch(resolvedDownloadDirProvider);
    final videoMap = ref.watch(videosByIdProvider);
    final coverFallbacks = ref.watch(videoCoverFallbackMapProvider);

    final currentList = viewState.selectedTab == 0 ? completed : active;
    final allSelected = SingleIdSelectionHelper.isAllSelected(
      viewState.selectedIds,
      currentList.map((t) => t.videoId),
    );
    final bottomInset = ZakoShellInsets.bottomOf(context);

    return ZakoSelectablePageScaffold(
      title: '离线下载',
      topBarActions: [
        ZakoIconButton(
          tooltip: '目录设置',
          onPressed: () => context.push('/settings/download'),
          icon: icons.folder,
          iconSize: tokens.iconMd,
        ),
      ],
      isSelectionMode: viewState.isSelectionMode,
      selectedCount: viewState.selectedIds.length,
      allSelected: allSelected,
      onExitSelection: viewNotifier.exitSelection,
      onToggleSelectAll: () => viewNotifier.toggleSelectAll(currentList),
      onOpenBatchMenu: (anchor) => _openBatchMenu(
        context,
        ref,
        viewState,
        allSelected,
        () => viewNotifier.toggleSelectAll(currentList),
        anchor,
      ),
      header: Padding(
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
            Row(
              children: [
                Expanded(
                  child: DownloadTabSwitcher(
                    selectedIndex: viewState.selectedTab,
                    completedCount: completed.length,
                    activeCount: active.length,
                    onSelect: viewNotifier.selectTab,
                  ),
                ),
                SizedBox(width: tokens.sm),
                ZakoButton(
                  label: missingScan.isScanning
                      ? '正在扫描'
                      : missingScan.isRenaming
                      ? '正在改名'
                      : '扫描修复',
                  icon: icons.refresh,
                  variant: ZakoButtonVariant.tonal,
                  compact: true,
                  onPressed: missingScan.isScanning || missingScan.isRenaming
                      ? null
                      : () => unawaited(_scanAndRepairMissing()),
                ),
              ],
            ),
          ],
        ),
      ),
      isEmpty: currentList.isEmpty,
      emptyState: ZakoEmptyState(
        icon: icons.download,
        message: viewState.selectedTab == 0 ? '暂无已完成的离线视频' : '当前没有下载中的任务',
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
        itemCount: currentList.length,
        separatorBuilder: (_, _) => SizedBox(height: tokens.sm),
        itemBuilder: (context, index) {
          final task = currentList[index];
          final catalogVideo = videoMap[task.videoId];
          final meta = VideoMetadataResolver.resolveCardMetadata(
            videoId: task.videoId,
            primaryAuthor: task.author,
            primaryCoverUrl: task.coverUrl,
            catalogVideo: catalogVideo,
            completedTask: task.isCompleted ? task : null,
            fallbackCovers: coverFallbacks,
            fallbackToCatalogSize: false,
          );
          final isSelected = viewState.selectedIds.contains(task.videoId);
          if (task.isCompleted) {
            return CompletedDownloadItemCard(
              task: task,
              sourceId: _resolveTaskSourceId(task),
              sourceName: _resolveTaskSourceName(task),
              author: meta.author,
              sizeLabel: meta.sizeLabel,
              coverUrl: meta.coverUrl,
              localCoverPath: meta.localCoverPath,
              isMissingFile: missingScan.missingVideoIds.contains(
                task.videoId,
              ),
              isSelectionMode: viewState.isSelectionMode,
              isSelected: isSelected,
              onTap: () {
                if (viewState.isSelectionMode) {
                  viewNotifier.toggleSelect(task.videoId);
                } else if (task.savePath.trim().isEmpty ||
                    !localFileExistsSync(task.savePath)) {
                  unawaited(_showMissingLocalFileDialog(task));
                } else {
                  _syncDownloadsQueue(ref);
                  final targetVideo = catalogVideo ??
                      VideoItem(
                        id: task.videoId,
                        title: task.title.isNotEmpty ? task.title : task.videoId,
                        subtitle: task.author,
                        badges: task.viewsLabel.isNotEmpty
                            ? [task.viewsLabel]
                            : const [],
                        duration: task.duration,
                        posterSeed: task.posterSeed,
                        coverUrl: task.coverUrl,
                        sourceId: _resolveTaskSourceId(task),
                      );
                  ref
                      .read(watchHistoryStoreProvider.notifier)
                      .recordWatch(targetVideo);
                  final encoded = Uri.encodeComponent(task.savePath);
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
            sourceId: _resolveTaskSourceId(task),
            sourceName: _resolveTaskSourceName(task),
            coverUrl: meta.coverUrl,
            localCoverPath: meta.localCoverPath,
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
    );
  }
}
