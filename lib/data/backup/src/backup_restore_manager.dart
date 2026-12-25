import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'backup_models.dart';
import 'backup_zip_isolate.dart';

part 'backup_merge_helper.dart';

typedef BackupDiagnosticLogger =
    void Function(ZakoLogLevel level, String tag, String message);

/// Room v4 / Drift compatible streaming Isolate ZIP backup exporter and importer.
class BackupRestoreManager {
  BackupRestoreManager({
    required ZakoDatabase database,
    required this.cacheDir,
    this.customDownloadsDir = '',
    this.defaultDownloadsDir = '',
    this.publicBackupsDir = '',
    this.onLog,
  }) : _db = database;

  static const String _tag = 'BackupManager';

  final ZakoDatabase _db;
  final String cacheDir;
  final String customDownloadsDir;
  final String defaultDownloadsDir;
  final String publicBackupsDir;
  final BackupDiagnosticLogger? onLog;

  String get backupsDir => path.join(cacheDir, 'backups');
  String get coversDir => path.join(cacheDir, 'covers');
  String get fallbackDownloadsDir => defaultDownloadsDir.trim().isNotEmpty
      ? defaultDownloadsDir.trim()
      : path.join(cacheDir, 'downloads');
  String get downloadsDir => customDownloadsDir.trim().isNotEmpty
      ? customDownloadsDir.trim()
      : fallbackDownloadsDir;

  void _log(ZakoLogLevel level, String message) {
    onLog?.call(level, _tag, message);
  }

  /// Lists `.zip` and `.json` backup files across public and cache backup folders.
  Future<List<File>> listAvailableBackups() async {
    final seen = <String>{};
    final files = <File>[];
    final dirsToScan = <String>[
      if (publicBackupsDir.trim().isNotEmpty) publicBackupsDir.trim(),
      backupsDir,
    ];
    for (final dirPath in dirsToScan) {
      final dir = Directory(dirPath);
      try {
        if (!await dir.exists()) continue;
        await for (final e in dir.list(followLinks: false)) {
          if (e is! File) continue;
          final lower = e.path.toLowerCase();
          if (!lower.endsWith('.zip') && !lower.endsWith('.json')) continue;
          final norm = path.normalize(e.absolute.path);
          if (seen.add(norm)) files.add(e);
        }
      } catch (e) {
        _log(ZakoLogLevel.warn, 'Skipping backup scan dir $dirPath: ${formatLogFields({'errorType': e.runtimeType, 'error': e})}');
      }
    }
    files.sort((a, b) => path.basename(b.path).compareTo(path.basename(a.path)));
    return files;
  }

