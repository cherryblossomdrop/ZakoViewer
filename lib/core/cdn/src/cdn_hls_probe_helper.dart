import 'dart:convert';

import 'package:dio/dio.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';

const Set<int> _kProbeRedirectStatuses = {301, 302, 303, 307, 308};
const int _kMaxManifestBytes = 512 * 1024;
final RegExp _kAttrRe = RegExp(r'([A-Z0-9-]+)=("([^"]*)"|[^,]*)');

/// Returns `true` when [url] or [contentType] identifies an HLS playlist.
bool isHlsProbeCandidate(String url, {String? contentType}) {
  final lowerUrl = url.toLowerCase();
  final lowerCt = (contentType ?? '').toLowerCase();
  return lowerUrl.contains('.m3u8') || lowerCt.contains('mpegurl');
}

/// Result of a guarded HTTP probe request following up to [maxRedirects] hops.
class GuardedProbeResponse {
  const GuardedProbeResponse({
    this.response,
    required this.finalUri,
    this.failedStatusCode,
    this.errorType,
  });

  final Response<ResponseBody>? response;
  final Uri finalUri;
  final int? failedStatusCode;
  final String? errorType;
}

/// Result of resolving an `.m3u8` playlist (up to 2 hops) to its first real segment.
class HlsFirstSegmentResolution {
  const HlsFirstSegmentResolution({
    this.segmentUri,
    this.segmentHeaders = const {},
    this.manifestStatusCode,
    this.manifestLatencyMs = -1,
    this.errorType,
    this.errorDetail,
  });

  final Uri? segmentUri;
  final Map<String, String> segmentHeaders;
  final int? manifestStatusCode;
  final int manifestLatencyMs;
  final String? errorType;
  final String? errorDetail;
}

/// Fetches [startUri] with manual anti-SSRF redirect validation, stripping
/// `Authorization` and `Cookie` on cross-origin hops while preserving
/// `User-Agent`, `Referer`, and `Origin`.
Future<GuardedProbeResponse> fetchGuardedProbeResponse({
  required Dio dio,
  required Uri startUri,
  required Map<String, String> headers,
  required int maxRedirects,
  required bool allowLoopbackForTest,
  Duration? connectTimeout,
  Duration? receiveTimeout,
  CancelToken? cancelToken,
}) async {
  var currentUri = startUri;
  var requestHeaders = Map<String, String>.of(headers);

  for (var hop = 0; hop <= maxRedirects; hop++) {
    final hopResp = await dio.get<ResponseBody>(
      currentUri.toString(),
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.stream,
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
        headers: requestHeaders,
        followRedirects: false,
        maxRedirects: 0,
        validateStatus: (status) => status != null && status < 500,
      ),
    );
    final hopStatus = hopResp.statusCode ?? 0;
    if (!_kProbeRedirectStatuses.contains(hopStatus)) {
      return GuardedProbeResponse(response: hopResp, finalUri: currentUri);
    }
    final location = hopResp.headers.value('location')?.trim() ?? '';
    await hopResp.data?.stream.drain<void>().catchError((_) {});
    if (location.isEmpty || hop >= maxRedirects) {
      return GuardedProbeResponse(
        finalUri: currentUri,
        failedStatusCode: hopStatus,
        errorType: location.isEmpty ? 'empty_redirect' : 'max_redirects',
      );
    }
    final nextUri = JsNetworkGuard.validateDownstreamUrl(
      currentUri.resolve(location).toString(),
      allowLoopbackForTest: allowLoopbackForTest,
    );
    if (nextUri.host.toLowerCase() != currentUri.host.toLowerCase()) {
      requestHeaders = Map<String, String>.of(requestHeaders)
        ..removeWhere((k, _) {
          final lower = k.toLowerCase();
          return lower == 'authorization' || lower == 'cookie';
        });
    }
    currentUri = nextUri;
  }

  return GuardedProbeResponse(
    finalUri: currentUri,
    errorType: 'max_redirects',
  );
}

/// Extracts the highest-bandwidth variant URL from an HLS master playlist.
String? extractBestHlsVariantUrl(String baseUrl, String masterContent) {
  final lines = const LineSplitter().convert(masterContent);
  String? bestUrl;
  var bestBandwidth = -1;
  var pendingBandwidth = 0;
  var expectUri = false;

  for (final raw in lines) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXT-X-STREAM-INF:')) {
      final attrText = line.substring('#EXT-X-STREAM-INF:'.length);
      var bw = 0;
      for (final m in _kAttrRe.allMatches(attrText)) {
        if (m.group(1)!.trim().toUpperCase() == 'BANDWIDTH') {
          bw = int.tryParse((m.group(3) ?? m.group(2) ?? '').trim()) ?? 0;
        }
      }
      pendingBandwidth = bw;
      expectUri = true;
      continue;
    }
    if (line.startsWith('#')) continue;
    if (expectUri) {
      expectUri = false;
      final resolved = _resolveHttpUri(baseUrl, line);
      if (resolved != null && pendingBandwidth >= bestBandwidth) {
        bestBandwidth = pendingBandwidth;
        bestUrl = resolved;
      }
    }
  }
  return bestUrl;
}

