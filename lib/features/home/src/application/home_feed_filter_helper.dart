import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
    this.selectedTag = '',
    required this.includeVip,
    required this.timeRange,
    required this.sortDimension,
    required this.sortDirection,
  });

  final String searchQuery;
  final String selectedCategory;
  final String selectedTag;
  final bool includeVip;
  final HomeTimeRange timeRange;
  final HomeSortDimension sortDimension;
  final HomeSortDirection sortDirection;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is HomeFeedQuery &&
          other.searchQuery == searchQuery &&
          other.selectedCategory == selectedCategory &&
          other.selectedTag == selectedTag &&
          other.includeVip == includeVip &&
          other.timeRange == timeRange &&
          other.sortDimension == sortDimension &&
          other.sortDirection == sortDirection);

  @override
  int get hashCode => Object.hash(
    searchQuery,
    selectedCategory,
    selectedTag,
    includeVip,
    timeRange,
    sortDimension,
    sortDirection,
  );
}

/// Source-scoped filter snapshot preserved across data source switches.
@immutable
class SourceScopedFilterSnapshot {
  const SourceScopedFilterSnapshot({
    this.category = '推荐',
    this.tag = '',
    this.includeVip = true,
    this.timeRange = HomeTimeRange.all,
    this.remoteOrder,
  });

  factory SourceScopedFilterSnapshot.fromState(HomeFeedState state) {
    return SourceScopedFilterSnapshot(
      category: state.selectedCategory,
      tag: state.selectedTag,
      includeVip: state.includeVip,
      timeRange: state.timeRange,
      remoteOrder: state.selectedRemoteOrder,
    );
  }

  final String category;
  final String tag;
  final bool includeVip;
  final HomeTimeRange timeRange;
  final String? remoteOrder;

  /// Sanitizes this snapshot against [catalog] so incompatible source options never leak.
  SourceScopedFilterSnapshot sanitizeFor(SourceFilterCatalog catalog) {
    final safeCategory = catalog.containsCategory(category)
        ? category
        : catalog.defaultCategory;
    final matchedTag = tag.isEmpty ? null : catalog.findTag(tag);
    return SourceScopedFilterSnapshot(
      category: safeCategory,
      tag: matchedTag?.label ?? '',
      includeVip: catalog.supportsVipFilter ? includeVip : true,
      timeRange: timeRange,
      remoteOrder: sanitizeRemoteSortOrder(remoteOrder, catalog),
    );
  }
}

