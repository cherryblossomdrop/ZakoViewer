import 'dart:io' show Directory, File, FileMode, Platform;

// ignore: depend_on_referenced_packages
import 'package:android_file_picker/android_file_picker.dart'
    show AndroidSAFOptions, FilePickerAndroidOptions;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;
import 'package:path/path.dart' as path;

const MethodChannel _kPlatformStorageChannel = MethodChannel(
  'moe.zako.viewer/platform_storage',
);

const FilePickerAndroidOptions _kAndroidZeroCopyOptions =
    FilePickerAndroidOptions(safOptions: AndroidSAFOptions(copyToCache: false));

/// Normalizes extension filters to dot-less lowercase tokens for `file_picker`.
List<String> normalizePickerExtensions(List<String>? extensions) {
  if (extensions == null || extensions.isEmpty) return const [];
  final result = <String>[];
  for (final raw in extensions) {
    final cleaned = raw.trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), '');
    if (cleaned.isNotEmpty && !result.contains(cleaned)) {
      result.add(cleaned);
    }
  }
  return List<String>.unmodifiable(result);
}

/// Converts a directory [Uri] returned by `file_picker` into a local filesystem
/// path. Returns `null` when an Android SAF URI cannot be mapped to local disk.
String? resolveAndroidSafDirectoryUri(
  Uri uri, {
  String externalRoot = '/storage/emulated/0',
}) {
  if (uri.scheme == 'file') {
    final filePath = uri.toFilePath().trim();
    return filePath.isEmpty ? null : path.normalize(filePath);
  }
  if (uri.scheme != 'content') return null;

  final decodedPath = Uri.decodeComponent(uri.path);
  final treeIndex = decodedPath.indexOf('/tree/');
  if (treeIndex < 0) return null;
  var treeId = decodedPath.substring(treeIndex + 6);
  final docIndex = treeId.indexOf('/document/');
  if (docIndex >= 0) treeId = treeId.substring(0, docIndex);
  if (treeId.isEmpty) return null;

  final colonIndex = treeId.indexOf(':');
  if (colonIndex <= 0) return null;
  final volume = treeId.substring(0, colonIndex).trim();
  final relative = treeId
      .substring(colonIndex + 1)
      .replaceAll('\\', '/')
      .replaceAll(RegExp(r'^/+'), '')
      .trim();

  if (volume.toLowerCase() == 'primary') {
    final root = externalRoot.trim().isNotEmpty
        ? externalRoot.trim()
        : '/storage/emulated/0';
    return relative.isEmpty
        ? path.posix.normalize(root)
        : path.posix.normalize(path.posix.join(root, relative));
  }
  if (RegExp(r'^[A-Za-z0-9_-]{2,32}$').hasMatch(volume)) {
    final mount = '/storage/$volume';
    return relative.isEmpty
        ? mount
        : path.posix.normalize(path.posix.join(mount, relative));
  }
  return null;
}

/// Converts a file URI returned by Android SAF (`content://`, `file://`, or
/// DownloadsProvider `raw:/storage/...`) into a local filesystem path without
/// copying file bytes. Returns `null` when the URI cannot be mapped safely.
String? resolveAndroidSafFileUri(
  String rawUri, {
  String externalRoot = '/storage/emulated/0',
}) {
  final trimmed = rawUri.trim();
  if (trimmed.isEmpty) return null;

  final directRaw = _stripRawLocalPath(trimmed);
  if (directRaw != null) return directRaw;

  final uri = Uri.tryParse(trimmed);
  if (uri == null) return null;
  if (uri.scheme == 'file') {
    try {
      final filePath = uri.toFilePath().trim();
      return filePath.isEmpty ? null : path.normalize(filePath);
    } catch (_) {
      return null;
    }
  }
  if (uri.scheme != 'content') return null;

  String decodedPath;
  try {
    decodedPath = Uri.decodeComponent(uri.path);
  } catch (_) {
    return null;
  }

  final docIndex = decodedPath.lastIndexOf('/document/');
  if (docIndex < 0) return null;
  final docId = decodedPath.substring(docIndex + 10).trim();
  if (docId.isEmpty) return null;

  final rawDocPath = _stripRawLocalPath(docId);
  if (rawDocPath != null) return rawDocPath;

  if (uri.host.toLowerCase() != 'com.android.externalstorage.documents') {
    return null;
  }

  final colonIndex = docId.indexOf(':');
  if (colonIndex <= 0) return null;
  final volume = docId.substring(0, colonIndex).trim();
  final relative = docId
      .substring(colonIndex + 1)
      .replaceAll('\\', '/')
      .replaceAll(RegExp(r'^/+'), '')
      .trim();
  if (relative.isEmpty || !_isSafeRelativePosixPath(relative)) {
    return null;
  }

  if (volume.toLowerCase() == 'primary') {
    final root = externalRoot.trim().isNotEmpty
        ? externalRoot.trim()
        : '/storage/emulated/0';
    return path.posix.normalize(path.posix.join(root, relative));
  }
  if (RegExp(r'^[A-Za-z0-9_-]{2,32}$').hasMatch(volume)) {
    return path.posix.normalize(path.posix.join('/storage/$volume', relative));
  }
  return null;
}

