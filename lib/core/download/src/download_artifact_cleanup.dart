import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as path;

import 'download_path_resolver.dart';

/// Warning sink for artifact-cleanup failures. Cleanup never throws into a
/// completion path: failures are reported here and completion proceeds.
typedef DownloadArtifactWarnLogger = void Function(String message);

/// Outcome of [cleanupCompletedDownloadArtifacts].
class DownloadArtifactCleanupResult {
  const DownloadArtifactCleanupResult({
    this.removedCount = 0,
    this.failedCount = 0,
    this.skipped = false,
  });

  /// Staging artifacts actually deleted (`.hls_tmp` counts once).
  final int removedCount;

  /// Artifacts that could not be deleted; each was logged as a warning.
  final int failedCount;

  /// True when nothing was touched because the final file is not in place,
  /// so the staging files may still be needed to resume.
  final bool skipped;
}

/// Outcome of [sweepOrphanDownloadArtifacts].
class OrphanArtifactSweepResult {
  const OrphanArtifactSweepResult({
    this.removedCount = 0,
    this.removedBytes = 0,
    this.failedCount = 0,
    this.skippedProtectedCount = 0,
    this.truncated = false,
  });

  /// Orphan staging artifacts actually deleted (`.hls_tmp` counts once).
  final int removedCount;

  /// Total bytes reclaimed, counted before deletion within the file budget.
  final int removedBytes;

  /// Orphans that could not be deleted; each was logged as a warning.
  final int failedCount;

  /// Artifacts kept because an unfinished (or lost-but-repairable) task may
  /// still resume from them.
  final int skippedProtectedCount;

  /// True when a bound stopped the sweep early; a later scan continues it.
  final bool truncated;
}

const List<String> _kArtifactSuffixes = [
  '.hls_tmp',
  '.meta.tmp',
  '.meta',
  '.part',
];

/// Deletes the staging artifacts of a download whose final file has landed:
/// the `.hls_tmp` segment directory plus `.meta` / `.meta.tmp` / `.part`
/// residuals next to [finalFile] (and next to its safe-renamed form when
/// they differ, covering cross-mode leftovers from an earlier attempt).
///
/// Every completion path funnels through here so no path can forget a
/// residual. If the final file is missing the artifacts are kept untouched:
/// they are still resume assets, not garbage. Failures only warn.
DownloadArtifactCleanupResult cleanupCompletedDownloadArtifacts(
  File finalFile, {
  String? videoId,
  DownloadArtifactWarnLogger? onWarn,
}) {
  final File safeFinal;
  try {
    safeFinal = resolveSafeDownloadFile(finalFile, videoId: videoId);
  } catch (e) {
    onWarn?.call(
      'Completed-artifact cleanup skipped for unsafe path '
      '${finalFile.path}: $e',
    );
    return const DownloadArtifactCleanupResult(skipped: true);
  }
  if (!safeFinal.existsSync() && !finalFile.existsSync()) {
    onWarn?.call(
      'Completed-artifact cleanup skipped, final file missing: '
      '${safeFinal.path}',
    );
    return const DownloadArtifactCleanupResult(skipped: true);
  }
  var removed = 0;
  var failed = 0;
  final bases = <String>{safeFinal.path, finalFile.path};
  for (final base in bases) {
    for (final suffix in _kArtifactSuffixes) {
      final artifactPath = '$base$suffix';
      final type = FileSystemEntity.typeSync(artifactPath, followLinks: false);
      if (type == FileSystemEntityType.notFound) continue;
      try {
        if (suffix == '.hls_tmp') {
          if (type == FileSystemEntityType.directory) {
            Directory(artifactPath).deleteSync(recursive: true);
          } else if (type == FileSystemEntityType.file) {
            File(artifactPath).deleteSync();
          } else {
            throw FileSystemException('unexpected entity type', artifactPath);
          }
        } else if (type == FileSystemEntityType.file) {
          File(artifactPath).deleteSync();
        } else {
          // A directory or link where a staging file belongs is not ours
          // to recursively delete; warn and leave it for the orphan sweep
          // bounds / manual inspection.
          throw FileSystemException('unexpected entity type', artifactPath);
        }
        removed++;
      } catch (e) {
        failed++;
        onWarn?.call('Completed-artifact cleanup failed for $artifactPath: $e');
      }
    }
  }
  return DownloadArtifactCleanupResult(
    removedCount: removed,
    failedCount: failed,
  );
}

