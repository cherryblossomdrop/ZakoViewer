import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/search/search_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

enum HomeFeedStatus { ready, loading, error, dataSourceDisabled }

enum HomeSearchAction {
  navigateToVideo,
  invalidShareCipher,
  appliedSearch,
}

@immutable
class HomeSearchOutcome {
  const HomeSearchOutcome({required this.action, this.targetVideoId});

  final HomeSearchAction action;
  final String? targetVideoId;
}

/// Immutable query key for [homeFilteredVideosProvider].
@immutable
class HomeFeedQuery {
  const HomeFeedQuery({
    required this.searchQuery,
    required this.selectedCategory,
    required this.timeRange,
    required this.sortDimension,
    required this.sortDirection,
    this.entityFilter,
  });

  final String searchQuery;
  final String selectedCategory;
  final HomeTimeRange timeRange;
  final HomeSortDimension sortDimension;
  final HomeSortDirection sortDirection;
  final VideoEntityFilter? entityFilter;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is HomeFeedQuery &&
          other.searchQuery == searchQuery &&
          other.selectedCategory == selectedCategory &&
          other.timeRange == timeRange &&
          other.sortDimension == sortDimension &&
          other.sortDirection == sortDirection &&
          other.entityFilter == entityFilter);

  @override
  int get hashCode => Object.hash(
    searchQuery,
    selectedCategory,
    timeRange,
    sortDimension,
    sortDirection,
    entityFilter,
  );
}

/// Sanitizes selected multi-group filter values against [catalog.filterGroups].
Map<String, List<String>> sanitizeSelectedFilterGroups(
  Map<String, List<String>> selected,
  SourceFilterCatalog catalog,
) {
  if (selected.isEmpty || catalog.filterGroups.isEmpty) return const {};
  final out = <String, List<String>>{};
  for (final group in catalog.filterGroups) {
    final rawValues = selected[group.id];
    if (rawValues == null || rawValues.isEmpty) continue;
    final clean = <String>[];
    final seen = <String>{};
    for (final raw in rawValues) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty || !group.containsValue(trimmed)) continue;
      if (seen.add(trimmed)) clean.add(trimmed);
      if (!group.multiSelect && clean.isNotEmpty) break;
    }
    if (clean.isNotEmpty) out[group.id] = List<String>.unmodifiable(clean);
  }
  return out.isEmpty ? const {} : Map<String, List<String>>.unmodifiable(out);
}

/// Converts validated filter-group selections into wire format for `getFeed`.
Map<String, Object?> buildRemoteFiltersPayload(
  Map<String, List<String>> selected,
  SourceFilterCatalog catalog,
) {
  if (catalog.filterGroups.isEmpty) return const {};
  final sanitized = sanitizeSelectedFilterGroups(selected, catalog);
  final payload = <String, Object?>{};
  for (final group in catalog.filterGroups) {
    final values = sanitized[group.id];
    if (group.isToggle) {
      if (values != null && values.isNotEmpty) {
        payload[group.id] = group.effectiveOnValue;
      } else if (group.effectiveOffValue.isNotEmpty) {
        payload[group.id] = group.effectiveOffValue;
      }
      continue;
    }
    if (values == null || values.isEmpty) continue;
    payload[group.id] = group.multiSelect ? values : values.first;
  }
  return payload.isEmpty ? const {} : Map<String, Object?>.unmodifiable(payload);
}

/// Deep structural equality helper for filter-group selections.
bool filterSelectionsEqual(
  Map<String, List<String>> a,
  Map<String, List<String>> b,
) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    final other = b[entry.key];
    if (other == null || !listEquals(entry.value, other)) return false;
  }
  return true;
}

/// Source-scoped filter snapshot preserved across data source switches.
@immutable
class SourceScopedFilterSnapshot {
  const SourceScopedFilterSnapshot({
    this.category = '推荐',
    this.timeRange = HomeTimeRange.all,
    this.remoteOrder,
    this.selectedFilters = const {},
  });

  factory SourceScopedFilterSnapshot.fromState(HomeFeedState state) {
    return SourceScopedFilterSnapshot(
      category: state.selectedCategory,
      timeRange: state.timeRange,
      remoteOrder: state.selectedRemoteOrder,
      selectedFilters: state.selectedFilters,
    );
  }

  final String category;
  final HomeTimeRange timeRange;
  final String? remoteOrder;
  final Map<String, List<String>> selectedFilters;

