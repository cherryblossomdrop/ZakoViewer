import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import '../../cover/cover_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'download_migration_isolate.dart';
import 'download_security_guard.dart';

/// Immutable progress snapshot emitted while migrating the download directory.
@immutable
class MigrationProgress {
  const MigrationProgress({
    required this.stage,
    this.currentFileName = '',
    required this.completedFiles,
    required this.totalFiles,
    required this.transferredBytes,
    required this.totalBytes,
    this.currentFileBytes = 0,
    this.currentFileTotalBytes = 0,
    this.usedFastMove = false,
  });

  final String stage;
  final String currentFileName;
  final int completedFiles;
  final int totalFiles;
  final int transferredBytes;
  final int totalBytes;
  final int currentFileBytes;
  final int currentFileTotalBytes;
  final bool usedFastMove;

  /// Overall progress fraction in `[0.0, 1.0]`, prioritizing byte progress when known.
  double get fraction {
    if (totalBytes > 0) {
      return (transferredBytes / totalBytes).clamp(0.0, 1.0);
    }
    if (totalFiles > 0) {
      return (completedFiles / totalFiles).clamp(0.0, 1.0);
    }
    return 0.0;
  }
}

/// Result summary emitted by [DownloadMigrationHelper].
@immutable
class MigrationResult {
  const MigrationResult({
    required this.successCount,
    required this.totalCount,
    this.fastMovedCount = 0,
    this.copiedCount = 0,
    this.errorMessage,
  });

  final int successCount;
  final int totalCount;
  final int fastMovedCount;
  final int copiedCount;
  final String? errorMessage;
}

typedef MigrationDiagnosticLogger =
    void Function(ZakoLogLevel level, String tag, String message);
typedef MigrationProgressCallback = void Function(MigrationProgress progress);

/// Resolves the active base download directory path.
String resolveDownloadDirectory({
  required String customDownloadDir,
  required String cacheDir,
  String defaultDownloadsDir = '',
}) {
  if (customDownloadDir.trim().isNotEmpty) {
    return customDownloadDir.trim();
  }
  if (defaultDownloadsDir.trim().isNotEmpty) {
    return defaultDownloadsDir.trim();
  }
  if (cacheDir.isNotEmpty) {
    return path.join(cacheDir, 'downloads');
  }
  return './data/cache/downloads';
}

/// Resolves the target `.mp4` path inside the active download directory.
String resolveDownloadTargetPath({
  required String customDownloadDir,
  required String cacheDir,
  String defaultDownloadsDir = '',
  required String fileKey,
}) {
  DownloadSecurityGuard.assertSafeDownloadFileKey(fileKey);
  final baseDir = resolveDownloadDirectory(
    customDownloadDir: customDownloadDir,
    cacheDir: cacheDir,
    defaultDownloadsDir: defaultDownloadsDir,
  );
  final safeBase = CoverCacheManager.sanitizeVideoId(fileKey);
  final target = File(path.join(baseDir, '$safeBase.mp4'));
  DownloadSecurityGuard.assertSafeDownloadFilePath(target, videoId: fileKey);
  return target.path;
}

/// Normalizes [outputFile] so its basename stays safely within filesystem segment limits.
File resolveSafeDownloadFile(File outputFile, {String? videoId}) {
  DownloadSecurityGuard.assertSafeDownloadFilePath(outputFile, videoId: videoId);
  final fileName = path.basename(outputFile.path);
  if (fileName.length <= CoverCacheManager.maxPlainFileKeyLength + 4) {
    return outputFile;
  }
  final rawExt = path.extension(fileName);
  final ext = (rawExt.isEmpty || rawExt.length > 8) ? '.mp4' : rawExt;
  final rawBase = path.basenameWithoutExtension(fileName);
  final key = (videoId != null && videoId.trim().isNotEmpty) ? videoId.trim() : rawBase;
  final safeBase = CoverCacheManager.sanitizeVideoId(key);
  final safeFile = File(path.join(outputFile.parent.path, '$safeBase$ext'));
  DownloadSecurityGuard.assertSafeDownloadFilePath(safeFile, videoId: videoId);
  return safeFile;
}

/// Returns the `.hls_tmp` segment staging directory for [outputFile] with safe length.
Directory resolveHlsTempDirectory(File outputFile, {String? videoId}) =>
    Directory('${resolveSafeDownloadFile(outputFile, videoId: videoId).path}.hls_tmp');

