import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_icons.dart';
import '../../../core/webview/web_challenge_dialog.dart';
import '../../../data/models/library_models.dart';
import '../../../data/models/video_models.dart';
import '../../../data/repositories/library_notifiers.dart';
import '../../../data/repositories/video_metadata_resolver.dart';
import '../../../data/source/source_filter_catalog.dart';
import '../../../shared/widgets/folder_tree_dialog.dart';
import '../../../shared/widgets/local_file_info_dialog.dart';
import '../../../shared/widgets/video_action_menu.dart';
import '../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../shared/widgets/zako_toast.dart';
import '../../../shared/widgets/zako_video_card.dart';
import '../../news/application/msn_news_notifier.dart';
import '../../news/presentation/msn_news_home_body.dart';
import '../application/home_feed_notifier.dart';
import 'home_dialogs_and_sheets.dart';

export '../application/home_feed_notifier.dart'
    show HomeFeedQuery, homeFilteredVideosProvider;

/// Pure filtering, sorting, and Zygote menu helpers for [HomePage].
abstract final class HomeFeedHelpers {
  static int durationToSeconds(String duration) =>
      parseHomeDurationSeconds(duration);

  static String shortPublishDate(String publishDate) {
    final parts = publishDate.split('-');
    return parts.length == 3 ? '${parts[1]}-${parts[2]}' : publishDate;
  }

  static ZakoVideoCardData toVideoCardData(
    VideoItem item,
    bool isLocalCached, {
    DownloadTask? completedTask,
  }) {
    return ZakoVideoCardData(
      id: item.id,
      title: item.title,
      author: VideoMetadataResolver.sanitizeAuthor(item.author),
      viewsLabel: VideoMetadataResolver.sanitizeViews(item.viewsLabel),
      dateLabel: shortPublishDate(item.publishDate),
      duration: item.duration,
      sizeLabel: VideoMetadataResolver.resolveVideoSizeLabel(
        completedTask: completedTask,
        catalogSizeLabel: item.sizeLabel,
      ),
      category: item.category,
      isLocalCached: isLocalCached || completedTask != null,
      isVipEarlyAccess: item.isVip,
      posterSeed: item.posterSeed,
      coverUrl: item.coverUrl,
    );
  }

  static List<VideoItem> filterAndSort({
    required List<VideoItem> catalog,
    required String searchQuery,
    required String selectedCategory,
    String selectedTag = '',
    required bool includeVip,
    required HomeTimeRange timeRange,
    required HomeSortDimension sortDimension,
    required HomeSortDirection sortDirection,
  }) {
    return filterAndSortHomeVideos(
      catalog: catalog,
      searchQuery: searchQuery,
      selectedCategory: selectedCategory,
      selectedTag: selectedTag,
      includeVip: includeVip,
      timeRange: timeRange,
      sortDimension: sortDimension,
      sortDirection: sortDirection,
    );
  }

  static Future<void> openFilterDialog(
    BuildContext context,
    WidgetRef ref,
    HomeFeedState feedState,
    SourceFilterCatalog catalog,
  ) async {
    final result = await showHomeFilterDialog(
      context: context,
      catalog: catalog,
      initialCategory: feedState.selectedCategory,
      initialTag: feedState.selectedTag,
      initialIncludeVip: feedState.includeVip,
      initialTimeRange: feedState.timeRange,
    );
    if (result != null && context.mounted) {
      ref.read(homeFeedProvider.notifier).applyFilter(
        category: result.selectedCategory,
        tag: result.selectedTag,
        includeVip: result.includeVip,
        timeRange: result.timeRange,
      );
    }
  }

  static Future<void> openSortDialog(
    BuildContext context,
    WidgetRef ref,
    HomeFeedState feedState,
  ) async {
    final result = await showHomeSortDialog(
      context: context,
      initialDimension: feedState.sortDimension,
      initialDirection: feedState.sortDirection,
    );
    if (result != null && context.mounted) {
      ref.read(homeFeedProvider.notifier).applySort(
        dimension: result.dimension,
        direction: result.direction,
      );
    }
  }

  static Future<void> openMsnFilterDialog(
    BuildContext context,
    WidgetRef ref,
    MsnNewsState msnState,
  ) async {
    final range = await showMsnFilterDialog(
      context: context,
      initialTimeRange: msnState.timeRange,
    );
    if (range != null && context.mounted) {
      ref.read(msnNewsProvider.notifier).applyFilter(timeRange: range);
    }
  }

  static Future<void> openMsnSortDialog(
    BuildContext context,
    WidgetRef ref,
    MsnNewsState msnState,
  ) async {
    final newest = await showMsnSortDialog(
      context: context,
      initialNewestFirst: msnState.sortNewestFirst,
    );
    if (newest != null && context.mounted) {
      ref.read(msnNewsProvider.notifier).applySort(sortNewestFirst: newest);
    }
  }

  static Future<void> handleVerifyChallenge(
    BuildContext context,
    WidgetRef ref,
    HomeFeedState feedState,
  ) async {
    final result = await showWebChallengeDialog(
      context: context,
      ref: ref,
      sourceId: feedState.challengeSourceId ?? 'javguru',
      initialUrl: feedState.challengeUrl ?? 'https://jav.guru/',
    );
    if (result != null && result.hasClearance && context.mounted) {
      ref.read(homeFeedProvider.notifier).retry();
    }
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

    final cleanAuthor = VideoMetadataResolver.sanitizeAuthor(item.author);
    final cleanSize = VideoMetadataResolver.resolveVideoSizeLabel(
      completedTask: completedTask,
      catalogSizeLabel: item.sizeLabel,
    );
    final subtitleParts = [
      if (cleanAuthor.isNotEmpty) cleanAuthor,
      if (cleanSize.isNotEmpty) cleanSize,
    ];
    return showAdaptiveVideoActionMenu(
      context: context,
      globalPosition: globalPosition,
      title: item.title,
      subtitle: subtitleParts.isEmpty ? null : subtitleParts.join(' · '),
      excluded: excluded,
      onBaseAction: onBaseAction,
      destructiveAction: deleteAction,
    );
  }
}
