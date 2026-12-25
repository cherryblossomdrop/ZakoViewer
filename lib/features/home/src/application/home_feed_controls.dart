part of 'home_feed_notifier.dart';

/// Filter, sort, pagination, and search-submission actions for [HomeFeedNotifier].
mixin _HomeFeedControls on Notifier<HomeFeedState> {
  List<VideoItem> get _rawRemoteItems;
  set _rawRemoteItems(List<VideoItem> value);

  void _cancelActiveRequest();

  /// Exits a section `moreQuery` sub-view back to the initial Home sections.
  ///
  /// Clears every condition the `moreQuery` brought in (category, keyword,
  /// filters, entity, time range and sort). When a sections snapshot is
  /// cached it is restored immediately with no reload; otherwise the
  /// default feed is refetched, which re-enters `getHomeSections`.
  void exitHomeSection() {
    if (!state.hasActiveHomeSubView) return;
    _cancelActiveRequest();
    final catalog = ref.read(activeSourceFilterCatalogProvider);
    final snapshot = state.cachedHomeSections;
    final hasSnapshot = snapshot.isNotEmpty;
    final trailingGrid = snapshot.whereType<HomeGridSection>().lastOrNull;
    final restoredItems = hasSnapshot
        ? List<VideoItem>.unmodifiable(trailingGrid?.items ?? const [])
        : const <VideoItem>[];
    _rawRemoteItems = restoredItems;
    state = state.copyWith(
      clearActiveSectionTitle: true,
      searchQuery: '',
      selectedCategory: catalog.defaultCategory,
      selectedFilters: const {},
      clearEntityFilter: true,
      entityKeywordFallback: false,
      timeRange: HomeTimeRange.all,
      sortDimension: HomeSortDimension.views,
      sortDirection: HomeSortDirection.desc,
      hasUserAppliedSort: false,
      clearSelectedRemoteOrder: true,
      isRemoteOrderFromCategoryDefault: false,
      homeSections: hasSnapshot ? snapshot : const [],
      remoteItems: restoredItems,
      remoteTotalCount: hasSnapshot ? restoredItems.length : 0,
      hasMoreRemote: hasSnapshot ? (trailingGrid?.hasMore ?? false) : false,
      currentPage: 1,
      showHistoryPanel: false,
      status: hasSnapshot ? HomeFeedStatus.ready : state.status,
      isLoadingMore: false,
      canContinueProbeForward: false,
      probeLastPage: 0,
      clearErrorMessage: true,
      clearLoadingHint: true,
      clearLoadingMoreHint: true,
    );
    if (!hasSnapshot && ref.read(liveNetworkModeProvider)) {
      unawaited(refreshLiveFeed());
    }
  }

  Future<void> refreshLiveFeed({
    int direction = 1,
    int? restorePageOnBackwardEmpty,
    List<VideoItem>? restoreRawOnBackwardEmpty,
  });

  List<VideoItem> _filterRemoteItems(List<VideoItem> raw);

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
    final catalog = ref.read(activeSourceFilterCatalogProvider);
    // Tapping the default first category (even when already selected)
    // inside a section sub-view exits back to the initial Home sections.
    if (state.hasActiveHomeSubView && category == catalog.defaultCategory) {
      exitHomeSection();
      return;
    }
    if (state.selectedCategory == category && state.currentPage == 1) return;
    final orderChange = _resolveCategoryOrderTransition(category, catalog);
    state = state.copyWith(
      clearActiveSectionTitle: true,
      entityKeywordFallback: false,
      selectedCategory: category,
      selectedRemoteOrder: orderChange.order,
      clearSelectedRemoteOrder: orderChange.clearOrder,
      isRemoteOrderFromCategoryDefault: orderChange.fromCategoryDefault,
      homeSections: const [],
      currentPage: 1,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  void applyFilter({
    String? category,
    Map<String, List<String>>? filters,
    required HomeTimeRange timeRange,
  }) {
    final prevPage = state.currentPage;
    final catalog = ref.read(activeSourceFilterCatalogProvider);
    final nextCategory = category ?? state.selectedCategory;
    final nextFilters = filters != null
        ? sanitizeSelectedFilterGroups(filters, catalog)
        : state.selectedFilters;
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
        !filterSelectionsEqual(nextFilters, state.selectedFilters) ||
        (safeTimeRange != HomeTimeRange.all) !=
            (state.timeRange != HomeTimeRange.all);

    state = state.copyWith(
      entityKeywordFallback: false,
      selectedCategory: nextCategory,
      selectedFilters: nextFilters,
      timeRange: safeTimeRange,
      selectedRemoteOrder: orderChange.order,
      clearSelectedRemoteOrder: orderChange.clearOrder,
      isRemoteOrderFromCategoryDefault: orderChange.fromCategoryDefault,
      homeSections: const [],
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
      entityKeywordFallback: false,
      sortDimension: dimension,
      sortDirection: direction,
      hasUserAppliedSort: true,
      clearSelectedRemoteOrder: true,
      isRemoteOrderFromCategoryDefault: false,
      homeSections: const [],
      currentPage: 1,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  /// Applies a plugin-declared dynamic sort value without direction suffix.
  void applyRemoteSort(String? orderValue) {
    final safeOrder = sanitizeRemoteSortOrder(
      orderValue,
      ref.read(activeSourceFilterCatalogProvider),
    );
    state = state.copyWith(
      entityKeywordFallback: false,
      selectedRemoteOrder: safeOrder,
      clearSelectedRemoteOrder: safeOrder == null,
      isRemoteOrderFromCategoryDefault: false,
      homeSections: const [],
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
        (state.homeSections.isNotEmpty ||
            state.currentPage > 1 ||
            _rawRemoteItems.length > state.remotePageSize ||
            state.canContinueProbeForward ||
            (state.remoteItems.isEmpty && state.hasMoreRemote));
    state = state.copyWith(
      isPaginatedMode: nextPaginated,
      homeSections: const [],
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
      homeSections: const [],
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
      clearActiveSectionTitle: true,
      clearEntityFilter: trimmed.isNotEmpty,
      entityKeywordFallback: false,
      homeSections: const [],
      currentPage: 1,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
    return const HomeSearchOutcome(action: HomeSearchAction.appliedSearch);
  }
}
