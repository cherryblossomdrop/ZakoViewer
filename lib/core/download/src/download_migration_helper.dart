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

/// Canonical form of [rawPath] for physical-location comparison.
///
/// Resolves symbolic links for the nearest existing ancestor (so a
/// not-yet-created destination inside an aliased directory still compares
/// equal), folds well-known Android external-storage aliases
/// (`/sdcard/...` and `/storage/self/primary/...` onto
/// `/storage/emulated/0/...`), and lower-cases Windows paths. Any
/// resolution failure falls back to normalized text; this never throws.
String canonicalMigrationPath(String rawPath) {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) return '';
  // Fold foreign-platform spellings textually first so host filesystem
  // resolution cannot rewrite them (e.g. Android aliases seen on Windows).
  final posixTrimmed = trimmed.replaceAll('\\', '/');
  for (final alias in const [
    '/sdcard',
    '/mnt/sdcard',
    '/storage/self/primary',
    '/storage/emulated/0',
  ]) {
    if (posixTrimmed == alias) return '/storage/emulated/0';
    if (posixTrimmed.startsWith('$alias/')) {
      var folded = '/storage/emulated/0${posixTrimmed.substring(alias.length)}';
      while (folded.length > 1 && folded.endsWith('/')) {
        folded = folded.substring(0, folded.length - 1);
      }
      return folded;
    }
  }
  if (!Platform.isWindows &&
      RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(trimmed)) {
    return posixTrimmed.toLowerCase();
  }
  var resolved = path.normalize(trimmed);
  try {
    final type = FileSystemEntity.typeSync(resolved, followLinks: true);
    if (type != FileSystemEntityType.notFound) {
      resolved = type == FileSystemEntityType.directory
          ? Directory(resolved).resolveSymbolicLinksSync()
          : File(resolved).resolveSymbolicLinksSync();
    } else {
      var ancestor = resolved;
      final suffix = <String>[];
      while (FileSystemEntity.typeSync(ancestor, followLinks: true) ==
          FileSystemEntityType.notFound) {
        final parent = path.dirname(ancestor);
        if (parent == ancestor) break;
        suffix.insert(0, path.basename(ancestor));
        ancestor = parent;
      }
      if (suffix.isNotEmpty &&
          FileSystemEntity.typeSync(ancestor, followLinks: true) !=
              FileSystemEntityType.notFound) {
        final resolvedAncestor = Directory(
          ancestor,
        ).resolveSymbolicLinksSync();
        resolved = path.joinAll([resolvedAncestor, ...suffix]);
      }
    }
  } catch (_) {
    resolved = path.normalize(trimmed);
  }
  var canonical = path.normalize(resolved);
  final posix = canonical.replaceAll('\\', '/');
  for (final alias in const [
    '/sdcard',
    '/mnt/sdcard',
    '/storage/self/primary',
  ]) {
    if (posix == alias) {
      canonical = '/storage/emulated/0';
      break;
    }
    if (posix.startsWith('$alias/')) {
      canonical = '/storage/emulated/0${posix.substring(alias.length)}';
      break;
    }
  }
  final isWindowsPath =
      Platform.isWindows || RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(canonical);
  if (isWindowsPath) {
    canonical = canonical.replaceAll('\\', '/').toLowerCase();
  }
  while (canonical.length > 1 &&
      (canonical.endsWith('/') || canonical.endsWith('\\'))) {
    canonical = canonical.substring(0, canonical.length - 1);
  }
  return canonical;
}