/// Idempotently creates a `.nomedia` guard file inside [directoryPath].
///
/// Logs clear diagnostics on permission or filesystem errors without crashing.
Future<bool> ensureNomediaFile(
  String directoryPath, {
  MigrationDiagnosticLogger? onLog,
}) async {
  const tag = 'NomediaGuard';
  final trimmed = directoryPath.trim();
  if (trimmed.isEmpty) {
    onLog?.call(
      ZakoLogLevel.warn,
      tag,
      'Skipped creating .nomedia because download directory path is empty',
    );
    return false;
  }

  final normalizedDir = path.normalize(trimmed);
  final nomediaFile = File(path.join(normalizedDir, '.nomedia'));
  try {
    final dir = Directory(normalizedDir);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    if (await nomediaFile.exists()) {
      onLog?.call(
        ZakoLogLevel.info,
        tag,
        'Verified existing .nomedia guard in $normalizedDir',
      );
      return true;
    }
    await nomediaFile.create();
    onLog?.call(
      ZakoLogLevel.info,
      tag,
      'Created .nomedia guard in $normalizedDir',
    );
    return true;
  } on FileSystemException catch (e) {
    onLog?.call(
      ZakoLogLevel.error,
      tag,
      'Failed to create .nomedia in $normalizedDir: ${e.message} (osError=${e.osError})',
    );
    return false;
  } catch (e) {
    onLog?.call(
      ZakoLogLevel.error,
      tag,
      'Unexpected error creating .nomedia in $normalizedDir: $e',
    );
    return false;
  }
}

/// Fast same-volume rename with background-Isolate 2 MiB buffered streaming copy
/// fallback for switching download directories.
class DownloadMigrationHelper {
  DownloadMigrationHelper({
    this.database,
    this.onLog,
    this.ioBufferSize = defaultIoBufferSize,
    @visibleForTesting this.forceCrossVolumeCopy = false,
  });

  static const String _tag = 'DownloadMigrationHelper';
  static const int defaultIoBufferSize = 2 * 1024 * 1024;

  final ZakoDatabase? database;
  final MigrationDiagnosticLogger? onLog;
  final int ioBufferSize;
  final bool forceCrossVolumeCopy;

  void _log(ZakoLogLevel level, String message) {
    onLog?.call(level, _tag, message);
  }