/// Returns `true` when [orderValue] matches one of [catalog]'s declared sort options.
bool isValidRemoteSortOrder(String? orderValue, SourceFilterCatalog catalog) {
  final trimmed = orderValue?.trim() ?? '';
  if (trimmed.isEmpty || catalog.sortOptions.isEmpty) return false;
  return catalog.sortOptions.any((opt) => opt.orderValue.trim() == trimmed);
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

/// Immutable state machine payload for the Home feed screen.
@immutable
class HomeFeedState {
  const HomeFeedState({
    this.searchQuery = '',
    this.selectedCategory = '推荐',
    this.selectedTag = '',
    this.includeVip = true,
    this.timeRange = HomeTimeRange.all,
    this.sortDimension = HomeSortDimension.views,
    this.sortDirection = HomeSortDirection.desc,
    this.hasUserAppliedSort = false,
    this.selectedRemoteOrder,
    this.isPaginatedMode = false,
    this.currentPage = 1,
    this.showHistoryPanel = false,
    this.status = HomeFeedStatus.ready,
    this.errorMessage,
    this.challengeSourceId,
    this.challengeUrl,
    this.challengeAllowedDomains = const [],
    this.remoteItems = const [],
    this.remoteTotalCount = 0,
    this.remotePageSize = 20,
    this.isLoadingMore = false,
    this.hasMoreRemote = false,
    this.loadingHint,
    this.loadingMoreHint,
    this.canContinueProbeForward = false,
    this.probeLastPage = 0,
    this.lastProbeWasVipOnly = false,
    this.skipNoticeMessage,
    this.skipNoticeSeq = 0,
  });

  final String searchQuery;
  final String selectedCategory;
  final String selectedTag;
  final bool includeVip;
  final HomeTimeRange timeRange;
  final HomeSortDimension sortDimension;
  final HomeSortDirection sortDirection;
  final bool hasUserAppliedSort;
  final String? selectedRemoteOrder;
  final bool isPaginatedMode;
  final int currentPage;
  final bool showHistoryPanel;
  final HomeFeedStatus status;
  final String? errorMessage;
  final String? challengeSourceId;
  final String? challengeUrl;
  final List<String> challengeAllowedDomains;
  final List<VideoItem> remoteItems;
  final int remoteTotalCount;
  final int remotePageSize;
  final bool isLoadingMore;
  final bool hasMoreRemote;
  final String? loadingHint;
  final String? loadingMoreHint;
  final bool canContinueProbeForward;
  final int probeLastPage;
  final bool lastProbeWasVipOnly;
  final String? skipNoticeMessage;
  final int skipNoticeSeq;

  HomeFeedQuery get query => HomeFeedQuery(
    searchQuery: searchQuery,
    selectedCategory: selectedCategory,
    selectedTag: selectedTag,
    includeVip: includeVip,
    timeRange: timeRange,
    sortDimension: sortDimension,
    sortDirection: sortDirection,
  );

  bool get hasNonDefaultFilter =>
      selectedCategory != '推荐' ||
      selectedTag.isNotEmpty ||
      !includeVip ||
      timeRange != HomeTimeRange.all;

  bool hasActiveFilter({required bool supportsVipFilter}) =>
      selectedCategory != '推荐' ||
      selectedTag.isNotEmpty ||
      timeRange != HomeTimeRange.all ||
      (supportsVipFilter && !includeVip);

  bool get hasNonDefaultSort =>
      (selectedRemoteOrder != null && selectedRemoteOrder!.trim().isNotEmpty) ||
      hasUserAppliedSort ||
      sortDimension != HomeSortDimension.views ||
      sortDirection != HomeSortDirection.desc;

  HomeFeedState copyWith({
    String? searchQuery,
    String? selectedCategory,
    String? selectedTag,
    bool? includeVip,
    HomeTimeRange? timeRange,
    HomeSortDimension? sortDimension,
    HomeSortDirection? sortDirection,
    bool? hasUserAppliedSort,
    String? selectedRemoteOrder,
    bool clearSelectedRemoteOrder = false,
    bool? isPaginatedMode,
    int? currentPage,
    bool? showHistoryPanel,
    HomeFeedStatus? status,
    String? errorMessage,
    bool clearErrorMessage = false,
    String? challengeSourceId,
    String? challengeUrl,
    List<String>? challengeAllowedDomains,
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
    bool? lastProbeWasVipOnly,
    String? skipNoticeMessage,
    bool clearSkipNotice = false,
    int? skipNoticeSeq,
  }) {
    return HomeFeedState(
      searchQuery: searchQuery ?? this.searchQuery,
      selectedCategory: selectedCategory ?? this.selectedCategory,
      selectedTag: selectedTag ?? this.selectedTag,
      includeVip: includeVip ?? this.includeVip,
      timeRange: timeRange ?? this.timeRange,
      sortDimension: sortDimension ?? this.sortDimension,
      sortDirection: sortDirection ?? this.sortDirection,
      hasUserAppliedSort: hasUserAppliedSort ?? this.hasUserAppliedSort,
      selectedRemoteOrder: clearSelectedRemoteOrder
          ? null
          : (selectedRemoteOrder ?? this.selectedRemoteOrder),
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
      lastProbeWasVipOnly: lastProbeWasVipOnly ?? this.lastProbeWasVipOnly,
      skipNoticeMessage: clearSkipNotice
          ? null
          : (skipNoticeMessage ?? this.skipNoticeMessage),
      skipNoticeSeq: skipNoticeSeq ?? this.skipNoticeSeq,
    );
  }
}

/// Resolves remote API `keyword`, `order`, `channel`, and `tags` parameters.
({String keyword, String order, String channel, String tags})
resolveRemoteFeedQueryParams(
  HomeFeedState state,
  SourceFilterCatalog catalog,
) {
  final trimmed = state.searchQuery.trim();
  final parsed = SearchQueryParser.parse(trimmed);
  final baseKw = trimmed.isEmpty
      ? ''
      : (parsed.isCompound
            ? [...parsed.orTerms, ...parsed.andTerms].join(' ')
            : trimmed);

  final catOption = catalog.findCategory(state.selectedCategory);
  final tagOption = state.selectedTag.isEmpty
      ? null
      : catalog.findTag(state.selectedTag);
  final rawTagQuery = state.selectedTag.isEmpty
      ? ''
      : (tagOption?.queryValue ?? state.selectedTag);
  final channel = catOption?.channelId ?? '';
  final catTag = catOption?.tagQuery ?? '';

  final String tags;
  final String keyword;
  if (rawTagQuery.isNotEmpty &&
      catTag.isNotEmpty &&
      rawTagQuery.toLowerCase() != catTag.toLowerCase()) {
    tags = rawTagQuery;
    keyword = baseKw.isEmpty ? catTag : '$baseKw $catTag';
  } else {
    tags = rawTagQuery.isNotEmpty ? rawTagQuery : catTag;
    keyword = baseKw;
  }

  final dynamicOrder = sanitizeRemoteSortOrder(
    state.selectedRemoteOrder,
    catalog,
  );
  final order = (catOption != null && catOption.order.isNotEmpty)
      ? catOption.order
      : dynamicOrder ??
            ((catalog.sortOptions.isEmpty && state.hasUserAppliedSort)
                ? (state.sortDimension == HomeSortDimension.publishDate
                      ? 'mr'
                      : 'mv')
                : (state.timeRange != HomeTimeRange.all ? 'mr' : ''));

  return (keyword: keyword, order: order, channel: channel, tags: tags);
}

/// Filters and sorts offline [catalog] using compound boolean search query semantics.
List<VideoItem> filterAndSortHomeVideos({
  required List<VideoItem> catalog,
  required String searchQuery,
  required String selectedCategory,
  String selectedTag = '',
  required bool includeVip,
  required HomeTimeRange timeRange,
  required HomeSortDimension sortDimension,
  required HomeSortDirection sortDirection,
}) {
  final parsed = SearchQueryParser.parse(searchQuery);
  final lowerTag = selectedTag.trim().toLowerCase();
  final maxDays = timeRange.maxDays;
  final filtered = catalog.where((item) {
    if (!includeVip && item.isVip) return false;
    if (selectedCategory != '推荐' && item.category != selectedCategory) {
      return false;
    }
    if (lowerTag.isNotEmpty &&
        !item.tags.any((t) => t.trim().toLowerCase() == lowerTag)) {
      return false;
    }
    if (maxDays != null && item.timestampDaysAgo > maxDays) {
      return false;
    }
    return parsed.matchesFields(item.searchableFields);
  }).toList();

  sortHomeVideoItems(filtered, sortDimension, sortDirection);
  return filtered;
}

/// Applies local UI filters (`includeVip`, `timeRange`, and optional client sort)
/// to remote server results without discarding server-matched items whose
/// indexed fields (barcode/tags/creator/metadata) are omitted in list DTOs.
List<VideoItem> filterAndSortRemoteHomeVideos({
  required List<VideoItem> remoteItems,
  required String searchQuery,
  required String sourceId,
  required bool includeVip,
  bool supportsVipFilter = true,
  required HomeTimeRange timeRange,
  required HomeSortDimension sortDimension,
  required HomeSortDirection sortDirection,
  required bool applyClientSort,
}) {
  final parsed = SearchQueryParser.parse(searchQuery);
  final checkClientNotTerms = parsed.notTerms.isNotEmpty;
  final maxDays = timeRange.maxDays;

  final filtered = remoteItems.where((item) {
    if (supportsVipFilter && !includeVip && item.isVip) return false;
    if (maxDays != null) {
      if (item.publishDate.trim().isEmpty || item.timestampDaysAgo > maxDays) {
        return false;
      }
    }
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
      HomeSortDimension.views => a.viewsCount.compareTo(b.viewsCount),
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
  required String order,
  required int page,
  required int items,
  required int elapsedMs,
}) =>
    '$action: ${formatLogFields({'sourceId': sourceId, 'category': category, 'order': order, 'page': page, 'items': items, 'elapsedMs': elapsedMs})}';

/// Lazily filters, sorts, and caches home feed videos per [HomeFeedQuery].
final homeFilteredVideosProvider =
    Provider.family<List<VideoItem>, HomeFeedQuery>((ref, query) {
      final catalog = ref.watch(catalogVideosProvider);
      return List.unmodifiable(
        filterAndSortHomeVideos(
          catalog: catalog,
          searchQuery: query.searchQuery,
          selectedCategory: query.selectedCategory,
          selectedTag: query.selectedTag,
          includeVip: query.includeVip,
          timeRange: query.timeRange,
          sortDimension: query.sortDimension,
          sortDirection: query.sortDirection,
        ),
      );
    });
