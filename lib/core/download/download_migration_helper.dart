import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../../data/local/zako_database.dart';
import '../../data/models/library_models.dart';
import '../cover/cover_cache_manager.dart';
import '../logger/zako_logger.dart';

/// Result summary emitted by [DownloadMigrationHelper].
@immutable
class MigrationResult {
  const MigrationResult({
    required this.successCount,
    required this.totalCount,
    this.errorMessage,
  });

  final int successCount;
  final int totalCount;
  final String? errorMessage;
}

typedef MigrationDiagnosticLogger =
    void Function(ZakoLogLevel level, String tag, String message);

/// Resolves the target `.mp4` path inside the active download directory.
String resolveDownloadTargetPath({
  required String customDownloadDir,
  required String cacheDir,
  String defaultDownloadsDir = '',
  required String fileKey,
}) {
  final baseDir = customDownloadDir.trim().isNotEmpty
      ? customDownloadDir.trim()
      : (defaultDownloadsDir.trim().isNotEmpty
            ? defaultDownloadsDir.trim()
            : (cacheDir.isNotEmpty
                  ? path.join(cacheDir, 'downloads')
                  : './data/cache/downloads'));
  final safeBase = CoverCacheManager.sanitizeVideoId(fileKey);
  return path.join(baseDir, '$safeBase.mp4');
}

/// 64KB chunked streaming migration helper for switching download directories.
class DownloadMigrationHelper {
  DownloadMigrationHelper({
    this.database,
    this.onLog,
  });

  static const String _tag = 'DownloadMigrationHelper';
  static const int defaultIoBufferSize = 64 * 1024;

  final ZakoDatabase? database;
  final MigrationDiagnosticLogger? onLog;

  void _log(ZakoLogLevel level, String message) {
    onLog?.call(level, _tag, message);
  }

  /// Streams local download files from [oldPath] to [newPath] in 64KB chunks
  /// using `.migrating_tmp` staging, verifies exact byte length, updates
  /// [ZakoDatabase] / task `savePath`, deletes originals, and persists [newPath].
  Future<MigrationResult> migrateDirectory({
    required String oldPath,
    required String newPath,
    required List<DownloadTask> tasks,
    required Future<void> Function(String videoId, String newSavePath)
    onUpdateSavePath,
    required Future<void> Function(String newDir) onUpdateDownloadDir,
  }) async {
    final normalizedOld = path.normalize(oldPath.trim());
    final normalizedNew = path.normalize(newPath.trim());

    if (normalizedNew.isEmpty) {
      return const MigrationResult(
        successCount: 0,
        totalCount: 0,
        errorMessage: '目标目录为空',
      );
    }

    final targetDir = Directory(normalizedNew);
    await targetDir.create(recursive: true);

    if (normalizedOld.isEmpty || normalizedOld == normalizedNew) {
      await onUpdateDownloadDir(normalizedNew);
      return const MigrationResult(successCount: 0, totalCount: 0);
    }

    final sourceDir = Directory(normalizedOld);
    final candidateFiles = <File>[];
    final seenPaths = <String>{};

    if (await sourceDir.exists()) {
      await for (final entity in sourceDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final lower = entity.path.toLowerCase();
        if (lower.endsWith('.migrating_tmp')) continue;
        final norm = path.normalize(entity.path);
        if (seenPaths.add(norm)) {
          candidateFiles.add(entity);
        }
      }
    }

    for (final task in tasks) {
      if (task.savePath.trim().isEmpty) continue;
      final file = File(task.savePath);
      final norm = path.normalize(file.path);
      if (seenPaths.add(norm) && await file.exists()) {
        candidateFiles.add(file);
      }
    }

    if (candidateFiles.isEmpty) {
      await onUpdateDownloadDir(normalizedNew);
      return const MigrationResult(successCount: 0, totalCount: 0);
    }

    var successCount = 0;
    for (final srcFile in candidateFiles) {
      final fileName = path.basename(srcFile.path);
      final destFile = File(path.join(normalizedNew, fileName));
      final tmpFile = File(path.join(normalizedNew, '$fileName.migrating_tmp'));

      try {
        final srcLength = await srcFile.length();
        if (await destFile.exists() && await destFile.length() == srcLength) {
          await _syncTaskSavePath(
            srcFile.path,
            destFile.path,
            tasks,
            onUpdateSavePath,
          );
          await srcFile.delete();
          successCount++;
          continue;
        }

        if (await tmpFile.exists()) {
          await tmpFile.delete();
        }
        await _streamCopy64Kb(srcFile, tmpFile);

        if (await tmpFile.exists() && await tmpFile.length() == srcLength) {
          if (await destFile.exists()) {
            await destFile.delete();
          }
          await tmpFile.rename(destFile.path);
          await _syncTaskSavePath(
            srcFile.path,
            destFile.path,
            tasks,
            onUpdateSavePath,
          );
          await srcFile.delete();
          successCount++;
        } else {
          if (await tmpFile.exists()) await tmpFile.delete();
          _log(
            ZakoLogLevel.warn,
            'Size mismatch while migrating $fileName',
          );
        }
      } catch (e) {
        try {
          if (await tmpFile.exists()) await tmpFile.delete();
        } catch (_) {}
        _log(ZakoLogLevel.error, 'Failed migrating $fileName: $e');
      }
    }

    await onUpdateDownloadDir(normalizedNew);
    _log(
      ZakoLogLevel.info,
      'Migrated $successCount/${candidateFiles.length} files to $normalizedNew',
    );
    return MigrationResult(
      successCount: successCount,
      totalCount: candidateFiles.length,
    );
  }

  Future<void> _streamCopy64Kb(File srcFile, File tmpFile) async {
    final rafIn = await srcFile.open(mode: FileMode.read);
    final sink = tmpFile.openWrite();
    try {
      while (true) {
        final chunk = await rafIn.read(defaultIoBufferSize);
        if (chunk.isEmpty) break;
        sink.add(chunk);
      }
      await sink.flush();
    } finally {
      await sink.close();
      await rafIn.close();
    }
  }

  Future<void> _syncTaskSavePath(
    String oldFilePath,
    String newFilePath,
    List<DownloadTask> tasks,
    Future<void> Function(String videoId, String newSavePath) onUpdateSavePath,
  ) async {
    final normOld = path.normalize(oldFilePath);
    for (final task in tasks) {
      if (task.savePath.trim().isEmpty) continue;
      if (path.normalize(task.savePath) == normOld) {
        await database?.downloadDao.updateSavePath(task.videoId, newFilePath);
        await onUpdateSavePath(task.videoId, newFilePath);
      }
    }
  }
}
