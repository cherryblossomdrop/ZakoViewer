import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/search/search_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../../shared/widgets/zako_selectable_page_scaffold.dart';

const List<String> _kDayBucketOrder = ['今天', '昨天', '更早'];

/// Grouped day bucket of watch history entries.
@immutable
class WatchHistoryDayGroup {
  const WatchHistoryDayGroup({
    required this.dayBucket,
    required this.entries,
  });

  final String dayBucket;
  final List<WatchHistoryEntry> entries;
}

/// Immutable UI state for the Watch History page search and multi-selection.
@immutable
class WatchHistoryViewState {
  const WatchHistoryViewState({
    this.searchQuery = '',
    this.isSelectionMode = false,
    this.selectedIds = const <String>{},
  });

  final String searchQuery;
  final bool isSelectionMode;
  final Set<String> selectedIds;

  WatchHistoryViewState copyWith({
    String? searchQuery,
    bool? isSelectionMode,
    Set<String>? selectedIds,
  }) {
    return WatchHistoryViewState(
      searchQuery: searchQuery ?? this.searchQuery,
      isSelectionMode: isSelectionMode ?? this.isSelectionMode,
      selectedIds: selectedIds != null
          ? Set<String>.unmodifiable(selectedIds)
          : this.selectedIds,
    );
  }
}

/// View state machine coordinating Watch History filtering, selection, and batch actions.
class WatchHistoryViewNotifier extends Notifier<WatchHistoryViewState> {
  @override
  WatchHistoryViewState build() => const WatchHistoryViewState();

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

  void toggleSelectAll(List<WatchHistoryEntry> visibleEntries) {
    state = state.copyWith(
      selectedIds: SingleIdSelectionHelper.toggleAll(
        state.selectedIds,
        visibleEntries.map((e) => e.videoId),
      ),
    );
  }

  void deleteSingle(String videoId) {
    ref.read(watchHistoryStoreProvider.notifier).deleteEntries({videoId});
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

  void deleteSelected() {
    if (state.selectedIds.isEmpty) return;
    final toDelete = Set<String>.of(state.selectedIds);
    ref.read(watchHistoryStoreProvider.notifier).deleteEntries(toDelete);
    exitSelection();
  }

  void clearAll() {
    ref.read(watchHistoryStoreProvider.notifier).clearAll();
    exitSelection();
  }

  void addVideosToFolder(Iterable<String> videoIds, String folderId) {
    final favNotifier = ref.read(favoritesStoreProvider.notifier);
    for (final id in videoIds) {
      favNotifier.addVideoToFolder(id, folderId);
    }
  }

  int addVideosToWatchLater(Iterable<String> videoIds) {
    final videoMap = ref.read(videosByIdProvider);
    final validIds = [
      for (final id in videoIds)
        if (videoMap.containsKey(id)) id,
    ];
    if (validIds.isEmpty) return 0;
    final beforeCount = ref.read(watchLaterStoreProvider).length;
    ref.read(watchLaterStoreProvider.notifier).addAllByIds(validIds);
    final afterCount = ref.read(watchLaterStoreProvider).length;
    return afterCount - beforeCount;
  }
}

final watchHistoryViewProvider =
    NotifierProvider<WatchHistoryViewNotifier, WatchHistoryViewState>(
      WatchHistoryViewNotifier.new,
    );

/// Derived watch history entries filtered by the current boolean search query.
final filteredWatchHistoryEntriesProvider = Provider<List<WatchHistoryEntry>>((
  ref,
) {
  final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
  final entries = ref.watch(watchHistoryStoreProvider);
  final visible = sfwOnly
      ? List<WatchHistoryEntry>.unmodifiable(entries.where((e) => !e.isNsfw))
      : entries;
  final query = ref.watch(
    watchHistoryViewProvider.select((s) => s.searchQuery),
  );
  final parsed = SearchQueryParser.parse(query);
  if (parsed.rawQuery.isEmpty) {
    return visible;
  }
  return List<WatchHistoryEntry>.unmodifiable(
    visible.where(
      (entry) => parsed.matchesFields([
        entry.title,
        entry.videoId,
        entry.dayBucket,
        entry.watchedAt,
      ]),
    ),
  );
});

/// Derived watch history entries grouped by day bucket in canonical display order.
final groupedWatchHistoryProvider = Provider<List<WatchHistoryDayGroup>>((ref) {
  final filtered = ref.watch(filteredWatchHistoryEntriesProvider);
  final buckets = <String, List<WatchHistoryEntry>>{
    for (final bucket in _kDayBucketOrder) bucket: <WatchHistoryEntry>[],
  };
  for (final entry in filtered) {
    buckets.putIfAbsent(entry.dayBucket, () => <WatchHistoryEntry>[]).add(entry);
  }
  return List<WatchHistoryDayGroup>.unmodifiable([
    for (final entry in buckets.entries)
      if (entry.value.isNotEmpty)
        WatchHistoryDayGroup(
          dayBucket: entry.key,
          entries: List<WatchHistoryEntry>.unmodifiable(entry.value),
        ),
  ]);
});
