import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'seed_library_data.dart';

/// Persistence contract for hierarchical favorite folders and video references.
abstract interface class FavoritesRepository {
  List<FavoriteFolder> loadFolders();

  List<FavoriteVideo> loadItems();

  Stream<List<FavoriteFolder>>? watchFolders() => null;

  Stream<List<FavoriteVideo>>? watchItems() => null;

  Future<void> saveFolders(List<FavoriteFolder> folders);

  Future<void> saveItems(List<FavoriteVideo> items);
}

/// Ephemeral in-memory favorites repository backed by seed folders & items.
class InMemoryFavoritesRepository implements FavoritesRepository {
  InMemoryFavoritesRepository({
    List<FavoriteFolder>? seedFolders,
    List<FavoriteVideo>? seedItems,
  }) : _folders = List<FavoriteFolder>.unmodifiable(
         seedFolders ?? kSeedFavoriteFolders,
       ),
       _items = List<FavoriteVideo>.unmodifiable(
         seedItems ?? kSeedFavoriteItems,
       );

  List<FavoriteFolder> _folders;
  List<FavoriteVideo> _items;

  @override
  List<FavoriteFolder> loadFolders() => _folders;

  @override
  List<FavoriteVideo> loadItems() => _items;

  @override
  Stream<List<FavoriteFolder>>? watchFolders() => null;

  @override
  Stream<List<FavoriteVideo>>? watchItems() => null;

  @override
  Future<void> saveFolders(List<FavoriteFolder> folders) async {
    _folders = List<FavoriteFolder>.unmodifiable(folders);
  }

  @override
  Future<void> saveItems(List<FavoriteVideo> items) async {
    _items = List<FavoriteVideo>.unmodifiable(items);
  }
}

final favoritesRepositoryProvider = Provider<FavoritesRepository>(
  (ref) => InMemoryFavoritesRepository(),
);

/// Persistence contract for offline download queue tasks.
abstract interface class DownloadsRepository {
  List<DownloadTask> loadTasks();

  Stream<List<DownloadTask>>? watchTasks() => null;

  Future<void> saveTasks(List<DownloadTask> tasks);
}

/// Ephemeral in-memory downloads repository backed by [kSeedDownloadTasks].
class InMemoryDownloadsRepository implements DownloadsRepository {
  InMemoryDownloadsRepository({List<DownloadTask>? seedTasks})
    : _tasks = List<DownloadTask>.unmodifiable(
        seedTasks ?? kSeedDownloadTasks,
      );

  List<DownloadTask> _tasks;

  @override
  List<DownloadTask> loadTasks() => _tasks;

  @override
  Stream<List<DownloadTask>>? watchTasks() => null;

  @override
  Future<void> saveTasks(List<DownloadTask> tasks) async {
    _tasks = List<DownloadTask>.unmodifiable(tasks);
  }
}

final downloadsRepositoryProvider = Provider<DownloadsRepository>(
  (ref) => InMemoryDownloadsRepository(),
);

/// Persistence contract for watch history, watch-later queue, and search history.
abstract interface class HistoryRepository {
  List<WatchHistoryEntry> loadEntries();

  Stream<List<WatchHistoryEntry>>? watchEntries() => null;

  Future<void> saveEntries(List<WatchHistoryEntry> entries);

  Future<void> upsertEntry(
    WatchHistoryEntry entry, {
    Set<String> mergeAliasIds = const {},
    bool preserveExistingProgressOnLowPosition = false,
  });

  Future<void> deleteEntriesByIds(Set<String> videoIds);

  Future<void> clearEntries();

  List<String> loadWatchLaterIds();

  Stream<List<String>>? watchWatchLaterIds() => null;

  Stream<List<WatchLaterEntity>>? watchWatchLaterEntities() => null;

  Future<void> saveWatchLaterIds(List<String> videoIds);

  Future<void> saveWatchLaterItems(List<VideoItem> items);

  List<String> loadSearchHistory();

