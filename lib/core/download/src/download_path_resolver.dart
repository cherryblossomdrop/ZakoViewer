import 'dart:convert';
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

/// Byte cap for a title-derived file base name. Keeps the full name plus
/// staging suffixes (`.part`, `.meta`, `.hls_tmp`) inside the 255-byte
/// per-segment filesystem limit even for all-CJK titles.
const int maxDownloadTitleBaseBytes = 180;

final RegExp _illegalFileNameChars = RegExp(r'[<>:\"/\\|?*\x00-\x1f\x7f]');
final RegExp _windowsReservedBase = RegExp(
  r'^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])$',
  caseSensitive: false,
);

String _capUtf8Bytes(String value, int maxBytes) {
  if (utf8.encode(value).length <= maxBytes) return value;
  final buffer = StringBuffer();
  var bytes = 0;
  for (final rune in value.runes) {
    final char = String.fromCharCode(rune);
    final charBytes = utf8.encode(char).length;
    if (bytes + charBytes > maxBytes) break;
    buffer.write(char);
    bytes += charBytes;
  }
  return buffer.toString().trimRight();
}

/// Sanitizes a video [title] into a safe file base name (no extension).
/// Illegal/control characters become spaces, whitespace collapses,
/// trailing dots/spaces (illegal on Windows) are stripped, reserved
/// device names are prefixed, and the result is byte-capped. Returns ''
/// when nothing usable remains, signalling the caller to fall back to
/// the video id.
String sanitizeDownloadTitleBase(String title) {
  var cleaned = title
      .replaceAll(_illegalFileNameChars, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  while (cleaned.endsWith('.') || cleaned.endsWith(' ')) {
    cleaned = cleaned.substring(0, cleaned.length - 1).trimRight();
  }
  if (cleaned.isEmpty) return '';
  if (_windowsReservedBase.hasMatch(cleaned)) cleaned = '_$cleaned';
  cleaned = _capUtf8Bytes(cleaned, maxDownloadTitleBaseBytes);
  while (cleaned.endsWith('.') || cleaned.endsWith(' ')) {
    cleaned = cleaned.substring(0, cleaned.length - 1).trimRight();
  }
  return cleaned;
}

/// Resolves the download file name (with `.mp4`): the sanitized [title]
/// by default, the sanitized [fileKey] (video id) only when the title
/// sanitizes to empty. When the title name is already taken
/// ([takenFileNames], compared case-insensitively), a `-<id>` suffix is
/// appended, then `-<id>-2`, `-<id>-3`, ... until free.
String resolveDownloadFileName({
  required String fileKey,
  String title = '',
  Set<String> takenFileNames = const {},
}) {
  final safeId = CoverCacheManager.sanitizeVideoId(fileKey);
  final titleBase = sanitizeDownloadTitleBase(title);
  if (titleBase.isEmpty) return '$safeId.mp4';
  final taken = {for (final name in takenFileNames) name.toLowerCase()};
  var candidate = '$titleBase.mp4';
  if (!taken.contains(candidate.toLowerCase())) return candidate;
  final suffix = '-$safeId';
  final capped = _capUtf8Bytes(
    titleBase,
    maxDownloadTitleBaseBytes - utf8.encode(suffix).length,
  );
  candidate = '$capped$suffix.mp4';
  var counter = 2;
  while (taken.contains(candidate.toLowerCase())) {
    candidate = '$capped$suffix-${counter++}.mp4';
  }
  return candidate;
}

/// Resolves the target `.mp4` path inside the active download directory.
/// Named after [title] when usable (see [resolveDownloadFileName]); a
/// same-named file already on disk also counts as taken, so two videos
/// sharing a title never overwrite each other.
String resolveDownloadTargetPath({
  required String customDownloadDir,
  required String cacheDir,
  String defaultDownloadsDir = '',
  required String fileKey,
  String title = '',
  Set<String> takenFileNames = const {},
}) {
  DownloadSecurityGuard.assertSafeDownloadFileKey(fileKey);
  final baseDir = resolveDownloadDirectory(
    customDownloadDir: customDownloadDir,
    cacheDir: cacheDir,
    defaultDownloadsDir: defaultDownloadsDir,
  );
  var fileName = resolveDownloadFileName(
    fileKey: fileKey,
    title: title,
    takenFileNames: takenFileNames,
  );
  if (sanitizeDownloadTitleBase(title).isNotEmpty &&
      File(path.join(baseDir, fileName)).existsSync()) {
    fileName = resolveDownloadFileName(
      fileKey: fileKey,
      title: title,
      takenFileNames: {...takenFileNames, fileName},
    );
  }
  final target = File(path.join(baseDir, fileName));
  DownloadSecurityGuard.assertSafeDownloadFilePath(target, videoId: fileKey);
  return target.path;
}

/// Preferred repair target for a lost download: when [current] is not
/// already the title-derived name (legacy numeric-id files), adopts the
/// title name in the same directory and migrates resume assets
/// (`.part`, `.meta`, `.meta.tmp`, `.hls_tmp`) alongside so segment/chunk
/// reuse stays attached to the new save path. Assets that cannot move
/// report through [onAssetMigrateFailed] and are left behind; the
/// download still proceeds. Returns [current] unchanged when the title
/// sanitizes to empty or the name already matches.
File resolveRepairTitleTarget({
  required File current,
  required String videoId,
  required String title,
  Set<String> takenFileNames = const {},
  void Function(String suffix, Object error)? onAssetMigrateFailed,
  void Function()? onRenamed,
}) {
  if (sanitizeDownloadTitleBase(title).isEmpty) return current;
  var fileName = resolveDownloadFileName(
    fileKey: videoId,
    title: title,
    takenFileNames: takenFileNames,
  );
  if (path.basename(current.path).toLowerCase() == fileName.toLowerCase()) {
    return current;
  }
  var preferred = File(path.join(path.dirname(current.path), fileName));
  if (preferred.existsSync()) {
    fileName = resolveDownloadFileName(
      fileKey: videoId,
      title: title,
      takenFileNames: {...takenFileNames, fileName},
    );
    preferred = File(path.join(path.dirname(current.path), fileName));
  }
  _migrateDownloadResumeAssets(
    fromPath: current.path,
    toPath: preferred.path,
    onFailed: onAssetMigrateFailed,
  );
  onRenamed?.call();
  return preferred;
}

/// Moves resume assets (`.part`, `.meta`, `.meta.tmp`, `.hls_tmp`)
/// from [fromPath] to [toPath] so chunk/segment reuse stays attached
/// to the renamed save path. An asset whose destination already exists
/// is left behind; failures report through [onFailed] and never throw,
/// so one stuck asset cannot block the rename itself.
void _migrateDownloadResumeAssets({
  required String fromPath,
  required String toPath,
  void Function(String suffix, Object error)? onFailed,
}) {
  for (final suffix in const ['.part', '.meta', '.meta.tmp', '.hls_tmp']) {
    final from = '$fromPath$suffix';
    final to = '$toPath$suffix';
    try {
      if (suffix == '.hls_tmp') {
        final dir = Directory(from);
        if (dir.existsSync() && !Directory(to).existsSync()) {
          dir.renameSync(to);
        }
      } else {
        final file = File(from);
        if (file.existsSync() && !File(to).existsSync()) {
          file.renameSync(to);
        }
      }
    } catch (e) {
      onFailed?.call(suffix, e);
    }
  }
}

/// Renames a completed download [current] file to [target] in the same
/// directory, migrating resume assets alongside (see
/// [_migrateDownloadResumeAssets]). Unlike [resolveRepairTitleTarget],
/// which only prepares a target for a lost file, the main file itself
/// moves here. Throws when [target] already exists or the main rename
/// fails; on failure the assets are rolled back next to [current] on a
/// best-effort basis so the record and its assets stay consistent.
File renameCompletedDownloadFile({
  required File current,
  required File target,
  void Function(String suffix, Object error)? onAssetMigrateFailed,
}) {
  if (current.path == target.path) return current;
  if (target.existsSync()) {
    throw FileSystemException('Rename target already exists', target.path);
  }
  _migrateDownloadResumeAssets(
    fromPath: current.path,
    toPath: target.path,
    onFailed: onAssetMigrateFailed,
  );
  try {
    return current.renameSync(target.path);
  } catch (_) {
    _migrateDownloadResumeAssets(fromPath: target.path, toPath: current.path);
    rethrow;
  }
}

/// Normalizes [outputFile] so its basename stays safely within filesystem segment limits.
File resolveSafeDownloadFile(File outputFile, {String? videoId}) {
  DownloadSecurityGuard.assertSafeDownloadFilePath(outputFile, videoId: videoId);
  final fileName = path.basename(outputFile.path);
  if (utf8.encode(fileName).length <= maxDownloadTitleBaseBytes + 4) {
    return outputFile;
  }
  final rawExt = path.extension(fileName);
  final ext = (rawExt.isEmpty || rawExt.length > 8) ? '.mp4' : rawExt;
  final rawBase = path.basenameWithoutExtension(fileName);
  // Title-derived names (spaces / non-ASCII) are truncated, never swapped
  // back to the numeric id; only id-shaped overlong keys hash down.
  final isTitleLike = RegExp(r'[^A-Za-z0-9_-]').hasMatch(rawBase);
  final safeBase = isTitleLike
      ? _capUtf8Bytes(rawBase, maxDownloadTitleBaseBytes)
      : CoverCacheManager.sanitizeVideoId(
          (videoId != null && videoId.trim().isNotEmpty)
              ? videoId.trim()
              : rawBase,
        );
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
