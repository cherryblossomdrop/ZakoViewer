import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'home_feed_filter_helper.dart';
import 'home_feed_remote_helper.dart';

/// Tunable bounds and rate-limit guards for smart page probing and waterfall fill.
@immutable
class HomeFeedProbeConfig {
  const HomeFeedProbeConfig({
    this.maxProbeRequests = 14,
    this.minWaterfallFillCount = 12,
    this.maxWaterfallExtraPages = 4,
    this.probeDelay = const Duration(milliseconds: 120),
    this.rateLimitBackoff = const Duration(milliseconds: 1200),
  });

  final int maxProbeRequests;
  final int minWaterfallFillCount;
  final int maxWaterfallExtraPages;
  final Duration probeDelay;
  final Duration rateLimitBackoff;
}

final homeFeedProbeConfigProvider = Provider<HomeFeedProbeConfig>(
  (_) => const HomeFeedProbeConfig(),
);

/// Paired raw remote fetch and client-filtered items for a single page.
class HomeRemotePageOutcome {
  const HomeRemotePageOutcome({
    required this.fetchResult,
    required this.filteredItems,
  });

  final HomeRemoteFetchResult fetchResult;
  final List<VideoItem> filteredItems;
}

/// Summary of an exponential-jump + binary boundary probe.
class HomeSmartProbeResult {
  const HomeSmartProbeResult({
    required this.hit,
    required this.lastProbedPage,
    required this.reachedProbeCap,
    required this.rateLimited,
    required this.probedPagesCount,
  });

  final HomeRemotePageOutcome? hit;
  final int lastProbedPage;
  final bool reachedProbeCap;
  final bool rateLimited;
  final int probedPagesCount;
}

/// Aggregated result after waterfall extra-page backfill.
class HomeWaterfallFillResult {
  const HomeWaterfallFillResult({
    required this.landedPage,
    required this.rawItems,
    required this.totalCount,
    required this.pageSize,
    required this.hasMore,
  });

  final int landedPage;
  final List<VideoItem> rawItems;
  final int totalCount;
  final int pageSize;
  final bool hasMore;
}

/// Returns true when empty [filteredItems] was caused by hiding VIP entries.
bool isVipOnlyFilteredEmpty({
  required List<VideoItem> rawItems,
  required List<VideoItem> filteredItems,
  required bool includeVip,
  required bool supportsVipFilter,
}) {
  return rawItems.isNotEmpty &&
      filteredItems.isEmpty &&
      supportsVipFilter &&
      !includeVip &&
      rawItems.any((item) => item.isVip);
}

/// Returns true when a page is non-empty on the server yet yields 0 client items
/// and further probing along [state] parameters can plausibly find matches.
bool shouldAutoSkipFilteredEmptyPage({
  required List<VideoItem> rawItems,
  required List<VideoItem> filteredItems,
  required HomeFeedState state,
  required SourceFilterCatalog catalog,
}) {
  if (rawItems.isEmpty || filteredItems.isNotEmpty) return false;
  if (isVipOnlyFilteredEmpty(
    rawItems: rawItems,
    filteredItems: filteredItems,
    includeVip: state.includeVip,
    supportsVipFilter: catalog.supportsVipFilter,
  )) {
    return true;
  }
  final effectiveOrder = resolveEffectiveListOrder(state, catalog);
  if (state.timeRange != HomeTimeRange.all && effectiveOrder == 'mr') {
    return false;
  }
  return true;
}

/// Identifies HTTP/business 429 rate-limit errors.
bool isRateLimitError(Object error) {
  if (error is DataSourceException) return error.isRateLimited;
  if (error is DioException) return error.response?.statusCode == 429;
  return false;
}

/// Formats progress copy displayed while skipping VIP or empty filtered pages.
String formatProbeLoadingHint(int page, bool vipOnly) => vipOnly
    ? '正在跳过 VIP 抢先看内容（已探测至第 $page 页）...'
    : '正在查找符合条件的内容（已探测至第 $page 页）...';

/// Builds a concise toast notice describing how many empty pages were skipped.
String buildPageSkipNoticeMessage({
  required int startPage,
  required int landedPage,
  required int direction,
  required bool vipOnly,
}) {
  final reason = vipOnly ? 'VIP 抢先看内容' : '无匹配内容';
  if (direction >= 0 && startPage == 1 && landedPage > 1) {
    return '已自动跳过前 ${landedPage - 1} 页 $reason';
  }
  final skipped = (landedPage - startPage).abs() + 1;
  return '已自动跳过 $skipped 页 $reason，已跳至第 $landedPage 页';
}

