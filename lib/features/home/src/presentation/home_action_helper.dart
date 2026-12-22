import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/download_confirm_dialog.dart';
import '../../../../shared/widgets/folder_tree_dialog.dart';
import '../../../../shared/widgets/local_file_info_dialog.dart';
import '../../../../shared/widgets/video_action_menu.dart';
import '../../../../shared/widgets/web_challenge_dialog.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../../../../shared/widgets/zako_video_card.dart';
import 'package:zako_viewer/features/news/news_api.dart';
import '../application/home_feed_notifier.dart';
import 'home_dialogs_and_sheets.dart';

export '../application/home_feed_notifier.dart'
    show HomeFeedQuery, homeFilteredVideosProvider;

/// Pure filtering, sorting, and Zygote menu helpers for [HomePage].
abstract final class HomeFeedHelpers {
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
      sourceId: item.sourceId,
      coverHeaders: item.coverHeaders,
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
      initialFilters: feedState.selectedFilters,
    );
    if (result != null && context.mounted) {
      ref.read(homeFeedProvider.notifier).applyFilter(
        category: result.selectedCategory,
        tag: result.selectedTag,
        filters: result.selectedFilters,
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
    final isLiveMode = ref.read(liveNetworkModeProvider);
    final catalog = isLiveMode
        ? ref.read(activeSourceFilterCatalogProvider)
        : null;
    final sortOptions = catalog?.sortOptions ?? const <SourceSortOption>[];
    final initialRemoteOrder = feedState.selectedRemoteOrder ??
        (catalog != null
            ? sanitizeRemoteSortOrder(
                catalog.findCategory(feedState.selectedCategory)?.defaultOrder,
                catalog,
              )
            : null);
    final result = await showHomeSortDialog(
      context: context,
      initialDimension: feedState.sortDimension,
      initialDirection: feedState.sortDirection,
      dynamicSortOptions: sortOptions,
      initialRemoteOrder: initialRemoteOrder,
    );
    if (result != null && context.mounted) {
      final notifier = ref.read(homeFeedProvider.notifier);
      if (result.isRemoteDynamic) {
        notifier.applyRemoteSort(result.remoteOrder);
      } else {
        notifier.applySort(
          dimension: result.dimension,
          direction: result.direction,
        );
      }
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
    final sourceId = feedState.challengeSourceId?.trim() ?? '';
    final initialUrl = feedState.challengeUrl?.trim() ?? '';
    if (sourceId.isEmpty || initialUrl.isEmpty) return;
    final result = await showWebChallengeDialog(
      context: context,
      ref: ref,
      sourceId: sourceId,
      initialUrl: initialUrl,
      allowedDomains: feedState.challengeAllowedDomains,
    );
    if (result != null && result.hasClearance && context.mounted) {
      await ref
          .read(jsPluginManagerProvider.notifier)
          .applyWebChallengeResult(sourceId, result, targetUrl: initialUrl);
      if (context.mounted) {
        ref.read(homeFeedProvider.notifier).retry();
      }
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
    final hasDownloadTask = isCached ||
        ref.read(downloadsStoreProvider).tasks.any((t) => t.videoId == item.id);
    final excluded = {
      BaseVideoMenuAction.batchSelect,
      if (!isCached) BaseVideoMenuAction.fileInfo,
    };

    final extraActions = <VideoMenuAction>[
      if (!hasDownloadTask)
        VideoMenuAction(
          id: 'offline_download',
          label: '离线下载',
          icon: AppIcons.of(context).downloadOffline,
          onSelected: () => _confirmAndDownload(context, ref, item),
        ),
    ];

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
          await pickFavoriteFolderId(
            context: context,
            folders: ref.read(favoritesStoreProvider).folders,
            onCreateFolder: (name, parentId) => ref
                .read(favoritesStoreProvider.notifier)
                .createFolder(name, parentId: parentId),
            onSelected: (folderId) => ref
                .read(favoritesStoreProvider.notifier)
                .addVideoToFolder(item.id, folderId),
            successToast: '已加入收藏夹',
          );
        case BaseVideoMenuAction.watchLater:
          ref.read(watchLaterStoreProvider.notifier).add(item);
          ZakoToast.show(context, '已加入稍后再看');
        case BaseVideoMenuAction.videoDetail:
          onOpenDetail();
        case BaseVideoMenuAction.fileInfo:
          await showLocalFileInfoDialog(
            context: context,
            data: LocalFileInfoData.fromDownloadTask(
              completedTask!,
              title: item.title,
              sizeLabel: VideoMetadataResolver.resolveCompletedDownloadSize(
                completedTask,
              ),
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
      extraActions: extraActions,
      destructiveAction: deleteAction,
    );
  }

  static Future<void> _confirmAndDownload(
    BuildContext context,
    WidgetRef ref,
    VideoItem item,
  ) async {
    final probeService = ref.read(downloadProbeServiceProvider);
    final supportsQuality = probeService.supportsQualitySelectionFor(item);
    VideoItem? detailVideo;
    final confirmed = await showZakoDownloadConfirmDialog(
      context: context,
      videoTitle: item.title,
      supportsQualitySelection: supportsQuality,
      onProbe: () async {
        final probed = await probeService.probeForDownload(video: item);
        detailVideo = probed.resolvedVideo;
        return ZakoDownloadProbeSnapshot(
          supportsQualitySelection: probed.supportsQualitySelection,
          qualities: [
            for (final q in probed.qualities)
              ZakoDownloadQualityChoice(
                id: q.id,
                label: q.label,
                url: q.url,
                estimatedBytes: q.estimatedBytes,
                isAuto: q.isAuto,
              ),
          ],
          resolvedUrl: probed.resolvedUrl,
          headers: probed.headers,
          estimatedBytes: probed.estimatedBytes,
        );
      },
    );
    if (confirmed == null || !context.mounted) return;
    ref.read(downloadsStoreProvider.notifier).addDownload(
      detailVideo ?? item,
      qualityLabel: confirmed.qualityLabel,
      selectedQualityUrl: confirmed.selectedUrl,
      extraHeaders: confirmed.headers,
      estimatedBytes: confirmed.estimatedBytes,
    );
    ZakoToast.show(context, '已加入下载队列');
  }
}
