import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/share/share_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/news/news_api.dart';
import 'home_feed_filter_helper.dart';
import 'home_feed_probe_helper.dart';
import 'home_feed_remote_helper.dart';

export 'home_feed_filter_helper.dart';

/// Manages Home feed query filters, pagination, ciphers, and live/offline load status.
class HomeFeedNotifier extends Notifier<HomeFeedState> {
  RequestCancelToken? _activeCancelToken;
  List<VideoItem> _rawRemoteItems = const [];
  String _rawSourceId = '';
  bool _rawFromRecommend = false;
  final Set<String> _warmedCategorySources = {};
  final Map<String, SourceScopedFilterSnapshot> _perSourceFilters = {};

  @override
  HomeFeedState build() {
    ref.onDispose(_cancelActiveRequest);

    final liveMode = ref.watch(liveNetworkModeProvider);
    final contentKind = ref.read(activeContentSourceKindProvider);
    if (!liveMode) {
      ref.listen<ActiveContentSourceKind>(activeContentSourceKindProvider, (prev, next) {
        if (prev == next) return;
        if (next != ActiveContentSourceKind.video) {
          _cancelActiveRequest();
          if (ref.read(catalogRepositoryProvider).requiresActivation) {
            state = state.copyWith(status: HomeFeedStatus.dataSourceDisabled, clearErrorMessage: true);
          }
        } else {
          state = state.copyWith(status: HomeFeedStatus.ready, clearErrorMessage: true);
        }
      });
    } else {
      ref.listen<SourceFilterCatalog>(activeSourceFilterCatalogProvider, (prev, next) {
        if (prev?.sourceId == next.sourceId &&
            state.selectedRemoteOrder != null &&
            !isValidRemoteSortOrder(state.selectedRemoteOrder, next)) {
          state = state.copyWith(clearSelectedRemoteOrder: true);
        }
      });
      ref.listen<VideoDataSource?>(activeDataSourceProvider, (prev, next) {
        if (next == null) {
          _cancelActiveRequest();
          _setSourceDisabled();
        } else if (prev?.id != next.id) {
          if (prev != null) {
            _perSourceFilters[prev.id] = SourceScopedFilterSnapshot.fromState(state);
          }
          final restored = (_perSourceFilters[next.id] ?? const SourceScopedFilterSnapshot())
              .sanitizeFor(_catalogFor(next));
          state = state.copyWith(
            selectedCategory: restored.category, selectedTag: restored.tag,
            includeVip: restored.includeVip, timeRange: restored.timeRange,
            selectedRemoteOrder: restored.remoteOrder,
            clearSelectedRemoteOrder: restored.remoteOrder == null,
            currentPage: 1, isLoadingMore: false, canContinueProbeForward: false, probeLastPage: 0,
          );
          unawaited(refreshLiveFeed());
        } else if (!identical(prev, next)) {
          final invalidatedId = ref.read(jsPluginManagerProvider).lastInvalidatedPluginId;
          final shaChanged = prev is JsVideoDataSource && next is JsVideoDataSource &&
              prev.manifest.sha256 != next.manifest.sha256;
          if (invalidatedId == next.id || shaChanged) {
            _cancelActiveRequest();
            _warmedCategorySources.remove(next.id);
            _rawRemoteItems = const [];
            state = state.copyWith(
              clearSelectedRemoteOrder: !isValidRemoteSortOrder(state.selectedRemoteOrder, _catalogFor(next)),
              currentPage: 1, isLoadingMore: false, canContinueProbeForward: false,
              probeLastPage: 0, clearErrorMessage: true,
            );
            unawaited(refreshLiveFeed());
          }
        }
      });
    }

    if (liveMode) {
      if (ref.read(activeDataSourceProvider) == null) {
        return const HomeFeedState(status: HomeFeedStatus.dataSourceDisabled);
      }
      Future.microtask(() {
        if (ref.mounted) unawaited(refreshLiveFeed());
      });
      return const HomeFeedState(status: HomeFeedStatus.loading);
    }

    final requiresActivation = ref.watch(
      catalogRepositoryProvider.select((r) => r.requiresActivation),
    );
    return HomeFeedState(
      status: (requiresActivation && contentKind != ActiveContentSourceKind.video)
          ? HomeFeedStatus.dataSourceDisabled
          : HomeFeedStatus.ready,
    );
  }

  SourceFilterCatalog _catalogFor(VideoDataSource source) =>
      ref.read(sourceFilterCatalogStoreProvider)[source.id] ??
      source.defaultFilterCatalog;

