import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'catalog_repository.dart';
import 'library_notifiers.dart';
import 'library_repositories.dart';
import 'video_id_alias_index.dart';

/// Interactive favorites folder tree + item state.
@immutable
class FavoritesStoreState {
  const FavoritesStoreState({
    required this.folders,
    required this.items,
    required this.currentFolderId,
  });

  final List<FavoriteFolder> folders;
  final List<FavoriteVideo> items;
  final String currentFolderId;

  List<FavoriteFolder> get breadcrumbs {
    final map = {for (final f in folders) f.id: f};
    final trail = <FavoriteFolder>[];
    String? cursor = currentFolderId;
    var guard = 0;
    while (cursor != null && map.containsKey(cursor) && guard < 32) {
      final folder = map[cursor]!;
      trail.insert(0, folder);
      cursor = folder.parentId;
      guard++;
    }
    return trail;
  }

  FavoritesStoreState copyWith({
    List<FavoriteFolder>? folders,
    List<FavoriteVideo>? items,
    String? currentFolderId,
  }) => FavoritesStoreState(
    folders: folders ?? this.folders,
    items: items ?? this.items,
    currentFolderId: currentFolderId ?? this.currentFolderId,
  );
}

class FavoritesStoreNotifier extends Notifier<FavoritesStoreState> {
  int _counter = 100;
  // Cold-start first-frame readiness (null-stream repos are synchronously
  // ready). Until ready, persists carry a partial list; the Drift repo
  // upserts only, and first-frame handling below preserves optimistic adds.
  bool _foldersReady = true;
  bool _itemsReady = true;

  @override
  FavoritesStoreState build() {
    final repo = ref.watch(favoritesRepositoryProvider);
    final folders = repo.loadFolders();
    final items = repo.loadItems();

    ref.listen<bool>(sfwOnlyEnabledProvider, (prev, next) {
      if (!next) return;
      final visibleId = resolveVisibleFavoriteFolderId(
        currentFolderId: state.currentFolderId,
        folders: state.folders,
        sfwOnly: true,
      );
      if (visibleId != state.currentFolderId) {
        state = state.copyWith(currentFolderId: visibleId);
      }
    });

    final foldersStream = repo.watchFolders();
    _foldersReady = foldersStream == null;
    bindLibraryStream(ref, foldersStream, (emittedFolders) {
      var nextFolders = emittedFolders;
      if (!_foldersReady) {
        _foldersReady = true;
        // Preserve folders created before the first frame if this snapshot
        // predates their insert, then persist the now-complete list.
        final emittedIds = {for (final f in emittedFolders) f.id};
        final optimistic = [
          for (final f in state.folders)
            if (f.id.startsWith('folder_') && !emittedIds.contains(f.id)) f,
        ];
        if (optimistic.isNotEmpty) {
          nextFolders = [...emittedFolders, ...optimistic];
          scheduleMicrotask(() => _persist(saveFolders: true));
        }
      }
      final candidateId = nextFolders.any((f) => f.id == state.currentFolderId)
          ? state.currentFolderId
          : (nextFolders.any((f) => f.id == 'root')
                ? 'root'
                : (nextFolders.firstOrNull?.id ?? 'root'));
      final resolvedId = resolveVisibleFavoriteFolderId(
        currentFolderId: candidateId,
        folders: nextFolders,
        sfwOnly: ref.read(sfwOnlyEnabledProvider),
      );
      state = state.copyWith(folders: nextFolders, currentFolderId: resolvedId);
    });
    final itemsStream = repo.watchItems();
    _itemsReady = itemsStream == null;
    bindLibraryStream(ref, itemsStream, (emittedItems) {
      var nextItems = emittedItems;
      if (!_itemsReady) {
        _itemsReady = true;
        final emittedKeys = {
          for (final i in emittedItems) '${i.folderId}_${i.videoId}',
        };
        final optimistic = [
          for (final i in state.items)
            if (i.id.startsWith('fav_') &&
                !emittedKeys.contains('${i.folderId}_${i.videoId}'))
              i,
        ];
        if (optimistic.isNotEmpty) {
          nextItems = [...optimistic, ...emittedItems];
          scheduleMicrotask(() => _persist(saveItems: true));
        }
      }
      state = state.copyWith(items: nextItems);
    });

    final initialFolderId = folders.any((f) => f.id == 'root')
        ? 'root'
        : (folders.firstOrNull?.id ?? 'root');
    return FavoritesStoreState(
      folders: folders,
      items: items,
      currentFolderId: initialFolderId,
    );
  }