  /// Sanitizes this snapshot against [catalog] so incompatible source options never leak.
  SourceScopedFilterSnapshot sanitizeFor(SourceFilterCatalog catalog) {
    final safeCategory = catalog.containsCategory(category)
        ? category
        : catalog.defaultCategory;
    return SourceScopedFilterSnapshot(
      category: safeCategory,
      timeRange: catalog.supportsTimeRangeFilter ? timeRange : HomeTimeRange.all,
      remoteOrder: sanitizeRemoteSortOrder(remoteOrder, catalog),
      selectedFilters: sanitizeSelectedFilterGroups(selectedFilters, catalog),
    );
  }
}

/// Returns `true` when [orderValue] matches one of [catalog]'s declared sort options.
bool isValidRemoteSortOrder(String? orderValue, SourceFilterCatalog catalog) {
  final trimmed = orderValue?.trim() ?? '';
  if (trimmed.isEmpty || catalog.sortOptions.isEmpty) return false;
  return catalog.sortOptions.any((opt) => opt.value.trim() == trimmed);
}

/// Returns the trimmed [orderValue] if valid for [catalog], otherwise `null`.
String? sanitizeRemoteSortOrder(
  String? orderValue,
  SourceFilterCatalog catalog,
) {
  return isValidRemoteSortOrder(orderValue, catalog)
      ? orderValue!.trim()
      : null;
}

/// Returns `true` when a user-selected sort applies to remote list fetching.
bool hasActiveRemoteSort(HomeFeedState state, SourceFilterCatalog catalog) {
  return catalog.sortOptions.isNotEmpty
      ? isValidRemoteSortOrder(state.selectedRemoteOrder, catalog)
      : state.hasUserAppliedSort;
}

/// Returns `true` when [state] is on the unfiltered default Home page (eligible for `getHomeSections`).
bool isPureHomeDefault(HomeFeedState state, SourceFilterCatalog catalog) {
  return state.activeSectionTitle == null &&
      state.selectedCategory == catalog.defaultCategory &&
      state.selectedFilters.isEmpty &&
      state.entityFilter == null &&
      state.timeRange == HomeTimeRange.all &&
      state.searchQuery.trim().isEmpty &&
      !hasActiveRemoteSort(state, catalog) &&
      state.currentPage == 1;
}

/// Immutable state machine payload for the Home feed screen.
@immutable
class HomeFeedState {
  const HomeFeedState({
    this.searchQuery = '',
    this.selectedCategory = '推荐',
    this.selectedFilters = const {},
    this.entityFilter,
    this.entityKeywordFallback = false,
    this.timeRange = HomeTimeRange.all,
    this.sortDimension = HomeSortDimension.views,
    this.sortDirection = HomeSortDirection.desc,
    this.hasUserAppliedSort = false,
    this.selectedRemoteOrder,
    this.isRemoteOrderFromCategoryDefault = false,
    this.isPaginatedMode = false,
    this.currentPage = 1,
    this.showHistoryPanel = false,
    this.status = HomeFeedStatus.ready,
    this.errorMessage,
    this.challengeSourceId,
    this.challengeUrl,
    this.challengeAllowedDomains = const [],
    this.homeSections = const [],
    this.cachedHomeSections = const [],
    this.activeSectionTitle,
    this.remoteItems = const [],
    this.remoteTotalCount = 0,
    this.remotePageSize = 20,
    this.isLoadingMore = false,
    this.hasMoreRemote = false,
    this.loadingHint,
    this.loadingMoreHint,
    this.canContinueProbeForward = false,
    this.probeLastPage = 0,
    this.skipNoticeMessage,
    this.skipNoticeSeq = 0,
  });

  final String searchQuery;
  final String selectedCategory;
  final Map<String, List<String>> selectedFilters;
  final VideoEntityFilter? entityFilter;

  /// True when an entity aggregation returned an empty first page and the
  /// host fell back to a plain keyword search for the entity label. The
  /// banner keeps showing [entityFilter], but wire queries omit it so
  /// pagination stays on the keyword path that actually returned items.
  final bool entityKeywordFallback;
  final HomeTimeRange timeRange;
  final HomeSortDimension sortDimension;
  final HomeSortDirection sortDirection;
  final bool hasUserAppliedSort;
  final String? selectedRemoteOrder;
  final bool isRemoteOrderFromCategoryDefault;
  final bool isPaginatedMode;
  final int currentPage;
  final bool showHistoryPanel;
  final HomeFeedStatus status;
  final String? errorMessage;
  final String? challengeSourceId;
  final String? challengeUrl;
  final List<String> challengeAllowedDomains;
  final List<HomeSection> homeSections;

