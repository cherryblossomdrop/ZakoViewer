import 'package:drift/drift.dart';

import 'zako_database.dart';
import 'zako_db_models.dart';

/// Reactive Drift DAO for `watch_history`.
class WatchHistoryDao {
  WatchHistoryDao(this._db);

  final ZakoDatabase _db;

  Stream<List<WatchHistoryEntity>> watchAll() {
    return _db
        .customSelect(
          'SELECT * FROM watch_history ORDER BY watchedAt DESC',
          readsFrom: {_db.watchHistoryTable},
        )
        .watch()
        .map((rows) => rows.map(WatchHistoryEntity.fromRow).toList());
  }

  Future<List<WatchHistoryEntity>> getAll() async {
    final rows = await _db
        .customSelect('SELECT * FROM watch_history ORDER BY watchedAt DESC')
        .get();
    return rows.map(WatchHistoryEntity.fromRow).toList();
  }

  Future<WatchHistoryEntity?> getByVideoId(String videoId) async {
    final rows = await _db
        .customSelect(
          'SELECT * FROM watch_history WHERE videoId = ? LIMIT 1',
          variables: [Variable.withString(videoId)],
        )
        .get();
    if (rows.isEmpty) return null;
    return WatchHistoryEntity.fromRow(rows.first);
  }

  Future<void> insertOrUpdate(WatchHistoryEntity entry) async {
    await _db.customInsert(
      'INSERT OR REPLACE INTO watch_history '
      '(videoId, title, coverUrl, duration, author, viewsLabel, isVip, is_nsfw, watchedAt, '
      'playbackPositionMs, totalDurationMs) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      variables: [
        Variable.withString(entry.videoId),
        Variable.withString(entry.title),
        Variable.withString(entry.coverUrl),
        Variable.withString(entry.duration),
        Variable.withString(entry.author),
        Variable.withString(entry.viewsLabel),
        Variable.withInt(entry.isVip ? 1 : 0),
        Variable.withInt(entry.isNsfw ? 1 : 0),
        Variable.withInt(entry.watchedAt),
        Variable.withInt(entry.playbackPositionMs),
        Variable.withInt(entry.totalDurationMs),
      ],
    );
    _db.markTablesUpdated({_db.watchHistoryTable});
  }

  Future<void> deleteByVideoIds(List<String> videoIds) async {
    if (videoIds.isEmpty) return;
    final placeholders = List.filled(videoIds.length, '?').join(', ');
    await _db.customUpdate(
      'DELETE FROM watch_history WHERE videoId IN ($placeholders)',
      variables: [for (final id in videoIds) Variable.withString(id)],
    );
    _db.markTablesUpdated({_db.watchHistoryTable});
  }

  Future<void> clearAll() async {
    await _db.customUpdate('DELETE FROM watch_history');
    _db.markTablesUpdated({_db.watchHistoryTable});
  }

  Future<void> updateDuration(String videoId, String duration) async {
    await _db.customUpdate(
      'UPDATE watch_history SET duration = ? WHERE videoId = ?',
      variables: [Variable.withString(duration), Variable.withString(videoId)],
    );
    _db.markTablesUpdated({_db.watchHistoryTable});
  }

  Future<void> updateCoverUrl(String videoId, String coverUrl) async {
    await _db.customUpdate(
      'UPDATE watch_history SET coverUrl = ? WHERE videoId = ?',
      variables: [Variable.withString(coverUrl), Variable.withString(videoId)],
    );
    _db.markTablesUpdated({_db.watchHistoryTable});
  }
}

/// Reactive Drift DAO for `watch_later`.
class WatchLaterDao {
  WatchLaterDao(this._db);

  final ZakoDatabase _db;

  Stream<List<WatchLaterEntity>> watchAll() {
    return _db
        .customSelect(
          'SELECT * FROM watch_later ORDER BY addedAt DESC',
          readsFrom: {_db.watchLaterTable},
        )
        .watch()
        .map((rows) => rows.map(WatchLaterEntity.fromRow).toList());
  }

  Future<List<WatchLaterEntity>> getAll() async {
    final rows = await _db
        .customSelect('SELECT * FROM watch_later ORDER BY addedAt DESC')
        .get();
    return rows.map(WatchLaterEntity.fromRow).toList();
  }

