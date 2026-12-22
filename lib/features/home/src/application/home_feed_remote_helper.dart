import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'home_feed_filter_helper.dart';
import 'home_feed_probe_helper.dart';

/// Result of a live initial page or load-more fetch.
class HomeRemoteFetchResult {
  const HomeRemoteFetchResult({
    required this.page,
    required this.items,
    required this.totalCount,
    required this.pageSize,
    required this.hasMore,
    required this.fromRecommend,
  });

  final int page;
  final List<VideoItem> items;
  final int totalCount;
  final int pageSize;
  final bool hasMore;
  final bool fromRecommend;
}

/// High-level result produced by [executeSmartHomeFeedFetch].
class HomeSmartFeedFetchOutcome {
  const HomeSmartFeedFetchOutcome({
    required this.rawItems,
    required this.filteredItems,
    required this.landedPage,
    required this.totalCount,
    required this.pageSize,
    required this.hasMore,
    required this.fromRecommend,
    this.canContinueProbeForward = false,
    this.probeLastPage = 0,
    this.lastProbeWasVipOnly = false,
    this.skipNoticeMessage,
    this.warmLines = true,
  });

  final List<VideoItem> rawItems;
  final List<VideoItem> filteredItems;
  final int landedPage;
  final int totalCount;
  final int pageSize;
  final bool hasMore;
  final bool fromRecommend;
  final bool canContinueProbeForward;
  final int probeLastPage;
  final bool lastProbeWasVipOnly;
  final String? skipNoticeMessage;
  final bool warmLines;
}

/// High-level result produced by [executeSmartHomeLoadMore].
class HomeSmartLoadMoreOutcome {
  const HomeSmartLoadMoreOutcome({
    required this.newlyAddedRaw,
    required this.combinedRaw,
    required this.filteredItems,
    required this.landedPage,
    required this.totalCount,
    required this.pageSize,
    required this.hasMore,
  });

  final List<VideoItem> newlyAddedRaw;
  final List<VideoItem> combinedRaw;
  final List<VideoItem> filteredItems;
  final int landedPage;
  final int totalCount;
  final int pageSize;
  final bool hasMore;
}

/// Resolves the effective `order` string sent to `/video/lists` for [state].
String resolveEffectiveListOrder(
  HomeFeedState state,
  SourceFilterCatalog catalog,
) {
  final params = resolveRemoteFeedQueryParams(state, catalog);
  final trimmedQuery = state.searchQuery.trim();
  if (params.order.isEmpty &&
      state.selectedCategory == '推荐' &&
      state.selectedTag.isEmpty &&
      state.selectedFilters.isEmpty &&
      state.entityFilter == null &&
      state.timeRange == HomeTimeRange.all &&
      trimmedQuery.isEmpty) {
    return 'mv';
  }
  return params.order;
}

/// Fetches a specific 1-based [page] from `/video/lists`.
Future<HomeRemoteFetchResult> fetchHomeRemotePageByNumber({
  required VideoDataSource dataSource,
  required HomeFeedState state,
  required SourceFilterCatalog catalog,
  required int page,
  required RequestCancelToken cancelToken,
  int? fallbackPageSize,
}) async {
  final safePage = page < 1 ? 1 : page;
  final params = resolveRemoteFeedQueryParams(state, catalog);
  final effectiveOrder = resolveEffectiveListOrder(state, catalog);
  final result = await dataSource.queryVideoLists(
    page: safePage,
    order: effectiveOrder,
    keyword: params.keyword,
    channel: params.channel,
    tags: params.tags,
    filters: params.filters,
    entityFilter: params.entityFilter,
    cancelToken: cancelToken,
  );
  final pageSize = result.pageSize > 0
      ? result.pageSize
      : (fallbackPageSize ?? (state.remotePageSize > 0 ? state.remotePageSize : 20));
  return HomeRemoteFetchResult(
    page: safePage,
    items: result.items,
    totalCount: result.totalCount,
    pageSize: pageSize,
    hasMore: result.items.isNotEmpty && safePage * pageSize < result.totalCount,
    fromRecommend: false,
  );
}

