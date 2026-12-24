import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/search/search_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';

/// Strict 3-state selection discriminator (+ `none`) per AGENTS.md §5.
enum FavoriteSelectionKind { none, videosOnly, foldersOnly, mixed }

/// Immutable view and multi-select state for [FavoritesPage].
@immutable
class FavoritesViewState {
  const FavoritesViewState({
    this.searchQuery = '',
    this.isSelectionMode = false,
    this.selectedFolderIds = const <String>{},
    this.selectedItemIds = const <String>{},
  });

  final String searchQuery;
  final bool isSelectionMode;
  final Set<String> selectedFolderIds;
  final Set<String> selectedItemIds;

  int get selectedCount => selectedFolderIds.length + selectedItemIds.length;

  FavoriteSelectionKind get selectionKind {
    final hasFolders = selectedFolderIds.isNotEmpty;
    final hasItems = selectedItemIds.isNotEmpty;
    if (!hasFolders && !hasItems) return FavoriteSelectionKind.none;
    if (!hasFolders && hasItems) return FavoriteSelectionKind.videosOnly;
    if (hasFolders && !hasItems) return FavoriteSelectionKind.foldersOnly;
    return FavoriteSelectionKind.mixed;
  }

  FavoritesViewState copyWith({
    String? searchQuery,
    bool? isSelectionMode,
    Set<String>? selectedFolderIds,
    Set<String>? selectedItemIds,
  }) {
    return FavoritesViewState(
      searchQuery: searchQuery ?? this.searchQuery,
      isSelectionMode: isSelectionMode ?? this.isSelectionMode,
      selectedFolderIds: selectedFolderIds ?? this.selectedFolderIds,
      selectedItemIds: selectedItemIds ?? this.selectedItemIds,
    );
  }
}

/// Collects [rootId] and all descendant folder IDs under it.
Set<String> collectFavoriteSubtreeFolderIds(
  String rootId,
  List<FavoriteFolder> folders,
) {
  final result = <String>{rootId};
  var added = true;
  while (added) {
    added = false;
    for (final folder in folders) {
      if (folder.parentId != null &&
          result.contains(folder.parentId) &&
          result.add(folder.id)) {
        added = true;
      }
    }
  }
  return result;
}

/// Manages Favorites search query, folder navigation, and 3-state batch selection.
class FavoritesViewNotifier extends Notifier<FavoritesViewState> {
  @override
  FavoritesViewState build() {
    ref.listen<bool>(sfwOnlyEnabledProvider, (prev, next) {
      if (!next) return;
      final store = ref.read(favoritesStoreProvider);
      final visibleId = resolveVisibleFavoriteFolderId(
        currentFolderId: store.currentFolderId,
        folders: store.folders,
        sfwOnly: true,
      );
      if (visibleId != store.currentFolderId) {
        ref.read(favoritesStoreProvider.notifier).enterFolder(visibleId);
      }
      if (state.isSelectionMode) {
        exitSelection();
      }
    });
    return const FavoritesViewState();
  }

  void setSearchQuery(String query) {
    if (state.searchQuery == query) return;
    state = state.copyWith(searchQuery: query);
  }

  void enterFolder(String folderId) {
    exitSelection();
    ref.read(favoritesStoreProvider.notifier).enterFolder(folderId);
  }

  void navigateToBreadcrumb(String folderId) => enterFolder(folderId);

  void enterSelectionMode() {
    if (state.isSelectionMode) return;
    state = state.copyWith(
      isSelectionMode: true,
      selectedFolderIds: const <String>{},
      selectedItemIds: const <String>{},
    );
  }

  void enterSelectionWithFolder(String folderId) {
    state = state.copyWith(
      isSelectionMode: true,
      selectedFolderIds: Set<String>.unmodifiable({folderId}),
      selectedItemIds: const <String>{},
    );
  }

  void enterSelectionWithItem(String itemId) {
    state = state.copyWith(
      isSelectionMode: true,
      selectedFolderIds: const <String>{},
      selectedItemIds: Set<String>.unmodifiable({itemId}),
    );
  }

  void exitSelection() {
    if (!state.isSelectionMode &&
        state.selectedFolderIds.isEmpty &&
        state.selectedItemIds.isEmpty) {
      return;
    }
    state = state.copyWith(
      isSelectionMode: false,
      selectedFolderIds: const <String>{},
      selectedItemIds: const <String>{},
    );
  }

  void toggleFolderSelection(String folderId) {
    final next = Set<String>.of(state.selectedFolderIds);
    if (!next.add(folderId)) {
      next.remove(folderId);
    }
    state = state.copyWith(
      selectedFolderIds: Set<String>.unmodifiable(next),
    );
  }

  void toggleItemSelection(String itemId) {
    final next = Set<String>.of(state.selectedItemIds);
    if (!next.add(itemId)) {
      next.remove(itemId);
    }
    state = state.copyWith(
      selectedItemIds: Set<String>.unmodifiable(next),
    );
  }

  void toggleSelectAll({
    required List<FavoriteFolder> visibleFolders,
    required List<FavoriteVideo> visibleItems,
  }) {
    final selectableFolderIds = {
      for (final f in visibleFolders)
        if (f.parentId != null) f.id,
    };
    final selectableItemIds = {for (final i in visibleItems) i.id};
    final allSelected =
        (selectableFolderIds.isNotEmpty || selectableItemIds.isNotEmpty) &&
        state.selectedFolderIds.containsAll(selectableFolderIds) &&
        state.selectedItemIds.containsAll(selectableItemIds);

    if (allSelected) {
      state = state.copyWith(
        selectedFolderIds: const <String>{},
        selectedItemIds: const <String>{},
      );
    } else {
      state = state.copyWith(
        selectedFolderIds: Set<String>.unmodifiable(selectableFolderIds),
        selectedItemIds: Set<String>.unmodifiable(selectableItemIds),
      );
    }
  }

