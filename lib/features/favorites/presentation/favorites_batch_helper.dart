import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/player/playback_queue_provider.dart';
import '../../../core/theme/app_icons.dart';
import '../../../data/models/library_models.dart';
import '../../../data/models/video_models.dart';
import '../../../data/repositories/library_notifiers.dart';
import '../../../shared/widgets/folder_tree_dialog.dart';
import '../../../shared/widgets/local_file_info_dialog.dart';
import '../../../shared/widgets/video_action_menu.dart';
import '../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../shared/widgets/zako_toast.dart';
import '../application/favorites_view_notifier.dart';
import 'favorites_dialogs.dart';

/// Pure helpers for hierarchical tree traversal, move dialogs, and 3-state batch menus.
abstract final class FavoritesBatchHelper {
  static Future<void> handleVideoBaseAction({
    required BuildContext context,
    required WidgetRef ref,
    required BaseVideoMenuAction action,
    required FavoriteVideo favItem,
    required VideoItem? catalogVideo,
    required DownloadTask? completedTask,
    required VoidCallback onEnterSelection,
  }) async {
    switch (action) {
      case BaseVideoMenuAction.batchSelect:
        onEnterSelection();
      case BaseVideoMenuAction.addToFavorite:
        break;
      case BaseVideoMenuAction.watchLater:
        if (catalogVideo != null) {
          ref.read(watchLaterStoreProvider.notifier).add(catalogVideo);
          ZakoToast.show(context, '已加入稍后再看');
        }
      case BaseVideoMenuAction.videoDetail:
        final visibleItems = ref.read(favoritesVisibleSliceProvider).items;
        final completed = ref.read(completedDownloadsProvider);
        ref.read(playbackQueueProvider.notifier).setVideoIds(
          'favorites',
          visibleItems.map((e) => e.videoId),
          completedDownloads: completed,
        );
        context.push('/video/${favItem.videoId}');
      case BaseVideoMenuAction.fileInfo:
        if (completedTask != null) {
          await showLocalFileInfoDialog(
            context: context,
            data: LocalFileInfoData(
              title: favItem.customTitle,
              filePath: completedTask.savePath,
              sizeLabel: completedTask.sizeLabel,
              resolution: completedTask.resolution,
              duration: completedTask.duration,
              statusLabel: '本地已缓存',
            ),
          );
        }
    }
  }

  static void openFolderMenu({
    required BuildContext context,
    required WidgetRef ref,
    required FavoriteFolder folder,
    required VoidCallback onEnterSelection,
    required VoidCallback onRename,
    Offset? globalPosition,
  }) {
    showFavoriteFolderActionMenu(
      context: context,
      folder: folder,
      globalPosition: globalPosition,
      onBatchSelect: onEnterSelection,
      onRename: onRename,
      onMove: () => moveSelection(
        context: context,
        ref: ref,
        folderIds: {folder.id},
        title: '移动目录「${folder.name}」',
      ),
      onDeleteConfirmed: () {
        ref.read(favoritesStoreProvider.notifier).deleteFolders({folder.id});
        ZakoToast.show(context, '已删除目录「${folder.name}」');
      },
    );
  }

  static void openItemMenu({
    required BuildContext context,
    required WidgetRef ref,
    required FavoriteVideo favItem,
    required VideoItem? video,
    required DownloadTask? completedTask,
    required VoidCallback onEnterSelection,
    required VoidCallback onRename,
    Offset? globalPosition,
  }) {
    showFavoriteItemActionMenu(
      context: context,
      item: favItem,
      isLocalCached: completedTask != null,
      globalPosition: globalPosition,
      onBaseAction: (action) => handleVideoBaseAction(
        context: context,
        ref: ref,
        action: action,
        favItem: favItem,
        catalogVideo: video,
        completedTask: completedTask,
        onEnterSelection: onEnterSelection,
      ),
      onRename: onRename,
      onMove: () => moveSelection(
        context: context,
        ref: ref,
        itemIds: {favItem.id},
        title: '移动视频至目标目录',
      ),
      onRemoveConfirmed: () {
        ref.read(favoritesStoreProvider.notifier).removeItems({favItem.id});
        ZakoToast.show(context, '已移出收藏夹');
      },
    );
  }