String? _stripRawLocalPath(String candidate) {
  if (!candidate.toLowerCase().startsWith('raw:')) return null;
  final stripped = candidate.substring(4).replaceAll('\\', '/').trim();
  if (!stripped.startsWith('/') || RegExp(r'[\x00-\x1F]').hasMatch(stripped)) {
    return null;
  }
  if (stripped.split('/').contains('..')) return null;
  return path.posix.normalize(stripped);
}

bool _isSafeRelativePosixPath(String relative) {
  if (RegExp(r'[\x00-\x1F]').hasMatch(relative)) return false;
  return !relative.split('/').contains('..');
}

bool _isLocalFileReadable(String filePath) {
  try {
    final file = File(filePath);
    if (!file.existsSync()) return false;
    final raf = file.openSync(mode: FileMode.read);
    raf.closeSync();
    return true;
  } catch (_) {
    return false;
  }
}

/// Resolves a [PlatformFile] to a readable local path with strict zero-copy
/// priority:
/// 1. Direct readable `picked.path`.
/// 2. Android SAF `picked.uri` mapped via [resolveAndroidSafFileUri] if local
///    file exists and is readable (zero bytes copied).
/// 3. Fallback staging into [stagingDir] (e.g. `cache/picked/`) only for
///    unmappable cloud/virtual documents.
Future<String> resolvePickedPlatformFile(
  PlatformFile picked, {
  String externalRoot = '/storage/emulated/0',
  String? stagingDir,
  int index = 0,
  bool Function(String filePath)? isReadableFile,
  Future<bool> Function(String uri, String targetPath)? contentUriStager,
}) async {
  final canRead = isReadableFile ?? _isLocalFileReadable;

  final directPath = picked.path?.trim();
  if (directPath != null && directPath.isNotEmpty) {
    final normalized = path.normalize(directPath);
    if (canRead(normalized)) {
      return normalized;
    }
  }

  final rawUri = picked.uri.toString().trim();
  if (rawUri.isNotEmpty) {
    final resolvedSafPath = resolveAndroidSafFileUri(
      rawUri,
      externalRoot: externalRoot,
    );
    if (resolvedSafPath != null && canRead(resolvedSafPath)) {
      return resolvedSafPath;
    }
  }

  return _stagePickedFile(
    picked,
    stagingDir: stagingDir,
    index: index,
    contentUriStager: contentUriStager,
  );
}

/// Filters out SAF-restricted Android app-private paths (`Android/data`,
/// `Android/obb`) before passing [rawDir] as `initialDirectory` to
/// `FilePicker.pickDirectory`, preventing slow DocumentsUI lookup & fallback.
String? sanitizeNativeDirectoryInitialPath(
  String? rawDir, {
  bool? isAndroid,
  bool Function(String dirPath)? directoryExists,
}) {
  final trimmed = rawDir?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  final android = isAndroid ?? Platform.isAndroid;
  if (android) {
    final normalized = trimmed.replaceAll('\\', '/').toLowerCase();
    if (normalized.contains('/android/data') ||
        normalized.contains('/android/obb')) {
      return null;
    }
  }
  final checkExists = directoryExists ?? _directoryExistsSync;
  return checkExists(trimmed) ? trimmed : null;
}

bool _directoryExistsSync(String dirPath) {
  try {
    return Directory(dirPath).existsSync();
  } catch (_) {
    return false;
  }
}

String? _existingInitialDirectory(String? rawDir) {
  final trimmed = rawDir?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  return _directoryExistsSync(trimmed) ? trimmed : null;
}