/// Sweeps [directories] (direct children only) for orphan staging artifacts:
/// `*.hls_tmp` directories and `*.meta` / `*.meta.tmp` / `*.part` files
/// whose base path belongs to no unfinished task.
///
/// [protectedBasePaths] are the final-file base paths of unfinished tasks
/// (downloading, queued, paused, failed): their artifacts are resume assets
/// and are never touched. [protectedArtifactPaths] are exact artifact paths
/// that must survive (e.g. a legacy task whose save path is the `.part`
/// itself). Artifacts of a completed task in [completedBasePaths] are only
/// removed once its final file exists; while the file is lost they are kept
/// so a repair can still resume from them. Unknown bases are orphans.
///
/// Bounded by entries scanned per directory, deletions, and files counted
/// for byte accounting; hitting a bound sets
/// [OrphanArtifactSweepResult.truncated] instead of running unbounded.
/// Links are never followed or deleted. Failures only warn. Synchronous
/// like the rest of the scan's existence checks, so a scan always finishes
/// deterministically; the bounds keep the worst case small.
OrphanArtifactSweepResult sweepOrphanDownloadArtifacts({
  required Iterable<Directory> directories,
  required Set<String> protectedBasePaths,
  Set<String> completedBasePaths = const {},
  Set<String> protectedArtifactPaths = const {},
  int maxEntriesPerDirectory = 2000,
  int maxDeletions = 500,
  int maxCountedFiles = 20000,
  DownloadArtifactWarnLogger? onWarn,
}) {
  final protectedBases = {
    for (final p in protectedBasePaths) canonicalMigrationPath(p),
  };
  final completedBases = {
    for (final p in completedBasePaths) canonicalMigrationPath(p),
  };
  final protectedArtifacts = {
    for (final p in protectedArtifactPaths) canonicalMigrationPath(p),
  };
  var removed = 0;
  var removedBytes = 0;
  var failed = 0;
  var skippedProtected = 0;
  var truncated = false;
  var countedFiles = 0;
  final seenDirs = <String>{};

  int entityBytes(FileSystemEntity entity) {
    var bytes = 0;
    try {
      if (entity is File) {
        countedFiles++;
        return entity.lengthSync();
      }
      if (entity is Directory) {
        for (final child in entity.listSync(
          recursive: true,
          followLinks: false,
        )) {
          if (child is! File) continue;
          if (countedFiles >= maxCountedFiles) {
            truncated = true;
            break;
          }
          countedFiles++;
          try {
            bytes += child.lengthSync();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return bytes;
  }

  for (final directory in directories) {
    if (truncated && removed >= maxDeletions) break;
    if (!seenDirs.add(canonicalMigrationPath(directory.path))) continue;
    if (!directory.existsSync()) continue;
    var scanned = 0;
    try {
      for (final entity in directory.listSync(followLinks: false)) {
        if (scanned >= maxEntriesPerDirectory || removed >= maxDeletions) {
          truncated = true;
          break;
        }
        scanned++;
        final name = path.basename(entity.path);
        String? suffix;
        for (final candidate in _kArtifactSuffixes) {
          if (name.endsWith(candidate) && name.length > candidate.length) {
            suffix = candidate;
            break;
          }
        }
        if (suffix == null) continue;
        final baseName = name.substring(0, name.length - suffix.length);
        final basePath = path.join(directory.path, baseName);
        final canonicalBase = canonicalMigrationPath(basePath);
        if (protectedBases.contains(canonicalBase) ||
            protectedArtifacts.contains(canonicalMigrationPath(entity.path)) ||
            (completedBases.contains(canonicalBase) &&
                !File(basePath).existsSync())) {
          skippedProtected++;
          continue;
        }
        if (entity is Link || (suffix != '.hls_tmp' && entity is Directory)) {
          skippedProtected++;
          onWarn?.call(
            'Orphan artifact sweep kept unexpected entity: ${entity.path}',
          );
          continue;
        }
        final bytes = entityBytes(entity);
        try {
          entity.deleteSync(recursive: entity is Directory);
          removed++;
          removedBytes += bytes;
        } catch (e) {
          failed++;
          onWarn?.call('Orphan artifact sweep failed for ${entity.path}: $e');
        }
      }
    } catch (e) {
      failed++;
      onWarn?.call(
        'Orphan artifact sweep could not list ${directory.path}: $e',
      );
    }
  }
  return OrphanArtifactSweepResult(
    removedCount: removed,
    removedBytes: removedBytes,
    failedCount: failed,
    skippedProtectedCount: skippedProtected,
    truncated: truncated,
  );
}

/// Progress sink for [sweepOrphanDownloadArtifactsAsync]: entries scanned
/// and artifacts removed so far. Called once per batch, never per file.
typedef OrphanSweepProgress = void Function(int scanned, int removed);

Future<void> _yieldToEventLoop() => Future<void>.delayed(Duration.zero);

/// Canonicalizes [paths] in batches, yielding between batches: each
/// canonicalization stats the filesystem synchronously, so thousands of
/// protected bases must never run as one unbroken UI-isolate block.
Future<Set<String>> _canonicalSetChunked(
  Iterable<String> paths, {
  required int batchSize,
  required bool Function() budgetExceeded,
}) async {
  final result = <String>{};
  var sinceYield = 0;
  for (final p in paths) {
    if (budgetExceeded()) break;
    result.add(canonicalMigrationPath(p));
    if (++sinceYield >= batchSize) {
      sinceYield = 0;
      await _yieldToEventLoop();
    }
  }
  return result;
}

/// Deletes [entity] without blocking the UI isolate: files are removed in
/// batches with event-loop yields, directories bottom-up. Async dart:io
/// work itself runs off the UI isolate; the yields keep progress painting.
Future<void> _deleteTreeChunked(
  FileSystemEntity entity, {
  required int batchSize,
}) async {
  if (entity is! Directory) {
    await entity.delete();
    return;
  }
  final dirs = <Directory>[entity];
  var sinceYield = 0;
  await for (final child in entity.list(recursive: true, followLinks: false)) {
    if (child is Directory) {
      dirs.add(child);
      continue;
    }
    await child.delete();
    if (++sinceYield >= batchSize) {
      sinceYield = 0;
      await _yieldToEventLoop();
    }
  }
  for (final dir in dirs.reversed) {
    try {
      await dir.delete();
    } on FileSystemException {
      // A racing writer may have recreated content; the next sweep retries.
      rethrow;
    }
    if (++sinceYield >= batchSize) {
      sinceYield = 0;
      await _yieldToEventLoop();
    }
  }
}

/// Async, chunked variant of [cleanupCompletedDownloadArtifacts] for
/// completion paths that may hold a large `.hls_tmp` tree.
Future<DownloadArtifactCleanupResult> cleanupCompletedDownloadArtifactsAsync(
  File finalFile, {
  String? videoId,
  DownloadArtifactWarnLogger? onWarn,
  int batchSize = 32,
}) async {
  final File safeFinal;
  try {
    safeFinal = resolveSafeDownloadFile(finalFile, videoId: videoId);
  } catch (e) {
    onWarn?.call(
      'Completed-artifact cleanup skipped for unsafe path '
      '${finalFile.path}: $e',
    );
    return const DownloadArtifactCleanupResult(skipped: true);
  }
  if (!await safeFinal.exists() && !await finalFile.exists()) {
    onWarn?.call(
      'Completed-artifact cleanup skipped, final file missing: '
      '${safeFinal.path}',
    );
    return const DownloadArtifactCleanupResult(skipped: true);
  }
  var removed = 0;
  var failed = 0;
  for (final base in <String>{safeFinal.path, finalFile.path}) {
    for (final suffix in _kArtifactSuffixes) {
      final artifactPath = '$base$suffix';
      final type = await FileSystemEntity.type(
        artifactPath,
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) continue;
      try {
        if (type == FileSystemEntityType.directory && suffix != '.hls_tmp') {
          throw FileSystemException('unexpected entity type', artifactPath);
        }
        if (type == FileSystemEntityType.link) {
          throw FileSystemException('unexpected entity type', artifactPath);
        }
        await _deleteTreeChunked(
          type == FileSystemEntityType.directory
              ? Directory(artifactPath)
              : File(artifactPath),
          batchSize: batchSize,
        );
        removed++;
      } catch (e) {
        failed++;
        onWarn?.call('Completed-artifact cleanup failed for $artifactPath: $e');
      }
      await _yieldToEventLoop();
    }
  }
  return DownloadArtifactCleanupResult(
    removedCount: removed,
    failedCount: failed,
  );
}

/// Async, chunked orphan sweep used by the scan-repair flow.
///
/// Unlike the synchronous [sweepOrphanDownloadArtifacts] (kept for small,
/// deterministic callers), this never runs an unbounded synchronous block
/// on the UI isolate: directory listing, byte accounting and deletion are
/// async dart:io, canonicalization of the protected sets is batched with
/// event-loop yields, and per-entity canonical paths are derived from the
/// once-canonicalized parent directory instead of stat-ing every entity.
/// Bounded by entries, deletions, counted files and [timeBudget]; hitting
/// any bound sets [OrphanArtifactSweepResult.truncated] and a later scan
/// continues. Defaults cover a few thousand download-directory entries in
/// one pass while [onProgress] keeps the UI informed per batch.
Future<OrphanArtifactSweepResult> sweepOrphanDownloadArtifactsAsync({
  required Iterable<Directory> directories,
  required Set<String> protectedBasePaths,
  Set<String> completedBasePaths = const {},
  Set<String> protectedArtifactPaths = const {},
  int maxEntriesPerDirectory = 10000,
  int maxDeletions = 5000,
  int maxCountedFiles = 50000,
  int batchSize = 32,
  Duration timeBudget = const Duration(seconds: 25),
  OrphanSweepProgress? onProgress,
  DownloadArtifactWarnLogger? onWarn,
}) async {
  final watch = Stopwatch()..start();
  bool budgetExceeded() => watch.elapsed > timeBudget;
  final safeBatch = batchSize < 1 ? 1 : batchSize;
  final protectedBases = await _canonicalSetChunked(
    protectedBasePaths,
    batchSize: safeBatch,
    budgetExceeded: budgetExceeded,
  );
  final completedBases = await _canonicalSetChunked(
    completedBasePaths,
    batchSize: safeBatch,
    budgetExceeded: budgetExceeded,
  );
  final protectedArtifacts = await _canonicalSetChunked(
    protectedArtifactPaths,
    batchSize: safeBatch,
    budgetExceeded: budgetExceeded,
  );
  var removed = 0;
  var removedBytes = 0;
  var failed = 0;
  var skippedProtected = 0;
  var truncated = budgetExceeded();
  var countedFiles = 0;
  var scannedTotal = 0;
  final seenDirs = <String>{};

  Future<int> entityBytes(FileSystemEntity entity) async {
    var bytes = 0;
    try {
      if (entity is File) {
        countedFiles++;
        return await entity.length();
      }
      if (entity is Directory) {
        var sinceYield = 0;
        await for (final child in entity.list(
          recursive: true,
          followLinks: false,
        )) {
          if (child is! File) continue;
          if (countedFiles >= maxCountedFiles || budgetExceeded()) {
            truncated = true;
            break;
          }
          countedFiles++;
          try {
            bytes += await child.length();
          } catch (_) {}
          if (++sinceYield >= safeBatch) {
            sinceYield = 0;
            await _yieldToEventLoop();
          }
        }
      }
    } catch (_) {}
    return bytes;
  }

  for (final directory in directories) {
    if (truncated && (removed >= maxDeletions || budgetExceeded())) break;
    // Canonicalize each directory once; direct children inherit it textually.
    final canonicalDir = canonicalMigrationPath(directory.path);
    if (!seenDirs.add(canonicalDir)) continue;
    if (!await directory.exists()) continue;
    var scanned = 0;
    var sinceYield = 0;
    try {
      await for (final entity in directory.list(followLinks: false)) {
        if (scanned >= maxEntriesPerDirectory ||
            removed >= maxDeletions ||
            budgetExceeded()) {
          truncated = true;
          break;
        }
        scanned++;
        scannedTotal++;
        if (++sinceYield >= safeBatch) {
          sinceYield = 0;
          onProgress?.call(scannedTotal, removed);
          await _yieldToEventLoop();
        }
        final name = path.basename(entity.path);
        String? suffix;
        for (final candidate in _kArtifactSuffixes) {
          if (name.endsWith(candidate) && name.length > candidate.length) {
            suffix = candidate;
            break;
          }
        }
        if (suffix == null) continue;
        final baseName = name.substring(0, name.length - suffix.length);
        final sep = canonicalDir.endsWith('/') ? '' : '/';
        String childKey(String child) => Platform.isWindows
            ? '$canonicalDir$sep${child.toLowerCase()}'
            : '$canonicalDir$sep$child';
        final canonicalBase = childKey(baseName);
        final canonicalEntity = childKey(name);
        final basePath = path.join(directory.path, baseName);
        if (protectedBases.contains(canonicalBase) ||
            protectedArtifacts.contains(canonicalEntity) ||
            (completedBases.contains(canonicalBase) &&
                !await File(basePath).exists())) {
          skippedProtected++;
          continue;
        }
        if (entity is Link || (suffix != '.hls_tmp' && entity is Directory)) {
          skippedProtected++;
          onWarn?.call(
            'Orphan artifact sweep kept unexpected entity: ${entity.path}',
          );
          continue;
        }
        final bytes = await entityBytes(entity);
        try {
          await _deleteTreeChunked(entity, batchSize: safeBatch);
          removed++;
          removedBytes += bytes;
        } catch (e) {
          failed++;
          onWarn?.call('Orphan artifact sweep failed for ${entity.path}: $e');
        }
      }
    } catch (e) {
      failed++;
      onWarn?.call(
        'Orphan artifact sweep could not list ${directory.path}: $e',
      );
    }
    onProgress?.call(scannedTotal, removed);
    await _yieldToEventLoop();
  }
  return OrphanArtifactSweepResult(
    removedCount: removed,
    removedBytes: removedBytes,
    failedCount: failed,
    skippedProtectedCount: skippedProtected,
    truncated: truncated,
  );
}
