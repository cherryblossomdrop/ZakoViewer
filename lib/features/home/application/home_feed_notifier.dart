import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_settings_state.dart';
import '../../../core/logger/zako_logger.dart';
import '../../../core/platform/platform_providers.dart';
import '../../../core/search/search_query_parser.dart';
import '../../../core/share/share_cipher_codec.dart';
import '../../../core/webview/web_challenge_models.dart';
import '../../../data/models/video_models.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/library_notifiers.dart';
import '../../../data/source/source_filter_catalog.dart';
import '../../../data/source/video_data_source.dart';
import '../../news/application/msn_news_notifier.dart';
import 'home_feed_filter_helper.dart';
import 'home_feed_remote_helper.dart';

export 'home_feed_filter_helper.dart';

/// Manages Home feed query filters, pagination, ciphers, and live/offline load status.
class HomeFeedNotifier extends Notifier<HomeFeedState> {
  CancelToken? _activeCancelToken;
  List<VideoItem> _rawRemoteItems = const [];
  String _rawSourceId = 'cosav';
  bool _rawFromRecommend = false;
  bool _cosCategoriesRequested = false;
  final Map<String, SourceScopedFilterSnapshot> _perSourceFilters = {};

  @override
  HomeFeedState build() {
    ref.onDispose(_cancelActiveRequest);

    final liveMode = ref.watch(liveNetworkModeProvider);
    final cosAvEnabled = ref.read(settingsProvider).cosAvEnabled;
    if (!liveMode) {
      ref.listen<bool>(settingsProvider.select((s) => s.cosAvEnabled), (
        prev,
        next,
      ) {
        if (prev == next) return;
        if (!next) {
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
      ref.listen<VideoDataSource?>(activeDataSourceProvider, (prev, next) {
        if (next == null) {
          _cancelActiveRequest();
          state = state.copyWith(
            status: HomeFeedStatus.dataSourceDisabled,
            isLoadingMore: false,
            clearErrorMessage: true,
          );
        } else if (prev?.id != next.id) {
          if (prev != null) {
            _perSourceFilters[prev.id] =
                SourceScopedFilterSnapshot.fromState(state);
          }
          final store = ref.read(sourceFilterCatalogStoreProvider);
          final targetCatalog =
              store[next.id] ??
              (next.id == 'javguru'
                  ? kDefaultJavGuruFilterCatalog
                  : kDefaultCosAvFilterCatalog);
          final restored =
              (_perSourceFilters[next.id] ?? const SourceScopedFilterSnapshot())
                  .sanitizeFor(targetCatalog);
          state = state.copyWith(
            selectedCategory: restored.category,
            selectedTag: restored.tag,
            includeVip: restored.includeVip,
            timeRange: restored.timeRange,
            currentPage: 1,
            isLoadingMore: false,
          );
          unawaited(refreshLiveFeed());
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
      status: (requiresActivation && !cosAvEnabled)
          ? HomeFeedStatus.dataSourceDisabled
          : HomeFeedStatus.ready,
    );
  }

  void _cancelActiveRequest() {
    _activeCancelToken?.cancel('Cancelled superseded feed request');
    _activeCancelToken = null;
  }

  List<VideoItem> _filterRemoteItems(List<VideoItem> raw) {
    final supportsVip = ref.read(activeSourceFilterCatalogProvider).supportsVipFilter;
    return List<VideoItem>.unmodifiable(
      filterAndSortRemoteHomeVideos(
        remoteItems: raw,
        searchQuery: state.searchQuery,
        sourceId: _rawSourceId,
        includeVip: state.includeVip,
        supportsVipFilter: supportsVip,
        timeRange: state.timeRange,
        sortDimension: state.sortDimension,
        sortDirection: state.sortDirection,
        applyClientSort: state.hasUserAppliedSort,
      ),
    );
  }

  Future<void> _warmCosAvCategories() async {
    try {
      final cats = await ref.read(cosApiClientProvider).getVideoCategories();
      if (ref.mounted && cats.isNotEmpty) {
        ref
            .read(sourceFilterCatalogStoreProvider.notifier)
            .mergeCosAvCategories(cats);
      }
    } catch (_) {}
  }

  /// Fetches live feed from [activeDataSourceProvider] when live mode is active.
  Future<void> refreshLiveFeed() async {
    if (!ref.mounted || !ref.read(liveNetworkModeProvider)) return;
    final dataSource = ref.read(activeDataSourceProvider);
    if (dataSource == null) {
      state = state.copyWith(
        status: HomeFeedStatus.dataSourceDisabled,
        isLoadingMore: false,
        clearErrorMessage: true,
      );
      return;
    }

    _cancelActiveRequest();
    final token = CancelToken();
    _activeCancelToken = token;
    state = state.copyWith(
      status: HomeFeedStatus.loading,
      isLoadingMore: false,
      clearErrorMessage: true,
    );

    if (dataSource.id == 'cosav' && !_cosCategoriesRequested) {
      _cosCategoriesRequested = true;
      unawaited(_warmCosAvCategories());
    }

    try {
      final fetched = await fetchHomeRemoteFeed(
        dataSource: dataSource,
        state: state,
        catalog: ref.read(activeSourceFilterCatalogProvider),
        cancelToken: token,
      );
      if (!ref.mounted || token.isCancelled) return;
      _rawFromRecommend = fetched.fromRecommend;
      _rawSourceId = dataSource.id;
      _rawRemoteItems = List<VideoItem>.unmodifiable(fetched.items);
      ref.read(remoteVideosCacheProvider.notifier).putAll(fetched.items);
      recordHomeSourceMetadata(ref, dataSource, fetched.items);
      state = state.copyWith(
        status: HomeFeedStatus.ready,
        remoteItems: _filterRemoteItems(_rawRemoteItems),
        remoteTotalCount: fetched.totalCount,
        remotePageSize: fetched.pageSize,
        hasMoreRemote: fetched.hasMore,
        isLoadingMore: false,
        clearErrorMessage: true,
      );
    } on CloudflareChallengeException catch (e) {
      if (!ref.mounted || token.isCancelled) return;
      state = state.copyWith(
        status: HomeFeedStatus.error,
        isLoadingMore: false,
        errorMessage: e.message,
        challengeSourceId: e.sourceId,
        challengeUrl: e.targetUrl,
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e) || !ref.mounted) return;
      state = state.copyWith(
        status: HomeFeedStatus.error,
        isLoadingMore: false,
        errorMessage: formatHomeRemoteErrorMessage(e),
      );
    } catch (e) {
      if (!ref.mounted || token.isCancelled) return;
      state = state.copyWith(
        status: HomeFeedStatus.error,
        isLoadingMore: false,
        errorMessage: formatHomeRemoteErrorMessage(e),
      );
    }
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

    final token = CancelToken();
    _activeCancelToken = token;
    final nextPage = state.currentPage + 1;
    state = state.copyWith(isLoadingMore: true);

    try {
      final fetched = await fetchNextHomeRemotePage(
        dataSource: dataSource,
        state: state,
        catalog: ref.read(activeSourceFilterCatalogProvider),
        existingRawItems: _rawRemoteItems,
        nextPage: nextPage,
        cancelToken: token,
      );
      if (!ref.mounted || token.isCancelled) return;
      final seen = <String>{};
      final combined = <VideoItem>[
        for (final v in [..._rawRemoteItems, ...fetched.items])
          if (seen.add(v.id)) v,
      ];
      _rawSourceId = dataSource.id;
      _rawRemoteItems = List<VideoItem>.unmodifiable(combined);
      if (fetched.items.isNotEmpty) {
        ref.read(remoteVideosCacheProvider.notifier).putAll(fetched.items);
        recordHomeSourceMetadata(
          ref,
          dataSource,
          fetched.items,
          warmLinesIfMissing: false,
        );
      }
      state = state.copyWith(
        currentPage: nextPage,
        remoteItems: _filterRemoteItems(_rawRemoteItems),
        remoteTotalCount: fetched.totalCount,
        remotePageSize: fetched.pageSize,
        hasMoreRemote: fetched.hasMore,
        isLoadingMore: false,
      );
    } catch (_) {
      if (!ref.mounted || token.isCancelled) return;
      state = state.copyWith(isLoadingMore: false);
    }
  }

  /// Applies an external route query parameter without touching search history.
  void applyExternalQuery(String rawQuery) {
    if (rawQuery.isEmpty) return;
    state = state.copyWith(
      searchQuery: rawQuery,
      currentPage: 1,
      showHistoryPanel: false,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  /// Updates live search input text and resets pagination to page 1.
  void setSearchQuery(String query) {
    final wasNonEmpty = state.searchQuery.isNotEmpty;
    if (state.searchQuery == query && state.currentPage == 1) return;
    state = state.copyWith(searchQuery: query, currentPage: 1);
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
    state = state.copyWith(selectedCategory: category, currentPage: 1);
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  /// Selects a tag chip cleanly without mutating [HomeFeedState.searchQuery].
  void selectTag(String tag) {
    if (state.selectedTag == tag && state.currentPage == 1) return;
    state = state.copyWith(selectedTag: tag, currentPage: 1);
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  /// Toggles [tag] on or off without mutating [HomeFeedState.searchQuery].
  void toggleTag(String tag) => selectTag(state.selectedTag == tag ? '' : tag);

  void applyFilter({
    String? category,
    String? tag,
    required bool includeVip,
    required HomeTimeRange timeRange,
  }) {
    final nextCategory = category ?? state.selectedCategory;
    final nextTag = tag ?? state.selectedTag;
    final supportsVip = ref.read(activeSourceFilterCatalogProvider).supportsVipFilter;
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
    );
    if (!ref.read(liveNetworkModeProvider)) return;
    if (serverQueryChanged || _rawRemoteItems.isEmpty || _rawFromRecommend) {
      unawaited(refreshLiveFeed());
    } else {
      state = state.copyWith(remoteItems: _filterRemoteItems(_rawRemoteItems));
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
      currentPage: 1,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  void toggleLayoutMode() {
    final nextPaginated = !state.isPaginatedMode;
    final needsReload =
        ref.read(liveNetworkModeProvider) &&
        (state.currentPage > 1 || _rawRemoteItems.length > state.remotePageSize);
    state = state.copyWith(isPaginatedMode: nextPaginated, currentPage: 1);
    if (needsReload) unawaited(refreshLiveFeed());
  }

  /// Navigates to a 1-based [page] clamped to `[1, totalPages]`.
  void goToPage(int page, {required int totalPages}) {
    final clamped = page.clamp(1, totalPages < 1 ? 1 : totalPages);
    if (state.currentPage == clamped) return;
    state = state.copyWith(currentPage: clamped);
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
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
    final cosAvEnabled = ref.read(settingsProvider).cosAvEnabled;
    if (requiresActivation && !cosAvEnabled) {
      state = state.copyWith(
        status: HomeFeedStatus.dataSourceDisabled,
        clearErrorMessage: true,
      );
      return;
    }
    state = state.copyWith(status: HomeFeedStatus.ready, clearErrorMessage: true);
  }

  /// Evaluates unlock ciphers, share ciphers, or regular search queries.
  HomeSearchOutcome submitSearch(String rawQuery) {
    final trimmed = rawQuery.trim();
    state = state.copyWith(showHistoryPanel: false);

    if (SearchQueryParser.isDataSourceUnlockCipher(trimmed)) {
      final liveMode = ref.read(liveNetworkModeProvider);
      state = state.copyWith(
        searchQuery: '',
        currentPage: 1,
        status: liveMode ? HomeFeedStatus.loading : HomeFeedStatus.ready,
        clearErrorMessage: true,
      );
      ref.read(settingsProvider.notifier).unlockCosAv();
      ref.read(logsProvider.notifier).info('HomeFeed', 'Unlocked CosAV data source via cipher');
      return const HomeSearchOutcome(action: HomeSearchAction.unlockedDataSource);
    }

    final isUnlocked = ref.read(isAppUnlockedProvider);
    final incognito = ref.read(settingsProvider).incognitoMode;
    if (!isUnlocked) {
      if (trimmed.isNotEmpty && !incognito) {
        ref.read(searchHistoryProvider.notifier).add(trimmed);
      }
      ref.read(msnNewsProvider.notifier).setSearchQuery(trimmed);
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