/// Opens the native OS directory picker via `file_picker`.
Future<String?> pickNativeDirectory({
  String? initialDirectory,
  String? dialogTitle,
  String externalRoot = '/storage/emulated/0',
}) async {
  final uri = await FilePicker.pickDirectory(
    dialogTitle: dialogTitle,
    initialDirectory: sanitizeNativeDirectoryInitialPath(initialDirectory),
  );
  if (uri == null) return null;
  final resolved = resolveAndroidSafDirectoryUri(
    uri,
    externalRoot: externalRoot,
  );
  if (resolved == null || resolved.isEmpty) {
    throw UnsupportedError('当前系统目录路径无法直接映射到本地文件系统');
  }
  return resolved;
}

/// Opens the native OS single-file picker via `file_picker` with Android
/// zero-copy SAF options (`copyToCache: false`), mapping local documents
/// directly and staging only unmappable virtual/cloud URIs into [stagingDir].
Future<String?> pickNativeFile({
  List<String>? allowedExtensions,
  String? initialDirectory,
  String? dialogTitle,
  String? stagingDir,
  String externalRoot = '/storage/emulated/0',
}) async {
  final exts = normalizePickerExtensions(allowedExtensions);
  final initDir = _existingInitialDirectory(initialDirectory);

  PlatformFile? picked;
  if (exts.isNotEmpty) {
    try {
      picked = await FilePicker.pickFile(
        dialogTitle: dialogTitle,
        initialDirectory: initDir,
        type: FileType.custom,
        allowedExtensions: exts,
        androidOptions: _kAndroidZeroCopyOptions,
      );
    } on PlatformException {
      if (!Platform.isAndroid) rethrow;
      picked = await FilePicker.pickFile(
        dialogTitle: dialogTitle,
        initialDirectory: initDir,
        type: FileType.any,
        androidOptions: _kAndroidZeroCopyOptions,
      );
    }
  } else {
    picked = await FilePicker.pickFile(
      dialogTitle: dialogTitle,
      initialDirectory: initDir,
      type: FileType.any,
      androidOptions: _kAndroidZeroCopyOptions,
    );
  }
  if (picked == null) return null;

  return resolvePickedPlatformFile(
    picked,
    externalRoot: externalRoot,
    stagingDir: stagingDir,
  );
}

/// Normalizes and deduplicates picked local file paths while preserving order.
List<String> normalizeAndDedupePickedPaths(
  Iterable<String> rawPaths, {
  bool? caseInsensitive,
}) {
  final ci = caseInsensitive ?? Platform.isWindows;
  final result = <String>[];
  final seen = <String>{};
  for (final raw in rawPaths) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) continue;
    final normalized = path.normalize(trimmed);
    final key = ci ? normalized.toLowerCase() : normalized;
    if (seen.add(key)) {
      result.add(normalized);
    }
  }
  return List<String>.unmodifiable(result);
}

/// Opens the native OS multi-file picker via `file_picker` with Android
/// zero-copy SAF options (`copyToCache: false`), mapping local documents
/// directly and staging only unmappable virtual/cloud URIs into [stagingDir].
Future<List<String>> pickNativeFiles({
  List<String>? allowedExtensions,
  String? initialDirectory,
  String? dialogTitle,
  String? stagingDir,
  String externalRoot = '/storage/emulated/0',
}) async {
  final exts = normalizePickerExtensions(allowedExtensions);
  final initDir = _existingInitialDirectory(initialDirectory);

  List<PlatformFile> pickedFiles;
  if (exts.isNotEmpty) {
    try {
      pickedFiles = await FilePicker.pickFiles(
        dialogTitle: dialogTitle,
        initialDirectory: initDir,
        type: FileType.custom,
        allowedExtensions: exts,
        androidOptions: _kAndroidZeroCopyOptions,
      );
    } on PlatformException {
      if (!Platform.isAndroid) rethrow;
      pickedFiles = await FilePicker.pickFiles(
        dialogTitle: dialogTitle,
        initialDirectory: initDir,
        type: FileType.any,
        androidOptions: _kAndroidZeroCopyOptions,
      );
    }
  } else {
    pickedFiles = await FilePicker.pickFiles(
      dialogTitle: dialogTitle,
      initialDirectory: initDir,
      type: FileType.any,
      androidOptions: _kAndroidZeroCopyOptions,
    );
  }
  if (pickedFiles.isEmpty) return const [];

  final resolved = <String>[];
  for (var index = 0; index < pickedFiles.length; index++) {
    resolved.add(
      await resolvePickedPlatformFile(
        pickedFiles[index],
        externalRoot: externalRoot,
        stagingDir: stagingDir,
        index: index,
      ),
    );
  }
  return normalizeAndDedupePickedPaths(resolved);
}

