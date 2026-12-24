import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../../shared/widgets/batch_action_menu.dart';
import '../../../../shared/widgets/folder_tree_dialog.dart';
import '../../../../shared/widgets/local_file_info_dialog.dart';
import '../../../../shared/widgets/video_action_menu.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_text_field.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../application/favorites_view_notifier.dart';

/// Prompts for creating or renaming a folder or favorite video item.
Future<String?> showFavoriteTextInputDialog({
  required BuildContext context,
  required String title,
  required String labelText,
  String initialValue = '',
  String hintText = '',
  String confirmLabel = '确认保存',
}) {
  final tokens = AppTokens.of(context);
  return showDialog<String>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => _FavoriteTextInputDialog(
      title: title,
      labelText: labelText,
      initialValue: initialValue,
      hintText: hintText,
      confirmLabel: confirmLabel,
    ),
  );
}

class _FavoriteTextInputDialog extends StatefulWidget {
  const _FavoriteTextInputDialog({
    required this.title,
    required this.labelText,
    required this.initialValue,
    required this.hintText,
    required this.confirmLabel,
  });

  final String title;
  final String labelText;
  final String initialValue;
  final String hintText;
  final String confirmLabel;

  @override
  State<_FavoriteTextInputDialog> createState() =>
      _FavoriteTextInputDialogState();
}

class _FavoriteTextInputDialogState extends State<_FavoriteTextInputDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) return;
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    return ZakoDialogShell(
      title: widget.title,
      content: ZakoTextField(
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        labelText: widget.labelText,
        hintText: widget.hintText.isEmpty ? null : widget.hintText,
      ),
      actions: [
        ZakoButton(
          label: '取消操作',
          variant: ZakoButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        ZakoButton(
          label: widget.confirmLabel,
          variant: ZakoButtonVariant.filled,
          onPressed: _submit,
        ),
      ],
    );
  }
}

/// Cohesive coordinator for Favorites context menus, move dialogs, and 3-state batch menu.
abstract final class FavoritesActions {
  static Future<void> openFolderMenu({
    required BuildContext context,
    required WidgetRef ref,
    required FavoriteFolder folder,
    required VoidCallback onEnterSelection,
    required VoidCallback onRename,
    Offset? globalPosition,
  }) {
    final icons = AppIcons.of(context);
    return showAdaptiveFolderActionMenu(
      context: context,
      globalPosition: globalPosition,
      title: folder.name,
      isNsfw: folder.isNsfw,
      excluded: folder.parentId == null
          ? const {BaseFolderMenuAction.toggleNsfw}
          : const <BaseFolderMenuAction>{},
      onBaseAction: (action) {
        switch (action) {
          case BaseFolderMenuAction.batchSelect:
            onEnterSelection();
          case BaseFolderMenuAction.rename:
            onRename();
          case BaseFolderMenuAction.move:
            _moveSelection(
              context: context,
              ref: ref,
              folderIds: {folder.id},
              title: '移动目录「${folder.name}」',
            );
          case BaseFolderMenuAction.toggleNsfw:
            final markedNsfw = ref
                .read(favoritesStoreProvider.notifier)
                .toggleFolderNsfw(folder.id);
            if (context.mounted) {
              ZakoToast.show(
                context,
                markedNsfw
                    ? '已将「${folder.name}」标记为 NSFW'
                    : '已取消「${folder.name}」的 NSFW 标记',
              );
            }
        }
      },
      destructiveAction: VideoMenuAction(
        id: 'delete_folder',
        label: '删除目录',
        icon: icons.deleteFile,
        isDestructive: true,
        onSelected: () async {
          final confirmed = await showZakoConfirmDialog(
            context: context,
            title: '删除目录',
            message: '确定要删除收藏夹「${folder.name}」及其全部子内容吗？此操作不可恢复。',
            cancelLabel: '取消操作',
            confirmLabel: '确认删除',
          );
          if (confirmed && context.mounted) {
            ref.read(favoritesStoreProvider.notifier).deleteFolders({folder.id});
            ZakoToast.show(context, '已删除目录「${folder.name}」');
          }
        },
      ),
    );
  }

