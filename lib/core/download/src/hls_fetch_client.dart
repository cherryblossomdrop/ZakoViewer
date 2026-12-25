import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'download_chunk_checkpoint.dart';
import 'download_content_validator.dart';
import 'download_security_guard.dart';
import 'hls_playlist_parser.dart';

/// HTTP fetching layer for HlsStreamDownloader: Master/Media playlist
/// resolution, AES-key/init-map byte fetches, and segment streaming with
/// in-flight rollback accounting, 401/403/410 fail-fast, and 429/503
/// backoff. Segment scheduling, merging, and verification stay in the
/// downloader.
class HlsFetchClient {
  HlsFetchClient({
    required this._dio,
    required this._securityGuard,
    required this._streamIdleTimeout,
    required this._retryBaseDelay,
    this._onLog,
  });

  final Dio _dio;
  final DownloadSecurityGuard _securityGuard;
  final Duration _streamIdleTimeout;
  final Duration _retryBaseDelay;
  final DownloaderDiagnosticLogger? _onLog;

  void _log(ZakoLogLevel level, String message) {
    _onLog?.call(level, 'HlsStreamDownloader', message);
  }

  Future<({String url, String body, int? variantBandwidth})> resolveMediaPlaylist({
    required String playlistUrl,
    required Map<String, String> headers,
    required CancelToken cancelToken,
    String targetQuality = '',
  }) async {
    var currentUrl = playlistUrl;
    int? selectedBandwidth;
    for (var depth = 0; depth < 3; depth++) {
      final fetched = await _fetchPlaylistText(currentUrl, headers: headers, cancelToken: cancelToken);
      if (!fetched.body.contains('#EXT-X-STREAM-INF')) {
        return (
          url: fetched.url,
          body: fetched.body,
          variantBandwidth: selectedBandwidth,
        );
      }
      final variant = HlsPlaylistParser.selectVariantForQuality(
        fetched.url,
        fetched.body,
        targetQuality: targetQuality,
      );
      if (variant == null) {
        throw const InvalidDownloadContentException('HLS 主列表无可用线路', detail: 'No variant URL found in master playlist');
      }
      if (variant.bandwidth > 0) selectedBandwidth = variant.bandwidth;
      currentUrl = variant.url;
    }
    throw const InvalidDownloadContentException('HLS 重定向层级过深', detail: 'Exceeded master playlist depth');
  }