  List<SearchHistoryEntity> loadSearchHistoryEntities() => [
    for (final q in loadSearchHistory())
      SearchHistoryEntity(query: q, searchedAt: 0, isNsfw: false),
  ];

  Stream<List<String>>? watchSearchHistory() => null;

  Stream<List<SearchHistoryEntity>>? watchSearchHistoryEntities() => null;

  Future<void> saveSearchHistory(List<String> queries);

  Future<void> upsertSearchHistory(String query, {bool isNsfw = true}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    final current = loadSearchHistory();
    await saveSearchHistory([
      trimmed,
      for (final item in current)
        if (item != trimmed) item,
    ]);
  }

  Future<void> deleteSearchHistory(String query) async {
    await saveSearchHistory([
      for (final item in loadSearchHistory())
        if (item != query) item,
    ]);
  }

  Future<void> clearSearchHistory() => saveSearchHistory(const []);
}

/// Ephemeral in-memory history repository backed by seed collections.
class InMemoryHistoryRepository implements HistoryRepository {
  InMemoryHistoryRepository({
    List<WatchHistoryEntry>? seedEntries,
    List<String>? seedWatchLaterIds,
    List<String>? seedSearchHistory,
    List<SearchHistoryEntity>? seedSearchHistoryEntities,
  }) : _entries = List<WatchHistoryEntry>.unmodifiable(
         seedEntries ?? kSeedHistoryEntries,
       ),
       _watchLaterIds = List<String>.unmodifiable(
         seedWatchLaterIds ?? const ['v02', 'v06', 'v10'],
       ),
       _searchHistoryEntities = List<SearchHistoryEntity>.unmodifiable(
         seedSearchHistoryEntities ??
             [
               for (final q in (seedSearchHistory ??
                   const ['WinUI 3', 'Zygote', '莫奈取色', 'libmpv']))
                 SearchHistoryEntity(query: q, searchedAt: 0, isNsfw: false),
             ],
       );

  List<WatchHistoryEntry> _entries;
  List<String> _watchLaterIds;
  List<SearchHistoryEntity> _searchHistoryEntities;

  @override
  List<WatchHistoryEntry> loadEntries() => _entries;

  @override
  Stream<List<WatchHistoryEntry>>? watchEntries() => null;

  @override
  Future<void> saveEntries(List<WatchHistoryEntry> entries) async {
    _entries = List<WatchHistoryEntry>.unmodifiable(entries);
  }

  @override
  Future<void> upsertEntry(
    WatchHistoryEntry entry, {
    Set<String> mergeAliasIds = const {},
    bool preserveExistingProgressOnLowPosition = false,
  }) async {
    final targetId = entry.videoId.trim();
    final matchIds = <String>{
      if (targetId.isNotEmpty) targetId,
      for (final alias in mergeAliasIds)
        if (alias.trim().isNotEmpty) alias.trim(),
    };
    final matches = [
      for (final item in _entries)
        if (matchIds.contains(item.videoId.trim())) item,
    ];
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
        entry.playbackPositionMs >= 0 &&
        entry.playbackPositionMs < 3000 &&
        bestPrevPosMs > 0;
    final keepPrevPos = entry.playbackPositionMs < 0 || protectLow;
    final resolvedPosMs = keepPrevPos
        ? bestPrevPosMs
        : entry.playbackPositionMs;
    final resolvedTotalMs = entry.totalDurationMs > 0
        ? entry.totalDurationMs
        : bestPrevTotalMs;
    final resolvedLabel = keepPrevPos &&
            bestPosPrev != null &&
            bestPosPrev.progressLabel.isNotEmpty
        ? bestPosPrev.progressLabel
        : (entry.playbackPositionMs < 0 &&
                  entry.progressLabel == '00:00' &&
                  prev != null &&
                  prev.progressLabel.isNotEmpty
              ? prev.progressLabel
              : entry.progressLabel);
    final merged = WatchHistoryEntry(
      videoId: entry.videoId,
      title: entry.title.isNotEmpty ? entry.title : (prev?.title ?? entry.videoId),
      duration: entry.duration.isNotEmpty ? entry.duration : (prev?.duration ?? ''),
      progressLabel: resolvedLabel,
      dayBucket: entry.dayBucket,
      watchedAt: entry.watchedAt,
      posterSeed: entry.posterSeed,
      coverUrl: entry.coverUrl.isNotEmpty ? entry.coverUrl : (prev?.coverUrl ?? ''),
      author: entry.author.isNotEmpty ? entry.author : (prev?.author ?? ''),
      viewsLabel: entry.viewsLabel.isNotEmpty ? entry.viewsLabel : (prev?.viewsLabel ?? ''),
      isVip: entry.isVip || (prev?.isVip ?? false),
      isNsfw: entry.isNsfw || (prev?.isNsfw ?? false),
      playbackPositionMs: resolvedPosMs,
      totalDurationMs: resolvedTotalMs,
    );
    _entries = List<WatchHistoryEntry>.unmodifiable([
      merged,
      for (final item in _entries)
        if (!matchIds.contains(item.videoId.trim())) item,
    ]);
  }