  /// Strips dead Android sandbox paths (`/data/user/...`, `/data/data/...`, or
  /// non-existent local file paths) from restored `coverUrl` values.
  static String cleanseCoverUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return '';
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return trimmed;
    }
    if (trimmed.startsWith('/data/user/') || trimmed.startsWith('/data/data/')) {
      return '';
    }
    try {
      return File(trimmed).existsSync() ? trimmed : '';
    } catch (_) {
      return '';
    }
  }

  static String _normalizeDuration(String raw, {int totalMs = 0}) {
    final formatted = DurationFormatter.format(raw);
    if (formatted.isNotEmpty) return formatted;
    return totalMs > 0 ? DurationFormatter.formatMs(totalMs) : '';
  }

  /// Exports a Room v4 compatible `.zip` archive using streaming file I/O.
  Future<BackupExportResult> exportBackup({
    bool includeOfflineVideos = false,
    void Function(BackupProgress progress)? onProgress,
    Future<String?> Function(String sourcePath, String fileName)? publicExporter,
    Future<PublicExportResult?> Function(String sourcePath, String fileName)?
        publicDetailedExporter,
  }) async {
    try {
      _log(
        ZakoLogLevel.info,
        'Starting backup export (includeOfflineVideos=$includeOfflineVideos)',
      );
      onProgress?.call(
        const BackupProgress(
          stage: '正在准备备份数据…',
          detail: '读取数据库索引与列表',
          percent: 0.08,
        ),
      );

      final folders = await _db.favoriteDao.getAllFolders();
      final items = [
        for (final i in await _db.favoriteDao.getAllItems())
          i.copyWith(duration: _normalizeDuration(i.duration)),
      ];
      final history = [
        for (final h in await _db.watchHistoryDao.getAll())
          h.copyWith(
            duration: _normalizeDuration(h.duration, totalMs: h.totalDurationMs),
          ),
      ];
      final watchLater = [
        for (final w in await _db.watchLaterDao.getAll())
          w.copyWith(duration: _normalizeDuration(w.duration)),
      ];
      final downloads = [
        for (final d in await _db.downloadDao.getAll())
          d.copyWith(duration: _normalizeDuration(d.duration)),
      ];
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
        for (final i in items)
          if (i.videoId.trim().isNotEmpty) i.videoId,
        for (final h in history)
          if (h.videoId.trim().isNotEmpty) h.videoId,
        for (final w in watchLater)
          if (w.videoId.trim().isNotEmpty) w.videoId,
        for (final d in downloads)
          if (d.videoId.trim().isNotEmpty) d.videoId,
      };

      final coverSources = <(String, String)>[];
      for (final id in videoIds) {
        final safeId = CoverCacheManager.sanitizeVideoId(id);
        final candidates = <String>[
          safeId,
          if (id != safeId && id.length <= CoverCacheManager.maxPlainFileKeyLength) id,
        ];
        for (final key in candidates) {
          var found = false;
          for (final ext in const ['jpg', 'png']) {
            final file = File(path.join(coversDir, '$key.$ext'));
            try {
              if (await file.exists() && await file.length() > 0) {
                coverSources.add(('covers/$key.$ext', file.path));
                found = true;
                break;
              }
            } catch (_) {}
          }
          if (found) break;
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

        for (final dirPath in {
          downloadsDir,
          fallbackDownloadsDir,
          path.join(cacheDir, 'downloads'),
        }) {
          final dlDir = Directory(dirPath);
          if (await dlDir.exists()) {
            await for (final entity in dlDir.list()) {
              if (entity is File) addVideoFile(entity);
            }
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

      onProgress?.call(
        BackupProgress(
          stage: '正在打包 ZIP 归档…',
          detail: '封面 ${coverSources.length} 个 · 视频 ${videoSources.length} 个',
          percent: 0.18,
        ),
      );

      final jsonString = jsonEncode(bundle.toJson());
      await runStreamingPackZipIsolate(
        outputPath: outputPath,
        jsonString: jsonString,
        covers: coverSources,
        videos: videoSources,
        onProgress: onProgress,
        onLog: _log,
      );

      var finalPath = outputPath;
      PublicExportResult? publicResult;
      if (publicDetailedExporter != null) {
        onProgress?.call(
          BackupProgress(
            stage: '正在导出至公共目录…',
            detail: fileName,
            percent: 0.92,
          ),
        );
        publicResult = await publicDetailedExporter(outputPath, fileName);
        if (publicResult == null) {
          _log(ZakoLogLevel.warn, 'Public backup export returned null; keeping local path=$outputPath');
        } else if (publicResult.displayPath.trim().isNotEmpty) {
          finalPath = publicResult.displayPath.trim();
          if (path.normalize(finalPath) != path.normalize(outputPath)) {
            try {
              final tempZip = File(outputPath);
              if (await tempZip.exists()) await tempZip.delete();
            } catch (_) {}
          }
        }
      } else if (publicExporter != null) {
        final exported = await publicExporter(outputPath, fileName);
        if (exported != null && exported.trim().isNotEmpty) {
          finalPath = exported.trim();
        }
      }

      onProgress?.call(
        const BackupProgress(stage: '备份完成', detail: '归档写入成功', percent: 1.0),
      );
      _log(
        ZakoLogLevel.info,
        'Exported ZIP archive $finalPath (folders=${folders.length}, items=${items.length}, covers=${coverSources.length}, videos=${videoSources.length})',
      );

      return BackupExportResult(
        success: true,
        filePath: finalPath,
        publicExport: publicResult,
        folderCount: folders.length,
        favoriteItemCount: items.length,
        historyCount: history.length,
        watchLaterCount: watchLater.length,
        downloadCount: downloads.length,
        coverCount: coverSources.length,
        videoCount: videoSources.length,
      );
    } catch (e, st) {
      _log(
        ZakoLogLevel.error,
        'Export failed: ${formatLogFields({'errorType': e.runtimeType, 'error': e, 'stack': summarizeErrorStack(st)})}',
      );
      return BackupExportResult(success: false, errorMessage: '$e');
    }
  }

  /// Restores a `.zip` or raw `.json` Room v4 / Drift backup via streaming Isolate.
  Future<BackupRestoreResult> restoreBackup({
    required String filePath,
    RestoreStrategy strategy = RestoreStrategy.merge,
    void Function(BackupProgress progress)? onProgress,
  }) async {
    try {
      _log(
        ZakoLogLevel.info,
        'Starting backup restore: file=$filePath, strategy=${strategy.name}',
      );
      final file = File(filePath);
      if (!await file.exists()) {
        const prefix = '备份文件不存在';
        _log(ZakoLogLevel.error, 'Restore aborted: $prefix ($filePath)');
        return BackupRestoreResult(
          success: false,
          errorMessage: '$prefix: $filePath',
        );
      }

      final fileSize = await file.length();
      final isZip = await _isZipArchive(file);
      _log(
        ZakoLogLevel.info,
        'Inspecting backup file: size=$fileSize bytes, isZip=$isZip',
      );
      onProgress?.call(
        BackupProgress(
          stage: '正在解析备份文件…',
          detail: path.basename(filePath),
          percent: 0.12,
        ),
      );

      final decoded = await runStreamingUnpackArchiveIsolate(
        filePath: filePath,
        isZip: isZip,
        coversDir: coversDir,
        primaryDownloadsDir: downloadsDir,
        fallbackDownloadsDir: fallbackDownloadsDir,
        onProgress: onProgress,
        onLog: _log,
      );

      final bundle = BackupBundle.fromJson(decoded.jsonMap);
      onProgress?.call(
        BackupProgress(
          stage: '正在写入数据库…',
          detail: '同步 ${bundle.folders.length} 个目录 · ${bundle.favoriteItems.length} 条收藏',
          percent: 0.84,
        ),
      );

      var skippedGhostDownloads = 0;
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

        final fallbackCoversByVideoId = <String, String>{};
        void recordFallbackCover(String videoId, String rawUrl) {
          final id = videoId.trim();
          if (id.isEmpty || fallbackCoversByVideoId.containsKey(id)) return;
          final cleaned = cleanseCoverUrl(rawUrl);
          if (cleaned.isNotEmpty) fallbackCoversByVideoId[id] = cleaned;
        }

        final folderMap = await _mergeBackupFolderTree(_db, bundle.folders);
        await _mergeBackupFavoriteItems(_db, bundle.favoriteItems, folderMap);
        for (final f in bundle.favoriteItems) {
          recordFallbackCover(f.videoId, f.coverUrl);
        }
        final isMerge = strategy == RestoreStrategy.merge;
        final existingHistoryById = isMerge
            ? {for (final h in await _db.watchHistoryDao.getAll()) h.videoId: h}
            : const <String, WatchHistoryEntity>{};
        for (final h in bundle.watchHistory) {
          recordFallbackCover(h.videoId, h.coverUrl);
          final incoming = h.copyWith(
            coverUrl: cleanseCoverUrl(h.coverUrl),
            duration: _normalizeDuration(h.duration, totalMs: h.totalDurationMs),
          );
          final existing = existingHistoryById[h.videoId];
          await _db.watchHistoryDao.insertOrUpdate(
            (isMerge && existing != null)
                ? _mergeWatchHistoryEntity(existing, incoming)
                : incoming,
          );
        }
        for (final w in bundle.watchLater) {
          recordFallbackCover(w.videoId, w.coverUrl);
          await _db.watchLaterDao.insert(
            w.copyWith(
              coverUrl: cleanseCoverUrl(w.coverUrl),
              duration: _normalizeDuration(w.duration),
            ),
          );
        }
        if (isMerge) {
          skippedGhostDownloads = await _mergeBackupDownloads(
            _db,
            bundle.downloads,
            fallbackCoversByVideoId: fallbackCoversByVideoId,
            restoredVideoPaths: decoded.restoredVideoPaths,
            candidateDirs: [downloadsDir, fallbackDownloadsDir],
          );
        } else {
          for (final d in bundle.downloads) {
            final cleanedCover = cleanseCoverUrl(d.coverUrl);
            final resolvedCover = cleanedCover.isNotEmpty
                ? cleanedCover
                : (fallbackCoversByVideoId[d.videoId.trim()] ?? '');
            await _db.downloadDao.insertOrUpdate(
              d.copyWith(
                coverUrl: resolvedCover,
                duration: _normalizeDuration(d.duration),
              ),
            );
          }
        }
        for (final s in bundle.searchHistory) {
          await _db.searchHistoryDao.insertOrUpdate(
            s.query,
            searchedAt: s.searchedAt,
          );
        }
        await _reconcileRestoredVideoFiles(_db, bundle, decoded.restoredVideoPaths);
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
        'Restored ${strategy.name}: folders=${bundle.folders.length}, items=${bundle.favoriteItems.length}, history=${bundle.watchHistory.length}, later=${bundle.watchLater.length}, covers=${decoded.restoredCoverCount}, videos=${decoded.restoredVideoPaths.length}, skippedGhostDownloads=$skippedGhostDownloads',
      );
      if (skippedGhostDownloads > 0) {
        _log(
          ZakoLogLevel.warn,
          'Merge restore skipped $skippedGhostDownloads ghost COMPLETED download(s) without a local physical file',
        );
      }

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
    } catch (e, st) {
      _log(
        ZakoLogLevel.error,
        'Restore failed: ${formatLogFields({'file': filePath, 'errorType': e.runtimeType, 'error': e, 'stack': summarizeErrorStack(st)})}',
      );
      return BackupRestoreResult(success: false, errorMessage: '$e');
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

  static String _formatFileTimestamp(DateTime dt) {
    String p2(int v) => v.toString().padLeft(2, '0');
    return '${dt.year.toString().padLeft(4, '0')}${p2(dt.month)}${p2(dt.day)}_${p2(dt.hour)}${p2(dt.minute)}${p2(dt.second)}';
  }
}
