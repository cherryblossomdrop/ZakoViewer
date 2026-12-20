import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/search/search_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

/// Time-window filter options for the article news feed.
enum MsnTimeRange {
  all('全部时间'),
  sevenDays('近7天'),
  thirtyDays('近30天');

  const MsnTimeRange(this.label);

  final String label;
}

/// Immutable state for the News Reader home feed backed by [ArticleDataSource].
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
    this.hasActivePlugin = true,
    this.availableCategories = kMsnCategories,
    this.articles = kSeedMsnNewsArticles,
  });

  final String selectedCategory;
  final String searchQuery;
  final bool isPaginatedMode;
  final int currentPage;
  final bool isLoading;
  final bool sortNewestFirst;
  final MsnTimeRange timeRange;
  final bool hasActivePlugin;
  final List<String> availableCategories;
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
    bool? hasActivePlugin,
    List<String>? availableCategories,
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
      hasActivePlugin: hasActivePlugin ?? this.hasActivePlugin,
      availableCategories: availableCategories ?? this.availableCategories,
      articles: articles ?? this.articles,
    );
  }
}

/// Manages News feed fetching, category filtering, search, and pagination
/// via the active [ArticleDataSource] JS plugin.
class MsnNewsNotifier extends Notifier<MsnNewsState> {
  RequestCancelToken? _cancelToken;

  @override
  MsnNewsState build() {
    ref.onDispose(_cancelActiveRequest);
    if (ref.watch(activeContentSourceKindProvider) ==
        ActiveContentSourceKind.video) {
      return const MsnNewsState(
        hasActivePlugin: false,
        availableCategories: [],
        articles: [],
      );
    }

    final articleSource = ref.watch(activeArticleDataSourceProvider);
    final pluginInitialized = ref.watch(
      jsPluginManagerProvider.select((s) => s.initialized),
    );
    final liveMode = ref.watch(liveNetworkModeProvider);

    if (articleSource == null) {
      if (!pluginInitialized) {
        return const MsnNewsState(isLoading: true, hasActivePlugin: true);
      }
      return const MsnNewsState(
        hasActivePlugin: false,
        isLoading: false,
        availableCategories: [],
        articles: [],
      );
    }

    if (liveMode || articleSource is! JsArticleDataSource) {
      Future.microtask(() {
        if (ref.mounted) unawaited(refresh());
      });
      return const MsnNewsState(isLoading: true, hasActivePlugin: true);
    }

    return const MsnNewsState(hasActivePlugin: true);
  }

  void _cancelActiveRequest() {
    _cancelToken?.cancel('Cancelled superseded news request');
    _cancelToken = null;
  }

  Future<void> refresh() async {
    if (!ref.mounted) return;
    final articleSource = ref.read(activeArticleDataSourceProvider);
    if (articleSource == null) {
      state = state.copyWith(
        hasActivePlugin: false,
        isLoading: false,
        availableCategories: const [],
        articles: const [],
      );
      return;
    }

    final liveMode = ref.read(liveNetworkModeProvider);
    if (!liveMode && articleSource is JsArticleDataSource) {
      state = state.copyWith(
        hasActivePlugin: true,
        isLoading: false,
        availableCategories: kMsnCategories,
        articles: kSeedMsnNewsArticles,
      );
      return;
    }

    _cancelActiveRequest();
    final token = RequestCancelToken();
    _cancelToken = token;
    state = state.copyWith(isLoading: true, hasActivePlugin: true);

    try {
      final categories = await articleSource.getCategories(cancelToken: token);
      final items = await articleSource.getArticles(
        liveMode: liveMode,
        cancelToken: token,
      );
      if (!ref.mounted || token.isCancelled) return;

      final catLabels = categories.isNotEmpty
          ? [for (final c in categories) c.label]
          : kMsnCategories;
      final converted = [for (final item in items) item.toMsnNewsArticle()];
      final fallbackPool =
          articleSource.id == kBundledMsnPluginId
              ? kSeedMsnNewsArticles
              : const <MsnNewsArticle>[];

      final merged = <MsnNewsArticle>[];
      final seenIds = <String>{};
      for (final article in [...converted, ...fallbackPool]) {
        if (seenIds.add(article.id)) {
          merged.add(article);
        }
      }

      final nextCategory = catLabels.contains(state.selectedCategory)
          ? state.selectedCategory
          : (catLabels.isNotEmpty ? catLabels.first : state.selectedCategory);
      state = state.copyWith(
        hasActivePlugin: true,
        isLoading: false,
        availableCategories: List<String>.unmodifiable(catLabels),
        selectedCategory: nextCategory,
        articles: List<MsnNewsArticle>.unmodifiable(merged),
      );
    } catch (_) {
      if (!ref.mounted || token.isCancelled) return;
      final fallback =
          articleSource.id == kBundledMsnPluginId
              ? kSeedMsnNewsArticles
              : const <MsnNewsArticle>[];
      state = state.copyWith(
        hasActivePlugin: true,
        isLoading: false,
        articles: fallback,
      );
    }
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
  final state = ref.watch(msnNewsProvider);
  if (!state.hasActivePlugin) return const {};
  return Map<String, MsnNewsArticle>.unmodifiable({
    for (final article in state.articles) article.id: article,
  });
});

/// Filtered and sorted news articles matching active category, time, and query.
final msnFilteredArticlesProvider =
    Provider.autoDispose<List<MsnNewsArticle>>((ref) {
  final state = ref.watch(msnNewsProvider);
  if (!state.hasActivePlugin) return const [];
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

/// Resolves an article with lazily fetched full paragraphs via active plugin.
final msnArticleDetailProvider =
    FutureProvider.autoDispose.family<MsnNewsArticle?, String>(
  (ref, articleId) async {
    final byId = ref.watch(msnArticlesByIdProvider);
    final article = byId[articleId];
    if (article == null) return null;

    final articleSource = ref.read(activeArticleDataSourceProvider);
    if (articleSource == null) return article;

    final liveMode = ref.read(liveNetworkModeProvider);
    if (!liveMode && articleSource is JsArticleDataSource) {
      return article;
    }
    final detail = await articleSource.getArticleDetail(
      ArticleItem.fromMsnNewsArticle(article, sourceId: articleSource.id),
      liveMode: liveMode,
    );
    return detail?.toMsnNewsArticle() ?? article;
  },
);