  void deleteSelected() {
    final storeNotifier = ref.read(favoritesStoreProvider.notifier);
    if (state.selectedItemIds.isNotEmpty) {
      storeNotifier.removeItems(Set<String>.of(state.selectedItemIds));
    }
    if (state.selectedFolderIds.isNotEmpty) {
      storeNotifier.deleteFolders(Set<String>.of(state.selectedFolderIds));
    }
    exitSelection();
  }

  void moveSelected(String targetFolderId) {
    if (state.selectedFolderIds.isEmpty && state.selectedItemIds.isEmpty) {
      exitSelection();
      return;
    }
    ref.read(favoritesStoreProvider.notifier).moveItemsAndFolders(
          folderIds: Set<String>.of(state.selectedFolderIds),
          itemIds: Set<String>.of(state.selectedItemIds),
          targetFolderId: targetFolderId,
        );
    exitSelection();
  }

  /// Adds selected favorite videos to watch-later, exits selection, and returns count.
  int addSelectedItemsToWatchLater() {
    final selectedIds = state.selectedItemIds;
    if (selectedIds.isEmpty) {
      exitSelection();
      return 0;
    }
    final items = ref.read(favoritesStoreProvider).items;
    final videoIds = [
      for (final item in items)
        if (selectedIds.contains(item.id)) item.videoId,
    ];
    if (videoIds.isNotEmpty) {
      ref.read(watchLaterStoreProvider.notifier).addAllByIds(videoIds);
    }
    final count = videoIds.length;
    exitSelection();
    return count;
  }
}

final favoritesViewProvider =
    NotifierProvider<FavoritesViewNotifier, FavoritesViewState>(
  FavoritesViewNotifier.new,
);

/// Memoized direct child counts (`folderId -> childFolderCount + childItemCount`).
final favoritesDirectChildCountsProvider = Provider<Map<String, int>>((ref) {
  final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
  final folders = ref.watch(favoritesStoreProvider.select((s) => s.folders));
  final items = ref.watch(favoritesStoreProvider.select((s) => s.items));
  final nsfwFolderIds = sfwOnly
      ? collectEffectiveNsfwFolderIds(folders)
      : const <String>{};
  final counts = <String, int>{};
  for (final folder in folders) {
    if (nsfwFolderIds.contains(folder.id)) continue;
    final parentId = folder.parentId;
    if (parentId != null) {
      counts[parentId] = (counts[parentId] ?? 0) + 1;
    }
  }
  for (final item in items) {
    if (sfwOnly && (item.isNsfw || nsfwFolderIds.contains(item.folderId))) {
      continue;
    }
    counts[item.folderId] = (counts[item.folderId] ?? 0) + 1;
  }
  return Map<String, int>.unmodifiable(counts);
});

/// Memoized visible folders and items slice for the current folder & search query.
final favoritesVisibleSliceProvider =
    Provider<({List<FavoriteFolder> folders, List<FavoriteVideo> items})>((ref) {
  final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
  final store = ref.watch(favoritesStoreProvider);
  final searchQuery = ref.watch(
    favoritesViewProvider.select((s) => s.searchQuery),
  );
  final catalogMap = ref.watch(videosByIdProvider);
  final parsed = SearchQueryParser.parse(searchQuery);
  final nsfwFolderIds = sfwOnly
      ? collectEffectiveNsfwFolderIds(store.folders)
      : const <String>{};
  final effectiveFolderId = resolveVisibleFavoriteFolderId(
    currentFolderId: store.currentFolderId,
    folders: store.folders,
    sfwOnly: sfwOnly,
  );

  if (parsed.rawQuery.isEmpty) {
    final folders = List<FavoriteFolder>.unmodifiable(
      store.folders.where(
        (f) => f.parentId == effectiveFolderId && !nsfwFolderIds.contains(f.id),
      ),
    );
    final items = List<FavoriteVideo>.unmodifiable(
      store.items.where(
        (i) =>
            i.folderId == effectiveFolderId &&
            (!sfwOnly || (!i.isNsfw && !nsfwFolderIds.contains(i.folderId))),
      ),
    );
    return (folders: folders, items: items);
  }

  final subtreeIds = collectFavoriteSubtreeFolderIds(
    effectiveFolderId,
    store.folders,
  );
  final folders = List<FavoriteFolder>.unmodifiable(
    store.folders.where(
      (f) =>
          f.id != effectiveFolderId &&
          f.parentId != null &&
          !nsfwFolderIds.contains(f.id) &&
          subtreeIds.contains(f.id) &&
          parsed.matchesText(f.name),
    ),
  );
  final items = List<FavoriteVideo>.unmodifiable(
    store.items.where((item) {
      if (sfwOnly && (item.isNsfw || nsfwFolderIds.contains(item.folderId))) {
        return false;
      }
      if (!subtreeIds.contains(item.folderId)) return false;
      final video = catalogMap[item.videoId];
      final fields = <String>[
        item.customTitle,
        if (video != null) ...video.searchableFields,
      ];
      return parsed.matchesFields(fields);
    }),
  );
  return (folders: folders, items: items);
});
