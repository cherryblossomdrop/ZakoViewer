import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/cover/cover_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'library_repositories.dart';

/// Reactive Drift-backed favorites repository mapping Room v4 integer IDs to
/// domain `'root'` / string folder IDs without synchronous cold-start I/O.
class DriftFavoritesRepository implements FavoritesRepository {
  DriftFavoritesRepository(this._db);

  final ZakoDatabase _db;
  final Map<String, int> _domainToDbFolderId = {};
  final Map<int, String> _dbToDomainFolderId = {};
  int? _rootDbId;
  Future<void>? _rootLoad;
  // Cold-start readiness: true once the corresponding watch stream has
  // emitted its first frame. Saves captured before that may carry a partial
  // (not-yet-loaded) list, so they must upsert only, never diff-delete.
  bool _foldersStreamReady = false;
  bool _itemsStreamReady = false;
  Future<void> _writeChain = Future<void>.value();

  Future<void> _ensureRootKnown() async {
    if (_rootDbId != null) return;
    _rootLoad ??= () async {
      final root = await _db.favoriteDao.ensureRootFolder();
      _rootDbId = root.id;
      _domainToDbFolderId['root'] = root.id;
    }();
    try {
      await _rootLoad;
    } finally {
      if (_rootDbId == null) _rootLoad = null;
    }
  }

  @override
  List<FavoriteFolder> loadFolders() => const [
    FavoriteFolder(id: 'root', parentId: null, name: '根目录', createdAt: ''),
  ];

  @override
  List<FavoriteVideo> loadItems() => const [];

  @override
  Stream<List<FavoriteFolder>> watchFolders() => _db.watchFolders().map(_mapFolderEntities);

  @override
  Stream<List<FavoriteVideo>> watchItems() async* {
    // Resolve the root row first so root items map to 'root' even when this
    // stream emits before watchFolders() has produced its first frame.
    await _ensureRootKnown();
    yield* _db.watchItems().map(_mapItemEntities);
  }

  @override
  Future<void> saveFolders(List<FavoriteFolder> folders) {
    // Capture readiness at call time: the list may be partial even if the
    // queued write executes after the first stream frame arrives.
    final allowDeletes = _foldersStreamReady;
    return _writeChain = _writeChain.then(
      (_) => _syncFolders(folders, allowDeletes: allowDeletes),
    );
  }

  @override
  Future<void> saveItems(List<FavoriteVideo> items) {
    final allowDeletes = _itemsStreamReady;
    return _writeChain = _writeChain.then(
      (_) => _syncItems(items, allowDeletes: allowDeletes),
    );
  }

  List<FavoriteFolder> _mapFolderEntities(List<FavoriteFolderEntity> rows) {
    _foldersStreamReady = true;
    final root = rows.where((f) => f.parentId == null).firstOrNull;
    if (root != null) {
      _rootDbId = root.id;
      _domainToDbFolderId['root'] = root.id;
    }
    return [
      for (final r in rows)
        FavoriteFolder(
          id: (r.parentId == null || r.id == _rootDbId) ? 'root' : (_dbToDomainFolderId[r.id] ?? '${r.id}'),
          parentId: r.parentId == null ? null : _toDomainParentId(r.parentId!),
          name: r.name,
          createdAt: _formatDate(r.createdAt),
          isNsfw: r.parentId != null && r.isNsfw,
        ),
    ];
  }

  List<FavoriteVideo> _mapItemEntities(List<FavoriteItemEntity> rows) {
    _itemsStreamReady = true;
    return [
    for (final r in rows)
      FavoriteVideo(
        id: '${r.id}',
        folderId: _toDomainParentId(r.folderId),
        videoId: r.videoId,
        customTitle: r.title,
        addedAt: _formatDate(r.addedAt),
        coverUrl: r.coverUrl,
        duration: DurationFormatter.format(r.duration),
        author: r.author,
        viewsLabel: r.viewsLabel,
        isVip: r.isVip,
        isNsfw: r.isNsfw,
      ),
    ];
  }

  String _toDomainParentId(int dbId) {
    if (_rootDbId != null && dbId == _rootDbId) return 'root';
    return _dbToDomainFolderId[dbId] ?? '$dbId';
  }

  int? _resolveDbFolderId(String domainId) =>
      domainId == 'root' ? _rootDbId : (_domainToDbFolderId[domainId] ?? int.tryParse(domainId));