  /// Last successfully loaded initial [homeSections], restored instantly
  /// when exiting a section sub-view instead of reloading from scratch.
  final List<HomeSection> cachedHomeSections;

  /// Title of the section whose `moreQuery` sub-view is active, or `null`
  /// on the initial Home sections view.
  final String? activeSectionTitle;
  final List<VideoItem> remoteItems;
  final int remoteTotalCount;
  final int remotePageSize;
  final bool isLoadingMore;
  final bool hasMoreRemote;
  final String? loadingHint;
  final String? loadingMoreHint;
  final bool canContinueProbeForward;
  final int probeLastPage;
  final String? skipNoticeMessage;
  final int skipNoticeSeq;

  bool get isShowingHomeSections => homeSections.isNotEmpty;

  bool get hasActiveHomeSubView => activeSectionTitle != null;

  HomeFeedQuery get query => HomeFeedQuery(
    searchQuery: searchQuery,
    selectedCategory: selectedCategory,
    timeRange: timeRange,
    sortDimension: sortDimension,
    sortDirection: sortDirection,
    entityFilter: entityFilter,
  );

  bool get hasNonDefaultFilter =>
      selectedCategory != '推荐' ||
      selectedFilters.isNotEmpty ||
      timeRange != HomeTimeRange.all;

  bool hasActiveFilter({
    bool supportsTimeRangeFilter = true,
  }) =>
      selectedCategory != '推荐' ||
      selectedFilters.isNotEmpty ||
      (supportsTimeRangeFilter && timeRange != HomeTimeRange.all);

  int activeFilterCountFor(SourceFilterCatalog catalog) {
    var count = 0;
    for (final values in sanitizeSelectedFilterGroups(selectedFilters, catalog).values) {
      count += values.length;
    }
    if (catalog.supportsTimeRangeFilter && timeRange != HomeTimeRange.all) count++;
    return count;
  }

  bool get hasNonDefaultSort =>
      (selectedRemoteOrder != null && selectedRemoteOrder!.trim().isNotEmpty) ||
      hasUserAppliedSort ||
      sortDimension != HomeSortDimension.views ||
      sortDirection != HomeSortDirection.desc;