  Future<void> insert(WatchLaterEntity entry) async {
    await _db.customInsert(
      'INSERT OR REPLACE INTO watch_later '
      '(videoId, title, coverUrl, duration, author, viewsLabel, isVip, is_nsfw, addedAt) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      variables: [
        Variable.withString(entry.videoId),
        Variable.withString(entry.title),
        Variable.withString(entry.coverUrl),
        Variable.withString(entry.duration),
        Variable.withString(entry.author),
        Variable.withString(entry.viewsLabel),
        Variable.withInt(entry.isVip ? 1 : 0),
        Variable.withInt(entry.isNsfw ? 1 : 0),
        Variable.withInt(entry.addedAt),
      ],
    );
    _db.markTablesUpdated({_db.watchLaterTable});
  }

  Future<void> deleteByVideoIds(List<String> videoIds) async {
    if (videoIds.isEmpty) return;
    final placeholders = List.filled(videoIds.length, '?').join(', ');
    await _db.customUpdate(
      'DELETE FROM watch_later WHERE videoId IN ($placeholders)',
      variables: [for (final id in videoIds) Variable.withString(id)],
    );
    _db.markTablesUpdated({_db.watchLaterTable});
  }

  Future<void> clearAll() async {
    await _db.customUpdate('DELETE FROM watch_later');
    _db.markTablesUpdated({_db.watchLaterTable});
  }

  Future<void> updateDuration(String videoId, String duration) async {
    await _db.customUpdate(
      'UPDATE watch_later SET duration = ? WHERE videoId = ?',
      variables: [Variable.withString(duration), Variable.withString(videoId)],
    );
    _db.markTablesUpdated({_db.watchLaterTable});
  }

  Future<void> updateCoverUrl(String videoId, String coverUrl) async {
    await _db.customUpdate(
      'UPDATE watch_later SET coverUrl = ? WHERE videoId = ?',
      variables: [Variable.withString(coverUrl), Variable.withString(videoId)],
    );
    _db.markTablesUpdated({_db.watchLaterTable});
  }
}

/// Reactive Drift DAO for `downloads`.
class DownloadDao {
  DownloadDao(this._db);

  final ZakoDatabase _db;

  Stream<List<DownloadEntity>> watchAll() {
    return _db
        .customSelect(
          'SELECT * FROM downloads ORDER BY createdAt DESC',
          readsFrom: {_db.downloadsTable},
        )
        .watch()
        .map((rows) => rows.map(DownloadEntity.fromRow).toList());
  }

  Future<List<DownloadEntity>> getAll() async {
    final rows = await _db
        .customSelect('SELECT * FROM downloads ORDER BY createdAt DESC')
        .get();
    return rows.map(DownloadEntity.fromRow).toList();
  }

  Future<DownloadEntity?> getByVideoId(String videoId) async {
    final rows = await _db
        .customSelect(
          'SELECT * FROM downloads WHERE videoId = ? LIMIT 1',
          variables: [Variable.withString(videoId)],
        )
        .get();
    if (rows.isEmpty) return null;
    return DownloadEntity.fromRow(rows.first);
  }