/// Whether [a] and [b] denote the same physical file or directory,
/// accounting for symbolic-link / storage aliases and Windows casing.
/// Never throws; unresolvable paths fall back to canonical text.
bool migrationPathsAreSamePhysicalLocation(String a, String b) {
  if (a.trim().isEmpty || b.trim().isEmpty) return false;
  try {
    if (FileSystemEntity.identicalSync(a.trim(), b.trim())) return true;
  } catch (_) {}
  return canonicalMigrationPath(a) == canonicalMigrationPath(b);
}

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

    if (normalizedOld.isEmpty) {
      await onUpdateDownloadDir(normalizedNew);
      return const MigrationResult(successCount: 0, totalCount: 0);
    }

    // Files already inside the target directory (possibly via a symbolic
    // link or storage alias) must never be treated as migration sources:
    // only their recorded savePath text is normalized below.
    await _syncAliasedSavePaths(tasks, normalizedNew, onUpdateSavePath);
    if (migrationPathsAreSamePhysicalLocation(normalizedOld, normalizedNew)) {
      await onUpdateDownloadDir(normalizedNew);
      return const MigrationResult(successCount: 0, totalCount: 0);
    }

    final candidateFiles = await _collectCandidateFiles(
      normalizedOld,
      normalizedNew,
      tasks,
    );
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
        // Hard guard: source and destination are the same physical file
        // (same path, symbolic link, or storage alias). Any delete /
        // overwrite / rename here would destroy the only copy, so skip
        // all file I/O and only normalize the recorded savePath text.
        if (migrationPathsAreSamePhysicalLocation(srcFile.path, destFile.path) ||
            migrationPathsAreSamePhysicalLocation(srcFile.path, tmpFile.path)) {
          if (path.normalize(srcFile.path) != path.normalize(destFile.path)) {
            await _syncTaskSavePath(
              srcFile.path,
              destFile.path,
              tasks,
              onUpdateSavePath,
            );
          }
          successCount++;
          completedBytes += srcLength;
          onProgress?.call(
            MigrationProgress(
              stage: '文件已在目标目录',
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

  /// Normalizes recorded savePaths of tasks whose file already lives in
  /// [normalizedNew] (possibly via an alias) without touching the file.
  Future<void> _syncAliasedSavePaths(
    List<DownloadTask> tasks,
    String normalizedNew,
    Future<void> Function(String videoId, String newSavePath) onUpdateSavePath,
  ) async {
    final seen = <String>{};
    for (final task in tasks) {
      final savePath = task.savePath.trim();
      if (savePath.isEmpty || !seen.add(canonicalMigrationPath(savePath))) {
        continue;
      }
      if (!migrationPathsAreSamePhysicalLocation(
        path.dirname(savePath),
        normalizedNew,
      )) {
        continue;
      }
      final destPath = path.join(normalizedNew, path.basename(savePath));
      if (path.normalize(savePath) != path.normalize(destPath)) {
        await _syncTaskSavePath(savePath, destPath, tasks, onUpdateSavePath);
      }
    }
  }

  Future<List<File>> _collectCandidateFiles(
    String normalizedOld,
    String normalizedNew,
    List<DownloadTask> tasks,
  ) async {
    final sourceDir = Directory(normalizedOld);
    final candidateFiles = <File>[];
    final seenPaths = <String>{};

    bool alreadyInTarget(String filePath) =>
        migrationPathsAreSamePhysicalLocation(
          path.dirname(filePath),
          normalizedNew,
        );

    if (await sourceDir.exists()) {
      await for (final entity in sourceDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final baseName = path.basename(entity.path);
        final lower = baseName.toLowerCase();
        if (lower == '.nomedia' || lower.endsWith('.migrating_tmp')) {
          continue;
        }
        if (alreadyInTarget(entity.path)) continue;
        if (seenPaths.add(canonicalMigrationPath(entity.path))) {
          candidateFiles.add(entity);
        }
      }
    }

    for (final task in tasks) {
      if (task.savePath.trim().isEmpty) continue;
      final file = File(task.savePath);
      if (alreadyInTarget(file.path)) continue;
      if (seenPaths.add(canonicalMigrationPath(file.path)) &&
          await file.exists()) {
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
      if (path.normalize(task.savePath) == normOld ||
          migrationPathsAreSamePhysicalLocation(task.savePath, oldFilePath)) {
        await database?.downloadDao.updateSavePath(task.videoId, newFilePath);
        await onUpdateSavePath(task.videoId, newFilePath);
      }
    }
  }
}
