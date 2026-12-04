import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_settings_state.dart';
import '../../../core/logger/zako_logger.dart';
import '../../../core/platform/platform_providers.dart';
import '../../../core/player/playback_source_coordinator.dart';
import '../../../core/search/search_query_parser.dart';
import '../../../core/share/share_cipher_codec.dart';
import '../../../core/webview/web_challenge_models.dart';
import '../../../data/models/video_models.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../data/repositories/library_notifiers.dart';
import '../../../data/source/cosav/cos_models.dart';
import '../../../data/source/video_data_source.dart';
import '../../news/application/msn_news_notifier.dart';

/// Immutable query key for [homeFilteredVideosProvider].
@immutable
class HomeFeedQuery {
  const HomeFeedQuery({
    required this.searchQuery,
    required this.selectedCategory,
    required this.includeVip,
    required this.timeRange,
    required this.sortDimension,
    required this.sortDirection,
  });

  final String searchQuery;
  final String selectedCategory;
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
          other.includeVip == includeVip &&
          other.timeRange == timeRange &&
          other.sortDimension == sortDimension &&
          other.sortDirection == sortDirection);

  @override
  int get hashCode => Object.hash(
    searchQuery,
    selectedCategory,
    includeVip,
    timeRange,
    sortDimension,
    sortDirection,
  );
}

/// Parses `MM:SS` or `HH:MM:SS` duration labels into total seconds.
int parseHomeDurationSeconds(String duration) {
  final parts = duration.split(':');
  if (parts.length == 2) {
    return (int.tryParse(parts[0]) ?? 0) * 60 + (int.tryParse(parts[1]) ?? 0);
  }
  if (parts.length == 3) {
    return (int.tryParse(parts[0]) ?? 0) * 3600 +
        (int.tryParse(parts[1]) ?? 0) * 60 +
        (int.tryParse(parts[2]) ?? 0);
  }
  return 0;
}

/// Filters and sorts [catalog] using compound boolean search query semantics.
List<VideoItem> filterAndSortHomeVideos({
  required List<VideoItem> catalog,
  required String searchQuery,
  required String selectedCategory,
  required bool includeVip,
  required HomeTimeRange timeRange,
  required HomeSortDimension sortDimension,
  required HomeSortDirection sortDirection,
}) {
  final parsed = SearchQueryParser.parse(searchQuery);
  final filtered = catalog.where((item) {
    if (!includeVip && item.isVip) return false;
    if (selectedCategory != '推荐' && item.category != selectedCategory) return false;
    if (timeRange == HomeTimeRange.sevenDays && item.timestampDaysAgo > 7) return false;
    if (timeRange == HomeTimeRange.thirtyDays && item.timestampDaysAgo > 30) return false;
    return parsed.matchesFields(item.searchableFields);
  }).toList();

  filtered.sort((a, b) {
    final cmp = switch (sortDimension) {
      HomeSortDimension.views => a.viewsCount.compareTo(b.viewsCount),
      HomeSortDimension.publishDate => a.publishDate.compareTo(b.publishDate),
      HomeSortDimension.duration =>
        parseHomeDurationSeconds(a.duration).compareTo(parseHomeDurationSeconds(b.duration)),
    };
    return sortDirection == HomeSortDirection.desc ? -cmp : cmp;
  });

  return filtered;
}

/// Lazily filters, sorts, and caches home feed videos per [HomeFeedQuery].
final homeFilteredVideosProvider = Provider.family<List<VideoItem>, HomeFeedQuery>((ref, query) {
  final catalog = ref.watch(catalogVideosProvider);
  return List.unmodifiable(
    filterAndSortHomeVideos(
      catalog: catalog,
      searchQuery: query.searchQuery,
      selectedCategory: query.selectedCategory,
      includeVip: query.includeVip,
      timeRange: query.timeRange,
      sortDimension: query.sortDimension,
      sortDirection: query.sortDirection,
    ),
  );
});

enum HomeFeedStatus { ready, loading, error, dataSourceDisabled }

enum HomeSearchAction { unlockedDataSource, navigateToVideo, invalidShareCipher, appliedSearch }

@immutable
class HomeSearchOutcome {
  const HomeSearchOutcome({required this.action, this.targetVideoId});

  final HomeSearchAction action;
  final String? targetVideoId;
}

/// Immutable state machine payload for the Home feed screen.
@immutable
class HomeFeedState {
  const HomeFeedState({
    this.searchQuery = '',
    this.selectedCategory = '推荐',
    this.includeVip = true,
    this.timeRange = HomeTimeRange.all,
    this.sortDimension = HomeSortDimension.views,
    this.sortDirection = HomeSortDirection.desc,
    this.isPaginatedMode = false,
    this.currentPage = 1,
    this.showHistoryPanel = false,
    this.status = HomeFeedStatus.ready,
    this.errorMessage,
    this.challengeSourceId,
    this.challengeUrl,
    this.remoteItems = const [],
    this.remoteTotalCount = 0,
  });