  /// Migrates local download files from [oldPath] to [newPath]:
  /// 1. Same-volume fast atomic `rename` via `.migrating_tmp` staging;
  /// 2. Cross-volume fallback via [runStreamingCopyFileIsolate] (2 MiB buffer);
  /// 3. Byte-size verification, [ZakoDatabase] / task `savePath` sync, and cleanup.
  Future<MigrationResult> migrateDirectory({
    required String oldPath,
    required String newPath,
    required List<DownloadTask> tasks,
    required Future<void> Function(String videoId, String newSavePath)
        onUpdateSavePath,
    required Future<void> Function(String newDir) onUpdateDownloadDir,
    MigrationProgressCallback? onProgress,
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

    final candidateFiles = await _collectCandidateFiles(normalizedOld, tasks);
    if (candidateFiles.isEmpty) {
      await onUpdateDownloadDir(normalizedNew);
      return const MigrationResult(successCount: 0, totalCount: 0);
    }

    final fileLengths = <int>[];
    var totalBytes = 0;
    for (final file in candidateFiles) {
      var len = 0;
      try {
        len = await file.length();
      } catch (_) {}
      fileLengths.add(len);
      totalBytes += len;
    }

    onProgress?.call(
      MigrationProgress(
        stage: '正在准备迁移…',
        completedFiles: 0,
        totalFiles: candidateFiles.length,
        transferredBytes: 0,
        totalBytes: totalBytes,
      ),
    );

    var successCount = 0;
    var fastMovedCount = 0;
    var copiedCount = 0;
    var completedBytes = 0;

    for (var i = 0; i < candidateFiles.length; i++) {
      final srcFile = candidateFiles[i];
      final srcLength = fileLengths[i];
      final fileName = path.basename(srcFile.path);
      final destFile = File(path.join(normalizedNew, fileName));
      final tmpFile = File(path.join(normalizedNew, '$fileName.migrating_tmp'));
      var movedSourceToTmp = false;

      try {
        if (await destFile.exists() && await destFile.length() == srcLength) {
          await _syncTaskSavePath(
            srcFile.path,
            destFile.path,
            tasks,
            onUpdateSavePath,
          );
          await srcFile.delete();
          successCount++;
          fastMovedCount++;
          completedBytes += srcLength;
          onProgress?.call(
            MigrationProgress(
              stage: '正在校验已存在文件…',
              currentFileName: fileName,
              completedFiles: i + 1,
              totalFiles: candidateFiles.length,
              transferredBytes: completedBytes,
              totalBytes: totalBytes,
              currentFileBytes: srcLength,
              currentFileTotalBytes: srcLength,
              usedFastMove: true,
            ),
          );
          continue;
        }

        if (await tmpFile.exists()) {
          await tmpFile.delete();
        }

        var fastMoved = false;
        if (!forceCrossVolumeCopy) {
          try {
            onProgress?.call(
              MigrationProgress(
                stage: '正在同卷瞬时移动…',
                currentFileName: fileName,
                completedFiles: i,
                totalFiles: candidateFiles.length,
                transferredBytes: completedBytes,
                totalBytes: totalBytes,
                currentFileBytes: 0,
                currentFileTotalBytes: srcLength,
                usedFastMove: true,
              ),
            );
            await srcFile.rename(tmpFile.path);
            movedSourceToTmp = true;
            if (await destFile.exists()) {
              await destFile.delete();
            }
            await tmpFile.rename(destFile.path);
            movedSourceToTmp = false;
            await _syncTaskSavePath(
              srcFile.path,
              destFile.path,
              tasks,
              onUpdateSavePath,
            );
            fastMoved = true;
            fastMovedCount++;
            successCount++;
          } on FileSystemException catch (e) {
            if (movedSourceToTmp &&
                await tmpFile.exists() &&
                !await srcFile.exists()) {
              await tmpFile.rename(srcFile.path);
              movedSourceToTmp = false;
            }
            _log(
              ZakoLogLevel.info,
              'Same-volume rename unavailable for $fileName, falling back to Isolate stream copy: ${e.message}',
            );
          }
        }

        if (!fastMoved) {
          if (await tmpFile.exists()) {
            await tmpFile.delete();
          }
          onProgress?.call(
            MigrationProgress(
              stage: '正在跨卷流式复制…',
              currentFileName: fileName,
              completedFiles: i,
              totalFiles: candidateFiles.length,
              transferredBytes: completedBytes,
              totalBytes: totalBytes,
              currentFileBytes: 0,
              currentFileTotalBytes: srcLength,
            ),
          );
          await runStreamingCopyFileIsolate(
            sourcePath: srcFile.path,
            targetPath: tmpFile.path,
            bufferSize: ioBufferSize,
            onBytesCopied: (copiedBytes, fileTotal) {
              onProgress?.call(
                MigrationProgress(
                  stage: '正在跨卷流式复制…',
                  currentFileName: fileName,
                  completedFiles: i,
                  totalFiles: candidateFiles.length,
                  transferredBytes: completedBytes + copiedBytes,
                  totalBytes: totalBytes,
                  currentFileBytes: copiedBytes,
                  currentFileTotalBytes: fileTotal,
                ),
              );
            },
          );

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
            copiedCount++;
            successCount++;
          } else {
            if (await tmpFile.exists()) await tmpFile.delete();
            _log(
              ZakoLogLevel.warn,
              'Size mismatch while migrating $fileName',
            );
          }
        }

        completedBytes += srcLength;
        onProgress?.call(
          MigrationProgress(
            stage: fastMoved ? '同卷移动完成' : '文件复制校验完成',
            currentFileName: fileName,
            completedFiles: i + 1,
            totalFiles: candidateFiles.length,
            transferredBytes: completedBytes,
            totalBytes: totalBytes,
            currentFileBytes: srcLength,
            currentFileTotalBytes: srcLength,
            usedFastMove: fastMoved,
          ),
        );
      } catch (e) {
        if (movedSourceToTmp) {
          try {
            if (await tmpFile.exists() && !await srcFile.exists()) {
              await tmpFile.rename(srcFile.path);
              movedSourceToTmp = false;
            }
          } catch (rollbackErr) {
            _log(
              ZakoLogLevel.error,
              'Failed to rollback $fileName after error: $rollbackErr',
            );
          }
        }
        try {
          if (await tmpFile.exists()) await tmpFile.delete();
        } catch (_) {}
        _log(ZakoLogLevel.error, 'Failed migrating $fileName: $e');
      }
    }

    await onUpdateDownloadDir(normalizedNew);
    onProgress?.call(
      MigrationProgress(
        stage: '迁移完成',
        completedFiles: candidateFiles.length,
        totalFiles: candidateFiles.length,
        transferredBytes: totalBytes,
        totalBytes: totalBytes,
      ),
    );
    _log(
      ZakoLogLevel.info,
      'Migrated $successCount/${candidateFiles.length} files to $normalizedNew (fastMoved=$fastMovedCount, copied=$copiedCount)',
    );
    return MigrationResult(
      successCount: successCount,
      totalCount: candidateFiles.length,
      fastMovedCount: fastMovedCount,
      copiedCount: copiedCount,
    );
  }

  Future<List<File>> _collectCandidateFiles(
    String normalizedOld,
    List<DownloadTask> tasks,
  ) async {
    final sourceDir = Directory(normalizedOld);
    final candidateFiles = <File>[];
    final seenPaths = <String>{};

    if (await sourceDir.exists()) {
      await for (final entity in sourceDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final baseName = path.basename(entity.path);
        final lower = baseName.toLowerCase();
        if (lower == '.nomedia' || lower.endsWith('.migrating_tmp')) {
          continue;
        }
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

    return candidateFiles;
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
