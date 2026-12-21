import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'plugin/js_payload_valve.dart';
import 'stream_quality_models.dart';

/// Expands an unexpanded HLS Master `.m3u8` [resolved] stream into concrete
/// [StreamQualityOption] variants and fills missing `bandwidth * duration / 8`
/// byte estimates without overwriting values already provided by the plugin.
///
/// Safe by default: returns [resolved] unchanged when [dio] is null, when the
/// URL is not HLS, when the playlist is already a Media Playlist, or on any
/// fetch/validation error.
Future<ResolvedStreamResult> expandMasterM3u8IfNeeded({
  required ResolvedStreamResult resolved,
  Dio? dio,
  Map<String, String> headers = const {},
  int? durationSeconds,
  CancelToken? cancelToken,
  bool allowLoopbackForTest = false,
}) async {
  final hasDuration = durationSeconds != null && durationSeconds > 0;
  final concreteExisting = [
    for (final q in resolved.qualities)
      if (!q.isAuto) q,
  ];
  if (concreteExisting.length > 1) {
    if (!hasDuration) return resolved;
    final updated = _backfillQualityEstimates(
      resolved.qualities,
      durationSeconds: durationSeconds,
    );
    final topEst =
        resolved.estimatedBytes ??
        updated.where((q) => !q.isAuto).firstOrNull?.estimatedBytes;
    final anyChanged = topEst != resolved.estimatedBytes ||
        _qualitiesChanged(resolved.qualities, updated);
    if (!anyChanged) return resolved;
    return resolved.copyWith(
      qualities: List<StreamQualityOption>.unmodifiable(updated),
      estimatedBytes: topEst,
      capabilities: StreamLineCapabilities(
        supportsQualitySelection: true,
        isHls: resolved.capabilities.isHls,
        supportsSizeEstimate:
            resolved.capabilities.supportsSizeEstimate || topEst != null,
      ),
    );
  }

  final isHls =
      resolved.capabilities.isHls ||
      resolved.url.toLowerCase().contains('.m3u8');
  if (dio == null || !isHls || cancelToken?.isCancelled == true) {
    return resolved;
  }

  final effectiveHeaders = <String, String>{
    'User-Agent': kDefaultNetworkUserAgent,
    ...headers,
    ...resolved.headers,
  };

  try {
    final safeUri = JsNetworkGuard.validateDownstreamUrl(
      resolved.url,
      allowLoopbackForTest: allowLoopbackForTest,
    );
    final fetched = await _fetchManifestText(
      dio: dio,
      initialUri: safeUri,
      headers: effectiveHeaders,
      cancelToken: cancelToken,
      allowLoopbackForTest: allowLoopbackForTest,
    );
    if (fetched == null) return resolved;
    if (!fetched.body.trimLeft().startsWith('#EXTM3U')) return resolved;

    JsNetworkGuard.validatePlaylistForDownstream(
      fetched.body,
      fetched.finalUri,
      allowLoopbackForTest: allowLoopbackForTest,
    );

    final parsed = JsHostHls.parseM3u8(
      fetched.body,
      fetched.finalUri.toString(),
      durationSecHint: hasDuration ? durationSeconds.toDouble() : null,
    );
    if (!parsed.isMaster || parsed.variants.isEmpty) {
      return resolved;
    }

    final cappedCount = math.min(
      parsed.variants.length,
      JsPayloadValve.kMaxQualityOptions,
    );
    final variants = parsed.variants.take(cappedCount).toList(growable: false);
    final qualities = <StreamQualityOption>[];
    if (variants.length > 1) {
      qualities.add(
        StreamQualityOption(
          id: 'auto',
          label: '自动',
          url: fetched.finalUri.toString(),
          isAuto: true,
        ),
      );
    }

    final seenIds = <String>{'auto'};
    for (var i = 0; i < variants.length; i++) {
      final v = variants[i];
      final rawId = v.height > 0
          ? '${v.height}p'
          : (v.label.isNotEmpty ? v.label.toLowerCase() : 'q_${i + 1}');
      final sanitized = sanitizeSafeIdentifier(rawId);
      var id = sanitized.isEmpty ? 'q_${i + 1}' : sanitized;
      if (!seenIds.add(id)) {
        id = '${id}_${i + 1}';
        seenIds.add(id);
      }
      final label = v.label.isNotEmpty
          ? v.label
          : (v.bandwidth > 0
                ? '${(v.bandwidth / 1000).round()} kbps'
                : '线路 ${i + 1}');
      final int? estBytes = (v.bandwidth > 0 && hasDuration)
          ? ((v.bandwidth * durationSeconds) / 8.0).round()
          : null;
      qualities.add(
        StreamQualityOption(
          id: id,
          label: label,
          url: v.url,
          height: v.height > 0 ? v.height : null,
          bandwidth: v.bandwidth > 0 ? v.bandwidth : null,
          estimatedBytes: estBytes,
        ),
      );
    }

    final firstConcrete = qualities.where((q) => !q.isAuto).firstOrNull;
    final topEstimated =
        resolved.estimatedBytes ??
        firstConcrete?.estimatedBytes ??
        parsed.estimatedBytes;
    final hasMulti = variants.length > 1;
    return resolved.copyWith(
      qualities: List<StreamQualityOption>.unmodifiable(qualities),
      estimatedBytes: topEstimated,
      capabilities: StreamLineCapabilities(
        supportsQualitySelection:
            resolved.capabilities.supportsQualitySelection || hasMulti,
        isHls: true,
        supportsSizeEstimate:
            resolved.capabilities.supportsSizeEstimate || topEstimated != null,
      ),
    );
  } catch (_) {
    return resolved;
  }
}