  final String searchQuery;
  final String selectedCategory;
  final bool includeVip;
  final HomeTimeRange timeRange;
  final HomeSortDimension sortDimension;
  final HomeSortDirection sortDirection;
  final bool isPaginatedMode;
  final int currentPage;
  final bool showHistoryPanel;
  final HomeFeedStatus status;
  final String? errorMessage;
  final String? challengeSourceId;
  final String? challengeUrl;
  final List<VideoItem> remoteItems;
  final int remoteTotalCount;

  HomeFeedQuery get query => HomeFeedQuery(
    searchQuery: searchQuery,
    selectedCategory: selectedCategory,
    includeVip: includeVip,
    timeRange: timeRange,
    sortDimension: sortDimension,
    sortDirection: sortDirection,
  );

  bool get hasNonDefaultFilter => !includeVip || timeRange != HomeTimeRange.all;

  bool get hasNonDefaultSort =>
      sortDimension != HomeSortDimension.views || sortDirection != HomeSortDirection.desc;

  HomeFeedState copyWith({
    String? searchQuery,
    String? selectedCategory,
    bool? includeVip,
    HomeTimeRange? timeRange,
    HomeSortDimension? sortDimension,
    HomeSortDirection? sortDirection,
    bool? isPaginatedMode,
    int? currentPage,
    bool? showHistoryPanel,
    HomeFeedStatus? status,
    String? errorMessage,
    bool clearErrorMessage = false,
    String? challengeSourceId,
    String? challengeUrl,
    List<VideoItem>? remoteItems,
    int? remoteTotalCount,
  }) {
    return HomeFeedState(
      searchQuery: searchQuery ?? this.searchQuery,
      selectedCategory: selectedCategory ?? this.selectedCategory,
      includeVip: includeVip ?? this.includeVip,
      timeRange: timeRange ?? this.timeRange,
      sortDimension: sortDimension ?? this.sortDimension,
      sortDirection: sortDirection ?? this.sortDirection,
      isPaginatedMode: isPaginatedMode ?? this.isPaginatedMode,
      currentPage: currentPage ?? this.currentPage,
      showHistoryPanel: showHistoryPanel ?? this.showHistoryPanel,
      status: status ?? this.status,
      errorMessage: clearErrorMessage ? null : (errorMessage ?? this.errorMessage),
      challengeSourceId: clearErrorMessage ? null : (challengeSourceId ?? this.challengeSourceId),
      challengeUrl: clearErrorMessage ? null : (challengeUrl ?? this.challengeUrl),
      remoteItems: remoteItems ?? this.remoteItems,
      remoteTotalCount: remoteTotalCount ?? this.remoteTotalCount,
    );
  }
}

/// Manages Home feed query filters, pagination, ciphers, and live/offline load status.
class HomeFeedNotifier extends Notifier<HomeFeedState> {
  CancelToken? _activeCancelToken;
  List<VideoItem> _rawRemoteItems = const [];