  static Set<String> collectSubtreeFolderIds(
    String rootId,
    List<FavoriteFolder> folders,
  ) =>
      collectFavoriteSubtreeFolderIds(rootId, folders);

  /// Shows folder tree picker excluding subtrees of [excludedFolderIds].
  static Future<String?> pickMoveTargetFolder({
    required BuildContext context,
    required WidgetRef ref,
    Set<String> excludedFolderIds = const {},
    String title = '选择目标收藏夹',
  }) async {
    final storeState = ref.read(favoritesStoreProvider);
    final excludedTargets = <String>{
      for (final fId in excludedFolderIds)
        ...collectFavoriteSubtreeFolderIds(fId, storeState.folders),
    };
    final validFolders = storeState.folders
        .where((f) => !excludedTargets.contains(f.id))
        .toList();

    return showFolderTreeDialog(
      context: context,
      folders: validFolders,
      initialSelectedFolderId: storeState.currentFolderId,
      title: title,
      onCreateFolder: (name, parentId) async {
        return ref
            .read(favoritesStoreProvider.notifier)
            .createFolder(name, parentId: parentId);
      },
    );
  }

  static Future<bool> moveSelection({
    required BuildContext context,
    required WidgetRef ref,
    Set<String> folderIds = const {},
    Set<String> itemIds = const {},
    String title = '选择目标收藏夹',
  }) async {
    final targetId = await pickMoveTargetFolder(
      context: context,
      ref: ref,
      excludedFolderIds: folderIds,
      title: title,
    );
    if (targetId == null || !context.mounted) return false;

    ref.read(favoritesStoreProvider.notifier).moveItemsAndFolders(
          folderIds: folderIds,
          itemIds: itemIds,
          targetFolderId: targetId,
        );
    ZakoToast.show(context, '已移动至目标收藏夹');
    return true;
  }

  /// Opens the strict 3-state multi-select batch menu (`videosOnly` / `foldersOnly` / `mixed`).
  static Future<void> openBatchMenu({
    required BuildContext context,
    required WidgetRef ref,
    required Offset anchor,
  }) async {
    final icons = AppIcons.of(context);
    final viewState = ref.read(favoritesViewProvider);
    final viewNotifier = ref.read(favoritesViewProvider.notifier);

    switch (viewState.selectionKind) {
      case FavoriteSelectionKind.none:
        return;
      case FavoriteSelectionKind.videosOnly:
        await _openVideosOnlyBatchMenu(
          context: context,
          ref: ref,
          icons: icons,
          anchor: anchor,
          itemCount: viewState.selectedItemIds.length,
          viewNotifier: viewNotifier,
        );
      case FavoriteSelectionKind.foldersOnly:
        await _openFoldersOnlyBatchMenu(
          context: context,
          ref: ref,
          icons: icons,
          anchor: anchor,
          selectedFolderIds: viewState.selectedFolderIds,
          viewNotifier: viewNotifier,
        );
      case FavoriteSelectionKind.mixed:
        await _openMixedBatchMenu(
          context: context,
          ref: ref,
          icons: icons,
          anchor: anchor,
          selectedFolderIds: viewState.selectedFolderIds,
          totalCount: viewState.selectedCount,
          viewNotifier: viewNotifier,
        );
    }
  }

  static Future<void> _openVideosOnlyBatchMenu({
    required BuildContext context,
    required WidgetRef ref,
    required AppIconSet icons,
    required Offset anchor,
    required int itemCount,
    required FavoritesViewNotifier viewNotifier,
  }) {
    return showStandardVideoBatchMenu(
      context: context,
      globalPosition: anchor,
      excluded: const {BaseVideoMenuAction.addToFavorite},
      onAddToWatchLater: () {
        final count = viewNotifier.addSelectedItemsToWatchLater();
        ZakoToast.show(context, '已将 $count 个视频加入稍后再看');
      },
      extraActions: [
        VideoMenuAction(
          id: 'batch_move_videos',
          label: '移动视频',
          icon: icons.driveFileMove,
          onSelected: () async {
            final targetId = await pickMoveTargetFolder(
              context: context,
              ref: ref,
              title: '移动所选视频',
            );
            if (targetId != null && context.mounted) {
              viewNotifier.moveSelected(targetId);
              ZakoToast.show(context, '已移动至目标收藏夹');
            }
          },
        ),
      ],
      destructiveAction: VideoMenuAction(
        id: 'batch_remove_videos',
        label: '移出收藏',
        icon: icons.deleteFile,
        isDestructive: true,
        onSelected: () async {
          final confirmed = await showZakoConfirmDialog(
            context: context,
            title: '移出收藏',
            message: '确定要将所选的 $itemCount 个视频移出收藏夹吗？',
            cancelLabel: '取消操作',
            confirmLabel: '确认移除',
          );
          if (confirmed && context.mounted) {
            viewNotifier.deleteSelected();
            ZakoToast.show(context, '已移出 $itemCount 个收藏视频');
          }
        },
      ),
    );
  }