  HomeFeedState copyWith({
    String? searchQuery,
    String? selectedCategory,
    Map<String, List<String>>? selectedFilters,
    VideoEntityFilter? entityFilter,
    bool clearEntityFilter = false,
    bool? entityKeywordFallback,
    HomeTimeRange? timeRange,
    HomeSortDimension? sortDimension,
    HomeSortDirection? sortDirection,
    bool? hasUserAppliedSort,
    String? selectedRemoteOrder,
    bool clearSelectedRemoteOrder = false,
    bool? isRemoteOrderFromCategoryDefault,
    bool? isPaginatedMode,
    int? currentPage,
    bool? showHistoryPanel,
    HomeFeedStatus? status,
    String? errorMessage,
    bool clearErrorMessage = false,
    String? challengeSourceId,
    String? challengeUrl,
    List<String>? challengeAllowedDomains,
    List<HomeSection>? homeSections,
    List<HomeSection>? cachedHomeSections,
    String? activeSectionTitle,
    bool clearActiveSectionTitle = false,
    List<VideoItem>? remoteItems,
    int? remoteTotalCount,
    int? remotePageSize,
    bool? isLoadingMore,
    bool? hasMoreRemote,
    String? loadingHint,
    bool clearLoadingHint = false,
    String? loadingMoreHint,
    bool clearLoadingMoreHint = false,
    bool? canContinueProbeForward,
    int? probeLastPage,
    String? skipNoticeMessage,
    bool clearSkipNotice = false,
    int? skipNoticeSeq,
  }) {
    return HomeFeedState(
      searchQuery: searchQuery ?? this.searchQuery,
      selectedCategory: selectedCategory ?? this.selectedCategory,
      selectedFilters: selectedFilters ?? this.selectedFilters,
      entityFilter: clearEntityFilter ? null : (entityFilter ?? this.entityFilter),
      entityKeywordFallback: clearEntityFilter
          ? false
          : (entityKeywordFallback ?? this.entityKeywordFallback),
      timeRange: timeRange ?? this.timeRange,
      sortDimension: sortDimension ?? this.sortDimension,
      sortDirection: sortDirection ?? this.sortDirection,
      hasUserAppliedSort: hasUserAppliedSort ?? this.hasUserAppliedSort,
      selectedRemoteOrder: clearSelectedRemoteOrder
          ? null
          : (selectedRemoteOrder ?? this.selectedRemoteOrder),
      isRemoteOrderFromCategoryDefault: clearSelectedRemoteOrder
          ? false
          : (isRemoteOrderFromCategoryDefault ??
              this.isRemoteOrderFromCategoryDefault),
      isPaginatedMode: isPaginatedMode ?? this.isPaginatedMode,
      currentPage: currentPage ?? this.currentPage,
      showHistoryPanel: showHistoryPanel ?? this.showHistoryPanel,
      status: status ?? this.status,
      errorMessage: clearErrorMessage
          ? null
          : (errorMessage ?? this.errorMessage),
      challengeSourceId: clearErrorMessage
          ? null
          : (challengeSourceId ?? this.challengeSourceId),
      challengeUrl: clearErrorMessage
          ? null
          : (challengeUrl ?? this.challengeUrl),
      challengeAllowedDomains: clearErrorMessage
          ? const []
          : (challengeAllowedDomains ?? this.challengeAllowedDomains),
      homeSections: homeSections ?? this.homeSections,
      cachedHomeSections: cachedHomeSections ?? this.cachedHomeSections,
      activeSectionTitle: clearActiveSectionTitle
          ? null
          : (activeSectionTitle ?? this.activeSectionTitle),
      remoteItems: remoteItems ?? this.remoteItems,
      remoteTotalCount: remoteTotalCount ?? this.remoteTotalCount,
      remotePageSize: remotePageSize ?? this.remotePageSize,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      hasMoreRemote: hasMoreRemote ?? this.hasMoreRemote,
      loadingHint: clearLoadingHint ? null : (loadingHint ?? this.loadingHint),
      loadingMoreHint: clearLoadingMoreHint
          ? null
          : (loadingMoreHint ?? this.loadingMoreHint),
      canContinueProbeForward:
          canContinueProbeForward ?? this.canContinueProbeForward,
      probeLastPage: probeLastPage ?? this.probeLastPage,
      skipNoticeMessage: clearSkipNotice
          ? null
          : (skipNoticeMessage ?? this.skipNoticeMessage),
      skipNoticeSeq: skipNoticeSeq ?? this.skipNoticeSeq,
    );
  }
}

/// Resolves clean v2 `getFeed` query parameters.
({
  String keyword,
  String category,
  String sort,
  Map<String, Object?> filters,
  VideoEntityFilter? entityFilter,
})
resolveRemoteFeedQueryParams(
  HomeFeedState state,
  SourceFilterCatalog catalog,
) {
  final trimmed = state.searchQuery.trim();
  final parsed = SearchQueryParser.parse(trimmed);
  final keyword = trimmed.isEmpty
      ? ''
      : (parsed.isCompound
            ? [...parsed.orTerms, ...parsed.andTerms].join(' ')
            : trimmed);

  final catOption = catalog.findCategory(state.selectedCategory);
  final category = catOption?.value.trim() ?? '';
  final dynamicSort = sanitizeRemoteSortOrder(
    state.selectedRemoteOrder,
    catalog,
  );
  final defaultCatSort = catOption?.defaultOrder.trim() ?? '';
  final sort = dynamicSort ?? defaultCatSort;

  return (
    keyword: keyword,
    category: category,
    sort: sort,
    filters: buildRemoteFiltersPayload(state.selectedFilters, catalog),
    // Keyword-fallback aggregations query exactly like a manual search:
    // the entity stays in state for the banner but leaves the wire.
    entityFilter: state.entityKeywordFallback ? null : state.entityFilter,
  );
}

