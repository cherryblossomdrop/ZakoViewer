import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';

/// Shared zero-trust network, playlist, header, and filesystem security guard
/// for `core/download` (`MultiNodeDownloader`, `HlsStreamDownloader`, `DownloadChunkCheckpoint`).
class DownloadSecurityGuard {
  const DownloadSecurityGuard({
    this.allowLoopbackForTest = false,
    this.dnsLookup,
    this.socketConnector,
  });

  static const int maxRedirects = 5;
  static const Set<int> _kRedirectStatuses = {301, 302, 303, 307, 308};

  static final RegExp _kControlChars = RegExp(r'[\x00-\x1f\x7f]');
  static final RegExp _kWindowsReserved = RegExp(
    r'^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\..*)?$',
    caseSensitive: false,
  );

  final bool allowLoopbackForTest;
  final JsDnsLookup? dnsLookup;
  final JsSocketConnector? socketConnector;

  /// Validates candidate URLs, headers, and output file path together before starting a download.
  ({List<String> urls, Map<String, String> headers, File safeOutput}) prepareDownload({
    required List<String> cdnUrls,
    required Map<String, String> headers,
    required File outputFile,
    required String videoId,
  }) {
    final validUrls = validateCandidateUrls(cdnUrls);
    if (validUrls.isEmpty) throw ArgumentError.value(cdnUrls, 'cdnUrls', 'No valid CDN URLs available');
    final safeHeaders = sanitizeHeaders(headers);
    assertSafeDownloadFilePath(outputFile, videoId: videoId);
    return (urls: validUrls, headers: safeHeaders, safeOutput: outputFile);
  }

  /// Validates a single remote download URL against scheme, injection, and SSRF.
  Uri validateUrl(String rawUrl) => JsNetworkGuard.validateDownstreamUrl(
    rawUrl,
    allowLoopbackForTest: allowLoopbackForTest,
  );

