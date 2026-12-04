import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../network/network_client_provider.dart';
import '../platform/platform_providers.dart';

/// Human-readable byte size formatter used by cache and download indicators.
class StorageByteFormatter {
  StorageByteFormatter._();

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

/// Manages persistent cover thumbnails and transient cache cleanup under
/// `path.join(cacheDir, 'covers')`, preserving completed `.mp4` downloads.
class CoverCacheManager {
  CoverCacheManager({
    required this.cacheDir,
    required this.coverDio,
  });

  final String cacheDir;
  final Dio coverDio;

  String get coversDir =>
      cacheDir.isEmpty ? '' : path.join(cacheDir, 'covers');

  static String sanitizeVideoId(String videoId) {
    final cleaned = videoId.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return cleaned.isEmpty ? 'cover' : cleaned;
  }

  /// Returns the target cover file (`{safeId}.jpg`) inside `covers/`.
  File getCoverFile(String videoId) {
    final dir = coversDir;
    final fileName = '${sanitizeVideoId(videoId)}.jpg';
    return File(dir.isEmpty ? fileName : path.join(dir, fileName));
  }

  /// Checks whether a non-empty local cover file already exists.
  Future<bool> hasValidCover(String videoId) async {
    if (cacheDir.isEmpty) return false;
    final file = getCoverFile(videoId);
    if (!await file.exists()) return false;
    return (await file.length()) > 0;
  }

  /// Streams [coverUrl] into an atomic `.tmp` file and renames to `.jpg`.
  Future<File?> ensureCoverPersisted(
    String videoId,
    String? coverUrl, {
    CancelToken? cancelToken,
  }) async {
    if (cacheDir.isEmpty) return null;
    final target = getCoverFile(videoId);
    if (await hasValidCover(videoId)) return target;
    if (!isHttpUrl(coverUrl)) return null;

    final dir = Directory(coversDir);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    final tmpFile = File('${target.path}.tmp');
    IOSink? sink;
    try {
      if (await tmpFile.exists()) {
        await tmpFile.delete();
      }
      final resp = await coverDio.get<ResponseBody>(
        coverUrl!.trim(),
        cancelToken: cancelToken,
        options: Options(responseType: ResponseType.stream),
      );
      final statusCode = resp.statusCode ?? 0;
      if (statusCode < 200 || statusCode >= 300 || resp.data == null) {
        return null;
      }

      sink = tmpFile.openWrite();
      await for (final chunk in resp.data!.stream) {
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (!await tmpFile.exists() || await tmpFile.length() <= 0) {
        if (await tmpFile.exists()) await tmpFile.delete();
        return null;
      }

      if (await target.exists()) {
        await target.delete();
      }
      return await tmpFile.rename(target.path);
    } catch (_) {
      await sink?.close();
      try {
        if (await tmpFile.exists()) await tmpFile.delete();
      } catch (_) {}
      return null;
    }
  }

  /// Computes total bytes occupied by cached covers and transient cache files,
  /// excluding completed `.mp4` downloads.
  Future<int> computeCacheBytes() async {
    if (cacheDir.isEmpty) return 0;
    final root = Directory(cacheDir);
    if (!await root.exists()) return 0;

    final webviewPrefix = path.join(cacheDir, 'webview');
    var totalBytes = 0;
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      if (entity.path.toLowerCase().endsWith('.mp4')) continue;
      if (path.isWithin(webviewPrefix, entity.path)) continue;
      totalBytes += await entity.length();
    }
    return totalBytes;
  }

  /// Clears cached covers and transient files while preserving `.mp4` downloads
  /// and WebView clearance data.
  Future<void> clearCacheDirectory() async {
    if (cacheDir.isEmpty) return;
    final root = Directory(cacheDir);
    if (!await root.exists()) return;

    final webviewPrefix = path.join(cacheDir, 'webview');
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      if (entity.path.toLowerCase().endsWith('.mp4')) continue;
      if (path.isWithin(webviewPrefix, entity.path)) continue;
      try {
        await entity.delete();
      } catch (_) {}
    }
  }
}

/// Provides [CoverCacheManager] wired to [storagePathsProvider] and `coverDio`.
final coverCacheManagerProvider = Provider<CoverCacheManager>((ref) {
  final paths = ref.watch(storagePathsProvider);
  final clients = ref.watch(networkClientsProvider);
  return CoverCacheManager(
    cacheDir: paths.cacheDir,
    coverDio: clients.coverDio,
  );
});