/// Filters and sorts offline [catalog] using compound boolean search query semantics.
List<VideoItem> filterAndSortHomeVideos({
  required List<VideoItem> catalog,
  required String searchQuery,
  required String selectedCategory,
  required HomeTimeRange timeRange,
  required HomeSortDimension sortDimension,
  required HomeSortDirection sortDirection,
  VideoEntityFilter? entityFilter,
}) {
  final parsed = SearchQueryParser.parse(searchQuery);
  final entityValueLower = entityFilter?.value.trim().toLowerCase() ?? '';
  final filtered = catalog.where((item) {
    if (entityFilter != null && entityValueLower.isNotEmpty) {
      final matchedChip = item.sections
          .whereType<DetailChipsSection>()
          .expand((s) => s.items)
          .any(
            (c) =>
                (c.kind.trim().toLowerCase() ==
                        entityFilter.kind.trim().toLowerCase() ||
                    entityFilter.kind.trim().isEmpty) &&
                (c.value.trim().toLowerCase() == entityValueLower ||
                    c.label.trim().toLowerCase() == entityValueLower),
          );
      final matchedText =
          item.subtitle.toLowerCase().contains(entityValueLower) ||
          item.badges.any((b) => b.toLowerCase().contains(entityValueLower));
      if (!matchedChip && !matchedText) return false;
    }
    return parsed.matchesFields(item.searchableFields);
  }).toList();

  sortHomeVideoItems(filtered, sortDimension, sortDirection);
  return filtered;
}

/// Applies local UI filters (search NOT terms and optional client sort) to remote items.
List<VideoItem> filterAndSortRemoteHomeVideos({
  required List<VideoItem> remoteItems,
  required String searchQuery,
  required String sourceId,
  required HomeTimeRange timeRange,
  required HomeSortDimension sortDimension,
  required HomeSortDirection sortDirection,
  required bool applyClientSort,
}) {
  final parsed = SearchQueryParser.parse(searchQuery);
  final checkClientNotTerms = parsed.notTerms.isNotEmpty;

  final filtered = remoteItems.where((item) {
    if (checkClientNotTerms) {
      final hay = item.searchableFields.join(' ').toLowerCase();
      for (final term in parsed.notTerms) {
        if (hay.contains(term)) return false;
      }
    }
    return true;
  }).toList();

  if (applyClientSort) {
    sortHomeVideoItems(filtered, sortDimension, sortDirection);
  }
  return filtered;
}

void sortHomeVideoItems(
  List<VideoItem> items,
  HomeSortDimension sortDimension,
  HomeSortDirection sortDirection,
) {
  items.sort((a, b) {
    final cmp = switch (sortDimension) {
      HomeSortDimension.views => a.title.compareTo(b.title),
      HomeSortDimension.publishDate => a.publishDate.compareTo(b.publishDate),
      HomeSortDimension.duration =>
        parsePlaybackDurationSeconds(
          a.duration,
        ).compareTo(parsePlaybackDurationSeconds(b.duration)),
    };
    return sortDirection == HomeSortDirection.desc ? -cmp : cmp;
  });
}

/// Classifies a remote feed error into a concise diagnostic category.
String classifyHomeFeedError(Object error) {
  if (error is DataSourceException) return 'data_source';
  if (isNetworkTimeoutError(error)) return 'timeout';
  if (isRateLimitedError(error)) return 'rate_limited';
  if (isNetworkRequestError(error)) return 'network';
  return 'unknown';
}

/// Formats a compact summary line for a home feed list/search/loadMore call.
String formatHomeFeedLoadSummary({
  required String action,
  required String sourceId,
  required String category,
  required String sort,
  required int page,
  required int items,
  required int elapsedMs,
}) =>
    '$action: ${formatLogFields({'sourceId': sourceId, 'category': category, 'sort': sort, 'page': page, 'items': items, 'elapsedMs': elapsedMs})}';

/// Lazily filters, sorts, and caches home feed videos per [HomeFeedQuery].
final homeFilteredVideosProvider =
    Provider.family<List<VideoItem>, HomeFeedQuery>((ref, query) {
      final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
      final catalog = ref.watch(catalogVideosProvider);
      final eligible = sfwOnly
          ? [for (final item in catalog) if (!item.isNsfw) item]
          : catalog;
      return List.unmodifiable(
        filterAndSortHomeVideos(
          catalog: eligible,
          searchQuery: query.searchQuery,
          selectedCategory: query.selectedCategory,
          timeRange: query.timeRange,
          sortDimension: query.sortDimension,
          sortDirection: query.sortDirection,
          entityFilter: query.entityFilter,
        ),
      );
    });
