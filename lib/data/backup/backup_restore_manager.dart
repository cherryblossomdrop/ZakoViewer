import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as path;

import '../../core/logger/zako_logger.dart';
import '../local/zako_database.dart';
import '../local/zako_db_models.dart';
import 'backup_models.dart';

typedef BackupDiagnosticLogger =
    void Function(ZakoLogLevel level, String tag, String message);

/// Room v4 / Drift compatible Isolate ZIP backup exporter and importer.
class BackupRestoreManager {
  BackupRestoreManager({
    required ZakoDatabase database,
    required this.cacheDir,
    this.onLog,
  }) : _db = database;

  static const String _tag = 'BackupManager';

  final ZakoDatabase _db;
  final String cacheDir;
  final BackupDiagnosticLogger? onLog;

  String get backupsDir => path.join(cacheDir, 'backups');
  String get coversDir => path.join(cacheDir, 'covers');
  String get downloadsDir => path.join(cacheDir, 'downloads');

  void _log(ZakoLogLevel level, String message) {
    onLog?.call(level, _tag, message);
  }

  /// Lists `.zip` and `.json` backup files inside `<cacheDir>/backups`, newest first.
  Future<List<File>> listAvailableBackups() async {
    final dir = Directory(backupsDir);
    if (!await dir.exists()) return const [];
    final entries = await dir.list().toList();
    final files = [
      for (final e in entries)
        if (e is File &&
            (e.path.toLowerCase().endsWith('.zip') ||
                e.path.toLowerCase().endsWith('.json')))
          e,
    ];
    files.sort((a, b) => b.path.compareTo(a.path));
    return files;
  }