  void _setSourceDisabled() {
    state = state.copyWith(
      status: HomeFeedStatus.dataSourceDisabled, clearSelectedRemoteOrder: true,
      isLoadingMore: false, clearLoadingHint: true, clearLoadingMoreHint: true,
      clearErrorMessage: true,
    );
  }

  void _cancelActiveRequest() {
    _activeCancelToken?.cancel('Cancelled superseded feed request');
    _activeCancelToken = null;
  }

  List<VideoItem> _filterRemoteItems(
    List<VideoItem> raw, {
    String? sourceIdOverride,
  }) {
    final catalog = ref.read(activeSourceFilterCatalogProvider);
    return List<VideoItem>.unmodifiable(
      filterAndSortRemoteHomeVideos(
        remoteItems: raw,
        searchQuery: state.searchQuery,
        sourceId: sourceIdOverride ?? _rawSourceId,
        includeVip: state.includeVip,
        supportsVipFilter: catalog.supportsVipFilter,
        timeRange: state.timeRange,
        sortDimension: state.sortDimension,
        sortDirection: state.sortDirection,
        applyClientSort: catalog.sortOptions.isEmpty && state.hasUserAppliedSort,
      ),
    );
  }

  Future<void> _warmRemoteCategories(VideoDataSource dataSource) async {
    try {
      final cats = await dataSource.fetchRemoteCategories();
      if (ref.mounted && cats.isNotEmpty) {
        ref
            .read(sourceFilterCatalogStoreProvider.notifier)
            .mergeRemoteCategories(
              dataSource.id,
              cats,
              baseCatalog: dataSource.defaultFilterCatalog,
            );
      }
    } catch (e) {
      if (ref.mounted) {
        ref.read(logsProvider.notifier).warn('HomeFeed', 'warmCategories failed: ${formatLogFields({'sourceId': dataSource.id, 'errorType': e.runtimeType, 'error': e})}');
      }
    }
  }

  /// Fetches live feed from [activeDataSourceProvider] when live mode is active.
  Future<void> refreshLiveFeed({
    int direction = 1,
    int? restorePageOnBackwardEmpty,
    List<VideoItem>? restoreRawOnBackwardEmpty,
  }) async {
    if (!ref.mounted || !ref.read(liveNetworkModeProvider)) return;
    final dataSource = ref.read(activeDataSourceProvider);
    if (dataSource == null) { _setSourceDisabled(); return; }

    _cancelActiveRequest();
    final token = RequestCancelToken();
    _activeCancelToken = token;
    final catalog = ref.read(activeSourceFilterCatalogProvider);
    final config = ref.read(homeFeedProbeConfigProvider);
    final watch = Stopwatch()..start();
    final reqOrder = resolveEffectiveListOrder(state, catalog);
    final reqPage = state.currentPage;
    state = state.copyWith(
      status: HomeFeedStatus.loading, isLoadingMore: false, canContinueProbeForward: false,
      clearLoadingHint: true, clearLoadingMoreHint: true, clearErrorMessage: true,
    );

    if (_warmedCategorySources.add(dataSource.id)) unawaited(_warmRemoteCategories(dataSource));

    try {
      final outcome = await executeSmartHomeFeedFetch(
        dataSource: dataSource, state: state, catalog: catalog, config: config,
        cancelToken: token, direction: direction,
        filterItems: (raw) => _filterRemoteItems(raw, sourceIdOverride: dataSource.id),
        onHintChanged: (hint) { if (ref.mounted && !token.isCancelled) state = state.copyWith(loadingHint: hint); },
        restorePageOnBackwardEmpty: restorePageOnBackwardEmpty,
        restoreRawOnBackwardEmpty: restoreRawOnBackwardEmpty,
      );
      if (!ref.mounted || token.isCancelled) return;
      watch.stop();

      _rawFromRecommend = outcome.fromRecommend;
      _rawSourceId = dataSource.id;
      _rawRemoteItems = List<VideoItem>.unmodifiable(outcome.rawItems);
      if (outcome.rawItems.isNotEmpty) {
        ref.read(remoteVideosCacheProvider.notifier).putAll(outcome.rawItems);
        recordHomeSourceMetadata(ref, dataSource, outcome.rawItems, warmLinesIfMissing: outcome.warmLines);
      }
      ref.read(logsProvider.notifier).info('HomeFeed', formatHomeFeedLoadSummary(
        action: state.searchQuery.trim().isNotEmpty ? 'search' : 'load',
        sourceId: dataSource.id, category: state.selectedCategory, order: reqOrder,
        page: outcome.landedPage, items: outcome.filteredItems.length, elapsedMs: watch.elapsedMilliseconds,
      ));
      state = state.copyWith(
        status: HomeFeedStatus.ready, currentPage: outcome.landedPage,
        remoteItems: outcome.filteredItems, remoteTotalCount: outcome.totalCount,
        remotePageSize: outcome.pageSize, hasMoreRemote: outcome.hasMore,
        isLoadingMore: false, canContinueProbeForward: outcome.canContinueProbeForward,
        probeLastPage: outcome.probeLastPage, lastProbeWasVipOnly: outcome.lastProbeWasVipOnly,
        skipNoticeMessage: outcome.skipNoticeMessage,
        skipNoticeSeq: outcome.skipNoticeMessage != null ? state.skipNoticeSeq + 1 : state.skipNoticeSeq,
        clearLoadingHint: true, clearLoadingMoreHint: true, clearErrorMessage: true,
      );
    } on CloudflareChallengeException catch (e) {
      if (!ref.mounted || token.isCancelled) return;
      ref.read(logsProvider.notifier).warn('HomeFeed', 'challengeRequired: ${formatLogFields({'sourceId': dataSource.id, 'category': state.selectedCategory, 'order': reqOrder, 'page': reqPage, 'elapsedMs': watch.elapsedMilliseconds, 'errorType': e.runtimeType})}');
      state = state.copyWith(
        status: HomeFeedStatus.error, isLoadingMore: false, clearLoadingHint: true,
        errorMessage: e.message, challengeSourceId: e.sourceId, challengeUrl: e.targetUrl,
        challengeAllowedDomains: e.allowedDomains,
      );
    } catch (e) {
      if (isRequestCancelledError(e) || !ref.mounted || token.isCancelled) return;
      ref.read(logsProvider.notifier).warn('HomeFeed', 'loadFailed: ${formatLogFields({'sourceId': dataSource.id, 'category': state.selectedCategory, 'order': reqOrder, 'page': reqPage, 'errorCategory': classifyHomeFeedError(e), 'errorType': e.runtimeType, 'elapsedMs': watch.elapsedMilliseconds, 'error': e})}');
      state = state.copyWith(
        status: HomeFeedStatus.error, isLoadingMore: false, clearLoadingHint: true,
        errorMessage: formatHomeRemoteErrorMessage(e),
      );
    }
  }

