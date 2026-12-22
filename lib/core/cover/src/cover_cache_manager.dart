import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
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
    this.onDiagnostic,
    @visibleForTesting this.allowLoopbackForTest = false,
    @visibleForTesting this.dnsLookup,
    @visibleForTesting this.socketConnector,
  });

  final String cacheDir;
  final Dio coverDio;
  final void Function(ZakoLogLevel level, String tag, String message)?
  onDiagnostic;
  final bool allowLoopbackForTest;
  final JsDnsLookup? dnsLookup;
  final JsSocketConnector? socketConnector;
  final Map<String, Future<File?>> _inFlight = {};
  final LogBurstRateLimiter _warnLimiter = LogBurstRateLimiter();

  String get coversDir =>
      cacheDir.isEmpty ? '' : path.join(cacheDir, 'covers');

  static const int maxPlainFileKeyLength = 100;
  static const int maxCoverBytes = 8 * 1024 * 1024;
  static const int maxRedirects = 5;
  static const Map<String, String> _kAllowedCoverHeaders = {
    'referer': 'Referer',
    'origin': 'Origin',
    'accept': 'Accept',
    'user-agent': 'User-Agent',
  };
  static const Set<int> _kRedirectStatuses = {301, 302, 303, 307, 308};
  static final RegExp _kWindowsReserved = RegExp(
    r'^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])$',
    caseSensitive: false,
  );

  static String sanitizeVideoId(String videoId) {
    final raw = videoId.trim();
    var cleaned = raw.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    if (cleaned.isEmpty) return 'cover';
    if (_kWindowsReserved.hasMatch(cleaned)) {
      cleaned = 'cover_$cleaned';
    }
    if (cleaned.length <= maxPlainFileKeyLength) return cleaned;
    final prefix = cleaned.substring(0, 16);
    final digest = sha256.convert(utf8.encode(raw)).toString();
    return '${prefix}_$digest';
  }

  /// Validates that [bytes] begins with a supported image magic header
  /// (JPEG, PNG, WebP, GIF, BMP, or AVIF).
  static bool hasValidImageMagicHeader(Uint8List bytes) {
    if (bytes.length < 2) return false;
    // BMP: 'BM'
    if (bytes[0] == 0x42 && bytes[1] == 0x4D) return true;
    // JPEG: FF D8 FF
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return true;
    }
    // GIF: GIF87a / GIF89a
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38 &&
        (bytes[4] == 0x37 || bytes[4] == 0x39) &&
        bytes[5] == 0x61) {
      return true;
    }
    // PNG: 89 50 4E 47 0D 0A 1A 0A
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return true;
    }
    // WebP: 'RIFF'....'WEBP'
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    // AVIF: ....'ftyp'('avif'|'avis'|'mif1'|'msf1')
    if (bytes.length >= 12 &&
        bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70) {
      final brand = ascii.decode(bytes.sublist(8, 12), allowInvalid: true);
      if (brand == 'avif' || brand == 'avis') return true;
      if ((brand == 'mif1' || brand == 'msf1') && bytes.length >= 16) {
        final full = ascii.decode(bytes, allowInvalid: true);
        if (full.contains('avif') || full.contains('avis')) return true;
      }
    }
    return false;
  }

  /// Filters declarative cover headers to the safe allowlist (`Referer`,
  /// `Origin`, `Accept`, `User-Agent`), stripping `Cookie`/`Authorization`/`Host`
  /// and rejecting CRLF/NUL/overlong values.
  static Map<String, String> sanitizeDeclarativeCoverHeaders(
    Map<String, String> raw,
  ) {
    if (raw.isEmpty) return const {};
    final cleaned = <String, String>{};
    for (final entry in raw.entries) {
      if (cleaned.length >= _kAllowedCoverHeaders.length) break;
      final canonical = _kAllowedCoverHeaders[entry.key.trim().toLowerCase()];
      if (canonical == null) continue;
      final value = entry.value.trim();
      if (value.isEmpty ||
          value.length > 2048 ||
          value.contains('\r') ||
          value.contains('\n') ||
          value.contains('\u0000')) {
        continue;
      }
      cleaned[canonical] = value;
    }
    return cleaned.isEmpty ? const {} : Map<String, String>.unmodifiable(cleaned);
  }

  /// Returns a stable cache key inside `covers/` for a detail gallery image URL.
  static String galleryCacheKey(String imageUrl) {
    final digest = sha256.convert(utf8.encode(imageUrl.trim())).toString();
    return 'gallery_$digest';
  }

  /// Builds source-aware HTTP headers for fetching cover and gallery images.
  ///
  /// Precedence (case-insensitive):
  /// `itemCoverHeaders` > `sourceDefaultCoverHeaders` > fallback `Referer`/`User-Agent`.
  /// Host-managed clearance `Cookie` is always preserved and cannot be overridden
  /// by declarative headers.
  static Map<String, String> buildRequestHeaders({
    required String videoId,
    required String coverUrl,
    String sourceId = '',
    Map<String, String> sourceCookies = const {},
    Map<String, String> sourceUserAgents = const {},
    Map<String, String> sourceDefaultCoverHeaders = const {},
    Map<String, String> itemCoverHeaders = const {},
    String referer = '',
  }) {
    final normalizedSource = sourceId.trim();
    final ua = normalizedSource.isNotEmpty
        ? sourceUserAgents[normalizedSource]?.trim()
        : null;
    final cookie = normalizedSource.isNotEmpty
        ? sourceCookies[normalizedSource]?.trim()
        : null;
    var effectiveReferer = referer.trim();
    if (effectiveReferer.isEmpty) {
      final parsed = Uri.tryParse(coverUrl.trim());
      if (parsed != null &&
          (parsed.scheme == 'http' || parsed.scheme == 'https') &&
          parsed.host.isNotEmpty) {
        effectiveReferer = '${parsed.scheme}://${parsed.host}/';
      }
    }
    final merged = <String, String>{
      'User-Agent': (ua != null && ua.isNotEmpty)
          ? ua
          : kDefaultNetworkUserAgent,
      if (effectiveReferer.isNotEmpty) 'Referer': effectiveReferer,
    };
    merged.addAll(sanitizeDeclarativeCoverHeaders(sourceDefaultCoverHeaders));
    merged.addAll(sanitizeDeclarativeCoverHeaders(itemCoverHeaders));
    if (cookie != null && cookie.isNotEmpty) {
      merged['Cookie'] = cookie;
    }
    return merged;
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
    if (coverUrl == null || coverUrl.trim().isEmpty) return null;
    final Uri safeInitialUri;
    try {
      safeInitialUri = JsNetworkGuard.validateDownstreamUrl(
        coverUrl.trim(),
        allowLoopbackForTest: allowLoopbackForTest,
      );
    } on JsSecurityViolationException {
      return null;
    }

    final inflightKey = sanitizeVideoId(videoId);
    final active = _inFlight[inflightKey];
    if (active != null) return active;

    final future = _downloadAndPersistCover(
      videoId: videoId,
      initialUri: safeInitialUri,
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

  ({Dio dio, bool ownsDio}) _createGuardedCoverDio() {
    if (coverDio.httpClientAdapter is! IOHttpClientAdapter &&
        coverDio.httpClientAdapter is! ZakoCanonicalHttpAdapter) {
      return (dio: coverDio, ownsDio: false);
    }
    final opts = coverDio.options;
    final guarded = Dio(
      BaseOptions(
        connectTimeout: opts.connectTimeout,
        receiveTimeout: opts.receiveTimeout,
        sendTimeout: opts.sendTimeout,
        headers: Map<String, dynamic>.of(opts.headers),
        followRedirects: false,
        maxRedirects: 0,
        validateStatus: (status) => status != null && status < 500,
      ),
    )..httpClientAdapter = JsNetworkGuard.createPinnedCanonicalAdapter(
        connectionTimeout: opts.connectTimeout,
        dnsLookup: dnsLookup,
        socketConnector: socketConnector,
        allowLoopbackForTest: allowLoopbackForTest,
      );
    return (dio: guarded, ownsDio: true);
  }

  Future<Response<ResponseBody>?> _fetchWithRedirectGuard(
    Dio dio,
    Uri initialUri,
    Map<String, String> headers,
    CancelToken? cancelToken,
  ) async {
    var currentUri = initialUri;
    var currentHeaders = Map<String, String>.of(sanitizeHttpHeaders(headers));
    for (var hop = 0; hop <= maxRedirects; hop++) {
      final resp = await dio.get<ResponseBody>(
        currentUri.toString(),
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          headers: currentHeaders.isEmpty ? null : currentHeaders,
          followRedirects: false,
          maxRedirects: 0,
          validateStatus: (status) => status != null && status < 500,
        ),
      );
      final status = resp.statusCode ?? 0;
      if (!_kRedirectStatuses.contains(status)) return resp;
      final location = resp.headers.value('location')?.trim() ?? '';
      await resp.data?.stream.drain<void>().catchError((_) {});
      if (location.isEmpty || hop >= maxRedirects) return null;
      final nextUri = JsNetworkGuard.validateDownstreamUrl(
        currentUri.resolve(location).toString(),
        allowLoopbackForTest: allowLoopbackForTest,
      );
      if (nextUri.host != currentUri.host) {
        currentHeaders.removeWhere((k, _) => k.toLowerCase() == 'authorization');
      }
      currentUri = nextUri;
    }
    return null;
  }

  Future<File?> _downloadAndPersistCover({
    required String videoId,
    required Uri initialUri,
    Map<String, String>? headers,
    CancelToken? cancelToken,
  }) async {
    final target = getCoverFile(videoId);
    final tmpFile = File('${target.path}.tmp');
    RandomAccessFile? raf;
    final guarded = _createGuardedCoverDio();
    final activeDio = guarded.dio;
    try {
      final dir = Directory(coversDir);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      if (await tmpFile.exists()) {
        await tmpFile.delete();
      }
      final resp = await _fetchWithRedirectGuard(
        activeDio,
        initialUri,
        headers ?? const {},
        cancelToken,
      );
      if (resp == null) return null;
      final statusCode = resp.statusCode ?? 0;
      if (statusCode < 200 || statusCode >= 300 || resp.data == null) {
        await resp.data?.stream.drain<void>().catchError((_) {});
        if (statusCode < 200 || statusCode >= 300) {
          _logNon2xxWarning(
            statusCode: statusCode,
            uri: initialUri,
            responseHeaders: resp.headers,
            requestHeaders: headers ?? const {},
          );
        }
        return null;
      }

      final declaredLen = int.tryParse(
        resp.headers.value(HttpHeaders.contentLengthHeader) ?? '',
      );
      if (declaredLen != null && declaredLen > maxCoverBytes) {
        await resp.data!.stream.drain<void>().catchError((_) {});
        return null;
      }

      raf = await tmpFile.open(mode: FileMode.write);
      var totalBytes = 0;
      final headBuf = BytesBuilder(copy: false);
      var magicVerified = false;
      await for (final chunk in resp.data!.stream) {
        if (chunk.isEmpty) continue;
        totalBytes += chunk.length;
        if (totalBytes > maxCoverBytes) {
          throw const JsSecurityViolationException(
            '封面响应体积超过 8 MiB 上限',
            code: 'COVER_TOO_LARGE',
          );
        }
        if (headBuf.length < 32) {
          final need = 32 - headBuf.length;
          headBuf.add(chunk.length <= need ? chunk : chunk.sublist(0, need));
        }
        if (!magicVerified && headBuf.length >= 12) {
          if (!hasValidImageMagicHeader(headBuf.toBytes())) {
            throw const JsSecurityViolationException(
              '封面内容未通过图片魔数头校验',
              code: 'INVALID_COVER_MAGIC',
            );
          }
          magicVerified = true;
        }
        await raf.writeFrom(chunk);
      }
      await raf.flush();
      await raf.close();
      raf = null;

      final headBytes = headBuf.takeBytes();
      if (totalBytes <= 0 ||
          totalBytes > maxCoverBytes ||
          !hasValidImageMagicHeader(headBytes) ||
          !await tmpFile.exists() ||
          await tmpFile.length() <= 0) {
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
    } finally {
      if (guarded.ownsDio) {
        activeDio.close(force: true);
      }
    }
  }

  void _logNon2xxWarning({
    required int statusCode,
    required Uri uri,
    required Headers responseHeaders,
    required Map<String, String> requestHeaders,
  }) {
    final cb = onDiagnostic;
    if (cb == null) return;
    final diag = HttpDiagnosticFormatter.formatUpstreamNon2xx(
      statusCode: statusCode,
      responseHeaders: responseHeaders,
      requestHeaders: requestHeaders,
      extraFields: {'host': extractLogHost(uri.toString())},
      includeHasFlags: false,
    );
    for (final entry in _warnLimiter.accept(
      sourceKey: 'cover_non_2xx',
      level: ZakoLogLevel.warn.label,
      tag: 'CoverCacheManager',
      message: redactLogMessage('Cover fetch non-2xx: $diag'),
    )) {
      cb(ZakoLogLevel.fromLabel(entry.level), entry.tag, entry.message);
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

/// Stores sanitized per-source declarative default cover headers declared by
/// plugins via `getCapabilities().defaultCoverHeaders`.
class SourceCoverHeadersNotifier
    extends Notifier<Map<String, Map<String, String>>> {
  @override
  Map<String, Map<String, String>> build() => const {};

  void setSourceHeaders(String sourceId, Map<String, String> headers) {
    final key = sourceId.trim();
    if (key.isEmpty) return;
    final sanitized = CoverCacheManager.sanitizeDeclarativeCoverHeaders(headers);
    if (sanitized.isEmpty) {
      removeSourceHeaders(key);
      return;
    }
    final existing = state[key];
    if (existing != null && mapEquals(existing, sanitized)) return;
    state = Map<String, Map<String, String>>.unmodifiable({
      ...state,
      key: sanitized,
    });
  }

  void removeSourceHeaders(String sourceId) {
    final key = sourceId.trim();
    if (key.isEmpty || !state.containsKey(key)) return;
    final next = Map<String, Map<String, String>>.of(state)..remove(key);
    state = Map<String, Map<String, String>>.unmodifiable(next);
  }
}

final sourceCoverHeadersProvider = NotifierProvider<
  SourceCoverHeadersNotifier,
  Map<String, Map<String, String>>
>(SourceCoverHeadersNotifier.new);

/// Provides [CoverCacheManager] wired to [storagePathsProvider] and `coverDio`.
final coverCacheManagerProvider = Provider<CoverCacheManager>((ref) {
  final paths = ref.watch(storagePathsProvider);
  final clients = ref.watch(networkClientsProvider);
  final logs = ref.read(logsProvider.notifier);
  return CoverCacheManager(
    cacheDir: paths.cacheDir,
    coverDio: clients.coverDio,
    onDiagnostic: (level, tag, message) =>
        logs.appendLog(level.label, tag, message),
  );
});