/// Wraps [fetchHomeRemotePageByNumber] with single-retry backoff on HTTP 429.
Future<HomeRemoteFetchResult> fetchRemotePageWithRateLimitGuard({
  required VideoDataSource dataSource,
  required HomeFeedState state,
  required SourceFilterCatalog catalog,
  required int page,
  required HomeFeedProbeConfig config,
  required CancelToken cancelToken,
  int? fallbackPageSize,
}) async {
  try {
    return await fetchHomeRemotePageByNumber(
      dataSource: dataSource,
      state: state,
      catalog: catalog,
      page: page,
      cancelToken: cancelToken,
      fallbackPageSize: fallbackPageSize,
    );
  } catch (e) {
    if (!isRateLimitError(e) || cancelToken.isCancelled) rethrow;
    if (config.rateLimitBackoff > Duration.zero) {
      await Future<void>.delayed(config.rateLimitBackoff);
      if (cancelToken.isCancelled) rethrow;
    }
    return fetchHomeRemotePageByNumber(
      dataSource: dataSource,
      state: state,
      catalog: catalog,
      page: page,
      cancelToken: cancelToken,
      fallbackPageSize: fallbackPageSize,
    );
  }
}

/// Exponential-jump + binary boundary probe to locate the nearest page along
/// [direction] (`>= 0` forward, `< 0` backward) with non-empty filtered items.
Future<HomeSmartProbeResult> probeNonEmptyFilteredPage({
  required VideoDataSource dataSource,
  required HomeFeedState state,
  required SourceFilterCatalog catalog,
  required HomeFeedProbeConfig config,
  required CancelToken cancelToken,
  required int startPage,
  required int totalPages,
  required int direction,
  required List<VideoItem> Function(List<VideoItem>) filterItems,
  void Function(int probingPage)? onProbeProgress,
  Map<int, HomeRemotePageOutcome>? pageCache,
}) async {
  final cache = pageCache ?? <int, HomeRemotePageOutcome>{};
  var probesUsed = 0;
  var lastProbed = startPage;
  var rateLimited = false;

  Future<HomeRemotePageOutcome> probePage(int page) async {
    final cached = cache[page];
    if (cached != null) return cached;
    if (cancelToken.isCancelled) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: '/video/lists'),
        reason: 'Cancelled superseded probe',
      );
    }
    onProbeProgress?.call(page);
    if (probesUsed > 0 && config.probeDelay > Duration.zero) {
      await Future<void>.delayed(config.probeDelay);
      if (cancelToken.isCancelled) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: '/video/lists'),
          reason: 'Cancelled superseded probe',
        );
      }
    }
    probesUsed++;
    lastProbed = page;
    final res = await fetchRemotePageWithRateLimitGuard(
      dataSource: dataSource,
      state: state,
      catalog: catalog,
      page: page,
      config: config,
      cancelToken: cancelToken,
      fallbackPageSize: state.remotePageSize,
    );
    final outcome = HomeRemotePageOutcome(
      fetchResult: res,
      filteredItems: filterItems(res.items),
    );
    cache[page] = outcome;
    return outcome;
  }

  HomeRemotePageOutcome? bestHit;
  var upperLimit = math.max(startPage, totalPages);
  var lo = startPage;
  var hi = startPage;

  try {
    if (direction >= 0) {
      int? hitHi;
      var step = 1;
      while (lo < upperLimit &&
          probesUsed < config.maxProbeRequests &&
          !cancelToken.isCancelled) {
        final candidate = math.min(upperLimit, lo + step);
        if (candidate <= lo) break;
        final outcome = await probePage(candidate);
        if (outcome.filteredItems.isNotEmpty) {
          hitHi = candidate;
          bestHit = outcome;
          break;
        }
        if (outcome.fetchResult.items.isEmpty) {
          upperLimit = candidate - 1;
          step = math.max(1, step ~/ 2);
        } else {
          lo = candidate;
          if (candidate < upperLimit) step *= 2;
        }
      }
      while (hitHi != null &&
          hitHi - lo > 1 &&
          probesUsed < config.maxProbeRequests &&
          !cancelToken.isCancelled) {
        final mid = lo + ((hitHi - lo) ~/ 2);
        if (mid <= lo || mid >= hitHi) break;
        final outcome = await probePage(mid);
        if (outcome.filteredItems.isNotEmpty) {
          hitHi = mid;
          bestHit = outcome;
        } else {
          lo = mid;
        }
      }
    } else {
      int? hitLo;
      var step = 1;
      while (hi > 1 &&
          probesUsed < config.maxProbeRequests &&
          !cancelToken.isCancelled) {
        final candidate = math.max(1, hi - step);
        if (candidate >= hi) break;
        final outcome = await probePage(candidate);
        if (outcome.filteredItems.isNotEmpty) {
          hitLo = candidate;
          bestHit = outcome;
          break;
        }
        hi = candidate;
        if (candidate > 1) step *= 2;
      }
      while (hitLo != null &&
          hi - hitLo > 1 &&
          probesUsed < config.maxProbeRequests &&
          !cancelToken.isCancelled) {
        final mid = hitLo + ((hi - hitLo) ~/ 2);
        if (mid <= hitLo || mid >= hi) break;
        final outcome = await probePage(mid);
        if (outcome.filteredItems.isNotEmpty) {
          hitLo = mid;
          bestHit = outcome;
        } else {
          hi = mid;
        }
      }
    }
  } on DioException catch (e) {
    if (CancelToken.isCancel(e)) rethrow;
    if (isRateLimitError(e)) {
      rateLimited = true;
    } else if (bestHit == null) {
      rethrow;
    }
  } catch (e) {
    if (isRateLimitError(e)) {
      rateLimited = true;
    } else if (bestHit == null) {
      rethrow;
    }
  }

  final reachedCap =
      bestHit == null &&
      direction >= 0 &&
      lo < upperLimit &&
      probesUsed >= config.maxProbeRequests;

  return HomeSmartProbeResult(
    hit: bestHit,
    lastProbedPage: bestHit?.fetchResult.page ?? lastProbed,
    reachedProbeCap: reachedCap,
    rateLimited: rateLimited,
    probedPagesCount: probesUsed,
  );
}

