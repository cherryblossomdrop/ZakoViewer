import 'dart:io' show Directory, File, Platform;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:path/path.dart' as path;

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

String? _existingInitialDirectory(String? rawDir) {
  final trimmed = rawDir?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  try {
    return Directory(trimmed).existsSync() ? trimmed : null;
  } catch (_) {
    return null;
  }
}

/// Opens the native OS directory picker via `file_picker`.
Future<String?> pickNativeDirectory({
  String? initialDirectory,
  String? dialogTitle,
  String externalRoot = '/storage/emulated/0',
}) async {
  final uri = await FilePicker.pickDirectory(
    dialogTitle: dialogTitle,
    initialDirectory: _existingInitialDirectory(initialDirectory),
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

/// Opens the native OS single-file picker via `file_picker`, staging Android
/// SAF `content://` files into [stagingDir] so downstream consumers receive a
/// real readable local file path.
Future<String?> pickNativeFile({
  List<String>? allowedExtensions,
  String? initialDirectory,
  String? dialogTitle,
  String? stagingDir,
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
      );
    } on PlatformException {
      if (!Platform.isAndroid) rethrow;
      picked = await FilePicker.pickFile(
        dialogTitle: dialogTitle,
        initialDirectory: initDir,
        type: FileType.any,
      );
    }
  } else {
    picked = await FilePicker.pickFile(
      dialogTitle: dialogTitle,
      initialDirectory: initDir,
      type: FileType.any,
    );
  }
  if (picked == null) return null;

  final directPath = picked.path?.trim();
  if (directPath != null && directPath.isNotEmpty) {
    return path.normalize(directPath);
  }
  return _stagePickedFile(picked, stagingDir: stagingDir);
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

/// Opens the native OS multi-file picker via `file_picker`, staging Android
/// SAF `content://` files into [stagingDir] so downstream consumers receive
/// real readable local file paths.
Future<List<String>> pickNativeFiles({
  List<String>? allowedExtensions,
  String? initialDirectory,
  String? dialogTitle,
  String? stagingDir,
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
      );
    } on PlatformException {
      if (!Platform.isAndroid) rethrow;
      pickedFiles = await FilePicker.pickFiles(
        dialogTitle: dialogTitle,
        initialDirectory: initDir,
        type: FileType.any,
      );
    }
  } else {
    pickedFiles = await FilePicker.pickFiles(
      dialogTitle: dialogTitle,
      initialDirectory: initDir,
      type: FileType.any,
    );
  }
  if (pickedFiles.isEmpty) return const [];

  final resolved = <String>[];
  for (var index = 0; index < pickedFiles.length; index++) {
    final picked = pickedFiles[index];
    final directPath = picked.path?.trim();
    if (directPath != null && directPath.isNotEmpty) {
      resolved.add(directPath);
    } else {
      resolved.add(
        await _stagePickedFile(picked, stagingDir: stagingDir, index: index),
      );
    }
  }
  return normalizeAndDedupePickedPaths(resolved);
}

Future<String> _stagePickedFile(
  PlatformFile picked, {
  String? stagingDir,
  int index = 0,
}) async {
  final baseDir = (stagingDir != null && stagingDir.trim().isNotEmpty)
      ? stagingDir.trim()
      : path.join(Directory.systemTemp.path, 'zako_picked_files');
  await Directory(baseDir).create(recursive: true);

  final safeName = _sanitizePickedFileName(picked.name);
  final stampedName =
      '${DateTime.now().microsecondsSinceEpoch}_${index}_$safeName';
  final target = File(path.join(baseDir, stampedName));
  final sink = target.openWrite();
  try {
    await sink.addStream(picked.readAsByteStream());
    await sink.flush();
  } finally {
    await sink.close();
  }
  return path.normalize(target.path);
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