  static Future<void> _openFoldersOnlyBatchMenu({
    required BuildContext context,
    required WidgetRef ref,
    required AppIconSet icons,
    required Offset anchor,
    required Set<String> selectedFolderIds,
    required FavoritesViewNotifier viewNotifier,
  }) {
    final folderCount = selectedFolderIds.length;
    return showStandardVideoBatchMenu(
      context: context,
      globalPosition: anchor,
      excluded: BaseVideoMenuAction.values.toSet(),
      extraActions: [
        VideoMenuAction(
          id: 'batch_move_folders',
          label: '移动目录',
          icon: icons.driveFileMove,
          onSelected: () async {
            final targetId = await pickMoveTargetFolder(
              context: context,
              ref: ref,
              excludedFolderIds: selectedFolderIds,
              title: '移动所选目录',
            );
            if (targetId != null && context.mounted) {
              viewNotifier.moveSelected(targetId);
              ZakoToast.show(context, '已移动至目标收藏夹');
            }
          },
        ),
      ],
      destructiveAction: VideoMenuAction(
        id: 'batch_delete_folders',
        label: '删除目录',
        icon: icons.deleteFile,
        isDestructive: true,
        onSelected: () async {
          final confirmed = await showZakoConfirmDialog(
            context: context,
            title: '删除目录',
            message: '确定要删除所选的 $folderCount 个目录及其所有子内容吗？此操作不可恢复。',
            cancelLabel: '取消操作',
            confirmLabel: '确认删除',
          );
          if (confirmed && context.mounted) {
            viewNotifier.deleteSelected();
            ZakoToast.show(context, '已删除 $folderCount 个目录');
          }
        },
      ),
    );
  }

  static Future<void> _openMixedBatchMenu({
    required BuildContext context,
    required WidgetRef ref,
    required AppIconSet icons,
    required Offset anchor,
    required Set<String> selectedFolderIds,
    required int totalCount,
    required FavoritesViewNotifier viewNotifier,
  }) {
    return showStandardVideoBatchMenu(
      context: context,
      globalPosition: anchor,
      excluded: BaseVideoMenuAction.values.toSet(),
      extraActions: [
        VideoMenuAction(
          id: 'batch_move_mixed',
          label: '批量移动',
          icon: icons.driveFileMove,
          onSelected: () async {
            final targetId = await pickMoveTargetFolder(
              context: context,
              ref: ref,
              excludedFolderIds: selectedFolderIds,
              title: '批量移动至目标目录',
            );
            if (targetId != null && context.mounted) {
              viewNotifier.moveSelected(targetId);
              ZakoToast.show(context, '已移动至目标收藏夹');
            }
          },
        ),
      ],
      destructiveAction: VideoMenuAction(
        id: 'batch_delete_mixed',
        label: '批量删除',
        icon: icons.deleteFile,
        isDestructive: true,
        onSelected: () async {
          final confirmed = await showZakoConfirmDialog(
            context: context,
            title: '批量删除',
            message: '确定要删除或移出所选的 $totalCount 个项目吗？目录内子内容也将一并删除。',
            cancelLabel: '取消操作',
            confirmLabel: '确认删除',
          );
          if (confirmed && context.mounted) {
            viewNotifier.deleteSelected();
            ZakoToast.show(context, '已清理所选项目');
          }
        },
      ),
    );
  }
}