  /// Strips dead Android sandbox paths (`/data/user/...`, `/data/data/...`, or
  /// non-existent absolute `/` paths) from restored `coverUrl` values.
  static String cleanseCoverUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('/data/user/') ||
        trimmed.startsWith('/data/data/') ||
        (trimmed.startsWith('/') && !File(trimmed).existsSync())) {
      return '';
    }
    return trimmed;
  }

  /// Exports a Room v4 compatible `.zip` archive in a background [Isolate].
  Future<BackupExportResult> exportBackup({
    bool includeOfflineVideos = false,
    void Function(BackupProgress progress)? onProgress,
    Future<String?> Function(String sourcePath, String fileName)? publicExporter,
  }) async {
    try {
      onProgress?.call(const BackupProgress(stage: '正在准备备份数据…', detail: '读取数据库索引与列表', percent: 0.10));

      final folders = await _db.favoriteDao.getAllFolders();
      final items = await _db.favoriteDao.getAllItems();
      final history = await _db.watchHistoryDao.getAll();
      final watchLater = await _db.watchLaterDao.getAll();
      final downloads = await _db.downloadDao.getAll();
      final searchHistory = await _db.searchHistoryDao.getAll(limit: 50);

      final bundle = BackupBundle(
        version: 1,
        exportedAt: DateTime.now().millisecondsSinceEpoch,
        folders: folders,
        favoriteItems: items,
        watchHistory: history,
        watchLater: watchLater,
        downloads: downloads,
        searchHistory: searchHistory,
      );

      final videoIds = <String>{
        for (final i in items) if (i.videoId.trim().isNotEmpty) i.videoId,
        for (final h in history) if (h.videoId.trim().isNotEmpty) h.videoId,
        for (final w in watchLater) if (w.videoId.trim().isNotEmpty) w.videoId,
        for (final d in downloads) if (d.videoId.trim().isNotEmpty) d.videoId,
      };

      final coverSources = <(String, String)>[];
      for (final id in videoIds) {
        final jpg = File(path.join(coversDir, '$id.jpg'));
        if (await jpg.exists() && await jpg.length() > 0) {
          coverSources.add(('covers/$id.jpg', jpg.path));
          continue;
        }
        final png = File(path.join(coversDir, '$id.png'));
        if (await png.exists() && await png.length() > 0) {
          coverSources.add(('covers/$id.png', png.path));
        }
      }

      final videoSources = <(String, String)>[];
      if (includeOfflineVideos) {
        final seenPaths = <String>{};
        void addVideoFile(File f) {
          if (!f.existsSync() || !f.path.toLowerCase().endsWith('.mp4')) return;
          if (seenPaths.add(path.normalize(f.absolute.path))) {
            videoSources.add(('videos/${path.basename(f.path)}', f.path));
          }
        }

        final dlDir = Directory(downloadsDir);
        if (await dlDir.exists()) {
          await for (final entity in dlDir.list()) {
            if (entity is File) addVideoFile(entity);
          }
        }
        for (final dl in downloads) {
          if (dl.savePath.trim().isNotEmpty) addVideoFile(File(dl.savePath));
        }
      }

      await Directory(backupsDir).create(recursive: true);
      final stamp = _formatFileTimestamp(DateTime.now());
      final fileName = 'ZakoViewer_Backup_$stamp.zip';
      final outputPath = path.join(backupsDir, fileName);

      onProgress?.call(const BackupProgress(stage: '正在写入 ZIP 归档…', detail: '后台 Isolate 打包元数据与资源', percent: 0.55));

      final jsonString = jsonEncode(bundle.toJson());
      await _runPackZip(outputPath, jsonString, coverSources, videoSources);

      var finalPath = outputPath;
      if (publicExporter != null) {
        final exported = await publicExporter(outputPath, fileName);
        if (exported != null && exported.trim().isNotEmpty) {
          finalPath = exported.trim();
        }
      }

      onProgress?.call(const BackupProgress(stage: '备份完成', detail: '归档写入成功', percent: 1.0));
      _log(
        ZakoLogLevel.info,
        'Exported ZIP archive $finalPath (folders=${folders.length}, items=${items.length}, covers=${coverSources.length}, videos=${videoSources.length})',
      );

      return BackupExportResult(
        success: true,
        filePath: finalPath,
        folderCount: folders.length,
        favoriteItemCount: items.length,
        historyCount: history.length,
        watchLaterCount: watchLater.length,
        downloadCount: downloads.length,
        coverCount: coverSources.length,
        videoCount: videoSources.length,
      );
    } on Exception catch (e) {
      _log(ZakoLogLevel.error, 'Export failed: $e');
      return BackupExportResult(success: false, errorMessage: '$e');
    }
  }

  /// Restores a `.zip` (checked by magic bytes `0x504B0304` or extension) or
  /// raw `.json` Room v4 / Drift backup file using [Isolate.run].
  Future<BackupRestoreResult> restoreBackup({
    required String filePath,
    RestoreStrategy strategy = RestoreStrategy.merge,
    void Function(BackupProgress progress)? onProgress,
  }) async {
    try {
      final file = File(filePath);
      if (!await file.exists()) {
        return BackupRestoreResult(
          success: false,
          errorMessage: '备份文件不存在: $filePath',
        );
      }

      onProgress?.call(const BackupProgress(stage: '正在解析备份文件…', detail: '后台 Isolate 解包并校验元数据', percent: 0.25));

      final isZip = await _isZipArchive(file);
      final decoded = await _runUnpackArchive(filePath, isZip, coversDir, downloadsDir);

      final bundle = BackupBundle.fromJson(decoded.jsonMap);
      onProgress?.call(const BackupProgress(stage: '正在写入数据库…', detail: '同步收藏夹目录树、历史记录与离线文件', percent: 0.72));

      await _db.transaction(() async {
        if (strategy == RestoreStrategy.overwrite) {
          await _db.favoriteDao.clearAll();
          await _db.watchHistoryDao.clearAll();
          await _db.watchLaterDao.clearAll();
          await _db.downloadDao.clearAll();
          if (bundle.searchHistory.isNotEmpty) {
            await _db.searchHistoryDao.clearAll();
          }
          await _db.favoriteDao.ensureRootFolder();
        }

        final folderMap = await _mergeFolderTree(bundle.folders);
        await _mergeFavoriteItems(bundle.favoriteItems, folderMap);
        for (final h in bundle.watchHistory) {
          await _db.watchHistoryDao.insertOrUpdate(
            h.copyWith(coverUrl: cleanseCoverUrl(h.coverUrl)),
          );
        }
        for (final w in bundle.watchLater) {
          await _db.watchLaterDao.insert(
            w.copyWith(coverUrl: cleanseCoverUrl(w.coverUrl)),
          );
        }
        for (final d in bundle.downloads) {
          await _db.downloadDao.insertOrUpdate(
            d.copyWith(coverUrl: cleanseCoverUrl(d.coverUrl)),
          );
        }
        for (final s in bundle.searchHistory) {
          await _db.searchHistoryDao.insertOrUpdate(
            s.query,
            searchedAt: s.searchedAt,
          );
        }
        await _reconcileRestoredVideos(bundle, decoded.restoredVideoPaths);
      });

      _db.markTablesUpdated({
        _db.favoriteFoldersTable,
        _db.favoriteItemsTable,
        _db.watchHistoryTable,
        _db.watchLaterTable,
        _db.downloadsTable,
        _db.searchHistoryTable,
      });

      onProgress?.call(
        const BackupProgress(stage: '恢复完成', detail: '所有数据已成功导入', percent: 1.0),
      );
      _log(
        ZakoLogLevel.info,
        'Restored ${strategy.name}: folders=${bundle.folders.length}, items=${bundle.favoriteItems.length}, history=${bundle.watchHistory.length}, videos=${decoded.restoredVideoPaths.length}',
      );

      return BackupRestoreResult(
        success: true,
        folderCount: bundle.folders.length,
        favoriteItemCount: bundle.favoriteItems.length,
        historyCount: bundle.watchHistory.length,
        watchLaterCount: bundle.watchLater.length,
        downloadCount: bundle.downloads.length,
        videoCount: decoded.restoredVideoPaths.length,
        coverCount: decoded.restoredCoverCount,
      );
    } on Exception catch (e) {
      _log(ZakoLogLevel.error, 'Restore failed: $e');
      return BackupRestoreResult(success: false, errorMessage: '$e');
    }
  }

  Future<Map<int, int>> _mergeFolderTree(
    List<FavoriteFolderEntity> incoming,
  ) async {
    final oldToNew = <int, int>{};
    final existing = List<FavoriteFolderEntity>.of(
      await _db.favoriteDao.getAllFolders(),
    );
    final root =
        existing.where((f) => f.parentId == null).firstOrNull ??
        await _db.favoriteDao.ensureRootFolder();
    if (!existing.any((f) => f.id == root.id)) existing.add(root);

    final remaining = List<FavoriteFolderEntity>.of(incoming);
    var progressed = true;
    while (remaining.isNotEmpty && progressed) {
      progressed = false;
      for (var i = 0; i < remaining.length;) {
        final folder = remaining[i];
        if (folder.parentId == null) {
          oldToNew[folder.id] = root.id;
          remaining.removeAt(i);
          progressed = true;
          continue;
        }
        final mappedParentId = oldToNew[folder.parentId!];
        if (mappedParentId == null) {
          i++;
          continue;
        }
        final matched = existing
            .where((f) => f.parentId == mappedParentId && f.name == folder.name)
            .firstOrNull;
        if (matched != null) {
          oldToNew[folder.id] = matched.id;
        } else {
          final now = DateTime.now().millisecondsSinceEpoch;
          final newId = await _db.favoriteDao.insertFolder(
            parentId: mappedParentId,
            name: folder.name,
            createdAt: folder.createdAt,
            updatedAt: now,
          );
          existing.add(
            folder.copyWith(id: newId, parentId: mappedParentId, updatedAt: now),
          );
          oldToNew[folder.id] = newId;
        }
        remaining.removeAt(i);
        progressed = true;
      }
    }
    return oldToNew;
  }

  Future<void> _mergeFavoriteItems(
    List<FavoriteItemEntity> incoming,
    Map<int, int> folderMap,
  ) async {
    final existing = await _db.favoriteDao.getAllItems();
    final existingKeys = {
      for (final item in existing) '${item.videoId}_${item.folderId}',
    };
    final toInsert = <FavoriteItemEntity>[];
    for (final item in incoming) {
      final targetFolderId = folderMap[item.folderId];
      if (targetFolderId == null) continue;
      if (!existingKeys.add('${item.videoId}_$targetFolderId')) continue;
      toInsert.add(
        item.copyWith(
          id: 0,
          folderId: targetFolderId,
          coverUrl: cleanseCoverUrl(item.coverUrl),
        ),
      );
    }
    if (toInsert.isNotEmpty) {
      await _db.favoriteDao.insertItems(toInsert);
    }
  }

  Future<void> _reconcileRestoredVideos(
    BackupBundle bundle,
    List<String> videoPaths,
  ) async {
    if (videoPaths.isEmpty) return;
    final allFavorites = await _db.favoriteDao.getAllItems();
    final allHistory = await _db.watchHistoryDao.getAll();
    final allWatchLater = await _db.watchLaterDao.getAll();
    final now = DateTime.now().millisecondsSinceEpoch;

    for (final videoPath in videoPaths) {
      final outFile = File(videoPath);
      if (!await outFile.exists()) continue;
      final fileName = path.basename(videoPath);
      final base = fileName.replaceAll(RegExp(r'\.mp4$', caseSensitive: false), '');
      final idCandidate = base.contains('-')
          ? base.split('-').last.trim()
          : base.trim();

      final currentDownloads = await _db.downloadDao.getAll();
      final matched = currentDownloads
          .where(
            (d) =>
                path.basename(d.savePath) == fileName ||
                (idCandidate.isNotEmpty && d.videoId == idCandidate),
          )
          .firstOrNull;
      final fileLen = await outFile.length();

      if (matched != null) {
        await _db.downloadDao.insertOrUpdate(
          matched.copyWith(
            savePath: outFile.absolute.path,
            status: DownloadEntity.statusCompleted,
            totalBytes: fileLen,
            downloadedBytes: fileLen,
            completedAt: matched.completedAt ?? now,
          ),
        );
        continue;
      }

      final bundleDl = bundle.downloads
          .where((d) => d.videoId == idCandidate || path.basename(d.savePath) == fileName)
          .firstOrNull;
      final fav = allFavorites.where((f) => f.videoId == idCandidate).firstOrNull;
      final hist = allHistory.where((h) => h.videoId == idCandidate).firstOrNull;
      final later = allWatchLater.where((w) => w.videoId == idCandidate).firstOrNull;

      final title =
          bundleDl?.title ??
          fav?.title ??
          hist?.title ??
          later?.title ??
          (base.contains('-') ? base.substring(0, base.lastIndexOf('-')).trim() : base);
      final cover =
          bundleDl?.coverUrl ?? fav?.coverUrl ?? hist?.coverUrl ?? later?.coverUrl ?? '';
      final duration =
          bundleDl?.duration ?? fav?.duration ?? hist?.duration ?? later?.duration ?? '';

      await _db.downloadDao.insertOrUpdate(
        DownloadEntity(
          videoId: idCandidate.isNotEmpty ? idCandidate : base,
          title: title.isNotEmpty ? title : '视频 $idCandidate',
          coverUrl: cleanseCoverUrl(cover),
          savePath: outFile.absolute.path,
          totalBytes: fileLen,
          downloadedBytes: fileLen,
          status: DownloadEntity.statusCompleted,
          createdAt: now,
          completedAt: now,
          duration: duration,
        ),
      );
    }
  }

  static Future<bool> _isZipArchive(File file) async {
    if (file.path.toLowerCase().endsWith('.zip')) return true;
    final length = await file.length();
    if (length < 4) return false;
    final raf = await file.open();
    try {
      final header = await raf.read(4);
      return header.length == 4 &&
          header[0] == 0x50 &&
          header[1] == 0x4B &&
          header[2] == 0x03 &&
          header[3] == 0x04;
    } finally {
      await raf.close();
    }
  }

  static Future<void> _runPackZip(
    String outputPath,
    String jsonString,
    List<(String, String)> covers,
    List<(String, String)> videos,
  ) => Isolate.run(
    () => packBackupZipIsolate(
      outputPath: outputPath,
      jsonString: jsonString,
      covers: covers,
      videos: videos,
    ),
  );

  static Future<UnpackedBackupPayload> _runUnpackArchive(
    String filePath,
    bool isZip,
    String coversDir,
    String downloadsDir,
  ) => Isolate.run(
    () => unpackBackupArchiveIsolate(
      filePath: filePath,
      isZip: isZip,
      coversDir: coversDir,
      downloadsDir: downloadsDir,
    ),
  );

  static String _formatFileTimestamp(DateTime dt) {
    String p2(int v) => v.toString().padLeft(2, '0');
    return '${dt.year.toString().padLeft(4, '0')}${p2(dt.month)}${p2(dt.day)}_${p2(dt.hour)}${p2(dt.minute)}${p2(dt.second)}';
  }
}