  Future<void> insertOrUpdate(DownloadEntity task) async {
    await _db.customInsert(
      'INSERT OR REPLACE INTO downloads '
      '(videoId, title, coverUrl, savePath, totalBytes, downloadedBytes, '
      'status, errorMessage, speedBps, activeNodesCount, createdAt, '
      'completedAt, cdnUrlsJson, duration, author, viewsLabel, sourceId, quality, lastLineName, is_nsfw, is_repairing) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      variables: [
        Variable.withString(task.videoId),
        Variable.withString(task.title),
        Variable.withString(task.coverUrl),
        Variable.withString(task.savePath),
        Variable.withInt(task.totalBytes),
        Variable.withInt(task.downloadedBytes),
        Variable.withString(task.status),
        task.errorMessage == null
            ? const Variable<String>(null)
            : Variable.withString(task.errorMessage!),
        Variable.withInt(task.speedBps),
        Variable.withInt(task.activeNodesCount),
        Variable.withInt(task.createdAt),
        task.completedAt == null
            ? const Variable<int>(null)
            : Variable.withInt(task.completedAt!),
        Variable.withString(task.cdnUrlsJson),
        Variable.withString(task.duration),
        Variable.withString(task.author),
        Variable.withString(task.viewsLabel),
        Variable.withString(task.sourceId),
        Variable.withString(task.quality),
        (task.lastLineName == null || task.lastLineName!.trim().isEmpty)
            ? const Variable<String>(null)
            : Variable.withString(task.lastLineName!.trim()),
        Variable.withInt(task.isNsfw ? 1 : 0),
        // Completion clears the repair marker at the DB layer too.
        Variable.withInt(
          task.isRepairing && task.status != DownloadEntity.statusCompleted
              ? 1
              : 0,
        ),
      ],
    );
    _db.markTablesUpdated({_db.downloadsTable});
  }

  Future<void> updateProgress({
    required String videoId,
    required int downloadedBytes,
    required int totalBytes,
    required int speedBps,
    required String status,
  }) async {
    await _db.customUpdate(
      'UPDATE downloads SET downloadedBytes = ?, totalBytes = ?, '
      'speedBps = ?, status = ? WHERE videoId = ?',
      variables: [
        Variable.withInt(downloadedBytes),
        Variable.withInt(totalBytes),
        Variable.withInt(speedBps),
        Variable.withString(status),
        Variable.withString(videoId),
      ],
    );
    _db.markTablesUpdated({_db.downloadsTable});
  }

  Future<void> updateSavePath(String videoId, String savePath) async {
    await _db.customUpdate(
      'UPDATE downloads SET savePath = ? WHERE videoId = ?',
      variables: [Variable.withString(savePath), Variable.withString(videoId)],
    );
    _db.markTablesUpdated({_db.downloadsTable});
  }

  Future<void> updateDuration(String videoId, String duration) async {
    await _db.customUpdate(
      'UPDATE downloads SET duration = ? WHERE videoId = ?',
      variables: [Variable.withString(duration), Variable.withString(videoId)],
    );
    _db.markTablesUpdated({_db.downloadsTable});
  }

  Future<void> updateCoverUrl(String videoId, String coverUrl) async {
    await _db.customUpdate(
      'UPDATE downloads SET coverUrl = ? WHERE videoId = ?',
      variables: [Variable.withString(coverUrl), Variable.withString(videoId)],
    );
    _db.markTablesUpdated({_db.downloadsTable});
  }

  Future<void> deleteByVideoIds(List<String> videoIds) async {
    if (videoIds.isEmpty) return;
    final placeholders = List.filled(videoIds.length, '?').join(', ');
    await _db.customUpdate(
      'DELETE FROM downloads WHERE videoId IN ($placeholders)',
      variables: [for (final id in videoIds) Variable.withString(id)],
    );
    _db.markTablesUpdated({_db.downloadsTable});
  }

  Future<void> clearAll() async {
    await _db.customUpdate('DELETE FROM downloads');
    _db.markTablesUpdated({_db.downloadsTable});
  }
}

/// Reactive Drift DAO for `search_history` (50-item cap).
class SearchHistoryDao {
  SearchHistoryDao(this._db);

  final ZakoDatabase _db;

  Stream<List<SearchHistoryEntity>> watchAll({int limit = 50}) {
    return _db
        .customSelect(
          'SELECT * FROM search_history ORDER BY searchedAt DESC LIMIT ?',
          variables: [Variable.withInt(limit)],
          readsFrom: {_db.searchHistoryTable},
        )
        .watch()
        .map((rows) => rows.map(SearchHistoryEntity.fromRow).toList());
  }

  Future<List<SearchHistoryEntity>> getAll({int limit = 50}) async {
    final rows = await _db
        .customSelect(
          'SELECT * FROM search_history ORDER BY searchedAt DESC LIMIT ?',
          variables: [Variable.withInt(limit)],
        )
        .get();
    return rows.map(SearchHistoryEntity.fromRow).toList();
  }

  Future<void> insertOrUpdate(
    String query, {
    int? searchedAt,
    bool isNsfw = true,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    await _db.customInsert(
      'INSERT OR REPLACE INTO search_history (query, searchedAt, is_nsfw) VALUES (?, ?, ?)',
      variables: [
        Variable.withString(trimmed),
        Variable.withInt(searchedAt ?? DateTime.now().millisecondsSinceEpoch),
        Variable.withInt(isNsfw ? 1 : 0),
      ],
    );
    await trimToMax50();
    _db.markTablesUpdated({_db.searchHistoryTable});
  }

  Future<void> delete(String query) async {
    await _db.customUpdate(
      'DELETE FROM search_history WHERE query = ?',
      variables: [Variable.withString(query)],
    );
    _db.markTablesUpdated({_db.searchHistoryTable});
  }

  Future<void> clearAll() async {
    await _db.customUpdate('DELETE FROM search_history');
    _db.markTablesUpdated({_db.searchHistoryTable});
  }

  Future<void> trimToMax50() async {
    await _db.customUpdate(
      'DELETE FROM search_history WHERE query NOT IN ('
      'SELECT query FROM search_history ORDER BY searchedAt DESC LIMIT 50)',
    );
  }
}