  static Future<void> openItemMenu({
    required BuildContext context,
    required WidgetRef ref,
    required FavoriteVideo favItem,
    required VideoItem? video,
    required DownloadTask? completedTask,
    required VoidCallback onEnterSelection,
    required VoidCallback onRename,
    Offset? globalPosition,
  }) {
    final icons = AppIcons.of(context);
    return showAdaptiveVideoActionMenu(
      context: context,
      globalPosition: globalPosition,
      title: favItem.customTitle,
      excluded: {
        BaseVideoMenuAction.addToFavorite,
        if (completedTask == null) BaseVideoMenuAction.fileInfo,
      },
      onBaseAction: (action) => _handleVideoBaseAction(
        context: context,
        ref: ref,
        action: action,
        favItem: favItem,
        catalogVideo: video,
        completedTask: completedTask,
        onEnterSelection: onEnterSelection,
      ),
      extraActions: [
        VideoMenuAction(
          id: 'rename_item',
          label: '重命名项',
          icon: icons.edit,
          onSelected: onRename,
        ),
        VideoMenuAction(
          id: 'move_item',
          label: '移动视频',
          icon: icons.driveFileMove,
          onSelected: () => _moveSelection(
            context: context,
            ref: ref,
            itemIds: {favItem.id},
            title: '移动视频至目标目录',
          ),
        ),
      ],
      destructiveAction: VideoMenuAction(
        id: 'remove_favorite',
        label: '移出收藏',
        icon: icons.deleteFile,
        isDestructive: true,
        onSelected: () async {
          final confirmed = await showZakoConfirmDialog(
            context: context,
            title: '移出收藏',
            message: '确定要将「${favItem.customTitle}」移出当前收藏夹吗？',
            cancelLabel: '取消操作',
            confirmLabel: '确认移除',
          );
          if (confirmed && context.mounted) {
            ref.read(favoritesStoreProvider.notifier).removeItems({favItem.id});
            ZakoToast.show(context, '已移出收藏夹');
          }
        },
      ),
    );
  }

