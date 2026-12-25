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

part 'home_feed_controls.dart';
part 'home_feed_query_controls.dart';

/// Manages Home feed query filters, controlled sections, pagination, ciphers,
/// and live/offline load status.
class HomeFeedNotifier extends Notifier<HomeFeedState>
    with _HomeFeedControls, _HomeFeedQueryControls {
  RequestCancelToken? _activeCancelToken;
  @override
  List<VideoItem> _rawRemoteItems = const [];
  String _rawSourceId = '';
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
            state = state.copyWith(
              status: HomeFeedStatus.dataSourceDisabled,
              clearErrorMessage: true,
            );
          }
        } else {
          state = state.copyWith(
            status: HomeFeedStatus.ready,
            clearErrorMessage: true,
          );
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
          // Cross-source entity aggregation: clean entity state on the
          // target source replaces its browsing snapshot restore, so the
          // entity query and keyword fallback run on that source.
          if (_consumePendingEntityFilter(next.id, _catalogFor(next))) {
            unawaited(refreshLiveFeed());
            return;
          }
          final restored = (_perSourceFilters[next.id] ?? const SourceScopedFilterSnapshot())
              .sanitizeFor(_catalogFor(next));
          state = state.copyWith(
            selectedCategory: restored.category,
            selectedFilters: restored.selectedFilters,
            clearEntityFilter: true,
            entityKeywordFallback: false,
            timeRange: restored.timeRange,
            selectedRemoteOrder: restored.remoteOrder,
            clearSelectedRemoteOrder: restored.remoteOrder == null,
            isRemoteOrderFromCategoryDefault: false,
            homeSections: const [],
            cachedHomeSections: const [],
            clearActiveSectionTitle: true,
            currentPage: 1,
            isLoadingMore: false,
            canContinueProbeForward: false,
            probeLastPage: 0,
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
              homeSections: const [],
              cachedHomeSections: const [],
              clearActiveSectionTitle: true,
              currentPage: 1,
              isLoadingMore: false,
              canContinueProbeForward: false,
              probeLastPage: 0,
              clearErrorMessage: true,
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
        final nextSections = state.homeSections.isNotEmpty
            ? filterHomeSections(state.homeSections, _filterRemoteItems)
            : const <HomeSection>[];
        state = state.copyWith(
          homeSections: nextSections,
          cachedHomeSections: state.cachedHomeSections.isNotEmpty
              ? filterHomeSections(state.cachedHomeSections, _filterRemoteItems)
              : state.cachedHomeSections,
          remoteItems: _filterRemoteItems(sfwRaw),
        );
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
      status: HomeFeedStatus.dataSourceDisabled,
      clearSelectedRemoteOrder: true,
      homeSections: const [],
      cachedHomeSections: const [],
      clearActiveSectionTitle: true,
      isLoadingMore: false,
      clearLoadingHint: true,
      clearLoadingMoreHint: true,
      clearErrorMessage: true,
    );
  }

  @override
  void _cancelActiveRequest() {
    _activeCancelToken?.cancel('Cancelled superseded feed request');
    _activeCancelToken = null;
  }

  @override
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
        !catalog.supportsTimeRangeFilter) {
      return true;
    }
    if (catalog.categories.length != 1) return catalog.categories.isNotEmpty;
    final only = catalog.categories.single;
    return only.label != '推荐' ||
        only.value.isNotEmpty ||
        only.defaultOrder.isNotEmpty;
  }

  Future<void> _warmRemoteCategories(VideoDataSource dataSource) async {
    try {
      final fullCatalog = await dataSource.fetchFilterCatalog();
      if (!ref.mounted) return;
      if (fullCatalog != null && _hasCustomFilterCatalog(fullCatalog)) {
        ref
            .read(sourceFilterCatalogStoreProvider.notifier)
            .registerPluginCatalog(fullCatalog);
      }
      final caps = await dataSource.fetchCapabilities();
      if (ref.mounted && caps.defaultCoverHeaders.isNotEmpty) {
        ref
            .read(sourceCoverHeadersProvider.notifier)
            .setSourceHeaders(dataSource.id, caps.defaultCoverHeaders);
      }
    } catch (e) {
      if (ref.mounted) {
        ref.read(logsProvider.notifier).warn(
          'HomeFeed',
          'warmCategories failed: ${formatLogFields({'sourceId': dataSource.id, 'errorType': e.runtimeType, 'error': e})}',
        );
      }
    }
  }

  /// Fetches live feed from [activeDataSourceProvider] when live mode is active.
  @override
  Future<void> refreshLiveFeed({
    int direction = 1,
    int? restorePageOnBackwardEmpty,
    List<VideoItem>? restoreRawOnBackwardEmpty,
  }) async {
    if (!ref.mounted || !ref.read(liveNetworkModeProvider)) return;
    final dataSource = ref.read(activeDataSourceProvider);
    if (dataSource == null) {
      _setSourceDisabled();
      return;
    }

    _cancelActiveRequest();
    final token = RequestCancelToken();
    _activeCancelToken = token;
    final catalog = ref.read(activeSourceFilterCatalogProvider);
    final config = ref.read(homeFeedProbeConfigProvider);
    final watch = Stopwatch()..start();
    final reqParams = resolveRemoteFeedQueryParams(state, catalog);
    final reqPage = state.currentPage;
    state = state.copyWith(
      status: HomeFeedStatus.loading,
      isLoadingMore: false,
      canContinueProbeForward: false,
      clearLoadingHint: true,
      clearLoadingMoreHint: true,
      clearErrorMessage: true,
    );

    if (_warmedCategorySources.add(dataSource.id)) {
      unawaited(_warmRemoteCategories(dataSource));
    }

    try {
      final outcome = await executeSmartHomeFeedFetch(
        dataSource: dataSource,
        state: state,
        catalog: catalog,
        config: config,
        cancelToken: token,
        direction: direction,
        filterItems: (raw) =>
            _filterRemoteItems(raw, sourceIdOverride: dataSource.id),
        onHintChanged: (hint) {
          if (ref.mounted && !token.isCancelled) {
            state = state.copyWith(loadingHint: hint);
          }
        },
        restorePageOnBackwardEmpty: restorePageOnBackwardEmpty,
        restoreRawOnBackwardEmpty: restoreRawOnBackwardEmpty,
      );
      if (!ref.mounted || token.isCancelled) return;
      watch.stop();

      _rawSourceId = dataSource.id;
      _rawRemoteItems = List<VideoItem>.unmodifiable(outcome.rawItems);
      if (outcome.rawItems.isNotEmpty) {
        ref.read(remoteVideosCacheProvider.notifier).putAll(outcome.rawItems);
        recordHomeSourceMetadata(
          ref,
          dataSource,
          outcome.rawItems,
          warmLinesIfMissing: outcome.warmLines,
        );
      }
      ref.read(logsProvider.notifier).info(
        'HomeFeed',
        formatHomeFeedLoadSummary(
          action: outcome.homeSections.isNotEmpty
              ? 'homeSections'
              : (state.searchQuery.trim().isNotEmpty ? 'search' : 'load'),
          sourceId: dataSource.id,
          category: state.selectedCategory,
          sort: reqParams.sort,
          page: outcome.landedPage,
          items: outcome.filteredItems.length,
          elapsedMs: watch.elapsedMilliseconds,
        ),
      );
      state = state.copyWith(
        status: HomeFeedStatus.ready,
        searchQuery: outcome.entityKeywordFallbackKeyword ?? state.searchQuery,
        entityKeywordFallback:
            outcome.entityKeywordFallbackKeyword != null ||
            state.entityKeywordFallback,
        currentPage: outcome.landedPage,
        homeSections: outcome.homeSections,
        cachedHomeSections:
            outcome.homeSections.isNotEmpty && !state.hasActiveHomeSubView
            ? outcome.homeSections
            : state.cachedHomeSections,
        remoteItems: outcome.filteredItems,
        remoteTotalCount: outcome.totalCount,
        remotePageSize: outcome.pageSize,
        hasMoreRemote: outcome.hasMore,
        isLoadingMore: false,
        canContinueProbeForward: outcome.canContinueProbeForward,
        probeLastPage: outcome.probeLastPage,
        skipNoticeMessage: outcome.skipNoticeMessage,
        skipNoticeSeq: outcome.skipNoticeMessage != null
            ? state.skipNoticeSeq + 1
            : state.skipNoticeSeq,
        clearLoadingHint: true,
        clearLoadingMoreHint: true,
        clearErrorMessage: true,
      );
    } on CloudflareChallengeException catch (e) {
      if (!ref.mounted || token.isCancelled) return;
      ref.read(logsProvider.notifier).warn(
        'HomeFeed',
        'challengeRequired: ${formatLogFields({'sourceId': dataSource.id, 'category': state.selectedCategory, 'sort': reqParams.sort, 'page': reqPage, 'elapsedMs': watch.elapsedMilliseconds, 'errorType': e.runtimeType})}',
      );
      state = state.copyWith(
        status: HomeFeedStatus.error,
        isLoadingMore: false,
        clearLoadingHint: true,
        errorMessage: e.message,
        challengeSourceId: e.sourceId,
        challengeUrl: e.targetUrl,
        challengeAllowedDomains: e.allowedDomains,
      );
    } catch (e) {
      if (isRequestCancelledError(e) || !ref.mounted || token.isCancelled) return;
      ref.read(logsProvider.notifier).warn(
        'HomeFeed',
        'loadFailed: ${formatLogFields({'sourceId': dataSource.id, 'category': state.selectedCategory, 'sort': reqParams.sort, 'page': reqPage, 'errorCategory': classifyHomeFeedError(e), 'errorType': e.runtimeType, 'elapsedMs': watch.elapsedMilliseconds, 'error': e})}',
      );
      state = state.copyWith(
        status: HomeFeedStatus.error,
        isLoadingMore: false,
        clearLoadingHint: true,
        errorMessage: formatHomeRemoteErrorMessage(e),
      );
    }
  }

  /// Continues forward boundary probing from [probeLastPage] when capped earlier.
  Future<void> continueForwardProbe() async {
    if (!ref.mounted ||
        !ref.read(liveNetworkModeProvider) ||
        !state.canContinueProbeForward) {
      return;
    }
    final nextStart =
        (state.probeLastPage > 0 ? state.probeLastPage : state.currentPage) + 1;
    state = state.copyWith(
      currentPage: nextStart,
      canContinueProbeForward: false,
    );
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
    final reqParams = resolveRemoteFeedQueryParams(state, catalog);
    state = state.copyWith(
      isLoadingMore: true,
      loadingMoreHint: '正在加载更多视频...',
    );

    try {
      final outcome = await executeSmartHomeLoadMore(
        dataSource: dataSource,
        state: state,
        catalog: catalog,
        config: config,
        cancelToken: token,
        existingRawItems: _rawRemoteItems,
        nextPage: nextPage,
        filterItems: (raw) =>
            _filterRemoteItems(raw, sourceIdOverride: dataSource.id),
        onHintChanged: (hint) {
          if (ref.mounted && !token.isCancelled) {
            state = state.copyWith(loadingMoreHint: hint);
          }
        },
      );
      if (!ref.mounted || token.isCancelled) return;
      watch.stop();
      _rawSourceId = dataSource.id;
      _rawRemoteItems = outcome.combinedRaw;
      if (outcome.newlyAddedRaw.isNotEmpty) {
        ref.read(remoteVideosCacheProvider.notifier).putAll(outcome.newlyAddedRaw);
        recordHomeSourceMetadata(
          ref,
          dataSource,
          outcome.newlyAddedRaw,
          warmLinesIfMissing: false,
        );
      }
      ref.read(logsProvider.notifier).info(
        'HomeFeed',
        formatHomeFeedLoadSummary(
          action: 'loadMore',
          sourceId: dataSource.id,
          category: state.selectedCategory,
          sort: reqParams.sort,
          page: outcome.landedPage,
          items: outcome.newlyAddedRaw.length,
          elapsedMs: watch.elapsedMilliseconds,
        ),
      );
      final newlyFiltered = _filterRemoteItems(
        outcome.newlyAddedRaw,
        sourceIdOverride: dataSource.id,
      );
      final updatedSections = state.homeSections.isNotEmpty
          ? appendItemsToTrailingGridSection(
              state.homeSections,
              newlyFiltered,
              hasMore: outcome.hasMore,
            )
          : state.homeSections;
      state = state.copyWith(
        currentPage: outcome.landedPage,
        homeSections: updatedSections,
        remoteItems: outcome.filteredItems,
        remoteTotalCount: outcome.totalCount,
        remotePageSize: outcome.pageSize,
        hasMoreRemote: outcome.hasMore,
        isLoadingMore: false,
        clearLoadingMoreHint: true,
      );
    } catch (e) {
      if (!ref.mounted || token.isCancelled) return;
      ref.read(logsProvider.notifier).warn(
        'HomeFeed',
        'loadMoreFailed: ${formatLogFields({'sourceId': dataSource.id, 'category': state.selectedCategory, 'sort': reqParams.sort, 'page': nextPage, 'errorCategory': classifyHomeFeedError(e), 'errorType': e.runtimeType, 'elapsedMs': watch.elapsedMilliseconds})}',
      );
      state = state.copyWith(isLoadingMore: false, clearLoadingMoreHint: true);
    }
  }
}

final homeFeedProvider = NotifierProvider<HomeFeedNotifier, HomeFeedState>(
  HomeFeedNotifier.new,
);