  /// Continues forward boundary probing from [probeLastPage] when capped earlier.
  Future<void> continueForwardProbe() async {
    if (!ref.mounted || !ref.read(liveNetworkModeProvider) || !state.canContinueProbeForward) return;
    final nextStart = (state.probeLastPage > 0 ? state.probeLastPage : state.currentPage) + 1;
    state = state.copyWith(currentPage: nextStart, canContinueProbeForward: false);
    await refreshLiveFeed(direction: 1);
  }

  /// Loads and appends the next remote page when scrolling near bottom in waterfall mode.
  Future<void> loadMore() async {
    if (!ref.mounted ||
        !ref.read(liveNetworkModeProvider) ||
        state.isPaginatedMode ||
        state.status != HomeFeedStatus.ready ||
        state.isLoadingMore ||
        !state.hasMoreRemote) {
      return;
    }
    final dataSource = ref.read(activeDataSourceProvider);
    if (dataSource == null) return;

    final token = RequestCancelToken();
    _activeCancelToken = token;
    final catalog = ref.read(activeSourceFilterCatalogProvider);
    final config = ref.read(homeFeedProbeConfigProvider);
    final nextPage = state.currentPage + 1;
    final watch = Stopwatch()..start();
    final reqOrder = resolveEffectiveListOrder(state, catalog);
    state = state.copyWith(
      isLoadingMore: true,
      loadingMoreHint: '正在加载更多视频...',
    );

    try {
      final outcome = await executeSmartHomeLoadMore(
        dataSource: dataSource, state: state, catalog: catalog, config: config,
        cancelToken: token, existingRawItems: _rawRemoteItems, nextPage: nextPage,
        filterItems: (raw) => _filterRemoteItems(raw, sourceIdOverride: dataSource.id),
        onHintChanged: (hint) { if (ref.mounted && !token.isCancelled) state = state.copyWith(loadingMoreHint: hint); },
      );
      if (!ref.mounted || token.isCancelled) return;
      watch.stop();
      _rawSourceId = dataSource.id;
      _rawRemoteItems = outcome.combinedRaw;
      if (outcome.newlyAddedRaw.isNotEmpty) {
        ref.read(remoteVideosCacheProvider.notifier).putAll(outcome.newlyAddedRaw);
        recordHomeSourceMetadata(ref, dataSource, outcome.newlyAddedRaw, warmLinesIfMissing: false);
      }
      ref.read(logsProvider.notifier).info('HomeFeed', formatHomeFeedLoadSummary(
        action: 'loadMore', sourceId: dataSource.id, category: state.selectedCategory,
        order: reqOrder, page: outcome.landedPage, items: outcome.newlyAddedRaw.length,
        elapsedMs: watch.elapsedMilliseconds,
      ));
      state = state.copyWith(
        currentPage: outcome.landedPage, remoteItems: outcome.filteredItems,
        remoteTotalCount: outcome.totalCount, remotePageSize: outcome.pageSize,
        hasMoreRemote: outcome.hasMore, isLoadingMore: false, clearLoadingMoreHint: true,
      );
    } catch (e) {
      if (!ref.mounted || token.isCancelled) return;
      ref.read(logsProvider.notifier).warn('HomeFeed', 'loadMoreFailed: ${formatLogFields({'sourceId': dataSource.id, 'category': state.selectedCategory, 'order': reqOrder, 'page': nextPage, 'errorCategory': classifyHomeFeedError(e), 'errorType': e.runtimeType, 'elapsedMs': watch.elapsedMilliseconds})}');
      state = state.copyWith(isLoadingMore: false, clearLoadingMoreHint: true);
    }
  }

