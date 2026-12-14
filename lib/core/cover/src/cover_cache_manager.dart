import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';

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
  final Map<String, Future<File?>> _inFlight = {};

  String get coversDir =>
      cacheDir.isEmpty ? '' : path.join(cacheDir, 'covers');

  static const int maxPlainFileKeyLength = 100;

  static String sanitizeVideoId(String videoId) {
    final raw = videoId.trim();
    final cleaned = raw.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    if (cleaned.isEmpty) return 'cover';
    if (cleaned.length <= maxPlainFileKeyLength) return cleaned;
    final prefix = cleaned.substring(0, 16);
    final digest = sha256.convert(utf8.encode(raw)).toString();
    return '${prefix}_$digest';
  }

  /// Builds source-aware HTTP headers for fetching cover images.
  static Map<String, String> buildRequestHeaders({
    required String videoId,
    required String coverUrl,
    Map<String, String> sourceCookies = const {},
    Map<String, String> sourceUserAgents = const {},
  }) {
    final isJavGuru =
        videoId.startsWith('jg_') ||
        coverUrl.toLowerCase().contains('jav.guru');
    final sourceId = isJavGuru ? 'javguru' : 'cosav';
    final ua = sourceUserAgents[sourceId]?.trim();
    final cookie = sourceCookies[sourceId]?.trim();
    return <String, String>{
      'User-Agent': (ua != null && ua.isNotEmpty)
          ? ua
          : kDefaultNetworkUserAgent,
      'Referer': isJavGuru ? 'https://jav.guru/' : 'https://api.cos-dkop.net/',
      if (cookie != null && cookie.isNotEmpty) 'Cookie': cookie,
    };
  }

  /// Returns the target cover file (`{safeId}.jpg`) inside `covers/`.
  File getCoverFile(String videoId) {
    final dir = coversDir;
    final fileName = '${sanitizeVideoId(videoId)}.jpg';
    return File(dir.isEmpty ? fileName : path.join(dir, fileName));
  }

  /// Returns candidate cached files (`.jpg` then `.png`) for [videoId].
  List<File> _candidateCoverFiles(String videoId) {
    final dir = coversDir;
    final safeId = sanitizeVideoId(videoId);
    final rawId = videoId.trim();
    final names = <String>{
      '$safeId.jpg',
      '$safeId.png',
      if (rawId.isNotEmpty &&
          rawId != safeId &&
          rawId.length <= maxPlainFileKeyLength &&
          !rawId.contains('/') &&
          !rawId.contains('\\')) ...['$rawId.jpg', '$rawId.png'],
    };
    return [
      for (final name in names)
        File(dir.isEmpty ? name : path.join(dir, name)),
    ];
  }

  /// Asynchronously locates an existing non-empty cached cover file (`.jpg`/`.png`).
  Future<File?> findExistingCover(String videoId) async {
    if (cacheDir.isEmpty || videoId.trim().isEmpty) return null;
    for (final candidate in _candidateCoverFiles(videoId)) {
      try {
        if (await candidate.exists() && await candidate.length() > 0) {
          return candidate;
        }
      } catch (_) {}
    }
    return null;
  }

  /// Checks whether a non-empty local cover file already exists.
  Future<bool> hasValidCover(String videoId) async {
    return (await findExistingCover(videoId)) != null;
  }

  /// Streams [coverUrl] into an atomic `.tmp` file and renames to `.jpg`,
  /// deduplicating concurrent requests for the same [videoId].
  Future<File?> ensureCoverPersisted(
    String videoId,
    String? coverUrl, {
    Map<String, String>? headers,
    CancelToken? cancelToken,
  }) async {
    if (cacheDir.isEmpty) return null;
    final existing = await findExistingCover(videoId);
    if (existing != null) return existing;
    if (!isHttpUrl(coverUrl)) return null;

    final inflightKey = sanitizeVideoId(videoId);
    final active = _inFlight[inflightKey];
    if (active != null) return active;

    final future = _downloadAndPersistCover(
      videoId: videoId,
      coverUrl: coverUrl!.trim(),
      headers: headers,
      cancelToken: cancelToken,
    );
    _inFlight[inflightKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlight[inflightKey], future)) {
        _inFlight.remove(inflightKey);
      }
    }
  }

  Future<File?> _downloadAndPersistCover({
    required String videoId,
    required String coverUrl,
    Map<String, String>? headers,
    CancelToken? cancelToken,
  }) async {
    final target = getCoverFile(videoId);
    final tmpFile = File('${target.path}.tmp');
    RandomAccessFile? raf;
    try {
      final dir = Directory(coversDir);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      if (await tmpFile.exists()) {
        await tmpFile.delete();
      }
      final resp = await coverDio.get<ResponseBody>(
        coverUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          headers: (headers == null || headers.isEmpty) ? null : headers,
        ),
      );
      final statusCode = resp.statusCode ?? 0;
      if (statusCode < 200 || statusCode >= 300 || resp.data == null) {
        return null;
      }

      raf = await tmpFile.open(mode: FileMode.write);
      await for (final chunk in resp.data!.stream) {
        await raf.writeFrom(chunk);
      }
      await raf.flush();
      await raf.close();
      raf = null;

      if (!await tmpFile.exists() || await tmpFile.length() <= 0) {
        if (await tmpFile.exists()) await tmpFile.delete();
        return null;
      }

      if (await target.exists()) {
        await target.delete();
      }
      return await tmpFile.rename(target.path);
    } catch (_) {
      try {
        await raf?.close();
      } catch (_) {}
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
