part of 'home_feed_notifier.dart';

/// Query-entry transitions for [HomeFeedNotifier]: section `moreQuery`,
/// external route query, entity filter, search text, and history panel.
/// Section exit and snapshot restore stay in `_HomeFeedControls`.
mixin _HomeFeedQueryControls on Notifier<HomeFeedState> {
  /// Entity aggregation waiting for its target source to become active.
  /// The source-switch listener consumes it instead of restoring that
  /// source's browsing snapshot and clearing the entity filter.
  VideoEntityFilter? _pendingEntityFilter;
  String _pendingEntitySourceId = '';

  Future<void> refreshLiveFeed({
    int direction = 1,
    int? restorePageOnBackwardEmpty,
    List<VideoItem>? restoreRawOnBackwardEmpty,
  });

  /// Transitions from a `HomeHorizontalRailSection`'s `moreQuery` into a paginated `getFeed`.
  ///
  /// [sectionTitle] records the originating section so the sub-view can
  /// show its title bar and exit back to the cached initial sections.
  void applyFeedQuery(FeedQuery query, {String? sectionTitle}) {
    final catalog = ref.read(activeSourceFilterCatalogProvider);
    var nextCategory = state.selectedCategory;
    if (query.category.trim().isNotEmpty) {
      final matched = catalog.categories.where(
        (c) => c.value == query.category.trim() || c.label == query.category.trim(),
      ).firstOrNull;
      nextCategory = matched?.label ?? query.category.trim();
    }
    final nextSort = sanitizeRemoteSortOrder(query.sort, catalog);
    final rawFilters = <String, List<String>>{};
    for (final entry in query.filters.entries) {
      if (entry.value is String && (entry.value as String).trim().isNotEmpty) {
        rawFilters[entry.key] = [(entry.value as String).trim()];
      } else if (entry.value is List) {
        rawFilters[entry.key] = [
          for (final v in entry.value as List)
            if (v.toString().trim().isNotEmpty) v.toString().trim(),
        ];
      }
    }
    final trimmedTitle = sectionTitle?.trim() ?? '';
    state = state.copyWith(
      selectedCategory: nextCategory,
      searchQuery: query.keyword.trim(),
      selectedFilters: sanitizeSelectedFilterGroups(rawFilters, catalog),
      entityFilter: query.entityFilter,
      clearEntityFilter: query.entityFilter == null,
      entityKeywordFallback: false,
      selectedRemoteOrder: nextSort,
      clearSelectedRemoteOrder: nextSort == null,
      isRemoteOrderFromCategoryDefault: false,
      homeSections: const [],
      cachedHomeSections: state.homeSections.isNotEmpty
          ? state.homeSections
          : state.cachedHomeSections,
      activeSectionTitle: trimmedTitle.isEmpty ? null : trimmedTitle,
      clearActiveSectionTitle: trimmedTitle.isEmpty,
      currentPage: 1,
      showHistoryPanel: false,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  /// Applies an external route query parameter without touching search history.
  void applyExternalQuery(String rawQuery) {
    if (rawQuery.isEmpty) return;
    state = state.copyWith(
      searchQuery: rawQuery,
      clearActiveSectionTitle: true,
      clearEntityFilter: true,
      entityKeywordFallback: false,
      homeSections: const [],
      currentPage: 1,
      showHistoryPanel: false,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  /// Clean aggregation state against the target source's [catalog]:
  /// residual category, filters, sort and time must not AND into it.
  void _applyCleanEntityState(
    VideoEntityFilter filter,
    SourceFilterCatalog catalog,
  ) {
    state = state.copyWith(
      searchQuery: '',
      clearActiveSectionTitle: true,
      selectedCategory: catalog.defaultCategory,
      selectedFilters: const {},
      timeRange: HomeTimeRange.all,
      sortDimension: HomeSortDimension.views,
      sortDirection: HomeSortDirection.desc,
      hasUserAppliedSort: false,
      clearSelectedRemoteOrder: true,
      isRemoteOrderFromCategoryDefault: false,
      entityFilter: filter,
      entityKeywordFallback: false,
      homeSections: const [],
      cachedHomeSections: const [],
      currentPage: 1,
      showHistoryPanel: false,
      canContinueProbeForward: false,
      probeLastPage: 0,
    );
  }

  bool _consumePendingEntityFilter(String sourceId, SourceFilterCatalog catalog) {
    final pending = _pendingEntityFilter;
    if (pending == null || _pendingEntitySourceId != sourceId) return false;
    _pendingEntityFilter = null;
    _pendingEntitySourceId = '';
    _applyCleanEntityState(pending, catalog);
    return true;
  }

  /// Activates entity aggregation from detail chips; [sourceId] switches
  /// the active source first so the query and its keyword fallback run
  /// on the detail video's source, never the previously shown one.
  void applyEntityFilter(VideoEntityFilter filter, {String sourceId = ''}) {
    final trimmedValue = filter.value.trim();
    if (trimmedValue.isEmpty) return;
    final normalized = VideoEntityFilter(
      kind: filter.kind.trim(),
      value: trimmedValue,
      label: filter.label.trim(),
      title: filter.title.trim(),
    );
    final targetSourceId = sourceId.trim();
    final activeSourceId = ref.read(activeDataSourceProvider)?.id ?? '';
    if (targetSourceId.isNotEmpty && targetSourceId != activeSourceId) {
      final target =
          ref.read(dataSourceRegistryProvider).findById(targetSourceId);
      if (target != null) {
        _pendingEntityFilter = normalized;
        _pendingEntitySourceId = targetSourceId;
        ref.read(settingsProvider.notifier).setActiveSourceId(targetSourceId);
        // Rebuild the active-source chain now; the switch listener
        // consumes the pending aggregation and refreshes exactly once.
        final switched = ref.read(activeDataSourceProvider);
        if (_pendingEntityFilter == null) return;
        final catalog =
            ref.read(sourceFilterCatalogStoreProvider)[targetSourceId] ??
            target.defaultFilterCatalog;
        if (switched?.id == targetSourceId) {
          _pendingEntityFilter = null;
          _pendingEntitySourceId = '';
          _applyCleanEntityState(normalized, catalog);
          if (ref.read(liveNetworkModeProvider)) {
            unawaited(refreshLiveFeed());
          }
        } else {
          // Target cannot become active yet: show the clean aggregation
          // state, keep it pending, and never query the wrong source.
          _applyCleanEntityState(normalized, catalog);
        }
        return;
      }
      // Unregistered target source: show the aggregation state without
      // querying the currently shown (wrong) source.
      _pendingEntityFilter = normalized;
      _pendingEntitySourceId = targetSourceId;
      _applyCleanEntityState(
        normalized,
        ref.read(sourceFilterCatalogStoreProvider)[targetSourceId] ??
            defaultFilterCatalogForSource(targetSourceId),
      );
      return;
    }
    _applyCleanEntityState(
      normalized,
      ref.read(activeSourceFilterCatalogProvider),
    );
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  /// Clears the active structured entity aggregation banner and reloads feed.
  void clearEntityFilter() {
    _pendingEntityFilter = null;
    _pendingEntitySourceId = '';
    if (state.entityFilter == null) return;
    state = state.copyWith(
      // A keyword fallback put the entity label in the search box; leaving
      // the aggregation must not leave that search behind.
      searchQuery: state.entityKeywordFallback ? '' : state.searchQuery,
      clearEntityFilter: true,
      entityKeywordFallback: false,
      homeSections: const [],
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
      clearActiveSectionTitle: true,
      homeSections: const [],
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
}
