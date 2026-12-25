import 'dart:io';

import 'package:path/path.dart' as path;

import '../../cover/cover_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'download_security_guard.dart';

/// Download-directory path resolution: canonical/physical-location
/// comparison (anti-self-delete guard), safe target-file naming, HLS temp
/// staging paths, and the `.nomedia` guard. Kept apart from
/// `DownloadMigrationHelper`, which only moves files between directories.

typedef MigrationDiagnosticLogger =
    void Function(ZakoLogLevel level, String tag, String message);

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