  @override
  HomeFeedState build() {
    ref.onDispose(_cancelActiveRequest);

    final liveMode = ref.watch(liveNetworkModeProvider);
    final cosAvEnabled = ref.read(settingsProvider).cosAvEnabled;
    if (!liveMode) {
      ref.listen<bool>(settingsProvider.select((s) => s.cosAvEnabled), (prev, next) {
        if (prev == next) return;
        if (!next) {
          _cancelActiveRequest();
          if (ref.read(catalogRepositoryProvider).requiresActivation) {
            state = state.copyWith(status: HomeFeedStatus.dataSourceDisabled, clearErrorMessage: true);
          }
        } else {
          state = state.copyWith(status: HomeFeedStatus.ready, clearErrorMessage: true);
        }
      });
    } else {
      ref.listen<VideoDataSource?>(activeDataSourceProvider, (prev, next) {
        if (next == null) {
          _cancelActiveRequest();
          state = state.copyWith(status: HomeFeedStatus.dataSourceDisabled, clearErrorMessage: true);
        } else if (prev?.id != next.id) {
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

    final requiresActivation = ref.watch(catalogRepositoryProvider.select((r) => r.requiresActivation));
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

  List<VideoItem> _filterRemoteItems(List<VideoItem> raw) =>
      List<VideoItem>.unmodifiable(filterAndSortHomeVideos(
        catalog: raw,
        searchQuery: state.searchQuery,
        selectedCategory: '推荐',
        includeVip: state.includeVip,
        timeRange: state.timeRange,
        sortDimension: state.sortDimension,
        sortDirection: state.sortDirection,
      ));

  /// Fetches live feed from [activeDataSourceProvider] when live mode is active.
  Future<void> refreshLiveFeed() async {
    if (!ref.mounted || !ref.read(liveNetworkModeProvider)) return;
    final dataSource = ref.read(activeDataSourceProvider);
    if (dataSource == null) {
      state = state.copyWith(status: HomeFeedStatus.dataSourceDisabled, clearErrorMessage: true);
      return;
    }

    _cancelActiveRequest();
    final token = CancelToken();
    _activeCancelToken = token;
    state = state.copyWith(status: HomeFeedStatus.loading, clearErrorMessage: true);

    try {
      final parsed = SearchQueryParser.parse(state.searchQuery);
      final useRecommend =
          state.selectedCategory == '推荐' && state.searchQuery.trim().isEmpty && state.currentPage == 1;
      final List<VideoItem> fetched;
      final int totalCount;
      if (useRecommend) {
        fetched = await dataSource.getRecommend(cancelToken: token);
        totalCount = fetched.length;
      } else {
        final order =
            (state.selectedCategory == '最新' || state.sortDimension == HomeSortDimension.publishDate)
                ? 'mr'
                : 'mv';
        final result = await dataSource.getVideoLists(
          page: state.currentPage,
          order: order,
          keyword: parsed.mainKeyword,
          cancelToken: token,
        );
        fetched = result.items;
        totalCount = result.totalCount;
      }

      if (!ref.mounted || token.isCancelled) return;
      _rawRemoteItems = List<VideoItem>.unmodifiable(fetched);
      ref.read(remoteVideosCacheProvider.notifier).putAll(fetched);
      for (final item in fetched) {
        final lines = PlaybackSourceCoordinator.collectCandidateLines(item);
        if (lines.isNotEmpty) {
          final srcId = resolveVideoSourceId(item, fallbackActiveSourceId: dataSource.id);
          ref.read(sourceLineCacheProvider.notifier).recordLines(srcId, [for (final l in lines) l.name]);
          break;
        }
      }
      state = state.copyWith(
        status: HomeFeedStatus.ready,
        remoteItems: _filterRemoteItems(_rawRemoteItems),
        remoteTotalCount: totalCount,
        clearErrorMessage: true,
      );
    } on CloudflareChallengeException catch (e) {
      if (!ref.mounted || token.isCancelled) return;
      state = state.copyWith(
        status: HomeFeedStatus.error,
        errorMessage: e.message,
        challengeSourceId: e.sourceId,
        challengeUrl: e.targetUrl,
      );
    } on CosApiException catch (e) {
      if (!ref.mounted || token.isCancelled) return;
      state = state.copyWith(status: HomeFeedStatus.error, errorMessage: e.rawMessage);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e) || !ref.mounted) return;
      final message = switch (e.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout => '网络请求超时，请检查网络连接',
        _ => e.response?.statusCode == 429 ? '搜索请求过于频繁，请稍候再试' : '网络连接失败，请稍后重试',
      };
      state = state.copyWith(status: HomeFeedStatus.error, errorMessage: message);
    } catch (_) {
      if (!ref.mounted || token.isCancelled) return;
      state = state.copyWith(status: HomeFeedStatus.error, errorMessage: '加载失败，请稍后重试');
    }
  }

  /// Applies an external route query parameter without touching search history.
  void applyExternalQuery(String rawQuery) {
    if (rawQuery.isEmpty) return;
    state = state.copyWith(searchQuery: rawQuery, currentPage: 1, showHistoryPanel: false);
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

  void applyFilter({required bool includeVip, required HomeTimeRange timeRange}) {
    state = state.copyWith(includeVip: includeVip, timeRange: timeRange, currentPage: 1);
    if (ref.read(liveNetworkModeProvider)) {
      state = state.copyWith(remoteItems: _filterRemoteItems(_rawRemoteItems));
    }
  }

  void applySort({required HomeSortDimension dimension, required HomeSortDirection direction}) {
    state = state.copyWith(sortDimension: dimension, sortDirection: direction, currentPage: 1);
    if (ref.read(liveNetworkModeProvider)) unawaited(refreshLiveFeed());
  }

  void toggleLayoutMode() {
    state = state.copyWith(isPaginatedMode: !state.isPaginatedMode, currentPage: 1);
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
      state = state.copyWith(status: HomeFeedStatus.dataSourceDisabled, clearErrorMessage: true);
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
        return HomeSearchOutcome(action: HomeSearchAction.navigateToVideo, targetVideoId: decodedId);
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

final homeFeedProvider = NotifierProvider<HomeFeedNotifier, HomeFeedState>(HomeFeedNotifier.new);
