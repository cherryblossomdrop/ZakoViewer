import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'catalog_repository.dart';
import 'downloads_store_notifier.dart';
import 'library_repositories.dart';
import 'video_id_alias_index.dart';

export 'downloads_store_notifier.dart';

void _bindStream<T>(Ref ref, Stream<T>? stream, void Function(T data) onData) {
  if (stream == null) return;
  final sub = stream.listen(onData);
  ref.onDispose(sub.cancel);
}

/// Search history state supporting single removal, clear all, add, and SFW-only hiding.
class SearchHistoryNotifier extends Notifier<List<String>> {
  List<SearchHistoryEntity> _allEntries = const [];

  List<String> _projectVisible(List<SearchHistoryEntity> entries, bool sfwOnly) {
    return List<String>.unmodifiable([
      for (final e in entries)
        if (!sfwOnly || !e.isNsfw) e.query,
    ]);
  }

  @override
  List<String> build() {
    final repo = ref.watch(historyRepositoryProvider);
    final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
    final entityStream = repo.watchSearchHistoryEntities();
    if (entityStream != null) {
      _bindStream<List<SearchHistoryEntity>>(ref, entityStream, (entries) {
        _allEntries = List<SearchHistoryEntity>.unmodifiable(entries);
        state = _projectVisible(_allEntries, ref.read(sfwOnlyEnabledProvider));
      });
    } else {
      _bindStream(ref, repo.watchSearchHistory(), (queries) {
        final prevRating = {for (final e in _allEntries) e.query: e.isNsfw};
        _allEntries = List<SearchHistoryEntity>.unmodifiable([
          for (final q in queries)
            SearchHistoryEntity(
              query: q,
              searchedAt: 0,
              isNsfw: prevRating[q] ?? false,
            ),
        ]);
        state = _projectVisible(_allEntries, ref.read(sfwOnlyEnabledProvider));
      });
    }
    _allEntries = List<SearchHistoryEntity>.unmodifiable(
      repo.loadSearchHistoryEntities(),
    );
    return _projectVisible(_allEntries, sfwOnly);
  }

  void add(String query, {bool? isNsfw}) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    final sfwOnly = ref.read(sfwOnlyEnabledProvider);
    final resolvedNsfw =
        isNsfw ??
        (sfwOnly
            ? false
            : (ref.read(activeDataSourceProvider)?.isNsfw ?? false));
    final entry = SearchHistoryEntity(
      query: trimmed,
      searchedAt: DateTime.now().millisecondsSinceEpoch,
      isNsfw: resolvedNsfw,
    );
    _allEntries = List<SearchHistoryEntity>.unmodifiable([
      entry,
      for (final item in _allEntries)
        if (item.query != trimmed) item,
    ].take(50));
    state = _projectVisible(_allEntries, sfwOnly).take(12).toList(growable: false);
    unawaited(
      ref
          .read(historyRepositoryProvider)
          .upsertSearchHistory(trimmed, isNsfw: resolvedNsfw),
    );
  }

  void remove(String query) {
    final nextAll = [
      for (final item in _allEntries)
        if (item.query != query) item,
    ];
    if (nextAll.length == _allEntries.length) return;
    _allEntries = List<SearchHistoryEntity>.unmodifiable(nextAll);
    state = _projectVisible(_allEntries, ref.read(sfwOnlyEnabledProvider));
    unawaited(ref.read(historyRepositoryProvider).deleteSearchHistory(query));
  }

  void clear() {
    if (_allEntries.isEmpty && state.isEmpty) return;
    final sfwOnly = ref.read(sfwOnlyEnabledProvider);
    if (sfwOnly) {
      // Hide-only: only clear visible SFW search entries; preserve hidden NSFW ones.
      final hidden = [for (final e in _allEntries) if (e.isNsfw) e];
      final removed = [for (final e in _allEntries) if (!e.isNsfw) e.query];
      _allEntries = List<SearchHistoryEntity>.unmodifiable(hidden);
      state = const [];
      final repo = ref.read(historyRepositoryProvider);
      for (final q in removed) {
        unawaited(repo.deleteSearchHistory(q));
      }
      return;
    }
    _allEntries = const [];
    state = const [];
    unawaited(ref.read(historyRepositoryProvider).clearSearchHistory());
  }
}