  Future<void> _syncFolders(
    List<FavoriteFolder> folders, {
    required bool allowDeletes,
  }) async {
    final root = await _db.favoriteDao.ensureRootFolder();
    _rootDbId = root.id;
    _domainToDbFolderId['root'] = root.id;

    await _db.transaction(() async {
      final existing = await _db.favoriteDao.getAllFolders();
      final existingById = {for (final f in existing) f.id: f};
      final remaining = folders.where((f) => f.id != 'root').toList();
      final keepDbIds = <int>{root.id};
      var progressed = true;

      while (remaining.isNotEmpty && progressed) {
        progressed = false;
        for (var i = 0; i < remaining.length;) {
          final folder = remaining[i];
          final parentDbId = _resolveDbFolderId(folder.parentId ?? 'root');
          if (parentDbId == null) {
            i++;
            continue;
          }
          final existingDbId = _resolveDbFolderId(folder.id);
          final now = DateTime.now().millisecondsSinceEpoch;
          if (existingDbId != null && existingById.containsKey(existingDbId)) {
            await _db.customUpdate(
              'UPDATE favorite_folders SET parentId = ?, name = ?, is_nsfw = ?, updatedAt = ? WHERE id = ?',
              variables: [
                Variable.withInt(parentDbId),
                Variable.withString(folder.name),
                Variable.withInt(folder.isNsfw ? 1 : 0),
                Variable.withInt(now),
                Variable.withInt(existingDbId),
              ],
            );
            keepDbIds.add(existingDbId);
          } else {
            final insertedId = await _db.customInsert(
              'INSERT INTO favorite_folders (parentId, name, is_nsfw, createdAt, updatedAt) VALUES (?, ?, ?, ?, ?)',
              variables: [
                Variable.withInt(parentDbId),
                Variable.withString(folder.name),
                Variable.withInt(folder.isNsfw ? 1 : 0),
                Variable.withInt(now),
                Variable.withInt(now),
              ],
            );
            _domainToDbFolderId[folder.id] = insertedId;
            _dbToDomainFolderId[insertedId] = folder.id;
            keepDbIds.add(insertedId);
          }
          remaining.removeAt(i);
          progressed = true;
        }
      }

      // Pre-first-frame saves are upsert-only: unseen folders are not deleted
      // (avoids ON DELETE CASCADE wiping not-yet-loaded subtrees).
      final removedIds = allowDeletes
          ? [for (final r in existing) if (r.parentId != null && !keepDbIds.contains(r.id)) r.id]
          : const <int>[];
      if (removedIds.isNotEmpty) {
        final placeholders = List.filled(removedIds.length, '?').join(', ');
        await _db.customUpdate(
          'DELETE FROM favorite_folders WHERE id IN ($placeholders)',
          variables: [for (final id in removedIds) Variable.withInt(id)],
        );
      }
    });
    _db.markTablesUpdated({_db.favoriteFoldersTable, _db.favoriteItemsTable});
  }

