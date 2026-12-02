import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_icons.dart';
import '../../../data/models/library_models.dart';
import '../../../data/models/video_models.dart';
import '../../../data/repositories/library_notifiers.dart';
import '../../../shared/widgets/folder_tree_dialog.dart';
import '../../../shared/widgets/local_file_info_dialog.dart';
import '../../../shared/widgets/video_action_menu.dart';
import '../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../shared/widgets/zako_toast.dart';
import '../application/home_feed_notifier.dart';

export '../application/home_feed_notifier.dart'
    show HomeFeedQuery, homeFilteredVideosProvider;

/// Pure filtering, sorting, and Zygote menu helpers for [HomePage].
abstract final class HomeFeedHelpers {
  static int durationToSeconds(String duration) =>
      parseHomeDurationSeconds(duration);

  static List<VideoItem> filterAndSort({
    required List<VideoItem> catalog,
    required String searchQuery,
    required String selectedCategory,
    required bool includeVip,
    required HomeTimeRange timeRange,
    required HomeSortDimension sortDimension,
    required HomeSortDirection sortDirection,
  }) {
    return filterAndSortHomeVideos(
      catalog: catalog,
      searchQuery: searchQuery,
      selectedCategory: selectedCategory,
      includeVip: includeVip,
      timeRange: timeRange,
      sortDimension: sortDimension,
      sortDirection: sortDirection,
    );
  }

  static Future<void> openVideoMenu({
    required BuildContext context,
    required WidgetRef ref,
    required VideoItem item,
    required DownloadTask? completedTask,
    required VoidCallback onOpenDetail,
    Offset? globalPosition,
  }) {
    final isCached = completedTask != null;
    final excluded = {
      BaseVideoMenuAction.batchSelect,
      if (!isCached) BaseVideoMenuAction.fileInfo,
    };

    final deleteAction = isCached
        ? VideoMenuAction(
            id: 'delete_file',
            label: '删除文件',
            icon: AppIcons.of(context).deleteFile,
            isDestructive: true,
            onSelected: () async {
              final confirmed = await showZakoConfirmDialog(
                context: context,
                title: '删除文件',
                message: '确认删除「${item.title}」的本地缓存文件？',
                cancelLabel: '取消操作',
                confirmLabel: '确认删除',
              );
              if (confirmed && context.mounted) {
                ref.read(downloadsStoreProvider.notifier).deleteTasks({item.id});
                ZakoToast.show(context, '已删除本地缓存');
              }
            },
          )
        : null;

    Future<void> onBaseAction(BaseVideoMenuAction action) async {
      switch (action) {
        case BaseVideoMenuAction.batchSelect:
          break;
        case BaseVideoMenuAction.addToFavorite:
          final folders = ref.read(favoritesStoreProvider).folders;
          final folderId = await showFolderTreeDialog(
            context: context,
            folders: folders,
            onCreateFolder: (name, parentId) async {
              return ref
                  .read(favoritesStoreProvider.notifier)
                  .createFolder(name, parentId: parentId);
            },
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
          onOpenDetail();
        case BaseVideoMenuAction.fileInfo:
          await showLocalFileInfoDialog(
            context: context,
            data: LocalFileInfoData(
              title: item.title,
              filePath: completedTask!.savePath,
              sizeLabel: completedTask.sizeLabel,
              resolution: completedTask.resolution,
              duration: completedTask.duration,
              statusLabel: '本地已缓存',
            ),
          );
      }
    }

    return showAdaptiveVideoActionMenu(
      context: context,
      globalPosition: globalPosition,
      title: item.title,
      subtitle: '${item.author} · ${item.sizeLabel}',
      excluded: excluded,
      onBaseAction: onBaseAction,
      destructiveAction: deleteAction,
    );
  }
}