/// Extracts the first media segment URL from an HLS media playlist.
String? extractFirstHlsSegmentUrl(String baseUrl, String mediaContent) {
  final lines = const LineSplitter().convert(mediaContent);
  for (final raw in lines) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final resolved = _resolveHttpUri(baseUrl, line);
    if (resolved != null) return resolved;
  }
  return null;
}

/// Resolves an HLS playlist (up to 2 manifest hops: master -> media) using the
/// same request headers (without `Range`) and extracts the first real segment.
Future<HlsFirstSegmentResolution> resolveFirstHlsSegment({
  required Dio dio,
  required Uri manifestUri,
  required Map<String, String> headers,
  required int maxRedirects,
  required bool allowLoopbackForTest,
  required Stopwatch connectWatch,
  Duration? connectTimeout,
  Duration? receiveTimeout,
  CancelToken? cancelToken,
}) async {
  var currentUri = manifestUri;
  final manifestHeaders = Map<String, String>.of(headers)
    ..removeWhere((k, _) => k.toLowerCase() == 'range');

  for (var depth = 0; depth < 2; depth++) {
    final fetched = await fetchGuardedProbeResponse(
      dio: dio,
      startUri: currentUri,
      headers: manifestHeaders,
      maxRedirects: maxRedirects,
      allowLoopbackForTest: allowLoopbackForTest,
      connectTimeout: connectTimeout,
      receiveTimeout: receiveTimeout,
      cancelToken: cancelToken,
    );
    final resp = fetched.response;
    final latencyMs = connectWatch.elapsedMilliseconds;
    if (resp == null || resp.data == null) {
      return HlsFirstSegmentResolution(
        manifestStatusCode: fetched.failedStatusCode,
        manifestLatencyMs: latencyMs,
        errorType: fetched.errorType ?? 'empty_manifest_response',
      );
    }
    final status = resp.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      final bodyPreview = await HttpDiagnosticFormatter.readBodyPreviewFromStream(
        resp.data!.stream,
        contentType: resp.headers.value('content-type'),
        declaredByteLength: int.tryParse(resp.headers.value('content-length') ?? ''),
      );
      final clues = HttpDiagnosticFormatter.formatCompactUpstreamClues(
        responseHeaders: resp.headers,
        bodyPreview: bodyPreview,
      );
      return HlsFirstSegmentResolution(
        manifestStatusCode: status,
        manifestLatencyMs: latencyMs,
        errorType: 'HttpStatus($status)',
        errorDetail: clues.isEmpty ? null : clues,
      );
    }
    final text = await _readUtf8Capped(resp.data!.stream, cancelToken: cancelToken);
    if (text.trimLeft().isEmpty || !text.trimLeft().startsWith('#EXTM3U')) {
      return HlsFirstSegmentResolution(
        manifestStatusCode: status,
        manifestLatencyMs: latencyMs,
        errorType: 'invalid_manifest',
      );
    }
    if (text.contains('#EXT-X-STREAM-INF')) {
      final variant = extractBestHlsVariantUrl(fetched.finalUri.toString(), text);
      if (variant == null) {
        return HlsFirstSegmentResolution(
          manifestStatusCode: status,
          manifestLatencyMs: latencyMs,
          errorType: 'empty_master_playlist',
        );
      }
      currentUri = JsNetworkGuard.validateDownstreamUrl(
        variant,
        allowLoopbackForTest: allowLoopbackForTest,
      );
      continue;
    }

    final firstSeg = extractFirstHlsSegmentUrl(fetched.finalUri.toString(), text);
    if (firstSeg == null) {
      return HlsFirstSegmentResolution(
        manifestStatusCode: status,
        manifestLatencyMs: latencyMs,
        errorType: 'empty_media_playlist',
      );
    }
    final segUri = JsNetworkGuard.validateDownstreamUrl(
      firstSeg,
      allowLoopbackForTest: allowLoopbackForTest,
    );
    return HlsFirstSegmentResolution(
      segmentUri: segUri,
      segmentHeaders: manifestHeaders,
      manifestStatusCode: status,
      manifestLatencyMs: latencyMs,
    );
  }

  return HlsFirstSegmentResolution(
    manifestLatencyMs: connectWatch.elapsedMilliseconds,
    errorType: 'manifest_max_depth',
  );
}

Future<String> _readUtf8Capped(
  Stream<List<int>> stream, {
  CancelToken? cancelToken,
}) async {
  final bytes = <int>[];
  await for (final chunk in stream) {
    if (cancelToken?.isCancelled ?? false) break;
    final remaining = _kMaxManifestBytes - bytes.length;
    if (remaining <= 0) break;
    if (chunk.length <= remaining) {
      bytes.addAll(chunk);
    } else {
      bytes.addAll(chunk.sublist(0, remaining));
      break;
    }
  }
  return utf8.decode(bytes, allowMalformed: true);
}

String? _resolveHttpUri(String baseUrl, String relative) {
  final trimmed = relative.trim();
  if (trimmed.isEmpty) return null;
  final base = Uri.tryParse(baseUrl);
  final resolved = base != null ? base.resolve(trimmed).toString() : trimmed;
  return isHttpUrl(resolved) ? resolved : null;
}