Future<String> _stagePickedFile(
  PlatformFile picked, {
  String? stagingDir,
  int index = 0,
  Future<bool> Function(String uri, String targetPath)? contentUriStager,
}) async {
  final baseDir = (stagingDir != null && stagingDir.trim().isNotEmpty)
      ? stagingDir.trim()
      : path.join(Directory.systemTemp.path, 'zako_picked_files');
  await Directory(baseDir).create(recursive: true);

  final safeName = _sanitizePickedFileName(picked.name);
  final stampedName =
      '${DateTime.now().microsecondsSinceEpoch}_${index}_$safeName';
  final target = File(path.join(baseDir, stampedName));

  if (picked.uri.scheme == 'content') {
    final stager = contentUriStager ?? _stageAndroidContentUriNative;
    final staged = await stager(picked.uri.toString(), target.path);
    if (staged && target.existsSync()) {
      return path.normalize(target.path);
    }
  }

  final sink = target.openWrite();
  try {
    await sink.addStream(picked.readAsByteStream());
    await sink.flush();
  } catch (_) {
    try {
      if (target.existsSync()) target.deleteSync();
    } catch (_) {}
    rethrow;
  } finally {
    await sink.close();
  }
  return path.normalize(target.path);
}

Future<bool> _stageAndroidContentUriNative(
  String uri,
  String targetPath,
) async {
  if (!Platform.isAndroid) return false;
  try {
    final ok = await _kPlatformStorageChannel.invokeMethod<bool>(
      'stageContentUri',
      {'uri': uri, 'targetPath': targetPath},
    );
    return ok ?? false;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

/// Deletes [filePath] if and only if it resides inside `<cacheDir>/picked/`.
Future<bool> cleanupStagedPickedFile(
  String? filePath, {
  required String cacheDir,
}) async {
  final rawPath = filePath?.trim() ?? '';
  final rawCache = cacheDir.trim();
  if (rawPath.isEmpty || rawCache.isEmpty) return false;

  final pickedRoot = path.normalize(path.join(rawCache, 'picked'));
  final normalizedTarget = path.normalize(rawPath);
  if (!path.isWithin(pickedRoot, normalizedTarget)) return false;

  try {
    final file = File(normalizedTarget);
    if (await file.exists()) {
      await file.delete();
      return true;
    }
  } catch (_) {
    // Best-effort cleanup of staged cache file.
  }
  return false;
}

/// Deletes every path in [filePaths] that resides inside `<cacheDir>/picked/`.
Future<int> cleanupStagedPickedFiles(
  Iterable<String> filePaths, {
  required String cacheDir,
}) async {
  var removed = 0;
  for (final filePath in filePaths) {
    if (await cleanupStagedPickedFile(filePath, cacheDir: cacheDir)) {
      removed++;
    }
  }
  return removed;
}

/// Purges stale staged files in `<cacheDir>/picked/` and (on Android) clears
/// legacy `file_picker` native cache copies under `context.cacheDir/file_picker`.
Future<void> purgePickedFileCache({
  required String cacheDir,
  bool clearNativePickerCache = true,
}) async {
  final rawCache = cacheDir.trim();
  if (rawCache.isNotEmpty) {
    final pickedDir = Directory(path.join(rawCache, 'picked'));
    try {
      if (pickedDir.existsSync()) {
        await for (final entity in pickedDir.list(followLinks: false)) {
          try {
            await entity.delete(recursive: true);
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  if (clearNativePickerCache && Platform.isAndroid) {
    try {
      await FilePicker.clearTemporaryFiles();
    } catch (_) {
      // Ignore MissingPluginException or transient cache errors.
    }
  }
}

String _sanitizePickedFileName(String rawName) {
  final base = path.basename(rawName.trim());
  final cleaned = base
      .replaceAll(RegExp(r'[\x00-\x1F<>:"/\\|?*]'), '_')
      .replaceAll(RegExp(r'^\.+'), '')
      .trim();
  if (cleaned.isEmpty) return 'picked_file.bin';
  return cleaned.length > 96 ? cleaned.substring(cleaned.length - 96) : cleaned;
}
