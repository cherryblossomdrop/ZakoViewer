import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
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
        if (prev?.sourceId != next.sourceId) return;
        final nextOrderInvalid =
            state.selectedRemoteOrder != null &&
            !isValidRemoteSortOrder(state.selectedRemoteOrder, next);
        final nextFilters = sanitizeSelectedFilterGroups(
          state.selectedFilters,
          next,
        );
        final filtersChanged =
            !filterSelectionsEqual(state.selectedFilters, nextFilters);
        final resetTime =
            !next.supportsTimeRangeFilter && state.timeRange != HomeTimeRange.all;
        if (nextOrderInvalid || filtersChanged || resetTime) {
          state = state.copyWith(
            clearSelectedRemoteOrder: nextOrderInvalid,
            selectedFilters: nextFilters,
            timeRange: resetTime ? HomeTimeRange.all : state.timeRange,
          );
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
            selectedFilters: restored.selectedFilters,
            clearEntityFilter: true,
            includeVip: restored.includeVip, timeRange: restored.timeRange,
            selectedRemoteOrder: restored.remoteOrder,
            clearSelectedRemoteOrder: restored.remoteOrder == null,
            isRemoteOrderFromCategoryDefault: false,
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

    ref.listen<bool>(sfwOnlyEnabledProvider, (prev, next) {
      if (prev == next) return;
      if (next) {
        final sfwRaw = [
          for (final item in _rawRemoteItems)
            if (!item.isNsfw) item,
        ];
        _rawRemoteItems = sfwRaw;
        state = state.copyWith(remoteItems: _filterRemoteItems(sfwRaw));
      } else if (ref.read(liveNetworkModeProvider) &&
          ref.read(activeDataSourceProvider) != null) {
        unawaited(refreshLiveFeed());
      }
    });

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
    final sfwOnly = ref.read(sfwOnlyEnabledProvider);
    final eligible = sfwOnly
        ? [for (final item in raw) if (!item.isNsfw) item]
        : raw;
    final catalog = ref.read(activeSourceFilterCatalogProvider);
    return List<VideoItem>.unmodifiable(
      filterAndSortRemoteHomeVideos(
        remoteItems: eligible,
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

  bool _hasCustomFilterCatalog(SourceFilterCatalog catalog) {
    if (catalog.filterGroups.isNotEmpty ||
        catalog.sortOptions.isNotEmpty ||
        catalog.tags.isNotEmpty ||
        catalog.supportsVipFilter ||
        !catalog.supportsTimeRangeFilter) {
      return true;
    }
    if (catalog.categories.length != 1) return catalog.categories.isNotEmpty;
    final only = catalog.categories.single;
    return only.label != '推荐' ||
        only.order.isNotEmpty ||
        only.defaultOrder.isNotEmpty ||
        only.channelId.isNotEmpty ||
        only.tagQuery.isNotEmpty;
  }

  Future<void> _warmRemoteCategories(VideoDataSource dataSource) async {
    try {
      final fullCatalog = await dataSource.fetchFilterCatalog();
      if (!ref.mounted) return;
      if (fullCatalog != null) {
        if (_hasCustomFilterCatalog(fullCatalog)) {
          ref
              .read(sourceFilterCatalogStoreProvider.notifier)
              .registerPluginCatalog(fullCatalog);
        }
      } else {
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
      }
      final caps = await dataSource.fetchCapabilities();
      if (ref.mounted && caps.defaultCoverHeaders.isNotEmpty) {
        ref
            .read(sourceCoverHeadersProvider.notifier)
            .setSourceHeaders(dataSource.id, caps.defaultCoverHeaders);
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
      clearEntityFilter: true,
      currentPage: 1,
      showHistoryPanel: false,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  /// Activates a structured entity aggregation view navigated from detail chips.
  void applyEntityFilter(VideoEntityFilter filter) {
    final trimmedValue = filter.value.trim();
    if (trimmedValue.isEmpty) return;
    final normalized = VideoEntityFilter(
      kind: filter.kind,
      value: trimmedValue,
      label: filter.label.trim(),
    );
    state = state.copyWith(
      searchQuery: '',
      entityFilter: normalized,
      currentPage: 1,
      showHistoryPanel: false,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  /// Clears the active structured entity aggregation banner and reloads feed.
  void clearEntityFilter() {
    if (state.entityFilter == null) return;
    state = state.copyWith(
      clearEntityFilter: true,
      currentPage: 1,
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

  ({String? order, bool clearOrder, bool fromCategoryDefault})
  _resolveCategoryOrderTransition(
    String nextCategory,
    SourceFilterCatalog catalog,
  ) {
    final defaultOrder = sanitizeRemoteSortOrder(
      catalog.findCategory(nextCategory)?.defaultOrder,
      catalog,
    );
    if (defaultOrder != null) {
      return (order: defaultOrder, clearOrder: false, fromCategoryDefault: true);
    }
    if (state.isRemoteOrderFromCategoryDefault) {
      return (order: null, clearOrder: true, fromCategoryDefault: false);
    }
    return (
      order: state.selectedRemoteOrder,
      clearOrder: false,
      fromCategoryDefault: state.isRemoteOrderFromCategoryDefault,
    );
  }

  void selectCategory(String category) {
    if (state.selectedCategory == category && state.currentPage == 1) return;
    final catalog = ref.read(activeSourceFilterCatalogProvider);
    final orderChange = _resolveCategoryOrderTransition(category, catalog);
    state = state.copyWith(
      selectedCategory: category,
      selectedRemoteOrder: orderChange.order,
      clearSelectedRemoteOrder: orderChange.clearOrder,
      isRemoteOrderFromCategoryDefault: orderChange.fromCategoryDefault,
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
    Map<String, List<String>>? filters,
    required bool includeVip,
    required HomeTimeRange timeRange,
  }) {
    final prevPage = state.currentPage;
    final catalog = ref.read(activeSourceFilterCatalogProvider);
    final nextCategory = category ?? state.selectedCategory;
    final nextTag = tag ?? state.selectedTag;
    final nextFilters = filters != null
        ? sanitizeSelectedFilterGroups(filters, catalog)
        : state.selectedFilters;
    final safeIncludeVip = catalog.supportsVipFilter ? includeVip : true;
    final safeTimeRange =
        catalog.supportsTimeRangeFilter ? timeRange : HomeTimeRange.all;
    final categoryChanged = nextCategory != state.selectedCategory;
    final orderChange = categoryChanged
        ? _resolveCategoryOrderTransition(nextCategory, catalog)
        : (
            order: state.selectedRemoteOrder,
            clearOrder: false,
            fromCategoryDefault: state.isRemoteOrderFromCategoryDefault,
          );
    final serverQueryChanged =
        categoryChanged ||
        nextTag != state.selectedTag ||
        !filterSelectionsEqual(nextFilters, state.selectedFilters) ||
        (safeTimeRange != HomeTimeRange.all) !=
            (state.timeRange != HomeTimeRange.all);

    state = state.copyWith(
      selectedCategory: nextCategory,
      selectedTag: nextTag,
      selectedFilters: nextFilters,
      includeVip: safeIncludeVip,
      timeRange: safeTimeRange,
      selectedRemoteOrder: orderChange.order,
      clearSelectedRemoteOrder: orderChange.clearOrder,
      isRemoteOrderFromCategoryDefault: orderChange.fromCategoryDefault,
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
      isRemoteOrderFromCategoryDefault: false,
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
      isRemoteOrderFromCategoryDefault: false,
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
    final activeSource = ref.read(activeContentSourceProvider);
    final incognito = ref.read(settingsProvider).incognitoMode;
    if (contentKind == ActiveContentSourceKind.article) {
      if (trimmed.isNotEmpty && !incognito) {
        ref.read(searchHistoryProvider.notifier).add(
          trimmed,
          isNsfw: activeSource.isNsfw,
        );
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
      ref.read(searchHistoryProvider.notifier).add(
        trimmed,
        isNsfw: activeSource.isNsfw,
      );
    }
    state = state.copyWith(
      searchQuery: trimmed,
      clearEntityFilter: trimmed.isNotEmpty,
      currentPage: 1,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
    return const HomeSearchOutcome(action: HomeSearchAction.appliedSearch);
  }
}

final homeFeedProvider = NotifierProvider<HomeFeedNotifier, HomeFeedState>(
  HomeFeedNotifier.new,
);
