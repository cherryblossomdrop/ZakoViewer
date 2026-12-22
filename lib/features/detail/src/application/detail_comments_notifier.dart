import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

/// Per-video lazy paginated comment state isolated by `videoId`.
@immutable
class DetailCommentsState {
  const DetailCommentsState({
    this.items = const [],
    this.totalCount,
    this.nextCursor,
    this.currentPage = 0,
    this.hasMore = false,
    this.isLoading = false,
    this.isLoadingMore = false,
    this.hasLoadedRemote = false,
    this.supportsRemote = false,
    this.errorMessage,
  });

  final List<CommentItem> items;
  final int? totalCount;
  final String? nextCursor;
  final int currentPage;
  final bool hasMore;
  final bool isLoading;
  final bool isLoadingMore;
  final bool hasLoadedRemote;
  final bool supportsRemote;
  final String? errorMessage;

  DetailCommentsState copyWith({
    List<CommentItem>? items,
    int? totalCount,
    bool clearTotalCount = false,
    String? nextCursor,
    bool clearNextCursor = false,
    int? currentPage,
    bool? hasMore,
    bool? isLoading,
    bool? isLoadingMore,
    bool? hasLoadedRemote,
    bool? supportsRemote,
    String? errorMessage,
    bool clearErrorMessage = false,
  }) {
    return DetailCommentsState(
      items: items ?? this.items,
      totalCount: clearTotalCount ? null : (totalCount ?? this.totalCount),
      nextCursor: clearNextCursor ? null : (nextCursor ?? this.nextCursor),
      currentPage: currentPage ?? this.currentPage,
      hasMore: hasMore ?? this.hasMore,
      isLoading: isLoading ?? this.isLoading,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      hasLoadedRemote: hasLoadedRemote ?? this.hasLoadedRemote,
      supportsRemote: supportsRemote ?? this.supportsRemote,
      errorMessage: clearErrorMessage
          ? null
          : (errorMessage ?? this.errorMessage),
    );
  }
}

/// Strictly lazy on-demand comment loader for [VideoDetailPage].
///
/// Never initiates network requests in [build]; requests only start when the
/// user explicitly expands the comments section or taps "加载更多".
class DetailCommentsNotifier extends Notifier<DetailCommentsState> {
  DetailCommentsNotifier(this.videoId);

  final String videoId;
  RequestCancelToken? _activeCancel;
  int _generation = 0;

  @override
  DetailCommentsState build() {
    ref.onDispose(() {
      _generation++;
      _activeCancel?.cancel('DetailCommentsNotifier disposed');
      _activeCancel = null;
    });
    return const DetailCommentsState();
  }

  VideoDataSource? _resolveSource(VideoItem video) {
    if (!ref.read(liveNetworkModeProvider)) return null;
    final registry = ref.read(dataSourceRegistryProvider);
    final explicitSourceId = video.sourceId.trim();
    if (explicitSourceId.isNotEmpty) {
      final found = registry.findById(explicitSourceId);
      if (found != null) return found;
    }
    return registry.resolveForVideoId(
      video.id,
      fallback: ref.read(activeDataSourceProvider),
    );
  }

  /// Triggered only when the user expands the comments panel.
  Future<void> loadInitialIfNeeded(VideoItem video) async {
    if (state.hasLoadedRemote || state.isLoading) return;
    final source = _resolveSource(video);
    if (source == null || !source.supportsPaginatedComments) {
      if (state.supportsRemote) {
        state = state.copyWith(supportsRemote: false);
      }
      return;
    }
    await _fetchPage(source: source, video: video, page: 1, cursor: null, isLoadMore: false);
  }

  /// Loads the next comment page when `hasMore == true`.
  Future<void> loadMore(VideoItem video) async {
    if (state.isLoading || state.isLoadingMore || !state.hasMore) return;
    final source = _resolveSource(video);
    if (source == null || !source.supportsPaginatedComments) return;
    await _fetchPage(
      source: source,
      video: video,
      page: state.currentPage + 1,
      cursor: state.nextCursor,
      isLoadMore: true,
    );
  }

  /// Retries either the failed initial fetch or failed pagination request.
  Future<void> retry(VideoItem video) async {
    if (state.hasLoadedRemote) {
      await loadMore(video);
    } else {
      final source = _resolveSource(video);
      if (source == null || !source.supportsPaginatedComments) return;
      await _fetchPage(source: source, video: video, page: 1, cursor: null, isLoadMore: false);
    }
  }

  Future<void> _fetchPage({
    required VideoDataSource source,
    required VideoItem video,
    required int page,
    required String? cursor,
    required bool isLoadMore,
  }) async {
    _activeCancel?.cancel('superseded_comment_fetch');
    final cancelToken = RequestCancelToken();
    _activeCancel = cancelToken;
    final gen = ++_generation;

    state = state.copyWith(
      supportsRemote: true,
      isLoading: !isLoadMore,
      isLoadingMore: isLoadMore,
      clearErrorMessage: true,
    );

    try {
      final result = await source.getVideoComments(
        video.id,
        page: page,
        cursor: cursor,
        cancelToken: cancelToken,
      );
      if (!ref.mounted || gen != _generation) return;

      final merged = isLoadMore
          ? _mergeDedupe(state.items, result.items)
          : result.items;
      state = state.copyWith(
        items: List<CommentItem>.unmodifiable(merged),
        totalCount: result.totalCount ?? state.totalCount ?? video.commentsCount,
        nextCursor: result.nextCursor,
        clearNextCursor: result.nextCursor == null,
        currentPage: page,
        hasMore: result.hasMore,
        isLoading: false,
        isLoadingMore: false,
        hasLoadedRemote: true,
        supportsRemote: true,
        clearErrorMessage: true,
      );
    } on CloudflareChallengeException {
      if (!ref.mounted || gen != _generation) return;
      state = state.copyWith(
        isLoading: false,
        isLoadingMore: false,
        errorMessage: '当前站点需要通过人机验证后再加载评论',
      );
    } catch (e) {
      if (!ref.mounted || gen != _generation) return;
      if (isRequestCancelledError(e)) return;
      final detail = e is DataSourceException ? e.message : '评论加载失败，请稍后重试';
      state = state.copyWith(
        isLoading: false,
        isLoadingMore: false,
        errorMessage: detail,
      );
    }
  }

  static List<CommentItem> _mergeDedupe(
    List<CommentItem> existing,
    List<CommentItem> incoming,
  ) {
    final seen = <String>{
      for (final c in existing) '${c.author}|${c.date}|${c.content}',
    };
    final out = <CommentItem>[...existing];
    for (final c in incoming) {
      final key = '${c.author}|${c.date}|${c.content}';
      if (seen.add(key)) out.add(c);
    }
    return out;
  }
}

final detailCommentsProvider = NotifierProvider.autoDispose
    .family<DetailCommentsNotifier, DetailCommentsState, String>(
      DetailCommentsNotifier.new,
    );