Future<({Uri finalUri, String body})?> _fetchManifestText({
  required Dio dio,
  required Uri initialUri,
  required Map<String, String> headers,
  CancelToken? cancelToken,
  required bool allowLoopbackForTest,
}) async {
  var currentUri = initialUri;
  var requestHeaders = Map<String, String>.from(headers);
  for (var hop = 0; hop <= 5; hop++) {
    if (cancelToken?.isCancelled == true) return null;
    final resp = await dio.get<String>(
      currentUri.toString(),
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.plain,
        followRedirects: false,
        sendTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 6),
        headers: requestHeaders,
        validateStatus: (s) => s != null && s < 600,
      ),
    );
    final status = resp.statusCode ?? 0;
    if (status >= 300 && status < 400) {
      final location = resp.headers.value('location')?.trim() ?? '';
      if (location.isEmpty) return null;
      final nextUri = JsNetworkGuard.validateDownstreamUrl(
        currentUri.resolve(location).toString(),
        allowLoopbackForTest: allowLoopbackForTest,
      );
      if (nextUri.host.toLowerCase() != currentUri.host.toLowerCase()) {
        requestHeaders = Map<String, String>.from(requestHeaders)
          ..removeWhere(
            (k, _) =>
                k.toLowerCase() == 'authorization' ||
                k.toLowerCase() == 'cookie',
          );
      }
      currentUri = nextUri;
      continue;
    }
    if (status < 200 || status >= 300) return null;
    final body = resp.data ?? '';
    return (finalUri: currentUri, body: body);
  }
  return null;
}

List<StreamQualityOption> _backfillQualityEstimates(
  List<StreamQualityOption> qualities, {
  required int durationSeconds,
}) {
  return [
    for (final q in qualities)
      if (!q.isAuto &&
          q.estimatedBytes == null &&
          q.bandwidth != null &&
          q.bandwidth! > 0)
        q.copyWith(
          estimatedBytes: ((q.bandwidth! * durationSeconds) / 8.0).round(),
        )
      else
        q,
  ];
}

bool _qualitiesChanged(
  List<StreamQualityOption> before,
  List<StreamQualityOption> after,
) {
  if (before.length != after.length) return true;
  for (var i = 0; i < before.length; i++) {
    if (before[i] != after[i]) return true;
  }
  return false;
}
