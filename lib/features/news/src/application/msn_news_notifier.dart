import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/search/search_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

/// Time-window filter options for SFW news feed.
enum MsnTimeRange {
  all('全部时间'),
  sevenDays('近7天'),
  thirtyDays('近30天');

  const MsnTimeRange(this.label);

  final String label;
}

/// Immutable state for the MSN News Reader home feed.
@immutable
class MsnNewsState {
  static const List<String> categories = kMsnCategories;

  const MsnNewsState({
    this.selectedCategory = '要闻',
    this.searchQuery = '',
    this.isPaginatedMode = false,
    this.currentPage = 1,
    this.isLoading = false,
    this.sortNewestFirst = true,
    this.timeRange = MsnTimeRange.all,
    this.articles = kSeedMsnNewsArticles,
  });

  final String selectedCategory;
  final String searchQuery;
  final bool isPaginatedMode;
  final int currentPage;
  final bool isLoading;
  final bool sortNewestFirst;
  final MsnTimeRange timeRange;
  final List<MsnNewsArticle> articles;

  bool get hasNonDefaultFilter => timeRange != MsnTimeRange.all;
  bool get hasNonDefaultSort => !sortNewestFirst;

  MsnNewsState copyWith({
    String? selectedCategory,
    String? searchQuery,
    bool? isPaginatedMode,
    int? currentPage,
    bool? isLoading,
    bool? sortNewestFirst,
    MsnTimeRange? timeRange,
    List<MsnNewsArticle>? articles,
  }) {
    return MsnNewsState(
      selectedCategory: selectedCategory ?? this.selectedCategory,
      searchQuery: searchQuery ?? this.searchQuery,
      isPaginatedMode: isPaginatedMode ?? this.isPaginatedMode,
      currentPage: currentPage ?? this.currentPage,
      isLoading: isLoading ?? this.isLoading,
      sortNewestFirst: sortNewestFirst ?? this.sortNewestFirst,
      timeRange: timeRange ?? this.timeRange,
      articles: articles ?? this.articles,
    );
  }
}

/// Manages MSN News feed fetching, category filtering, search, and pagination.
class MsnNewsNotifier extends Notifier<MsnNewsState> {
  RequestCancelToken? _cancelToken;

  @override
  MsnNewsState build() {
    ref.onDispose(_cancelActiveRequest);
    if (ref.watch(isAppUnlockedProvider)) {
      return const MsnNewsState();
    }
    ref.watch(msnNewsClientProvider);
    final liveMode = ref.watch(liveNetworkModeProvider);
    if (liveMode) {
      Future.microtask(() {
        if (ref.mounted) unawaited(refresh());
      });
      return const MsnNewsState(isLoading: true);
    }
    return const MsnNewsState();
  }

  void _cancelActiveRequest() {
    _cancelToken?.cancel('Cancelled superseded news request');
    _cancelToken = null;
  }

  Future<void> refresh() async {
    if (!ref.mounted) return;
    final liveMode = ref.read(liveNetworkModeProvider);
    if (!liveMode) {
      state = state.copyWith(
        isLoading: false,
        articles: kSeedMsnNewsArticles,
      );
      return;
    }

    _cancelActiveRequest();
    final token = RequestCancelToken();
    _cancelToken = token;
    state = state.copyWith(isLoading: true);

    final fetched = await ref.read(msnNewsClientProvider).fetchFeed(
          liveMode: true,
          cancelToken: token,
        );
    if (!ref.mounted || token.isCancelled) return;

    final merged = <MsnNewsArticle>[];
    final seenIds = <String>{};
    for (final article in [...fetched, ...kSeedMsnNewsArticles]) {
      if (seenIds.add(article.id)) {
        merged.add(article);
      }
    }
    state = state.copyWith(
      isLoading: false,
      articles: List<MsnNewsArticle>.unmodifiable(merged),
    );
  }

  void selectCategory(String category) {
    if (state.selectedCategory == category && state.currentPage == 1) return;
    state = state.copyWith(selectedCategory: category, currentPage: 1);
  }

  void setSearchQuery(String query) {
    if (state.searchQuery == query && state.currentPage == 1) return;
    state = state.copyWith(searchQuery: query, currentPage: 1);
  }

  void toggleLayoutMode() {
    state = state.copyWith(
      isPaginatedMode: !state.isPaginatedMode,
      currentPage: 1,
    );
  }

  void goToPage(int page, {required int totalPages}) {
    final clamped = page.clamp(1, totalPages < 1 ? 1 : totalPages);
    if (state.currentPage == clamped) return;
    state = state.copyWith(currentPage: clamped);
  }

  void applyFilter({required MsnTimeRange timeRange}) {
    state = state.copyWith(timeRange: timeRange, currentPage: 1);
  }

  void applySort({required bool sortNewestFirst}) {
    state = state.copyWith(sortNewestFirst: sortNewestFirst, currentPage: 1);
  }
}

final msnNewsProvider = NotifierProvider.autoDispose<MsnNewsNotifier, MsnNewsState>(
  MsnNewsNotifier.new,
);

/// Lookup index mapping article IDs to [MsnNewsArticle] instances.
final msnArticlesByIdProvider =
    Provider.autoDispose<Map<String, MsnNewsArticle>>((ref) {
  if (ref.watch(isAppUnlockedProvider)) return const {};
  final articles = ref.watch(msnNewsProvider.select((s) => s.articles));
  return Map<String, MsnNewsArticle>.unmodifiable({
    for (final article in kSeedMsnNewsArticles) article.id: article,
    for (final article in articles) article.id: article,
  });
});

/// Filtered and sorted MSN news articles matching active category, time, and query.
final msnFilteredArticlesProvider =
    Provider.autoDispose<List<MsnNewsArticle>>((ref) {
  if (ref.watch(isAppUnlockedProvider)) return const [];
  final state = ref.watch(msnNewsProvider);
  final parsed = SearchQueryParser.parse(state.searchQuery);
  final now = DateTime.now();

  final filtered = state.articles.where((article) {
    if (article.category != state.selectedCategory) return false;
    if (state.timeRange != MsnTimeRange.all) {
      final date = DateTime.tryParse(article.publishDate);
      if (date != null) {
        final daysAgo = now.difference(date).inDays.abs();
        if (state.timeRange == MsnTimeRange.sevenDays && daysAgo > 7) {
          return false;
        }
        if (state.timeRange == MsnTimeRange.thirtyDays && daysAgo > 30) {
          return false;
        }
      }
    }
    return parsed.matchesFields(article.searchableFields);
  }).toList();

  filtered.sort((a, b) {
    final cmp = a.publishDate.compareTo(b.publishDate);
    return state.sortNewestFirst ? -cmp : cmp;
  });

  return List<MsnNewsArticle>.unmodifiable(filtered);
});

/// Resolves an article with lazily fetched full paragraphs when online.
final msnArticleDetailProvider =
    FutureProvider.autoDispose.family<MsnNewsArticle?, String>(
  (ref, articleId) async {
    final byId = ref.watch(msnArticlesByIdProvider);
    final article = byId[articleId];
    if (article == null) return null;

    final liveMode = ref.read(liveNetworkModeProvider);
    final paragraphs = await ref.read(msnNewsClientProvider).fetchArticleParagraphs(
          article,
          liveMode: liveMode,
        );
    return article.copyWith(paragraphs: paragraphs);
  },
);
