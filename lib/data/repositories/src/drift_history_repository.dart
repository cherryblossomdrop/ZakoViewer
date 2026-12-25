import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'library_repositories.dart';

/// Reactive Drift-backed history, watch-later, and search-history repository.
class DriftHistoryRepository implements HistoryRepository {
  DriftHistoryRepository(this._db, {this.onLog});

  final ZakoDatabase _db;
  final void Function(ZakoLogLevel level, String tag, String message)? onLog;
  Future<void> _writeChain = Future<void>.value();

  Future<void> _enqueueWrite(String op, Future<void> Function() action) {
    _writeChain = _writeChain.then((_) async {
      try {
        await action();
      } catch (e, st) {
        onLog?.call(
          ZakoLogLevel.error,
          'WatchHistoryRepo',
          'SQLite $op failed: $e (${st.toString().split('\n').firstOrNull ?? ''})',
        );
      }
    });
    return _writeChain;
  }

  @override
  List<WatchHistoryEntry> loadEntries() => const [];

  @override
  Stream<List<WatchHistoryEntry>> watchEntries() => _db
      .watchWatchHistory()
      .map((rows) => rows.map(_mapHistoryEntity).toList())
      .handleError((Object error, StackTrace stack) {
        onLog?.call(
          ZakoLogLevel.error,
          'WatchHistoryRepo',
          'watchEntries query error: $error',
        );
      });

  @override
  Future<void> saveEntries(List<WatchHistoryEntry> entries) =>
      _enqueueWrite('saveEntries', () => _syncEntries(entries));

  @override
  Future<void> upsertEntry(
    WatchHistoryEntry entry, {
    Set<String> mergeAliasIds = const {},
    bool preserveExistingProgressOnLowPosition = false,
  }) => _enqueueWrite(
    'upsertEntry',
    () => _upsertSingleEntry(
      entry,
      mergeAliasIds: mergeAliasIds,
      preserveExistingProgressOnLowPosition:
          preserveExistingProgressOnLowPosition,
    ),
  );

  @override
  Future<void> deleteEntriesByIds(Set<String> videoIds) => _enqueueWrite(
    'deleteEntries',
    () => _db.watchHistoryDao.deleteByVideoIds(videoIds.toList()),
  );

  @override
  Future<void> clearEntries() =>
      _enqueueWrite('clearEntries', () => _db.watchHistoryDao.clearAll());

  @override
  List<String> loadWatchLaterIds() => const [];

  @override
  Stream<List<String>> watchWatchLaterIds() =>
      _db.watchWatchLater().map((rows) => [for (final r in rows) r.videoId]);

  @override
  Stream<List<WatchLaterEntity>> watchWatchLaterEntities() => _db.watchWatchLater();

  @override
  Future<void> saveWatchLaterIds(List<String> videoIds) =>
      _writeChain = _writeChain.then((_) => _syncWatchLater(videoIds));

  @override
  Future<void> saveWatchLaterItems(List<VideoItem> items) =>
      _writeChain = _writeChain.then((_) => _syncWatchLaterItems(items));

  @override
  List<String> loadSearchHistory() => const [];

  @override
  List<SearchHistoryEntity> loadSearchHistoryEntities() => const [];

  @override
  Stream<List<String>> watchSearchHistory() =>
      _db.watchSearchHistory(limit: 50).map((rows) => [for (final r in rows) r.query]);

  @override
  Stream<List<SearchHistoryEntity>> watchSearchHistoryEntities() =>
      _db.watchSearchHistory(limit: 50);

  @override
  Future<void> saveSearchHistory(List<String> queries) =>
      _writeChain = _writeChain.then((_) => _syncSearchHistory(queries));

  @override
  Future<void> upsertSearchHistory(String query, {bool isNsfw = true}) =>
      _writeChain = _writeChain.then(
        (_) => _db.searchHistoryDao.insertOrUpdate(query, isNsfw: isNsfw),
      );

  @override
  Future<void> deleteSearchHistory(String query) =>
      _writeChain = _writeChain.then((_) => _db.searchHistoryDao.delete(query));

  @override
  Future<void> clearSearchHistory() =>
      _writeChain = _writeChain.then((_) => _db.searchHistoryDao.clearAll());

