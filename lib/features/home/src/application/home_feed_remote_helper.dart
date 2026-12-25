import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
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
    this.homeSections = const [],
  });

  final int page;
  final List<VideoItem> items;
  final int totalCount;
  final int pageSize;
  final bool hasMore;
  final List<HomeSection> homeSections;

  bool get fromSections => homeSections.isNotEmpty;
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
    this.homeSections = const [],
    this.canContinueProbeForward = false,
    this.probeLastPage = 0,
    this.skipNoticeMessage,
    this.warmLines = true,
    this.entityKeywordFallbackKeyword,
  });

  final List<VideoItem> rawItems;
  final List<VideoItem> filteredItems;
  final int landedPage;
  final int totalCount;
  final int pageSize;
  final bool hasMore;
  final List<HomeSection> homeSections;
  final bool canContinueProbeForward;
  final int probeLastPage;
  final String? skipNoticeMessage;
  final bool warmLines;

  /// Non-null when an empty entity aggregation was retried as a keyword
  /// search for this label; the notifier mirrors it into state so later
  /// pagination keeps querying the path that returned items.
  final String? entityKeywordFallbackKeyword;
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

/// Fetches a specific 1-based [page] from `getFeed`.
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
  final result = await dataSource.getFeed(
    page: safePage,
    category: params.category,
    sort: params.sort,
    keyword: params.keyword,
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
  );
}

/// Filters items inside each [HomeSection], dropping empty sections.
List<HomeSection> filterHomeSections(
  List<HomeSection> sections,
  List<VideoItem> Function(List<VideoItem>) filterItems,
) {
  final out = <HomeSection>[];
  for (final section in sections) {
    final kept = filterItems(section.items);
    if (kept.isEmpty) continue;
    switch (section) {
      case HomeCarouselSection():
        out.add(HomeCarouselSection(items: kept));
      case HomeHorizontalRailSection():
        out.add(HomeHorizontalRailSection(
          id: section.id,
          title: section.title,
          cardAspect: section.cardAspect,
          items: kept,
          moreQuery: section.moreQuery,
        ));
      case HomeGridSection():
        out.add(HomeGridSection(
          title: section.title,
          cardAspect: section.cardAspect,
          items: kept,
          hasMore: section.hasMore,
        ));
    }
  }
  return List<HomeSection>.unmodifiable(out);
}

/// Appends [newItems] into the trailing [HomeGridSection] of [sections].
List<HomeSection> appendItemsToTrailingGridSection(
  List<HomeSection> sections,
  List<VideoItem> newItems, {
  required bool hasMore,
}) {
  if (sections.isEmpty || newItems.isEmpty) return sections;
  final last = sections.last;
  if (last is! HomeGridSection) return sections;
  final seen = {for (final item in last.items) item.id};
  final merged = <VideoItem>[
    ...last.items,
    for (final item in newItems)
      if (seen.add(item.id)) item,
  ];
  return List<HomeSection>.unmodifiable([
    ...sections.sublist(0, sections.length - 1),
    last.copyWith(items: merged, hasMore: hasMore),
  ]);
}

/// Coordinates initial fetch (`getHomeSections` when default, else `getFeed`),
/// generic empty-page penetration, backward restore, and sparse waterfall backfill.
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
  if (!state.isPaginatedMode &&
      isPureHomeDefault(state, catalog) &&
      dataSource.supportsHomeSections) {
    final rawSections = await dataSource.getHomeSections(
      cancelToken: cancelToken,
    );
    if (rawSections.isNotEmpty) {
      final filteredSections = filterHomeSections(rawSections, filterItems);
      if (filteredSections.isNotEmpty) {
        final allRaw = <VideoItem>[
          for (final s in rawSections) ...s.items,
        ];
        final allFiltered = <VideoItem>[
          for (final s in filteredSections) ...s.items,
        ];
        final trailingGrid = filteredSections.last is HomeGridSection
            ? filteredSections.last as HomeGridSection
            : null;
        return HomeSmartFeedFetchOutcome(
          homeSections: filteredSections,
          rawItems: allRaw,
          filteredItems: allFiltered,
          landedPage: 1,
          totalCount: allFiltered.length,
          pageSize: allFiltered.isNotEmpty ? allFiltered.length : 20,
          hasMore: trailingGrid?.hasMore ?? false,
        );
      }
    }
  }

  final fetched = await fetchHomeRemotePageByNumber(
    dataSource: dataSource,
    state: state,
    catalog: catalog,
    page: state.currentPage,
    cancelToken: cancelToken,
  );
  // Entity aggregation empty-page fallback: some sources answer an
  // entityFilter query with an empty page even though a plain keyword
  // search for the same label returns plenty. Retry once exactly like a
  // manual search (keyword only, entity off the wire) before declaring
  // the aggregation empty. Applies to every entity kind uniformly.
  final entity = state.entityFilter;
  if (direction >= 0 &&
      entity != null &&
      !state.entityKeywordFallback &&
      state.searchQuery.trim().isEmpty &&
      fetched.items.isEmpty &&
      entity.effectiveLabel.isNotEmpty) {
    final fallbackState = state.copyWith(
      searchQuery: entity.effectiveLabel,
      entityKeywordFallback: true,
      currentPage: 1,
    );
    HomeRemoteFetchResult? retried;
    try {
      retried = await fetchHomeRemotePageByNumber(
        dataSource: dataSource,
        state: fallbackState,
        catalog: catalog,
        page: 1,
        cancelToken: cancelToken,
      );
    } on CloudflareChallengeException {
      rethrow;
    } catch (_) {
      retried = null;
    }
    if (retried != null && retried.items.isNotEmpty) {
      return HomeSmartFeedFetchOutcome(
        rawItems: retried.items,
        filteredItems: filterItems(retried.items),
        landedPage: 1,
        totalCount: retried.totalCount,
        pageSize: retried.pageSize,
        hasMore: retried.hasMore,
        entityKeywordFallbackKeyword: entity.effectiveLabel,
      );
    }
  }

  final initialFiltered = filterItems(fetched.items);

  final canProbe = direction >= 0 ? fetched.hasMore : fetched.page > 1;
  final needsProbe =
      canProbe &&
      shouldAutoSkipFilteredEmptyPage(
        rawItems: fetched.items,
        filteredItems: initialFiltered,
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
      onProbeProgress: (p) => onHintChanged(formatProbeLoadingHint(p)),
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
          onPageProgress: (p) => onHintChanged('正在补齐第 $p 页内容...'),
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
        skipNoticeMessage: '前 ${fetched.page} 页暂无匹配内容，当前已是首个可看页',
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
      canContinueProbeForward: canContinue,
      probeLastPage: probe.lastProbedPage,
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
      initialFiltered.isNotEmpty &&
      initialFiltered.length < fetched.items.length &&
      initialFiltered.length < config.minWaterfallFillCount &&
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
      onPageProgress: (p) => onHintChanged('正在补齐第 $p 页内容...'),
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
  );
}

/// Coordinates waterfall load-more and skips filtered empty page gaps.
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
  final fetched = await fetchHomeRemotePageByNumber(
    dataSource: dataSource,
    state: state,
    catalog: catalog,
    page: nextPage,
    cancelToken: cancelToken,
    fallbackPageSize: state.remotePageSize,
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
      )) {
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
      onProbeProgress: (p) => onHintChanged(formatProbeLoadingHint(p)),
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

/// Warms per-source stream line cache lazily from discovered items.
void recordHomeSourceMetadata(
  Ref ref,
  VideoDataSource dataSource,
  List<VideoItem> items, {
  bool warmLinesIfMissing = true,
}) {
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
