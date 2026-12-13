import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/search/search_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';

/// Immutable UI state for the Watch Later page search and multi-selection.
@immutable
class WatchLaterViewState {
  const WatchLaterViewState({
    this.searchQuery = '',
    this.isSelectionMode = false,
    this.selectedIds = const <String>{},
  });

  final String searchQuery;
  final bool isSelectionMode;
  final Set<String> selectedIds;

  WatchLaterViewState copyWith({
    String? searchQuery,
    bool? isSelectionMode,
    Set<String>? selectedIds,
  }) {
    return WatchLaterViewState(
      searchQuery: searchQuery ?? this.searchQuery,
      isSelectionMode: isSelectionMode ?? this.isSelectionMode,
      selectedIds: selectedIds != null
          ? Set<String>.unmodifiable(selectedIds)
          : this.selectedIds,
    );
  }
}

/// View state machine coordinating Watch Later filtering, selection, and batch actions.
class WatchLaterViewNotifier extends Notifier<WatchLaterViewState> {
  @override
  WatchLaterViewState build() => const WatchLaterViewState();

  void setSearchQuery(String query) {
    if (state.searchQuery == query) return;
    state = state.copyWith(searchQuery: query);
  }

  void enterSelection(String videoId) {
    state = state.copyWith(
      isSelectionMode: true,
      selectedIds: {...state.selectedIds, videoId},
    );
  }

  void exitSelection() {
    if (!state.isSelectionMode && state.selectedIds.isEmpty) return;
    state = state.copyWith(
      isSelectionMode: false,
      selectedIds: const <String>{},
    );
  }

  void toggleSelect(String videoId) {
    final next = Set<String>.of(state.selectedIds);
    if (!next.remove(videoId)) {
      next.add(videoId);
    }
    state = state.copyWith(
      isSelectionMode: next.isNotEmpty,
      selectedIds: next,
    );
  }

  void toggleSelectAll(List<VideoItem> visibleVideos) {
    final ids = visibleVideos.map((v) => v.id).toSet();
    final allSelected = ids.isNotEmpty && ids.every(state.selectedIds.contains);
    final next = Set<String>.of(state.selectedIds);
    if (allSelected) {
      next.removeAll(ids);
    } else {
      next.addAll(ids);
    }
    state = state.copyWith(selectedIds: next);
  }

  void removeSingle(String videoId) {
    ref.read(watchLaterStoreProvider.notifier).removeBatch({videoId});
    if (state.selectedIds.contains(videoId)) {
      final next = Set<String>.of(state.selectedIds)..remove(videoId);
      state = state.copyWith(
        isSelectionMode: next.isNotEmpty && state.isSelectionMode,
        selectedIds: next,
      );
    }
  }

  void removeSelected() {
    if (state.selectedIds.isEmpty) return;
    final toRemove = Set<String>.of(state.selectedIds);
    ref.read(watchLaterStoreProvider.notifier).removeBatch(toRemove);
    exitSelection();
  }

  void addVideosToFolder(Iterable<String> videoIds, String folderId) {
    final favNotifier = ref.read(favoritesStoreProvider.notifier);
    for (final id in videoIds) {
      favNotifier.addVideoToFolder(id, folderId);
    }
  }
}

final watchLaterViewProvider =
    NotifierProvider<WatchLaterViewNotifier, WatchLaterViewState>(
      WatchLaterViewNotifier.new,
    );

/// Derived Watch Later queue filtered by the current boolean search query.
final filteredWatchLaterVideosProvider = Provider<List<VideoItem>>((ref) {
  final videos = ref.watch(watchLaterStoreProvider);
  final query = ref.watch(
    watchLaterViewProvider.select((s) => s.searchQuery),
  );
  final parsed = SearchQueryParser.parse(query);
  if (parsed.rawQuery.isEmpty) {
    return videos;
  }
  return List<VideoItem>.unmodifiable(
    videos.where((video) => parsed.matchesFields(video.searchableFields)),
  );
});
