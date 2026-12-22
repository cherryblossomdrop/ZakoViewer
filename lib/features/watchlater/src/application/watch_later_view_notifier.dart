import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/search/search_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../../shared/widgets/zako_selectable_page_scaffold.dart';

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
    final next = SingleIdSelectionHelper.enter(state.selectedIds, videoId);
    state = state.copyWith(
      isSelectionMode: next.isSelectionMode,
      selectedIds: next.selectedIds,
    );
  }

  void exitSelection() {
    if (!state.isSelectionMode && state.selectedIds.isEmpty) return;
    final next = SingleIdSelectionHelper.exit();
    state = state.copyWith(
      isSelectionMode: next.isSelectionMode,
      selectedIds: next.selectedIds,
    );
  }

  void toggleSelect(String videoId) {
    final next = SingleIdSelectionHelper.toggle(state.selectedIds, videoId);
    state = state.copyWith(
      isSelectionMode: next.isSelectionMode,
      selectedIds: next.selectedIds,
    );
  }

  void toggleSelectAll(List<VideoItem> visibleVideos) {
    state = state.copyWith(
      selectedIds: SingleIdSelectionHelper.toggleAll(
        state.selectedIds,
        visibleVideos.map((v) => v.id),
      ),
    );
  }

  void removeSingle(String videoId) {
    ref.read(watchLaterStoreProvider.notifier).removeBatch({videoId});
    final next = SingleIdSelectionHelper.removeId(
      isSelectionMode: state.isSelectionMode,
      current: state.selectedIds,
      id: videoId,
    );
    if (next.selectedIds != state.selectedIds) {
      state = state.copyWith(
        isSelectionMode: next.isSelectionMode,
        selectedIds: next.selectedIds,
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
  final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
  final videos = ref.watch(watchLaterStoreProvider);
  final visible = sfwOnly
      ? List<VideoItem>.unmodifiable(videos.where((v) => !v.isNsfw))
      : videos;
  final query = ref.watch(
    watchLaterViewProvider.select((s) => s.searchQuery),
  );
  final parsed = SearchQueryParser.parse(query);
  if (parsed.rawQuery.isEmpty) {
    return visible;
  }
  return List<VideoItem>.unmodifiable(
    visible.where((video) => parsed.matchesFields(video.searchableFields)),
  );
});