  Future<void> _syncItems(
    List<FavoriteVideo> items, {
    required bool allowDeletes,
  }) async {
    final root = await _db.favoriteDao.ensureRootFolder();
    _rootDbId = root.id;
    _domainToDbFolderId['root'] = root.id;

    await _db.transaction(() async {
      final existing = await _db.favoriteDao.getAllItems();
      final desiredKeys = <String>{};
      final now = DateTime.now().millisecondsSinceEpoch;

      for (final item in items) {
        final folderDbId = _resolveDbFolderId(item.folderId) ?? root.id;
        desiredKeys.add('${folderDbId}_${item.videoId}');
        final match = existing.where((e) => e.folderId == folderDbId && e.videoId == item.videoId).firstOrNull;
        if (match != null) {
          final nextCover = item.coverUrl.isNotEmpty ? item.coverUrl : match.coverUrl;
          final nextDuration = item.duration.isNotEmpty ? item.duration : match.duration;
          final nextAuthor = item.author.isNotEmpty ? item.author : match.author;
          final nextViews = item.viewsLabel.isNotEmpty ? item.viewsLabel : match.viewsLabel;
          if (match.title != item.customTitle ||
              match.coverUrl != nextCover ||
              match.duration != nextDuration ||
              match.author != nextAuthor ||
              match.viewsLabel != nextViews ||
              match.isNsfw != item.isNsfw) {
            await _db.customUpdate(
              'UPDATE favorite_items SET title = ?, coverUrl = ?, duration = ?, author = ?, viewsLabel = ?, isVip = ?, is_nsfw = ? WHERE id = ?',
              variables: [
                Variable.withString(item.customTitle),
                Variable.withString(nextCover),
                Variable.withString(nextDuration),
                Variable.withString(nextAuthor),
                Variable.withString(nextViews),
                Variable.withInt(item.isVip ? 1 : 0),
                Variable.withInt(item.isNsfw ? 1 : 0),
                Variable.withInt(match.id),
              ],
            );
          }
        } else {
          await _db.customInsert(
            'INSERT OR REPLACE INTO favorite_items (folderId, videoId, title, coverUrl, duration, author, viewsLabel, isVip, is_nsfw, addedAt) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            variables: [
              Variable.withInt(folderDbId),
              Variable.withString(item.videoId),
              Variable.withString(item.customTitle),
              Variable.withString(item.coverUrl),
              Variable.withString(item.duration),
              Variable.withString(item.author),
              Variable.withString(item.viewsLabel),
              Variable.withInt(item.isVip ? 1 : 0),
              Variable.withInt(item.isNsfw ? 1 : 0),
              Variable.withInt(now),
            ],
          );
        }
      }

      for (final row in existing) {
        if (allowDeletes &&
            !desiredKeys.contains('${row.folderId}_${row.videoId}')) {
          await _db.customUpdate('DELETE FROM favorite_items WHERE id = ?', variables: [Variable.withInt(row.id)]);
        }
      }
    });
    _db.markTablesUpdated({_db.favoriteItemsTable});
  }
}

/// Reactive Drift-backed downloads repository.
class DriftDownloadsRepository implements DownloadsRepository {
  DriftDownloadsRepository(this._db);

  final ZakoDatabase _db;
  Future<void> _writeChain = Future<void>.value();

  @override
  List<DownloadTask> loadTasks() => const [];

  @override
  Stream<List<DownloadTask>> watchTasks() =>
      _db.watchDownloads().map((rows) => rows.map(_mapDownloadEntity).toList());

  @override
  Future<void> saveTasks(List<DownloadTask> tasks) =>
      _writeChain = _writeChain.then((_) => _syncTasks(tasks));

  DownloadTask _mapDownloadEntity(DownloadEntity e) {
    final completed = e.status == DownloadEntity.statusCompleted;
    final failed =
        !completed &&
        (e.status == DownloadEntity.statusFailed || e.status == 'ERROR');
    final paused = !completed && !failed && e.status == DownloadEntity.statusPaused;
    final errorReason = failed
        ? ((e.errorMessage ?? '').trim().isNotEmpty
              ? e.errorMessage!.trim()
              : '下载失败')
        : '';
    final totalSize = e.totalBytes > 0 ? StorageByteFormatter.formatBytes(e.totalBytes) : '';
    final doneSize = e.downloadedBytes > 0 ? StorageByteFormatter.formatBytes(e.downloadedBytes) : '0 B';
    final sizeLabel = completed
        ? totalSize
        : (totalSize.isNotEmpty ? '$doneSize / $totalSize' : doneSize);
    final speed = completed
        ? '已完成'
        : (failed
            ? errorReason
            : (paused
                ? '已暂停'
                : (e.speedBps > 0 ? '${StorageByteFormatter.formatBytes(e.speedBps)}/s' : '排队等待')));
    final phase = completed
        ? DownloadTaskPhase.completed
        : (failed ? DownloadTaskPhase.failed : (paused ? DownloadTaskPhase.paused : DownloadTaskPhase.queued));
    final effectiveQuality = e.quality.trim().isNotEmpty ? e.quality.trim() : '1080P';
    return DownloadTask(
      videoId: e.videoId,
      title: e.title,
      duration: DurationFormatter.format(e.duration),
      sizeLabel: sizeLabel,
      savePath: e.savePath,
      resolution: effectiveQuality,
      progress: completed ? 1.0 : e.progress,
      speedLabel: speed,
      isCompleted: completed,
      isPaused: paused,
      posterSeed: e.videoId.hashCode.abs() % 5,
      coverUrl: e.coverUrl,
      author: e.author,
      viewsLabel: e.viewsLabel,
      totalBytes: e.totalBytes,
      downloadedBytes: e.downloadedBytes,
      status: e.status,
      errorMessage: errorReason,
      cdnUrls: _decodeCdnUrls(e.cdnUrlsJson),
      sourceId: _resolveSourceId(e.sourceId),
      quality: effectiveQuality,
      speedBytesPerSec: (completed || failed || paused) ? 0 : e.speedBps,
      lastLineName: e.lastLineName,
      isNsfw: e.isNsfw,
      isRepairing: e.isRepairing && !completed,
      phase: phase,
    );
  }