final searchHistoryProvider =
    NotifierProvider<SearchHistoryNotifier, List<String>>(SearchHistoryNotifier.new);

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
    _bindStream(ref, foldersStream, (emittedFolders) {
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
    _bindStream(ref, itemsStream, (emittedItems) {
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

/// Interactive watch history state respecting incognito mode.
class WatchHistoryStoreNotifier extends Notifier<List<WatchHistoryEntry>> {
  @override
  List<WatchHistoryEntry> build() {
    final repo = ref.watch(historyRepositoryProvider);
    _bindStream(ref, repo.watchEntries(), (e) => state = List<WatchHistoryEntry>.unmodifiable(e));
    return repo.loadEntries();
  }

  void deleteEntries(Set<String> videoIds) {
    if (videoIds.isEmpty) return;
    state = List<WatchHistoryEntry>.unmodifiable(
      state.where((e) => !videoIds.contains(e.videoId)),
    );
    unawaited(_runRepoOp('delete', () => ref.read(historyRepositoryProvider).deleteEntriesByIds(videoIds)));
  }

  void clearAll() {
    state = const [];
    unawaited(_runRepoOp('clear', () => ref.read(historyRepositoryProvider).clearEntries()));
  }

  Future<void> _runRepoOp(String op, Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (ref.mounted) {
        ref.read(logsProvider.notifier).error('WatchHistory', 'History $op failed: $e');
      }
    }
  }

  void recordWatch(
    VideoItem video, {
    String progressLabel = '00:00',
    int playbackPositionMs = -1,
    int totalDurationMs = -1,
    bool preserveExistingProgressOnLowPosition = false,
    Iterable<String> aliasVideoIds = const [],
  }) {
    if (ref.read(settingsProvider).incognitoMode) {
      ref.read(logsProvider.notifier).info(
        'WatchHistory',
        'Skipped recordWatch: ${formatLogFields({'reason': 'incognito', 'videoId': video.id, 'sourceId': video.sourceId})}',
      );
      return;
    }
    final aliasIndex = ref.read(videoIdAliasIndexProvider);
    final equivalentIds = aliasIndex.expandAll(
      [video.id, ...aliasVideoIds],
      sourceId: video.sourceId,
    );
    final matches = [
      for (final e in state)
        if (equivalentIds.contains(e.videoId.trim())) e,
    ];
    final preferredCanonical = aliasIndex.canonicalIdFor(
      video.id,
      sourceId: video.sourceId,
    );
    final targetId = (preferredCanonical != null &&
            matches.any((e) => e.videoId.trim() == preferredCanonical))
        ? preferredCanonical
        : video.id.trim();
    final bestPosPrev = matches
        .where((e) => e.playbackPositionMs > 0)
        .firstOrNull;
    final prev =
        matches.where((e) => e.videoId.trim() == targetId).firstOrNull ??
        bestPosPrev ??
        matches.firstOrNull;
    final bestPrevPosMs =
        bestPosPrev?.playbackPositionMs ?? (prev?.playbackPositionMs ?? 0);
    final bestPrevTotalMs = matches
            .where((e) => e.totalDurationMs > 0)
            .firstOrNull
            ?.totalDurationMs ??
        (prev?.totalDurationMs ?? 0);
    final protectLow =
        preserveExistingProgressOnLowPosition &&
        playbackPositionMs >= 0 &&
        playbackPositionMs < 3000;
    final keepPrevPos =
        playbackPositionMs < 0 || (protectLow && bestPrevPosMs > 0);
    final resolvedPosMs = keepPrevPos ? bestPrevPosMs : playbackPositionMs;
    final resolvedTotalMs = totalDurationMs > 0
        ? totalDurationMs
        : bestPrevTotalMs;
    final resolvedLabel = keepPrevPos &&
            bestPosPrev != null &&
            bestPosPrev.progressLabel.isNotEmpty
        ? bestPosPrev.progressLabel
        : (playbackPositionMs < 0 &&
                  progressLabel == '00:00' &&
                  prev != null &&
                  prev.progressLabel.isNotEmpty
              ? prev.progressLabel
              : progressLabel);

    final optimistic = WatchHistoryEntry(
      videoId: targetId,
      title: video.title.isNotEmpty ? video.title : (prev?.title ?? targetId),
      duration: video.duration.isNotEmpty ? video.duration : (prev?.duration ?? ''),
      progressLabel: resolvedLabel,
      dayBucket: '今天',
      watchedAt: '刚刚',
      posterSeed: video.posterSeed,
      coverUrl: video.coverUrl.isNotEmpty ? video.coverUrl : (prev?.coverUrl ?? ''),
      author: video.subtitle.isNotEmpty ? video.subtitle : (prev?.author ?? ''),
      viewsLabel: video.badges.isNotEmpty
          ? video.badges.join(' · ')
          : (prev?.viewsLabel ?? ''),
      isVip: video.isAccessLocked || (prev?.isVip ?? false),
      isNsfw: video.isNsfw || (prev?.isNsfw ?? false),
      playbackPositionMs: resolvedPosMs,
      totalDurationMs: resolvedTotalMs,
    );
    state = List<WatchHistoryEntry>.unmodifiable([
      optimistic,
      for (final e in state)
        if (!equivalentIds.contains(e.videoId.trim())) e,
    ]);
    final repoEntry = WatchHistoryEntry(
      videoId: optimistic.videoId,
      title: optimistic.title,
      duration: optimistic.duration,
      progressLabel: optimistic.progressLabel,
      dayBucket: optimistic.dayBucket,
      watchedAt: optimistic.watchedAt,
      posterSeed: optimistic.posterSeed,
      coverUrl: optimistic.coverUrl,
      author: optimistic.author,
      viewsLabel: optimistic.viewsLabel,
      isVip: optimistic.isVip,
      isNsfw: optimistic.isNsfw,
      playbackPositionMs: playbackPositionMs,
      totalDurationMs: totalDurationMs,
    );
    unawaited(
      _runRepoOp(
        'upsert($targetId)',
        () => ref.read(historyRepositoryProvider).upsertEntry(
          repoEntry,
          mergeAliasIds: equivalentIds,
          preserveExistingProgressOnLowPosition:
              preserveExistingProgressOnLowPosition,
        ),
      ),
    );
    ref.read(logsProvider.notifier).info(
      'WatchHistory',
      'Recorded watch: ${formatLogFields({'videoId': targetId, 'sourceId': video.sourceId, 'posMs': resolvedPosMs, if (equivalentIds.length > 1) 'mergedAliases': equivalentIds.length})}',
    );
  }
}

/// Resolves [VideoItem] metadata for watch history across catalog, downloads,
/// favorites, watch-later, existing history, or offline local path fallback.
VideoItem? resolveVideoForWatchHistory(
  Ref ref,
  String videoId, {
  VideoItem? primary,
  String localPath = '',
}) {
  if (primary != null && primary.id.isNotEmpty) return primary;
  final fromCatalog = ref.read(videosByIdProvider)[videoId];
  if (fromCatalog != null) return fromCatalog;

  final sourceId =
      ref.read(dataSourceRegistryProvider).resolveSourceForVideoId(videoId)?.id ??
      '';
  final equivalentIds = ref
      .read(videoIdAliasIndexProvider)
      .equivalentIds(videoId, sourceId: sourceId);
  final byId = ref.read(videosByIdProvider);
  for (final eqId in equivalentIds) {
    final aliasCatalog = byId[eqId];
    if (aliasCatalog != null) return aliasCatalog;
  }
  final dl = ref.read(downloadsStoreProvider).tasks.where((t) => equivalentIds.contains(t.videoId.trim())).firstOrNull;
  if (dl != null) {
    final trimmedAuthor = dl.author.trim();
    final trimmedViews = dl.viewsLabel.trim();
    return VideoItem(
      id: dl.videoId,
      sourceId: dl.sourceId.isNotEmpty ? dl.sourceId : sourceId,
      title: dl.title.isNotEmpty ? dl.title : dl.videoId,
      coverUrl: dl.coverUrl,
      duration: dl.duration,
      isNsfw: dl.isNsfw,
      posterSeed: dl.posterSeed,
      subtitle: trimmedAuthor.isNotEmpty ? trimmedAuthor : trimmedViews,
      badges: [
        if (dl.resolution.trim().isNotEmpty) dl.resolution.trim(),
        if (dl.sizeLabel.trim().isNotEmpty) dl.sizeLabel.trim(),
      ],
    );
  }
  final fav = ref.read(favoritesStoreProvider).items.where((f) => equivalentIds.contains(f.videoId.trim())).firstOrNull;
  if (fav != null) {
    final trimmedAuthor = fav.author.trim();
    final trimmedViews = fav.viewsLabel.trim();
    return VideoItem(
      id: fav.videoId,
      sourceId: sourceId,
      title: fav.customTitle.isNotEmpty ? fav.customTitle : fav.videoId,
      coverUrl: fav.coverUrl,
      duration: fav.duration,
      publishDate: fav.addedAt,
      isNsfw: fav.isNsfw,
      posterSeed: fav.videoId.hashCode.abs() % 5,
      subtitle: trimmedAuthor.isNotEmpty ? trimmedAuthor : trimmedViews,
      badges: trimmedAuthor.isNotEmpty && trimmedViews.isNotEmpty
          ? [trimmedViews]
          : const [],
      accessLock: fav.isVip
          ? const MediaAccessLock(badge: '受限', title: '当前内容受限，暂不可播放')
          : null,
    );
  }
  final later = ref.read(watchLaterStoreProvider).where((v) => equivalentIds.contains(v.id.trim())).firstOrNull;
  if (later != null) return later;
  final hist = ref.read(watchHistoryStoreProvider).where((h) => equivalentIds.contains(h.videoId.trim())).firstOrNull;
  if (hist != null) {
    final trimmedAuthor = hist.author.trim();
    final trimmedViews = hist.viewsLabel.trim();
    return VideoItem(
      id: hist.videoId,
      sourceId: sourceId,
      title: hist.title.isNotEmpty ? hist.title : hist.videoId,
      coverUrl: hist.coverUrl,
      duration: hist.duration,
      isNsfw: hist.isNsfw,
      posterSeed: hist.posterSeed,
      subtitle: trimmedAuthor.isNotEmpty ? trimmedAuthor : trimmedViews,
      badges: trimmedAuthor.isNotEmpty && trimmedViews.isNotEmpty
          ? [trimmedViews]
          : const [],
      accessLock: hist.isVip
          ? const MediaAccessLock(badge: '受限', title: '当前内容受限，暂不可播放')
          : null,
    );
  }
  if (localPath.trim().isNotEmpty) {
    return VideoItem(
      id: videoId,
      sourceId: sourceId,
      title: videoId,
      isNsfw: true,
      posterSeed: videoId.hashCode.abs() % 5,
    );
  }
  return null;
}

final watchHistoryStoreProvider =
    NotifierProvider<WatchHistoryStoreNotifier, List<WatchHistoryEntry>>(
      WatchHistoryStoreNotifier.new,
    );

/// Interactive watch-later queue.
class WatchLaterStoreNotifier extends Notifier<List<VideoItem>> {
  @override
  List<VideoItem> build() {
    final repo = ref.watch(historyRepositoryProvider);
    final ids = repo.loadWatchLaterIds();
    final byId = ref.read(videosByIdProvider);
    final entityStream = repo.watchWatchLaterEntities();
    if (entityStream != null) {
      _bindStream<List<WatchLaterEntity>>(ref, entityStream, (entities) {
        final lookup = ref.read(videosByIdProvider);
        state = List<VideoItem>.unmodifiable([
          for (final e in entities)
            if (lookup[e.videoId] case final catalogVideo?)
              catalogVideo.copyWith(
                subtitle: catalogVideo.subtitle.isNotEmpty
                    ? catalogVideo.subtitle
                    : (e.author.trim().isNotEmpty
                          ? e.author.trim()
                          : e.viewsLabel.trim()),
                badges: catalogVideo.badges.isNotEmpty
                    ? catalogVideo.badges
                    : (e.viewsLabel.trim().isNotEmpty
                          ? [e.viewsLabel.trim()]
                          : const []),
                duration: catalogVideo.duration.isNotEmpty
                    ? catalogVideo.duration
                    : e.duration,
                isNsfw: catalogVideo.isNsfw || e.isNsfw,
              )
            else
              e.toVideoItem(),
        ]);
      });
    } else {
      _bindStream<List<String>>(ref, repo.watchWatchLaterIds(), (nextIds) {
        final lookup = ref.read(videosByIdProvider);
        state = List<VideoItem>.unmodifiable([for (final id in nextIds) ?lookup[id]]);
      });
    }
    return List<VideoItem>.unmodifiable([for (final id in ids) ?byId[id]]);
  }

  void _commit(List<VideoItem> next) {
    state = List<VideoItem>.unmodifiable(next);
    unawaited(ref.read(historyRepositoryProvider).saveWatchLaterItems(state));
  }

  void add(VideoItem video) {
    if (!state.any((v) => v.id == video.id)) _commit([video, ...state]);
  }

  void addAllByIds(Iterable<String> videoIds) {
    final byId = ref.read(videosByIdProvider);
    final existingIds = {for (final video in state) video.id};
    final additions = <VideoItem>[];
    for (final id in videoIds) {
      if (existingIds.contains(id)) continue;
      final video = byId[id];
      if (video == null) continue;
      existingIds.add(id);
      additions.add(video);
    }
    if (additions.isNotEmpty) _commit([...additions, ...state]);
  }

  void removeBatch(Set<String> videoIds) {
    final next = state.where((v) => !videoIds.contains(v.id)).toList();
    if (next.length != state.length) _commit(next);
  }
}

final watchLaterStoreProvider =
    NotifierProvider<WatchLaterStoreNotifier, List<VideoItem>>(WatchLaterStoreNotifier.new);
