import 'package:dio/dio.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'cdn_smart_router.dart';

/// Determines whether a CDN probe target represents an HLS `manifest` or media `segment`.
String inferCdnProbeKind(String url, {String? contentType}) {
  final lowerUrl = url.toLowerCase();
  final lowerCt = (contentType ?? '').toLowerCase();
  if (lowerUrl.contains('.m3u8') || lowerCt.contains('mpegurl')) {
    return 'manifest';
  }
  return 'segment';
}

/// Returns a concise, precise error category string for failed CDN probes.
String describeCdnProbeError(Object error) {
  if (error is JsSecurityViolationException) {
    return 'SecurityViolation(${error.code})';
  }
  if (error is DioException) {
    final status = error.response?.statusCode;
    if (status != null && status > 0) {
      return 'HttpStatus($status)';
    }
    return 'Dio(${error.type.name})';
  }
  return error.runtimeType.toString();
}

/// Sanitizes candidate CDN URLs/headers and enforces the anti-amplification cap.
({
  List<String> urls,
  List<String> names,
  List<Map<String, String>> lineHeaders,
}) sanitizeAndCapCdnNodes(
  List<String> urls, {
  required int maxNodes,
  required bool allowLoopbackForTest,
  List<String>? names,
  List<Map<String, String>>? lineHeaders,
  void Function(ZakoLogLevel level, String tag, String message)? onDiagnostic,
}) {
  final safeUrls = <String>[];
  final safeNames = <String>[];
  final safeHeaders = <Map<String, String>>[];
  for (var i = 0; i < urls.length; i++) {
    if (safeUrls.length >= maxNodes) {
      onDiagnostic?.call(
        ZakoLogLevel.warn,
        'CdnSmartRouter',
        'Truncated CDN candidate list from ${urls.length} to $maxNodes nodes',
      );
      break;
    }
    final raw = urls[i].trim();
    final name =
        (names != null && i < names.length && names[i].trim().isNotEmpty)
        ? names[i].trim()
        : '线路 ${i + 1}';
    try {
      final safeUri = JsNetworkGuard.validateDownstreamUrl(
        raw,
        allowLoopbackForTest: allowLoopbackForTest,
      );
      var cleanHeaders = const <String, String>{};
      final rawHdr = (lineHeaders != null && i < lineHeaders.length)
          ? lineHeaders[i]
          : const <String, String>{};
      if (rawHdr.isNotEmpty) {
        try {
          cleanHeaders = sanitizeHttpHeaders(rawHdr);
        } on JsSecurityViolationException catch (e) {
          onDiagnostic?.call(
            ZakoLogLevel.warn,
            'CdnSmartRouter',
            'Stripped unsafe CDN headers for node $name: ${e.message}',
          );
        }
      }
      safeUrls.add(safeUri.toString());
      safeNames.add(name);
      safeHeaders.add(cleanHeaders);
    } on JsSecurityViolationException catch (e) {
      onDiagnostic?.call(
        ZakoLogLevel.warn,
        'CdnSmartRouter',
        'Filtered unsafe CDN node ($name): ${e.message}',
      );
    }
  }
  return (urls: safeUrls, names: safeNames, lineHeaders: safeHeaders);
}

/// Formats a compact single-line diagnostic summary for one CDN speed-test round.
String formatCdnProbeRoundSummary({
  required String mode,
  required List<CdnNode> nodes,
  required CdnNode? selected,
  required String reason,
}) {
  final hasRealSegmentProbe =
      (selected != null &&
          selected.probeKind == 'segment' &&
          (selected.testSuccess || selected.probedBytes > 0)) ||
      nodes.any(
        (n) =>
            n.probeKind == 'segment' &&
            (n.testSuccess || n.probedBytes > 0),
      );
  final probeKind = hasRealSegmentProbe
      ? 'segment'
      : (nodes.any((n) => n.probeKind == 'manifest')
            ? 'manifest'
            : (nodes.isNotEmpty &&
                      nodes.every((n) => n.probeKind == 'manifest_only')
                  ? 'manifest_only'
                  : 'segment'));
  final parts = <String>[];
  for (final n in nodes) {
    if (n.testSuccess) {
      final speedKBps = n.speedBps >= 0 ? (n.speedBps / 1024).round() : -1;
      parts.add(
        '${n.name}(status=${n.statusCode ?? 0},bytes=${n.probedBytes},latencyMs=${n.latencyMs},speedKBps=$speedKBps)',
      );
    } else {
      final errLabel = (n.errorType != null && n.errorType!.isNotEmpty)
          ? n.errorType!
          : (n.statusCode != null && n.statusCode! > 0
                ? 'HttpStatus(${n.statusCode})'
                : 'no_data');
      final detailSuffix =
          (n.errorDetail != null && n.errorDetail!.isNotEmpty)
              ? ',${n.errorDetail}'
              : '';
      parts.add(
        '${n.name}(status=${n.statusCode ?? 0},bytes=${n.probedBytes},latencyMs=${n.latencyMs},err=$errLabel$detailSuffix)',
      );
    }
  }
  return 'round: ${formatLogFields({'mode': mode, 'probe': probeKind, 'selected': selected?.name ?? 'none', 'reason': reason, 'results': parts.join(';')})}';
}