/// Appends subsequent pages in waterfall mode until [config.minWaterfallFillCount]
/// visible items are accumulated or the extra-page budget is exhausted.
Future<HomeWaterfallFillResult> fillWaterfallPagesSequentially({
  required VideoDataSource dataSource,
  required HomeFeedState state,
  required SourceFilterCatalog catalog,
  required HomeFeedProbeConfig config,
  required CancelToken cancelToken,
  required int startPage,
  required List<VideoItem> initialRawItems,
  required int totalCount,
  required int pageSize,
  required bool hasMore,
  required List<VideoItem> Function(List<VideoItem>) filterItems,
  void Function(int page)? onPageProgress,
}) async {
  final currentRaw = List<VideoItem>.from(initialRawItems);
  final seenIds = {for (final item in currentRaw) item.id};
  var currentPage = startPage;
  var currentTotal = totalCount;
  var currentPageSize = pageSize;
  var currentHasMore = hasMore;
  var visibleCount = filterItems(currentRaw).length;
  var extraFetched = 0;

  while (visibleCount < config.minWaterfallFillCount &&
      currentHasMore &&
      extraFetched < config.maxWaterfallExtraPages &&
      !cancelToken.isCancelled) {
    final nextPage = currentPage + 1;
    try {
      onPageProgress?.call(nextPage);
      if (config.probeDelay > Duration.zero) {
        await Future<void>.delayed(config.probeDelay);
        if (cancelToken.isCancelled) break;
      }
      final nextRes = await fetchRemotePageWithRateLimitGuard(
        dataSource: dataSource,
        state: state,
        catalog: catalog,
        page: nextPage,
        config: config,
        cancelToken: cancelToken,
        fallbackPageSize: currentPageSize,
      );
      extraFetched++;
      currentPage = nextPage;
      currentTotal = nextRes.totalCount;
      currentPageSize = nextRes.pageSize;
      currentHasMore = nextRes.hasMore;
      for (final item in nextRes.items) {
        if (seenIds.add(item.id)) currentRaw.add(item);
      }
      visibleCount = filterItems(currentRaw).length;
      if (nextRes.items.isEmpty) {
        currentHasMore = false;
        break;
      }
    } catch (e) {
      if (e is DioException && CancelToken.isCancel(e)) rethrow;
      break;
    }
  }

  return HomeWaterfallFillResult(
    landedPage: currentPage,
    rawItems: List<VideoItem>.unmodifiable(currentRaw),
    totalCount: currentTotal,
    pageSize: currentPageSize,
    hasMore: currentHasMore,
  );
}