  /// Validates candidate CDN URLs, rejecting unsafe/private targets and
  /// rethrowing the first security violation if none survive.
  List<String> validateCandidateUrls(List<String> rawUrls) {
    final valid = <String>[];
    JsSecurityViolationException? firstViolation;
    for (final raw in rawUrls) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      try {
        final safeUri = validateUrl(trimmed);
        valid.add(safeUri.toString());
      } on JsSecurityViolationException catch (e) {
        firstViolation ??= e;
      }
    }
    if (valid.isEmpty && firstViolation != null) {
      throw firstViolation;
    }
    return valid;
  }

  /// Sanitizes HTTP request headers against CRLF injection and hop-by-hop smuggling.
  Map<String, String> sanitizeHeaders(Map<String, String> headers) =>
      sanitizeHttpHeaders(headers);

  /// Audits Master and Media `.m3u8` playlist sub-URIs (`#EXT-X-KEY`,
  /// `#EXT-X-MAP`, `#EXT-X-MEDIA`, variants, and segments).
  List<Uri> auditPlaylistContent(String m3u8Content, Uri baseUri) =>
      JsNetworkGuard.validatePlaylistForDownstream(
        m3u8Content,
        baseUri,
        allowLoopbackForTest: allowLoopbackForTest,
      );

  /// Creates a download-scoped [Dio] pinned against DNS rebinding and with
  /// automatic redirects disabled so every hop is re-validated manually.
  ({Dio dio, bool ownsDio}) createGuardedDio(Dio baseDio) {
    final baseOpts = baseDio.options;
    if (baseDio.httpClientAdapter is! IOHttpClientAdapter &&
        baseDio.httpClientAdapter is! ZakoCanonicalHttpAdapter) {
      return (dio: baseDio, ownsDio: false);
    }
    final guarded = Dio(
      BaseOptions(
        connectTimeout: baseOpts.connectTimeout,
        receiveTimeout: baseOpts.receiveTimeout,
        sendTimeout: baseOpts.sendTimeout,
        headers: Map<String, dynamic>.of(baseOpts.headers),
        followRedirects: false,
        maxRedirects: 0,
        validateStatus: baseOpts.validateStatus,
      ),
    )..httpClientAdapter = JsNetworkGuard.createPinnedCanonicalAdapter(
        connectionTimeout: baseOpts.connectTimeout,
        dnsLookup: dnsLookup,
        socketConnector: socketConnector,
        allowLoopbackForTest: allowLoopbackForTest,
      );
    return (dio: guarded, ownsDio: true);
  }

  /// Executes an HTTP request with manual redirect validation up to [maxRedirects] hops.
  Future<({Response<T> response, Uri finalUrl})> sendGuarded<T>({
    required Dio dio,
    required String method,
    required String url,
    required ResponseType responseType,
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
    Duration? receiveTimeout,
    bool Function(int? status)? validateStatus,
  }) async {
    var currentUri = validateUrl(url);
    var currentHeaders = Map<String, String>.of(sanitizeHeaders(headers));
    var currentMethod = method.toUpperCase();

    for (var hop = 0; hop <= maxRedirects; hop++) {
      final resp = await dio.request<T>(
        currentUri.toString(),
        cancelToken: cancelToken,
        options: Options(
          method: currentMethod,
          responseType: responseType,
          headers: currentHeaders.isEmpty ? null : currentHeaders,
          receiveTimeout: receiveTimeout,
          followRedirects: false,
          maxRedirects: 0,
          validateStatus: validateStatus ?? (status) => status != null && status < 500,
        ),
      );
      final status = resp.statusCode ?? 0;
      if (!_kRedirectStatuses.contains(status)) {
        return (response: resp, finalUrl: currentUri);
      }
      final location = resp.headers.value('location')?.trim() ?? '';
      if (resp.data is ResponseBody) {
        await (resp.data as ResponseBody).stream.drain<void>().catchError((_) {});
      }
      if (location.isEmpty) {
        return (response: resp, finalUrl: currentUri);
      }
      if (hop >= maxRedirects) {
        throw const JsSecurityViolationException(
          '下载 HTTP 重定向超过上限 $maxRedirects 跳',
          code: 'TOO_MANY_REDIRECTS',
        );
      }
      final nextUri = validateUrl(currentUri.resolve(location).toString());
      if (nextUri.host.toLowerCase() != currentUri.host.toLowerCase()) {
        currentHeaders.removeWhere((k, _) {
          final lower = k.toLowerCase();
          return lower == 'authorization' || lower == 'cookie';
        });
      }
      if (currentUri.scheme.toLowerCase() == 'https' &&
          nextUri.scheme.toLowerCase() == 'http') {
        currentHeaders.removeWhere((k, _) => k.toLowerCase() == 'referer');
      }
      if (status == 303 ||
          ((status == 301 || status == 302) && currentMethod == 'POST')) {
        currentMethod = 'GET';
      }
      currentUri = nextUri;
    }
    throw const JsSecurityViolationException(
      '下载 HTTP 重定向次数超限',
      code: 'TOO_MANY_REDIRECTS',
    );
  }

  /// Validates [outputFile] and optional [videoId] against path traversal (`..`),
  /// control characters, and Windows reserved device names (`CON`, `NUL`, etc.).
  static void assertSafeDownloadFilePath(File outputFile, {String? videoId}) {
    final rawPath = outputFile.path;
    if (rawPath.trim().isEmpty || _kControlChars.hasMatch(rawPath)) {
      throw const JsSecurityViolationException(
        '下载目标路径包含控制字符或为空',
        code: 'UNSAFE_DOWNLOAD_PATH',
      );
    }
    if (path.split(rawPath).contains('..')) {
      throw const JsSecurityViolationException(
        '下载路径禁止包含目录穿越段 (..)',
        code: 'PATH_TRAVERSAL_BLOCKED',
      );
    }
    final fileName = path.basename(rawPath).trim();
    if (fileName.isEmpty ||
        fileName == '.' ||
        fileName == '..' ||
        fileName.contains('/') ||
        fileName.contains(r'\')) {
      throw JsSecurityViolationException(
        '非法下载文件名: "$fileName"',
        code: 'PATH_TRAVERSAL_BLOCKED',
      );
    }
    if (_kWindowsReserved.hasMatch(fileName)) {
      throw JsSecurityViolationException(
        '下载文件名命中系统保留设备名: "$fileName"',
        code: 'RESERVED_FILENAME_BLOCKED',
      );
    }
  }

  /// Validates a filename key against traversal, separators, and reserved names.
  static void assertSafeDownloadFileKey(String rawKey) {
    final trimmed = rawKey.trim();
    if (trimmed.isEmpty || _kControlChars.hasMatch(trimmed)) {
      throw const JsSecurityViolationException(
        '下载文件标识包含非法控制字符或为空',
        code: 'UNSAFE_IDENTIFIER',
      );
    }
    if (trimmed.contains('..') ||
        trimmed.contains('/') ||
        trimmed.contains(r'\')) {
      throw JsSecurityViolationException(
        '下载文件标识含路径穿越字符: "$rawKey"',
        code: 'PATH_TRAVERSAL_BLOCKED',
      );
    }
    if (_kWindowsReserved.hasMatch(trimmed)) {
      throw JsSecurityViolationException(
        '下载文件标识命中系统保留设备名: "$rawKey"',
        code: 'RESERVED_FILENAME_BLOCKED',
      );
    }
  }
}
