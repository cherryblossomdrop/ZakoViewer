import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cdn/source_line_cache.dart';
import '../../../core/cdn/source_line_loader.dart';
import '../../../core/player/playback_source_coordinator.dart';
import '../../../data/models/video_models.dart';
import '../../../data/source/cosav/cos_models.dart';
import '../../../data/source/source_filter_catalog.dart';
import '../../../data/source/video_data_source.dart';
import 'home_feed_filter_helper.dart';

/// Result of a live initial page or load-more fetch.
class HomeRemoteFetchResult {
  const HomeRemoteFetchResult({
    required this.items,
    required this.totalCount,
    required this.pageSize,
    required this.hasMore,
    required this.fromRecommend,
  });

  final List<VideoItem> items;
  final int totalCount;
  final int pageSize;
  final bool hasMore;
  final bool fromRecommend;
}

/// Fetches the active page (or initial recommend feed) from [dataSource].
Future<HomeRemoteFetchResult> fetchHomeRemoteFeed({
  required VideoDataSource dataSource,
  required HomeFeedState state,
  required SourceFilterCatalog catalog,
  required CancelToken cancelToken,
}) async {
  final trimmedQuery = state.searchQuery.trim();
  final useRecommend =
      state.selectedCategory == '推荐' &&
      state.selectedTag.isEmpty &&
      state.timeRange == HomeTimeRange.all &&
      trimmedQuery.isEmpty &&
      !state.hasUserAppliedSort &&
      state.currentPage == 1;

  if (useRecommend) {
    final fetched = await dataSource.getRecommend(cancelToken: cancelToken);
    return HomeRemoteFetchResult(
      items: fetched,
      totalCount: fetched.length,
      pageSize: fetched.isNotEmpty ? fetched.length : 20,
      hasMore: fetched.isNotEmpty,
      fromRecommend: true,
    );
  }

  final params = resolveRemoteFeedQueryParams(state, catalog);
  final effectiveOrder =
      (params.order.isEmpty &&
          state.selectedCategory == '推荐' &&
          state.selectedTag.isEmpty &&
          state.timeRange == HomeTimeRange.all &&
          trimmedQuery.isEmpty)
      ? 'mv'
      : params.order;
  final result = await dataSource.getVideoLists(
    page: state.currentPage,
    order: effectiveOrder,
    keyword: params.keyword,
    channel: params.channel,
    tags: params.tags,
    cancelToken: cancelToken,
  );
  final pageSize = result.pageSize > 0 ? result.pageSize : 20;
  return HomeRemoteFetchResult(
    items: result.items,
    totalCount: result.totalCount,
    pageSize: pageSize,
    hasMore:
        result.items.isNotEmpty && state.currentPage * pageSize < result.totalCount,
    fromRecommend: false,
  );
}

/// Fetches and prepares page `nextPage` items for waterfall load-more.
Future<HomeRemoteFetchResult> fetchNextHomeRemotePage({
  required VideoDataSource dataSource,
  required HomeFeedState state,
  required SourceFilterCatalog catalog,
  required List<VideoItem> existingRawItems,
  required int nextPage,
  required CancelToken cancelToken,
}) async {
  final trimmedQuery = state.searchQuery.trim();
  final isPureRecommend =
      state.selectedCategory == '推荐' &&
      state.selectedTag.isEmpty &&
      state.timeRange == HomeTimeRange.all &&
      trimmedQuery.isEmpty &&
      !state.hasUserAppliedSort;

  if (isPureRecommend) {
    final moreRecs = await dataSource.getRecommend(cancelToken: cancelToken);
    final existingIds = {for (final v in existingRawItems) v.id};
    final nextItems = [
      for (final v in moreRecs)
        if (!existingIds.contains(v.id)) v,
    ];
    if (nextItems.isNotEmpty) {
      return HomeRemoteFetchResult(
        items: nextItems,
        totalCount: existingRawItems.length + nextItems.length,
        pageSize: state.remotePageSize,
        hasMore: true,
        fromRecommend: true,
      );
    }
    final fallback = await dataSource.getVideoLists(
      page: nextPage,
      order: 'mv',
      cancelToken: cancelToken,
    );
    final pageSize = fallback.pageSize > 0 ? fallback.pageSize : state.remotePageSize;
    return HomeRemoteFetchResult(
      items: fallback.items,
      totalCount: fallback.totalCount,
      pageSize: pageSize,
      hasMore: fallback.items.isNotEmpty && nextPage * pageSize < fallback.totalCount,
      fromRecommend: false,
    );
  }

  final params = resolveRemoteFeedQueryParams(state, catalog);
  final result = await dataSource.getVideoLists(
    page: nextPage,
    order: params.order,
    keyword: params.keyword,
    channel: params.channel,
    tags: params.tags,
    cancelToken: cancelToken,
  );
  final pageSize = result.pageSize > 0 ? result.pageSize : state.remotePageSize;
  return HomeRemoteFetchResult(
    items: result.items,
    totalCount: result.totalCount,
    pageSize: pageSize,
    hasMore: result.items.isNotEmpty && nextPage * pageSize < result.totalCount,
    fromRecommend: false,
  );
}

/// Records observed tags and warms per-source stream line cache lazily.
void recordHomeSourceMetadata(
  Ref ref,
  VideoDataSource dataSource,
  List<VideoItem> items, {
  bool warmLinesIfMissing = true,
}) {
  if (dataSource.id == 'cosav' && items.isNotEmpty) {
    ref
        .read(sourceFilterCatalogStoreProvider.notifier)
        .recordObservedCosAvTags(items);
  }
  if (!warmLinesIfMissing) return;

  for (final item in items) {
    final lines = PlaybackSourceCoordinator.collectCandidateLines(item);
    if (lines.isNotEmpty) {
      final srcId = resolveVideoSourceId(
        item,
        fallbackActiveSourceId: dataSource.id,
      );
      ref
          .read(sourceLineCacheProvider.notifier)
          .recordLines(srcId, [for (final l in lines) l.name]);
      return;
    }
  }
  final cached = ref.read(sourceLineCacheProvider)[dataSource.id];
  if ((cached == null || cached.isEmpty) && items.isNotEmpty) {
    unawaited(
      ref
          .read(sourceLineLoaderProvider)
          .ensureLinesLoaded(dataSource.id, seedItems: items),
    );
  }
}

/// Formats non-Cloudflare remote exceptions into concise UI messages.
String formatHomeRemoteErrorMessage(Object error) {
  if (error is CosApiException) return error.rawMessage;
  if (error is DioException) {
    return switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout => '网络请求超时，请检查网络连接',
      _ =>
        error.response?.statusCode == 429
            ? '搜索请求过于频繁，请稍候再试'
            : '网络连接失败，请稍后重试',
    };
  }
  return '加载失败，请稍后重试';
}