/// Fetches the active page (or initial recommend feed) from [dataSource].
Future<HomeRemoteFetchResult> fetchHomeRemoteFeed({
  required VideoDataSource dataSource,
  required HomeFeedState state,
  required SourceFilterCatalog catalog,
  required RequestCancelToken cancelToken,
}) async {
  final trimmedQuery = state.searchQuery.trim();
  final useRecommend =
      state.selectedCategory == '推荐' &&
      state.selectedTag.isEmpty &&
      state.selectedFilters.isEmpty &&
      state.entityFilter == null &&
      state.timeRange == HomeTimeRange.all &&
      trimmedQuery.isEmpty &&
      !hasActiveRemoteSort(state, catalog) &&
      state.currentPage == 1;

  if (useRecommend) {
    final fetched = await dataSource.getRecommend(cancelToken: cancelToken);
    return HomeRemoteFetchResult(
      page: 1,
      items: fetched,
      totalCount: fetched.length,
      pageSize: fetched.isNotEmpty ? fetched.length : 20,
      hasMore: fetched.isNotEmpty,
      fromRecommend: true,
    );
  }

  return fetchHomeRemotePageByNumber(
    dataSource: dataSource,
    state: state,
    catalog: catalog,
    page: state.currentPage,
    cancelToken: cancelToken,
  );
}

/// Fetches and prepares page `nextPage` items for waterfall load-more.
Future<HomeRemoteFetchResult> fetchNextHomeRemotePage({
  required VideoDataSource dataSource,
  required HomeFeedState state,
  required SourceFilterCatalog catalog,
  required List<VideoItem> existingRawItems,
  required int nextPage,
  required RequestCancelToken cancelToken,
}) async {
  final trimmedQuery = state.searchQuery.trim();
  final isPureRecommend =
      state.selectedCategory == '推荐' &&
      state.selectedTag.isEmpty &&
      state.selectedFilters.isEmpty &&
      state.entityFilter == null &&
      state.timeRange == HomeTimeRange.all &&
      trimmedQuery.isEmpty &&
      !hasActiveRemoteSort(state, catalog);

  if (isPureRecommend) {
    final moreRecs = await dataSource.getRecommend(cancelToken: cancelToken);
    final existingIds = {for (final v in existingRawItems) v.id};
    final nextItems = [
      for (final v in moreRecs)
        if (!existingIds.contains(v.id)) v,
    ];
    if (nextItems.isNotEmpty) {
      return HomeRemoteFetchResult(
        page: nextPage,
        items: nextItems,
        totalCount: existingRawItems.length + nextItems.length,
        pageSize: state.remotePageSize,
        hasMore: true,
        fromRecommend: true,
      );
    }
  }

  return fetchHomeRemotePageByNumber(
    dataSource: dataSource,
    state: state,
    catalog: catalog,
    page: nextPage,
    cancelToken: cancelToken,
    fallbackPageSize: state.remotePageSize,
  );
}