  void _persist({bool saveFolders = false, bool saveItems = false}) {
    final repo = ref.read(favoritesRepositoryProvider);
    if (saveFolders) unawaited(repo.saveFolders(state.folders));
    if (saveItems) unawaited(repo.saveItems(state.items));
  }

  void enterFolder(String folderId) {
    if (state.folders.any((f) => f.id == folderId)) {
      state = state.copyWith(currentFolderId: folderId);
    }
  }

  void navigateToBreadcrumb(String folderId) => enterFolder(folderId);

  String createFolder(String name, {String? parentId}) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return state.currentFolderId;
    _counter++;
    final folder = FavoriteFolder(
      id: 'folder_$_counter',
      parentId: parentId ?? state.currentFolderId,
      name: trimmed,
      createdAt: '2026-11-26',
    );
    state = state.copyWith(folders: [...state.folders, folder]);
    _persist(saveFolders: true);
    return folder.id;
  }

  void renameFolder(String folderId, String newName) {
    final trimmed = newName.trim();
    if (trimmed.isEmpty || folderId == 'root') return;
    state = state.copyWith(
      folders: [
        for (final f in state.folders)
          if (f.id == folderId) f.copyWith(name: trimmed) else f,
      ],
    );
    _persist(saveFolders: true);
  }

  /// Marks or unmarks a subfolder as NSFW (root folder is always immutable SFW).
  void setFolderNsfw(String folderId, bool isNsfw) {
    if (folderId == 'root') return;
    var changed = false;
    final nextFolders = <FavoriteFolder>[
      for (final f in state.folders)
        if (f.id == folderId && f.parentId != null && f.isNsfw != isNsfw) ...[
          (() {
            changed = true;
            return f.copyWith(isNsfw: isNsfw);
          })(),
        ] else
          f,
    ];
    if (!changed) return;
    state = state.copyWith(folders: nextFolders);
    _persist(saveFolders: true);
  }

  /// Toggles the custom NSFW flag on a subfolder and returns the new value.
  bool toggleFolderNsfw(String folderId) {
    final target = state.folders.where((f) => f.id == folderId).firstOrNull;
    if (target == null || target.parentId == null || folderId == 'root') {
      return false;
    }
    final next = !target.isNsfw;
    setFolderNsfw(folderId, next);
    return next;
  }

  void deleteFolders(Set<String> folderIds) {
    final toRemove = <String>{};
    void collect(String id) {
      if (id == 'root' || !toRemove.add(id)) return;
      for (final child in state.folders.where((f) => f.parentId == id)) {
        collect(child.id);
      }
    }

    for (final id in folderIds) {
      collect(id);
    }
    if (toRemove.isEmpty) return;

    final nextFolderId = toRemove.contains(state.currentFolderId)
        ? 'root'
        : state.currentFolderId;
    state = state.copyWith(
      folders: state.folders.where((f) => !toRemove.contains(f.id)).toList(),
      items: state.items.where((i) => !toRemove.contains(i.folderId)).toList(),
      currentFolderId: nextFolderId,
    );
    _persist(saveFolders: true, saveItems: true);
  }

  void renameItem(String itemId, String newTitle) {
    final trimmed = newTitle.trim();
    if (trimmed.isEmpty) return;
    state = state.copyWith(
      items: [
        for (final item in state.items)
          if (item.id == itemId) item.copyWith(customTitle: trimmed) else item,
      ],
    );
    _persist(saveItems: true);
  }

  void moveItemsAndFolders({
    Set<String> itemIds = const {},
    Set<String> folderIds = const {},
    required String targetFolderId,
  }) {
    if (!state.folders.any((f) => f.id == targetFolderId)) return;
    state = state.copyWith(
      folders: [
        for (final f in state.folders)
          if (folderIds.contains(f.id) && f.id != 'root' && f.id != targetFolderId)
            f.copyWith(parentId: targetFolderId)
          else
            f,
      ],
      items: [
        for (final item in state.items)
          if (itemIds.contains(item.id)) item.copyWith(folderId: targetFolderId) else item,
      ],
    );
    _persist(saveFolders: folderIds.isNotEmpty, saveItems: itemIds.isNotEmpty);
  }

  void addVideoToFolder(String videoId, String folderId, {String? customTitle}) {
    final equivalentIds = ref.read(videoIdAliasIndexProvider).equivalentIds(videoId);
    if (state.items.any((i) => i.folderId == folderId && equivalentIds.contains(i.videoId.trim()))) {
      return;
    }
    final byId = ref.read(videosByIdProvider);
    VideoItem? video;
    for (final id in equivalentIds) {
      video = byId[id];
      if (video != null) break;
    }
    final dl = ref.read(downloadsStoreProvider).tasks.where((t) => equivalentIds.contains(t.videoId.trim())).firstOrNull;
    final hist = ref.read(watchHistoryStoreProvider).where((h) => equivalentIds.contains(h.videoId.trim())).firstOrNull;
    final later = ref.read(watchLaterStoreProvider).where((v) => equivalentIds.contains(v.id.trim())).firstOrNull;
    String pick(Iterable<String?> candidates) {
      for (final c in candidates) {
        if (c != null && c.trim().isNotEmpty) return c.trim();
      }
      return '';
    }

    _counter++;
    final item = FavoriteVideo(
      id: 'fav_$_counter',
      folderId: folderId,
      videoId: videoId,
      customTitle: customTitle ??
          (pick([video?.title, dl?.title, hist?.title, later?.title]).isNotEmpty
              ? pick([video?.title, dl?.title, hist?.title, later?.title])
              : videoId),
      addedAt: '2026-11-26',
      coverUrl: pick([video?.coverUrl, dl?.coverUrl, hist?.coverUrl, later?.coverUrl]),
      duration: pick([video?.duration, dl?.duration, hist?.duration, later?.duration]),
      author: pick([video?.subtitle, dl?.author, hist?.author, later?.subtitle]),
      viewsLabel: pick([
        if (video != null && video.badges.isNotEmpty)
          video.badges.join(' · '),
        dl?.viewsLabel,
        hist?.viewsLabel,
        if (later != null && later.badges.isNotEmpty)
          later.badges.join(' · '),
      ]),
      isVip:
          (video?.isAccessLocked ?? false) ||
          (hist?.isVip ?? false) ||
          (later?.isAccessLocked ?? false),
      isNsfw:
          video?.isNsfw ??
          dl?.isNsfw ??
          hist?.isNsfw ??
          later?.isNsfw ??
          (ref.read(activeDataSourceProvider)?.isNsfw ?? false),
    );
    state = state.copyWith(items: [item, ...state.items]);
    _persist(saveItems: true);
  }

  void removeItems(Set<String> itemIds) {
    state = state.copyWith(
      items: state.items.where((i) => !itemIds.contains(i.id)).toList(),
    );
    _persist(saveItems: true);
  }
}

final favoritesStoreProvider =
    NotifierProvider<FavoritesStoreNotifier, FavoritesStoreState>(
      FavoritesStoreNotifier.new,
    );