  WatchHistoryEntry _mapHistoryEntity(WatchHistoryEntity e) {
    final posLabel = DurationFormatter.formatMs(e.playbackPositionMs);
    final formattedDuration = DurationFormatter.format(e.duration);
    final resolvedDuration = formattedDuration.isNotEmpty
        ? formattedDuration
        : DurationFormatter.formatMs(e.totalDurationMs);
    return WatchHistoryEntry(
      videoId: e.videoId,
      title: e.title,
      duration: resolvedDuration,
      progressLabel: posLabel.isNotEmpty ? posLabel : '00:00',
      dayBucket: _resolveDayBucket(e.watchedAt),
      watchedAt: _formatTimestamp(e.watchedAt),
      posterSeed: e.videoId.hashCode.abs() % 5,
      coverUrl: e.coverUrl,
      author: e.author,
      viewsLabel: e.viewsLabel,
      isVip: e.isVip,
      isNsfw: e.isNsfw,
      playbackPositionMs: e.playbackPositionMs,
      totalDurationMs: e.totalDurationMs,
    );
  }

  Future<void> _upsertSingleEntry(
    WatchHistoryEntry e, {
    Set<String> mergeAliasIds = const {},
    bool preserveExistingProgressOnLowPosition = false,
  }) async {
    final targetId = e.videoId.trim();
    final matchIds = <String>{
      if (targetId.isNotEmpty) targetId,
      for (final alias in mergeAliasIds)
        if (alias.trim().isNotEmpty) alias.trim(),
    };
    await _db.transaction(() async {
      final matched = <WatchHistoryEntity>[];
      for (final id in matchIds) {
        final row = await _db.watchHistoryDao.getByVideoId(id);
        if (row != null) matched.add(row);
      }
      matched.sort((a, b) => b.watchedAt.compareTo(a.watchedAt));
      final bestPosRow = matched
          .where((r) => r.playbackPositionMs > 0)
          .firstOrNull;
      final prev =
          matched.where((r) => r.videoId.trim() == targetId).firstOrNull ??
          bestPosRow ??
          matched.firstOrNull;
      final bestPrevPosMs =
          bestPosRow?.playbackPositionMs ?? (prev?.playbackPositionMs ?? 0);
      final bestPrevTotalMs = matched
              .where((r) => r.totalDurationMs > 0)
              .firstOrNull
              ?.totalDurationMs ??
          (prev?.totalDurationMs ?? 0);
      final protectLow =
          preserveExistingProgressOnLowPosition &&
          e.playbackPositionMs >= 0 &&
          e.playbackPositionMs < 3000 &&
          bestPrevPosMs > 0;
      final nextPosMs = (e.playbackPositionMs < 0 || protectLow)
          ? bestPrevPosMs
          : e.playbackPositionMs;
      final nextTotalMs = e.totalDurationMs > 0
          ? e.totalDurationMs
          : bestPrevTotalMs;
      final now = DateTime.now().millisecondsSinceEpoch;
      await _db.watchHistoryDao.insertOrUpdate(
        WatchHistoryEntity(
          videoId: e.videoId,
          title: e.title.isNotEmpty ? e.title : (prev?.title ?? e.videoId),
          coverUrl: e.coverUrl.isNotEmpty ? e.coverUrl : (prev?.coverUrl ?? ''),
          duration: e.duration.isNotEmpty ? e.duration : (prev?.duration ?? ''),
          author: e.author.isNotEmpty ? e.author : (prev?.author ?? ''),
          viewsLabel: e.viewsLabel.isNotEmpty
              ? e.viewsLabel
              : (prev?.viewsLabel ?? ''),
          isVip: e.isVip || (prev?.isVip ?? false),
          isNsfw: e.isNsfw || (prev?.isNsfw ?? false),
          watchedAt: now,
          playbackPositionMs: nextPosMs,
          totalDurationMs: nextTotalMs,
        ),
      );
      final orphanIds = [
        for (final row in matched)
          if (row.videoId.trim() != targetId) row.videoId,
      ];
      if (orphanIds.isNotEmpty) {
        await _db.watchHistoryDao.deleteByVideoIds(orphanIds);
      }
    });
  }

