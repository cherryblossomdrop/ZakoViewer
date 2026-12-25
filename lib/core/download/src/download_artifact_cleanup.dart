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
        onWarn?.call(
          'Completed-artifact cleanup failed for $artifactPath: $e',
        );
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
            protectedArtifacts.contains(
              canonicalMigrationPath(entity.path),
            ) ||
            (completedBases.contains(canonicalBase) &&
                !File(basePath).existsSync())) {
          skippedProtected++;
          continue;
        }
        if (entity is Link ||
            (suffix != '.hls_tmp' && entity is Directory)) {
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
          onWarn?.call(
            'Orphan artifact sweep failed for ${entity.path}: $e',
          );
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