  Future<({String url, String body})> _fetchPlaylistText(
    String url, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
  }) async {
    final res = await _securityGuard.sendGuarded<String>(
      dio: _dio, method: 'GET', url: url, responseType: ResponseType.plain,
      headers: headers, cancelToken: cancelToken, receiveTimeout: _streamIdleTimeout,
    );
    final resp = res.response;
    final finalUrl = res.finalUrl;
    final status = resp.statusCode ?? 0;
    final contentType = resp.headers.value('content-type') ?? '';
    if (status == 401 || status == 403 || status == 410) {
      throw DioException.badResponse(
        statusCode: status, requestOptions: resp.requestOptions,
        response: Response(requestOptions: resp.requestOptions, statusCode: status, headers: resp.headers),
      );
    }
    if (status < 200 || status >= 400) {
      validateDirectResponse(statusCode: status, contentType: contentType, url: finalUrl.toString());
    }
    final text = resp.data ?? '';
    if (!text.trimLeft().startsWith('#EXTM3U')) {
      throw InvalidDownloadContentException(
        isHtmlOrErrorContentType(contentType) ? '链接返回无效网页' : 'HLS 列表无效',
        detail: 'Expected #EXTM3U from $finalUrl (status=$status, ct=$contentType)',
      );
    }
    _securityGuard.auditPlaylistContent(text, finalUrl);
    return (url: finalUrl.toString(), body: text);
  }

  static int? _httpStatusOf(Object error) =>
      error is DioException ? error.response?.statusCode : null;

  Future<Uint8List> fetchSegmentWithRetry(
    String url, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
    required bool Function() isCancelled,
    required void Function(int chunkBytes) onChunkBytes,
    required void Function(int rollbackBytes) onAttemptRollback,
  }) async {
    Object? lastError;
    var maxAttempts = 3;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (isCancelled()) return Uint8List(0);
      try {
        return await _fetchSegmentStream(
          url,
          headers: headers,
          cancelToken: cancelToken,
          isCancelled: isCancelled,
          onChunkBytes: onChunkBytes,
          onAttemptRollback: onAttemptRollback,
        );
      } catch (e) {
        if (e is JsSecurityViolationException ||
            isCancelled() ||
            (e is DioException && CancelToken.isCancel(e))) {
          rethrow;
        }
        if (e is DioException && e.error is JsSecurityViolationException) {
          throw e.error! as JsSecurityViolationException;
        }
        final status = _httpStatusOf(e);
        // Fail fast on expired/unauthorized links so outer coordinator can refresh playlist.
        if (status == 401 || status == 403 || status == 410) {
          rethrow;
        }
        lastError = e;
        final isRateLimit = status == 429 || status == 503;
        if (isRateLimit) maxAttempts = 4;
        if (attempt + 1 < maxAttempts) {
          final delayMs = isRateLimit
              ? math.min(5000, _retryBaseDelay.inMilliseconds * (1 << attempt))
              : _retryBaseDelay.inMilliseconds * (attempt + 1);
          await Future<void>.delayed(Duration(milliseconds: delayMs));
        }
      }
    }
    _log(
      ZakoLogLevel.warn,
      'HLS segment retries exhausted: ${formatLogFields({'attempts': maxAttempts, 'host': extractLogHost(url), 'status': _httpStatusOf(lastError ?? Object()) ?? 0, 'errorType': lastError?.runtimeType})}',
    );
    throw lastError ?? StateError('Segment fetch failed');
  }

  Future<Uint8List> _fetchSegmentStream(
    String url, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
    required bool Function() isCancelled,
    required void Function(int chunkBytes) onChunkBytes,
    required void Function(int rollbackBytes) onAttemptRollback,
  }) async {
    final res = await _securityGuard.sendGuarded<ResponseBody>(
      dio: _dio,
      method: 'GET',
      url: url,
      responseType: ResponseType.stream,
      headers: headers,
      cancelToken: cancelToken,
      receiveTimeout: _streamIdleTimeout,
    );
    final resp = res.response;
    final status = resp.statusCode ?? 0;
    if (status < 200 || status >= 400) {
      await resp.data?.stream.drain<void>().catchError((_) {});
      throw DioException.badResponse(
        statusCode: status,
        requestOptions: resp.requestOptions,
        response: Response(
          requestOptions: resp.requestOptions,
          statusCode: status,
          headers: resp.headers,
        ),
      );
    }
    final body = resp.data;
    if (body == null) {
      throw HttpException('Empty HLS segment response from $url');
    }

    final builder = BytesBuilder(copy: false);
    var receivedInAttempt = 0;
    try {
      await for (final packet in body.stream.timeout(_streamIdleTimeout)) {
        if (isCancelled()) {
          if (receivedInAttempt > 0) {
            onAttemptRollback(receivedInAttempt);
            receivedInAttempt = 0;
          }
          return Uint8List(0);
        }
        if (packet.isEmpty) continue;
        builder.add(packet);
        receivedInAttempt += packet.length;
        onChunkBytes(packet.length);
      }
    } on TimeoutException {
      if (receivedInAttempt > 0) {
        onAttemptRollback(receivedInAttempt);
        receivedInAttempt = 0;
      }
      throw DioException.receiveTimeout(
        timeout: _streamIdleTimeout,
        requestOptions: resp.requestOptions,
      );
    } catch (_) {
      if (receivedInAttempt > 0) {
        onAttemptRollback(receivedInAttempt);
        receivedInAttempt = 0;
      }
      rethrow;
    }

    final bytes = builder.takeBytes();
    if (bytes.isEmpty) {
      throw HttpException('Empty HLS segment response from $url');
    }
    return bytes;
  }

  Future<Uint8List> fetchBytes(
    String url, {
    required Map<String, String> headers,
    required CancelToken cancelToken,
    required String label,
  }) async {
    final res = await _securityGuard.sendGuarded<List<int>>(
      dio: _dio,
      method: 'GET',
      url: url,
      responseType: ResponseType.bytes,
      headers: headers,
      cancelToken: cancelToken,
      receiveTimeout: _streamIdleTimeout,
    );
    final resp = res.response;
    final status = resp.statusCode ?? 0;
    if (status < 200 || status >= 400) {
      throw DioException.badResponse(
        statusCode: status,
        requestOptions: resp.requestOptions,
        response: Response(
          requestOptions: resp.requestOptions,
          statusCode: status,
          headers: resp.headers,
        ),
      );
    }
    final data = resp.data;
    if (data == null || data.isEmpty) {
      throw HttpException('Empty HLS $label response from $url');
    }
    return Uint8List.fromList(data);
  }
}