  Future<void> _syncEntries(List<WatchHistoryEntry> entries) async {
    await _db.transaction(() async {
      final existing = await _db.watchHistoryDao.getAll();
      final existingById = {for (final h in existing) h.videoId: h};
      final desiredIds = {for (final e in entries) e.videoId};
      final baseTime = DateTime.now().millisecondsSinceEpoch;

      for (var i = 0; i < entries.length; i++) {
        final e = entries[i];
        final prev = existingById[e.videoId];
        await _db.watchHistoryDao.insertOrUpdate(
          WatchHistoryEntity(
            videoId: e.videoId,
            title: e.title,
            coverUrl: e.coverUrl.isNotEmpty ? e.coverUrl : (prev?.coverUrl ?? ''),
            duration: e.duration.isNotEmpty ? e.duration : (prev?.duration ?? ''),
            author: e.author.isNotEmpty ? e.author : (prev?.author ?? ''),
            viewsLabel: e.viewsLabel.isNotEmpty ? e.viewsLabel : (prev?.viewsLabel ?? ''),
            isVip: e.isVip || (prev?.isVip ?? false),
            isNsfw: e.isNsfw || (prev?.isNsfw ?? false),
            watchedAt: prev?.watchedAt ?? (baseTime - i * 1000),
            playbackPositionMs: e.playbackPositionMs < 0 ? (prev?.playbackPositionMs ?? 0) : e.playbackPositionMs,
            totalDurationMs: e.totalDurationMs > 0 ? e.totalDurationMs : (prev?.totalDurationMs ?? 0),
          ),
        );
      }

      final deletedIds = [for (final p in existing) if (!desiredIds.contains(p.videoId)) p.videoId];
      if (deletedIds.isNotEmpty) await _db.watchHistoryDao.deleteByVideoIds(deletedIds);
    });
  }

  Future<void> _syncWatchLater(List<String> videoIds) async {
    await _db.transaction(() async {
      final existing = await _db.watchLaterDao.getAll();
      final existingById = {for (final w in existing) w.videoId: w};
      final desiredIds = videoIds.toSet();
      final baseTime = DateTime.now().millisecondsSinceEpoch;

      for (var i = 0; i < videoIds.length; i++) {
        final id = videoIds[i];
        if (!existingById.containsKey(id)) {
          await _db.watchLaterDao.insert(WatchLaterEntity(videoId: id, title: id, addedAt: baseTime - i * 1000));
        }
      }

      final deletedIds = [for (final p in existing) if (!desiredIds.contains(p.videoId)) p.videoId];
      if (deletedIds.isNotEmpty) await _db.watchLaterDao.deleteByVideoIds(deletedIds);
    });
  }

  Future<void> _syncWatchLaterItems(List<VideoItem> items) async {
    await _db.transaction(() async {
      final existing = await _db.watchLaterDao.getAll();
      final existingById = {for (final w in existing) w.videoId: w};
      final desiredIds = {for (final v in items) v.id};
      final baseTime = DateTime.now().millisecondsSinceEpoch;

      for (var i = 0; i < items.length; i++) {
        final v = items[i];
        final prev = existingById[v.id];
        await _db.watchLaterDao.insert(
          WatchLaterEntity(
            videoId: v.id,
            title: v.title.isNotEmpty ? v.title : (prev?.title ?? v.id),
            coverUrl: v.coverUrl.isNotEmpty ? v.coverUrl : (prev?.coverUrl ?? ''),
            duration: v.duration.isNotEmpty ? v.duration : (prev?.duration ?? ''),
            author: v.subtitle.isNotEmpty ? v.subtitle : (prev?.author ?? ''),
            viewsLabel: v.badges.isNotEmpty
                ? v.badges.join(' · ')
                : (prev?.viewsLabel ?? ''),
            isVip: v.isAccessLocked || (prev?.isVip ?? false),
            isNsfw: v.isNsfw || (prev?.isNsfw ?? false),
            addedAt: prev?.addedAt ?? (baseTime - i * 1000),
          ),
        );
      }

      final deletedIds = [for (final p in existing) if (!desiredIds.contains(p.videoId)) p.videoId];
      if (deletedIds.isNotEmpty) await _db.watchLaterDao.deleteByVideoIds(deletedIds);
    });
  }

  Future<void> _syncSearchHistory(List<String> queries) async {
    await _db.transaction(() async {
      final existing = await _db.searchHistoryDao.getAll(limit: 50);
      final ratingByQuery = {for (final e in existing) e.query: e.isNsfw};
      await _db.searchHistoryDao.clearAll();
      final baseTime = DateTime.now().millisecondsSinceEpoch;
      for (var i = 0; i < queries.length && i < 50; i++) {
        final q = queries[i];
        await _db.searchHistoryDao.insertOrUpdate(
          q,
          searchedAt: baseTime - i * 1000,
          isNsfw: ratingByQuery[q] ?? true,
        );
      }
    });
  }
}

String _formatTimestamp(int epochMs) {
  final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final hhmm = '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  final bucket = _resolveDayBucket(epochMs);
  if (bucket == '今天' || bucket == '昨天') return '$bucket $hhmm';
  return '${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')} $hhmm';
}

String _resolveDayBucket(int epochMs) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final targetDt = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final diffDays = today.difference(DateTime(targetDt.year, targetDt.month, targetDt.day)).inDays;
  if (diffDays <= 0) return '今天';
  if (diffDays == 1) return '昨天';
  return '更早';
}