  static void _handleVideoBaseAction({
    required BuildContext context,
    required WidgetRef ref,
    required BaseVideoMenuAction action,
    required FavoriteVideo favItem,
    required VideoItem? catalogVideo,
    required DownloadTask? completedTask,
    required VoidCallback onEnterSelection,
  }) {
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
          showLocalFileInfoDialog(
            context: context,
            data: LocalFileInfoData.fromDownloadTask(
              completedTask,
              title: favItem.customTitle,
            ),
          );
        }
    }
  }

  /// Shows folder tree picker excluding subtrees of [excludedFolderIds].
  static Future<String?> pickMoveTargetFolder({
    required BuildContext context,
    required WidgetRef ref,
    Set<String> excludedFolderIds = const {},
    String title = '选择目标收藏夹',
  }) {
    final storeState = ref.read(favoritesStoreProvider);
    final sfwOnly = ref.read(sfwOnlyEnabledProvider);
    final hiddenNsfwIds = sfwOnly
        ? collectEffectiveNsfwFolderIds(storeState.folders)
        : const <String>{};
    final excludedTargets = <String>{
      for (final fId in excludedFolderIds)
        ...collectFavoriteSubtreeFolderIds(fId, storeState.folders),
      ...hiddenNsfwIds,
    };
    final validFolders = storeState.folders
        .where((f) => !excludedTargets.contains(f.id))
        .toList();
    final initialSelected = resolveVisibleFavoriteFolderId(
      currentFolderId: storeState.currentFolderId,
      folders: storeState.folders,
      sfwOnly: sfwOnly,
    );

    return pickFavoriteFolderId(
      context: context,
      folders: validFolders,
      initialSelectedFolderId: initialSelected,
      title: title,
      onCreateFolder: (name, parentId) => ref
          .read(favoritesStoreProvider.notifier)
          .createFolder(name, parentId: parentId),
    );
  }

  static Future<void> _moveSelection({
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
    if (targetId == null || !context.mounted) return;
    ref.read(favoritesStoreProvider.notifier).moveItemsAndFolders(
          folderIds: folderIds,
          itemIds: itemIds,
          targetFolderId: targetId,
        );
    ZakoToast.show(context, '已移动至目标收藏夹');
  }

  /// Opens the strict 3-state batch menu via the unified [showZakoBatchActionMenu] Zygote.
  static Future<void> openBatchMenu({
    required BuildContext context,
    required WidgetRef ref,
    required Offset anchor,
    required bool allSelected,
    required VoidCallback onToggleSelectAll,
  }) {
    final icons = AppIcons.of(context);
    final viewState = ref.read(favoritesViewProvider);
    final viewNotifier = ref.read(favoritesViewProvider.notifier);
    if (viewState.selectionKind == FavoriteSelectionKind.none) {
      return Future<void>.value();
    }

    final itemCount = viewState.selectedItemIds.length;
    final folderCount = viewState.selectedFolderIds.length;
    final totalCount = viewState.selectedCount;

    final spec = switch (viewState.selectionKind) {
      FavoriteSelectionKind.videosOnly => (
        excluded: const {
          BatchMenuAction.addToFavorite,
          BatchMenuAction.offlineDownload,
        },
        moveId: 'batch_move_videos',
        moveLabel: '移动视频',
        moveTitle: '移动所选视频',
        excludedFolderIds: const <String>{},
        deleteId: 'batch_remove_videos',
        deleteLabel: '移出收藏',
        confirmTitle: '移出收藏',
        confirmMessage: '确定要将所选的 $itemCount 个视频移出收藏夹吗？',
        confirmButton: '确认移除',
        doneToast: '已移出 $itemCount 个收藏视频',
      ),
      FavoriteSelectionKind.foldersOnly => (
        excluded: const {
          BatchMenuAction.addToFavorite,
          BatchMenuAction.watchLater,
          BatchMenuAction.offlineDownload,
        },
        moveId: 'batch_move_folders',
        moveLabel: '移动目录',
        moveTitle: '移动所选目录',
        excludedFolderIds: viewState.selectedFolderIds,
        deleteId: 'batch_delete_folders',
        deleteLabel: '删除目录',
        confirmTitle: '删除目录',
        confirmMessage: '确定要删除所选的 $folderCount 个目录及其所有子内容吗？此操作不可恢复。',
        confirmButton: '确认删除',
        doneToast: '已删除 $folderCount 个目录',
      ),
      FavoriteSelectionKind.mixed => (
        excluded: const {
          BatchMenuAction.addToFavorite,
          BatchMenuAction.watchLater,
          BatchMenuAction.offlineDownload,
        },
        moveId: 'batch_move_mixed',
        moveLabel: '批量移动',
        moveTitle: '批量移动至目标目录',
        excludedFolderIds: viewState.selectedFolderIds,
        deleteId: 'batch_delete_mixed',
        deleteLabel: '批量删除',
        confirmTitle: '批量删除',
        confirmMessage: '确定要删除或移出所选的 $totalCount 个项目吗？目录内子内容也将一并删除。',
        confirmButton: '确认删除',
        doneToast: '已清理所选项目',
      ),
      FavoriteSelectionKind.none => throw StateError('Unreachable'),
    };

    return showZakoBatchActionMenu(
      context: context,
      globalPosition: anchor,
      selectedCount: totalCount,
      allSelected: allSelected,
      excluded: spec.excluded,
      onToggleSelectAll: onToggleSelectAll,
      onAddToWatchLater: () {
        final count = viewNotifier.addSelectedItemsToWatchLater();
        ZakoToast.show(context, '已将 $count 个视频加入稍后再看');
      },
      extraActions: [
        BatchExtraAction(
          id: spec.moveId,
          label: spec.moveLabel,
          icon: icons.driveFileMove,
          onSelected: () async {
            final targetId = await pickMoveTargetFolder(
              context: context,
              ref: ref,
              excludedFolderIds: spec.excludedFolderIds,
              title: spec.moveTitle,
            );
            if (targetId != null && context.mounted) {
              viewNotifier.moveSelected(targetId);
              ZakoToast.show(context, '已移动至目标收藏夹');
            }
          },
        ),
      ],
      destructiveConfig: BatchDestructiveConfig(
        id: spec.deleteId,
        label: spec.deleteLabel,
        confirmTitle: spec.confirmTitle,
        confirmMessage: spec.confirmMessage,
        confirmLabel: spec.confirmButton,
        onConfirmed: () {
          viewNotifier.deleteSelected();
          ZakoToast.show(context, spec.doneToast);
        },
      ),
    );
  }
}