  @override
  Future<void> deleteEntriesByIds(Set<String> videoIds) async {
    if (videoIds.isEmpty) return;
    _entries = List<WatchHistoryEntry>.unmodifiable([
      for (final item in _entries)
        if (!videoIds.contains(item.videoId)) item,
    ]);
  }

  @override
  Future<void> clearEntries() async {
    _entries = const [];
  }

  @override
  List<String> loadWatchLaterIds() => _watchLaterIds;

  @override
  Stream<List<String>>? watchWatchLaterIds() => null;

  @override
  Stream<List<WatchLaterEntity>>? watchWatchLaterEntities() => null;

  @override
  Future<void> saveWatchLaterIds(List<String> videoIds) async {
    _watchLaterIds = List<String>.unmodifiable(videoIds);
  }

  @override
  Future<void> saveWatchLaterItems(List<VideoItem> items) async {
    _watchLaterIds = List<String>.unmodifiable([for (final v in items) v.id]);
  }

  @override
  List<String> loadSearchHistory() =>
      List<String>.unmodifiable([for (final e in _searchHistoryEntities) e.query]);

  @override
  List<SearchHistoryEntity> loadSearchHistoryEntities() => _searchHistoryEntities;

  @override
  Stream<List<String>>? watchSearchHistory() => null;

  @override
  Stream<List<SearchHistoryEntity>>? watchSearchHistoryEntities() => null;

  @override
  Future<void> saveSearchHistory(List<String> queries) async {
    final prevRating = {for (final e in _searchHistoryEntities) e.query: e.isNsfw};
    _searchHistoryEntities = List<SearchHistoryEntity>.unmodifiable([
      for (final q in queries)
        SearchHistoryEntity(
          query: q,
          searchedAt: DateTime.now().millisecondsSinceEpoch,
          isNsfw: prevRating[q] ?? false,
        ),
    ]);
  }

  @override
  Future<void> upsertSearchHistory(String query, {bool isNsfw = true}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    _searchHistoryEntities = List<SearchHistoryEntity>.unmodifiable([
      SearchHistoryEntity(
        query: trimmed,
        searchedAt: DateTime.now().millisecondsSinceEpoch,
        isNsfw: isNsfw,
      ),
      for (final e in _searchHistoryEntities)
        if (e.query != trimmed) e,
    ]);
  }

  @override
  Future<void> deleteSearchHistory(String query) async {
    _searchHistoryEntities = List<SearchHistoryEntity>.unmodifiable([
      for (final e in _searchHistoryEntities)
        if (e.query != query) e,
    ]);
  }

  @override
  Future<void> clearSearchHistory() async {
    _searchHistoryEntities = const [];
  }
}

final historyRepositoryProvider = Provider<HistoryRepository>(
  (ref) => InMemoryHistoryRepository(),
);