  /// Applies an external route query parameter without touching search history.
  void applyExternalQuery(String rawQuery) {
    if (rawQuery.isEmpty) return;
    state = state.copyWith(
      searchQuery: rawQuery,
      currentPage: 1,
      showHistoryPanel: false,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  /// Updates live search input text and resets pagination to page 1.
  void setSearchQuery(String query) {
    final wasNonEmpty = state.searchQuery.isNotEmpty;
    if (state.searchQuery == query && state.currentPage == 1) return;
    state = state.copyWith(
      searchQuery: query,
      currentPage: 1,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (ref.read(liveNetworkModeProvider) && wasNonEmpty && query.isEmpty) {
      unawaited(refreshLiveFeed());
    }
  }

  void setShowHistoryPanel(bool visible) {
    if (state.showHistoryPanel != visible) {
      state = state.copyWith(showHistoryPanel: visible);
    }
  }

  void selectCategory(String category) {
    if (state.selectedCategory == category && state.currentPage == 1) return;
    state = state.copyWith(
      selectedCategory: category,
      currentPage: 1,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  /// Selects a tag chip cleanly without mutating [HomeFeedState.searchQuery].
  void selectTag(String tag) {
    if (state.selectedTag == tag && state.currentPage == 1) return;
    state = state.copyWith(
      selectedTag: tag,
      currentPage: 1,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  void applyFilter({
    String? category,
    String? tag,
    required bool includeVip,
    required HomeTimeRange timeRange,
  }) {
    final prevPage = state.currentPage;
    final nextCategory = category ?? state.selectedCategory;
    final nextTag = tag ?? state.selectedTag;
    final supportsVip =
        ref.read(activeSourceFilterCatalogProvider).supportsVipFilter;
    final safeIncludeVip = supportsVip ? includeVip : true;
    final serverQueryChanged =
        nextCategory != state.selectedCategory ||
        nextTag != state.selectedTag ||
        (timeRange != HomeTimeRange.all) != (state.timeRange != HomeTimeRange.all);

    state = state.copyWith(
      selectedCategory: nextCategory,
      selectedTag: nextTag,
      includeVip: safeIncludeVip,
      timeRange: timeRange,
      currentPage: 1,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (!ref.read(liveNetworkModeProvider)) return;
    final reFiltered = _filterRemoteItems(_rawRemoteItems);
    final config = ref.read(homeFeedProbeConfigProvider);
    final needsSmartRefetch =
        serverQueryChanged ||
        _rawRemoteItems.isEmpty ||
        _rawFromRecommend ||
        prevPage != 1 ||
        (reFiltered.isEmpty && state.hasMoreRemote) ||
        (!state.isPaginatedMode &&
            reFiltered.length < config.minWaterfallFillCount &&
            state.hasMoreRemote);
    if (needsSmartRefetch) {
      unawaited(refreshLiveFeed());
    } else {
      state = state.copyWith(remoteItems: reFiltered);
    }
  }

  void applySort({
    required HomeSortDimension dimension,
    required HomeSortDirection direction,
  }) {
    state = state.copyWith(
      sortDimension: dimension,
      sortDirection: direction,
      hasUserAppliedSort: true,
      clearSelectedRemoteOrder: true,
      currentPage: 1,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  /// Applies a plugin-declared dynamic sort `orderValue` without direction suffix.
  void applyRemoteSort(String? orderValue) {
    final safeOrder = sanitizeRemoteSortOrder(
      orderValue,
      ref.read(activeSourceFilterCatalogProvider),
    );
    state = state.copyWith(
      selectedRemoteOrder: safeOrder,
      clearSelectedRemoteOrder: safeOrder == null,
      currentPage: 1,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  void toggleLayoutMode() {
    final nextPaginated = !state.isPaginatedMode;
    final needsReload =
        ref.read(liveNetworkModeProvider) &&
        (state.currentPage > 1 ||
            _rawRemoteItems.length > state.remotePageSize ||
            state.canContinueProbeForward ||
            (state.remoteItems.isEmpty && state.hasMoreRemote));
    state = state.copyWith(
      isPaginatedMode: nextPaginated,
      currentPage: 1,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (needsReload) unawaited(refreshLiveFeed());
  }

  /// Navigates to a 1-based [page] clamped to `[1, totalPages]`.
  void goToPage(int page, {required int totalPages, int direction = 1}) {
    final clamped = page.clamp(1, totalPages < 1 ? 1 : totalPages);
    if (state.currentPage == clamped) return;
    final prevPage = state.currentPage;
    final prevRaw = _rawRemoteItems;
    final effectiveDirection =
        direction < 0 || clamped < prevPage ? -1 : 1;
    state = state.copyWith(
      currentPage: clamped,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (ref.read(liveNetworkModeProvider)) {
      unawaited(
        refreshLiveFeed(
          direction: effectiveDirection,
          restorePageOnBackwardEmpty:
              effectiveDirection < 0 ? prevPage : null,
          restoreRawOnBackwardEmpty:
              effectiveDirection < 0 ? prevRaw : null,
        ),
      );
    }
  }

  void setStatus(HomeFeedStatus status, {String? errorMessage}) {
    state = state.copyWith(
      status: status,
      errorMessage: errorMessage,
      clearErrorMessage: errorMessage == null,
    );
  }

  /// Retries loading the feed if data source activation permits.
  void retry() {
    if (ref.read(liveNetworkModeProvider)) {
      unawaited(refreshLiveFeed());
      return;
    }
    final requiresActivation = ref.read(catalogRepositoryProvider).requiresActivation;
    final contentKind = ref.read(activeContentSourceKindProvider);
    if (requiresActivation && contentKind != ActiveContentSourceKind.video) {
      state = state.copyWith(
        status: HomeFeedStatus.dataSourceDisabled,
        clearErrorMessage: true,
      );
      return;
    }
    state = state.copyWith(status: HomeFeedStatus.ready, clearErrorMessage: true);
  }

  /// Evaluates share ciphers or regular search queries according to active source kind.
  HomeSearchOutcome submitSearch(String rawQuery) {
    final trimmed = rawQuery.trim();
    state = state.copyWith(
      showHistoryPanel: false,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );

    final contentKind = ref.read(activeContentSourceKindProvider);
    final incognito = ref.read(settingsProvider).incognitoMode;
    if (contentKind == ActiveContentSourceKind.article) {
      if (trimmed.isNotEmpty && !incognito) {
        ref.read(searchHistoryProvider.notifier).add(trimmed);
      }
      ref.read(msnNewsProvider.notifier).setSearchQuery(trimmed);
      state = state.copyWith(searchQuery: trimmed, currentPage: 1);
      return const HomeSearchOutcome(action: HomeSearchAction.appliedSearch);
    }

    if (contentKind == ActiveContentSourceKind.none) {
      state = state.copyWith(searchQuery: trimmed, currentPage: 1);
      return const HomeSearchOutcome(action: HomeSearchAction.appliedSearch);
    }

    if (ShareCipherCodec.containsCipherMarker(trimmed)) {
      final decodedId = ShareCipherCodec.decode(trimmed);
      if (decodedId != null) {
        return HomeSearchOutcome(
          action: HomeSearchAction.navigateToVideo,
          targetVideoId: decodedId,
        );
      }
      return const HomeSearchOutcome(action: HomeSearchAction.invalidShareCipher);
    }

    if (trimmed.isNotEmpty && !incognito) {
      ref.read(searchHistoryProvider.notifier).add(trimmed);
    }
    state = state.copyWith(searchQuery: trimmed, currentPage: 1);
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
    return const HomeSearchOutcome(action: HomeSearchAction.appliedSearch);
  }
}

final homeFeedProvider = NotifierProvider<HomeFeedNotifier, HomeFeedState>(
  HomeFeedNotifier.new,
);