/// Coordinates initial fetch, smart VIP page skipping, backward restore, and
/// sparse waterfall backfill.
Future<HomeSmartFeedFetchOutcome> executeSmartHomeFeedFetch({
  required VideoDataSource dataSource,
  required HomeFeedState state,
  required SourceFilterCatalog catalog,
  required HomeFeedProbeConfig config,
  required RequestCancelToken cancelToken,
  required int direction,
  required List<VideoItem> Function(List<VideoItem>) filterItems,
  required void Function(String hint) onHintChanged,
  int? restorePageOnBackwardEmpty,
  List<VideoItem>? restoreRawOnBackwardEmpty,
}) async {
  var fetched = await fetchHomeRemoteFeed(
    dataSource: dataSource,
    state: state,
    catalog: catalog,
    cancelToken: cancelToken,
  );
  var initialFiltered = filterItems(fetched.items);
  if (fetched.fromRecommend &&
      shouldAutoSkipFilteredEmptyPage(
        rawItems: fetched.items,
        filteredItems: initialFiltered,
        state: state,
        catalog: catalog,
      )) {
    fetched = await fetchHomeRemotePageByNumber(
      dataSource: dataSource,
      state: state,
      catalog: catalog,
      page: 1,
      cancelToken: cancelToken,
    );
    initialFiltered = filterItems(fetched.items);
  }

  final vipOnly = isVipOnlyFilteredEmpty(
    rawItems: fetched.items,
    filteredItems: initialFiltered,
    includeVip: state.includeVip,
    supportsVipFilter: catalog.supportsVipFilter,
  );
  final canProbe = direction >= 0 ? fetched.hasMore : fetched.page > 1;
  final needsProbe =
      canProbe &&
      shouldAutoSkipFilteredEmptyPage(
        rawItems: fetched.items,
        filteredItems: initialFiltered,
        state: state,
        catalog: catalog,
      );

  if (needsProbe) {
    final totalPages = math.max(
      fetched.page,
      (fetched.totalCount / math.max(1, fetched.pageSize)).ceil(),
    );
    final probe = await probeNonEmptyFilteredPage(
      dataSource: dataSource,
      state: state,
      catalog: catalog,
      config: config,
      cancelToken: cancelToken,
      startPage: fetched.page,
      totalPages: totalPages,
      direction: direction,
      filterItems: filterItems,
      onProbeProgress: (p) => onHintChanged(formatProbeLoadingHint(p, vipOnly)),
    );

    final hit = probe.hit;
    if (hit != null) {
      var finalRaw = hit.fetchResult.items;
      var finalPage = hit.fetchResult.page;
      var finalTotal = hit.fetchResult.totalCount;
      var finalPageSize = hit.fetchResult.pageSize;
      var finalHasMore = hit.fetchResult.hasMore;
      final notice = buildPageSkipNoticeMessage(
        startPage: fetched.page,
        landedPage: hit.fetchResult.page,
        direction: direction,
        vipOnly: vipOnly,
      );

      if (!state.isPaginatedMode &&
          hit.filteredItems.length < config.minWaterfallFillCount &&
          finalHasMore) {
        final filled = await fillWaterfallPagesSequentially(
          dataSource: dataSource,
          state: state,
          catalog: catalog,
          config: config,
          cancelToken: cancelToken,
          startPage: finalPage,
          initialRawItems: finalRaw,
          totalCount: finalTotal,
          pageSize: finalPageSize,
          hasMore: finalHasMore,
          filterItems: filterItems,
          onPageProgress: (p) => onHintChanged('正在补齐第 $p 页可看视频...'),
        );
        finalRaw = filled.rawItems;
        finalPage = filled.landedPage;
        finalTotal = filled.totalCount;
        finalPageSize = filled.pageSize;
        finalHasMore = filled.hasMore;
      }

      return HomeSmartFeedFetchOutcome(
        rawItems: finalRaw,
        filteredItems: filterItems(finalRaw),
        landedPage: finalPage,
        totalCount: finalTotal,
        pageSize: finalPageSize,
        hasMore: finalHasMore,
        fromRecommend: false,
        skipNoticeMessage: notice,
      );
    }

    if (direction < 0 &&
        restorePageOnBackwardEmpty != null &&
        restoreRawOnBackwardEmpty != null) {
      return HomeSmartFeedFetchOutcome(
        rawItems: restoreRawOnBackwardEmpty,
        filteredItems: filterItems(restoreRawOnBackwardEmpty),
        landedPage: restorePageOnBackwardEmpty,
        totalCount: fetched.totalCount,
        pageSize: fetched.pageSize,
        hasMore: true,
        fromRecommend: false,
        skipNoticeMessage: vipOnly
            ? '前 ${fetched.page} 页均为 VIP 抢先看内容，当前已是首个可看页'
            : '前 ${fetched.page} 页暂无匹配内容，当前已是首个可看页',
        warmLines: false,
      );
    }

    final canContinue =
        direction >= 0 && (probe.reachedProbeCap || probe.rateLimited);
    return HomeSmartFeedFetchOutcome(
      rawItems: const [],
      filteredItems: const [],
      landedPage: probe.lastProbedPage,
      totalCount: fetched.totalCount,
      pageSize: fetched.pageSize,
      hasMore: canContinue,
      fromRecommend: false,
      canContinueProbeForward: canContinue,
      probeLastPage: probe.lastProbedPage,
      lastProbeWasVipOnly: vipOnly,
      skipNoticeMessage: probe.rateLimited ? '请求频率受限，可点击继续向后查找' : null,
      warmLines: false,
    );
  }

  var finalRaw = fetched.items;
  var finalPage = fetched.page;
  var finalTotal = fetched.totalCount;
  var finalPageSize = fetched.pageSize;
  var finalHasMore = fetched.hasMore;

  if (!state.isPaginatedMode &&
      !fetched.fromRecommend &&
      initialFiltered.isNotEmpty &&
      initialFiltered.length < config.minWaterfallFillCount &&
      finalHasMore &&
      catalog.supportsVipFilter &&
      !state.includeVip) {
    final filled = await fillWaterfallPagesSequentially(
      dataSource: dataSource,
      state: state,
      catalog: catalog,
      config: config,
      cancelToken: cancelToken,
      startPage: finalPage,
      initialRawItems: finalRaw,
      totalCount: finalTotal,
      pageSize: finalPageSize,
      hasMore: finalHasMore,
      filterItems: filterItems,
      onPageProgress: (p) => onHintChanged('正在补齐第 $p 页可看视频...'),
    );
    finalRaw = filled.rawItems;
    finalPage = filled.landedPage;
    finalTotal = filled.totalCount;
    finalPageSize = filled.pageSize;
    finalHasMore = filled.hasMore;
  }

  return HomeSmartFeedFetchOutcome(
    rawItems: finalRaw,
    filteredItems: filterItems(finalRaw),
    landedPage: finalPage,
    totalCount: finalTotal,
    pageSize: finalPageSize,
    hasMore: finalHasMore,
    fromRecommend: fetched.fromRecommend,
  );
}