  static String _resolveSourceId(String sourceId, [String? prev]) {
    final s = sourceId.trim();
    final p = (prev ?? '').trim();
    return s.isNotEmpty ? s : p;
  }

  Future<void> _syncTasks(List<DownloadTask> tasks) async {
    await _db.transaction(() async {
      final existing = await _db.downloadDao.getAll();
      final existingById = {for (final d in existing) d.videoId: d};
      final desiredIds = {for (final t in tasks) t.videoId};
      final now = DateTime.now().millisecondsSinceEpoch;

      for (final task in tasks) {
        final prev = existingById[task.videoId];
        final status = task.isCompleted
            ? DownloadEntity.statusCompleted
            : (task.isError
                  ? DownloadEntity.statusFailed
                  : (task.isPaused
                        ? DownloadEntity.statusPaused
                        : (task.status == 'PENDING' && task.progress > 0
                              ? DownloadEntity.statusDownloading
                              : task.status)));
        final totalBytes = task.totalBytes > 0 ? task.totalBytes : (prev?.totalBytes ?? 0);
        final downloadedBytes = task.downloadedBytes > 0
            ? task.downloadedBytes
            : (totalBytes > 0 ? (totalBytes * task.progress).round() : (prev?.downloadedBytes ?? 0));
        await _db.downloadDao.insertOrUpdate(
          DownloadEntity(
            videoId: task.videoId,
            title: task.title,
            coverUrl: task.coverUrl.isNotEmpty ? task.coverUrl : (prev?.coverUrl ?? ''),
            savePath: task.savePath,
            totalBytes: totalBytes,
            downloadedBytes: downloadedBytes,
            status: status,
            errorMessage: task.isError
                ? (task.errorMessage.isNotEmpty ? task.errorMessage : '下载失败')
                : null,
            speedBps: prev?.speedBps ?? 0,
            activeNodesCount: prev?.activeNodesCount ?? 0,
            createdAt: prev?.createdAt ?? now,
            completedAt: task.isCompleted ? (prev?.completedAt ?? now) : null,
            cdnUrlsJson: task.cdnUrls.isNotEmpty ? jsonEncode(task.cdnUrls) : (prev?.cdnUrlsJson ?? ''),
            duration: task.duration.isNotEmpty ? task.duration : (prev?.duration ?? ''),
            author: task.author.isNotEmpty ? task.author : (prev?.author ?? ''),
            viewsLabel: task.viewsLabel.isNotEmpty ? task.viewsLabel : (prev?.viewsLabel ?? ''),
            sourceId: _resolveSourceId(task.sourceId, prev?.sourceId),
            quality: task.quality.trim().isNotEmpty ? task.quality.trim() : (prev?.quality ?? ''),
            lastLineName: (task.lastLineName?.trim().isNotEmpty ?? false) ? task.lastLineName!.trim() : null,
            isNsfw: task.isNsfw,
            // Keep a persisted repair marker across flag-less task
            // rebuilds; only completion (or deletion) clears it.
            isRepairing:
                !task.isCompleted &&
                (task.isRepairing || (prev?.isRepairing ?? false)),
          ),
        );
      }

      final deletedIds = [for (final p in existing) if (!desiredIds.contains(p.videoId)) p.videoId];
      if (deletedIds.isNotEmpty) await _db.downloadDao.deleteByVideoIds(deletedIds);
    });
  }

  static List<String> _decodeCdnUrls(String raw) {
    if (raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) return decoded.whereType<String>().toList();
    } on FormatException {
      // Ignore malformed legacy strings.
    }
    return const [];
  }
}


String _formatDate(int epochMs) {
  final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
  return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
}