/// Coordinates waterfall load-more and skips VIP-only empty page gaps.
Future<HomeSmartLoadMoreOutcome> executeSmartHomeLoadMore({
  required VideoDataSource dataSource,
  required HomeFeedState state,
  required SourceFilterCatalog catalog,
  required HomeFeedProbeConfig config,
  required RequestCancelToken cancelToken,
  required List<VideoItem> existingRawItems,
  required int nextPage,
  required List<VideoItem> Function(List<VideoItem>) filterItems,
  required void Function(String hint) onHintChanged,
}) async {
  final fetched = await fetchNextHomeRemotePage(
    dataSource: dataSource,
    state: state,
    catalog: catalog,
    existingRawItems: existingRawItems,
    nextPage: nextPage,
    cancelToken: cancelToken,
  );

  var landedPage = nextPage;
  var latestTotal = fetched.totalCount;
  var latestPageSize = fetched.pageSize;
  var latestHasMore = fetched.hasMore;
  final existingIds = {for (final v in existingRawItems) v.id};
  final newlyAddedRaw = <VideoItem>[
    for (final v in fetched.items)
      if (existingIds.add(v.id)) v,
  ];
  final newVisible = filterItems(newlyAddedRaw);

  if (newVisible.isEmpty &&
      fetched.hasMore &&
      shouldAutoSkipFilteredEmptyPage(
        rawItems: fetched.items,
        filteredItems: newVisible,
        state: state,
        catalog: catalog,
      )) {
    final vipOnly = isVipOnlyFilteredEmpty(
      rawItems: fetched.items,
      filteredItems: newVisible,
      includeVip: state.includeVip,
      supportsVipFilter: catalog.supportsVipFilter,
    );
    final totalPages = math.max(
      nextPage,
      (fetched.totalCount / math.max(1, fetched.pageSize)).ceil(),
    );
    final probe = await probeNonEmptyFilteredPage(
      dataSource: dataSource,
      state: state,
      catalog: catalog,
      config: config,
      cancelToken: cancelToken,
      startPage: nextPage,
      totalPages: totalPages,
      direction: 1,
      filterItems: filterItems,
      onProbeProgress: (p) => onHintChanged(formatProbeLoadingHint(p, vipOnly)),
    );
    final hit = probe.hit;
    if (hit != null) {
      landedPage = hit.fetchResult.page;
      latestTotal = hit.fetchResult.totalCount;
      latestPageSize = hit.fetchResult.pageSize;
      latestHasMore = hit.fetchResult.hasMore;
      for (final item in hit.fetchResult.items) {
        if (existingIds.add(item.id)) newlyAddedRaw.add(item);
      }
    } else {
      landedPage = probe.lastProbedPage;
      latestHasMore = probe.reachedProbeCap || probe.rateLimited;
    }
  }

  final combined = List<VideoItem>.unmodifiable([
    ...existingRawItems,
    ...newlyAddedRaw,
  ]);
  return HomeSmartLoadMoreOutcome(
    newlyAddedRaw: List<VideoItem>.unmodifiable(newlyAddedRaw),
    combinedRaw: combined,
    filteredItems: filterItems(combined),
    landedPage: landedPage,
    totalCount: latestTotal,
    pageSize: latestPageSize,
    hasMore: latestHasMore,
  );
}

/// Records observed tags and warms per-source stream line cache lazily.
void recordHomeSourceMetadata(
  Ref ref,
  VideoDataSource dataSource,
  List<VideoItem> items, {
  bool warmLinesIfMissing = true,
}) {
  if (items.isNotEmpty) {
    ref
        .read(sourceFilterCatalogStoreProvider.notifier)
        .recordObservedTags(
          dataSource.id,
          items,
          baseCatalog: dataSource.defaultFilterCatalog,
        );
  }
  if (!warmLinesIfMissing) return;

  for (final item in items) {
    final lines = collectCandidateStreamLines(item);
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
  if (error is DataSourceException) return error.message;
  if (isNetworkTimeoutError(error)) return '网络请求超时，请检查网络连接';
  if (isRateLimitedError(error)) return '搜索请求过于频繁，请稍候再试';
  if (isNetworkRequestError(error)) return '网络连接失败，请稍后重试';
  return '加载失败，请稍后重试';
}
