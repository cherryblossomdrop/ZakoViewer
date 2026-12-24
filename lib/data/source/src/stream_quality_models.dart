import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'package:zako_viewer/core/network/network_api.dart';

/// Immutable quality variant option exposed by a unified stream resolution.
@immutable
class StreamQualityOption {
  const StreamQualityOption({
    required this.id,
    required this.label,
    required this.url,
    this.headers = const {},
    this.height,
    this.bandwidth,
    this.estimatedBytes,
    this.isAuto = false,
  });

  final String id;
  final String label;
  final String url;
  final Map<String, String> headers;
  final int? height;
  final int? bandwidth;
  final int? estimatedBytes;
  final bool isAuto;

  StreamQualityOption copyWith({
    String? id,
    String? label,
    String? url,
    Map<String, String>? headers,
    int? height,
    int? bandwidth,
    int? estimatedBytes,
    bool? isAuto,
  }) {
    return StreamQualityOption(
      id: id ?? this.id,
      label: label ?? this.label,
      url: url ?? this.url,
      headers: headers ?? this.headers,
      height: height ?? this.height,
      bandwidth: bandwidth ?? this.bandwidth,
      estimatedBytes: estimatedBytes ?? this.estimatedBytes,
      isAuto: isAuto ?? this.isAuto,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StreamQualityOption &&
          id == other.id &&
          label == other.label &&
          url == other.url &&
          mapEquals(headers, other.headers) &&
          height == other.height &&
          bandwidth == other.bandwidth &&
          estimatedBytes == other.estimatedBytes &&
          isAuto == other.isAuto;

  @override
  int get hashCode => Object.hash(
    id,
    label,
    url,
    Object.hashAllUnordered(headers.entries),
    height,
    bandwidth,
    estimatedBytes,
    isAuto,
  );

  @override
  String toString() =>
      'StreamQualityOption(id: $id, label: $label, height: $height, '
      'bandwidth: $bandwidth, estimatedBytes: $estimatedBytes, isAuto: $isAuto)';
}

/// Capability flags describing a resolved stream line's runtime behavior.
@immutable
class StreamLineCapabilities {
  const StreamLineCapabilities({
    this.supportsQualitySelection = false,
    this.isHls = false,
    this.supportsSizeEstimate = false,
  });

  final bool supportsQualitySelection;
  final bool isHls;
  final bool supportsSizeEstimate;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StreamLineCapabilities &&
          supportsQualitySelection == other.supportsQualitySelection &&
          isHls == other.isHls &&
          supportsSizeEstimate == other.supportsSizeEstimate;

  @override
  int get hashCode =>
      Object.hash(supportsQualitySelection, isHls, supportsSizeEstimate);
}

/// Resolved playable stream payload, headers, quality list, and estimated size.
@immutable
class ResolvedStreamResult {
  const ResolvedStreamResult({
    required this.url,
    this.headers = const {},
    this.qualities = const [],
    this.capabilities = const StreamLineCapabilities(),
    this.estimatedBytes,
  });

  final String url;
  final Map<String, String> headers;
  final List<StreamQualityOption> qualities;
  final StreamLineCapabilities capabilities;
  final int? estimatedBytes;

  ResolvedStreamResult copyWith({
    String? url,
    Map<String, String>? headers,
    List<StreamQualityOption>? qualities,
    StreamLineCapabilities? capabilities,
    int? estimatedBytes,
  }) {
    return ResolvedStreamResult(
      url: url ?? this.url,
      headers: headers ?? this.headers,
      qualities: qualities ?? this.qualities,
      capabilities: capabilities ?? this.capabilities,
      estimatedBytes: estimatedBytes ?? this.estimatedBytes,
    );
  }
}

final RegExp _kContentRangeTotalRe = RegExp(
  r'bytes\s+\d+-\d+/(\d+)',
  caseSensitive: false,
);

bool _isNonMediaContentType(String? contentType) {
  if (contentType == null) return false;
  final lower = contentType.toLowerCase();
  return lower.contains('text/html') ||
      lower.contains('application/json') ||
      lower.contains('mpegurl');
}

int? _parsePositiveHeaderInt(String? raw) {
  if (raw == null) return null;
  final parsed = int.tryParse(raw.trim());
  return (parsed != null && parsed > 0) ? parsed : null;
}

/// Estimates byte size of a direct HTTP media resource using `HEAD` first,
/// falling back to `GET` with `Range: bytes=0-0` (`Content-Range`) and finally
/// `bandwidth * durationSeconds / 8` when available.
Future<int?> estimateDirectHttpStreamBytes({
  required String url,
  Dio? dio,
  Map<String, String> headers = const {},
  int? durationSeconds,
  int? bandwidth,
  CancelToken? cancelToken,
}) async {
  final trimmedUrl = url.trim();
  if (!isHttpUrl(trimmedUrl) || cancelToken?.isCancelled == true) return null;

  final ownsDio = dio == null;
  final client = dio ??
      (Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 6),
        ),
      )..httpClientAdapter = ZakoCanonicalHttpAdapter());
  final effectiveHeaders = <String, String>{
    'User-Agent': kDefaultNetworkUserAgent,
    ...headers,
  };

  try {
    try {
      final headResp = await client.head<void>(
        trimmedUrl,
        cancelToken: cancelToken,
        options: Options(
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 6),
          followRedirects: true,
          headers: effectiveHeaders,
          validateStatus: (s) => s != null && s < 600,
        ),
      );
      final code = headResp.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        final contentType = headResp.headers.value('content-type');
        if (!_isNonMediaContentType(contentType)) {
          final len = _parsePositiveHeaderInt(
            headResp.headers.value('content-length'),
          );
          if (len != null) return len;
        }
      }
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) return null;
    }

    if (cancelToken?.isCancelled == true) return null;

    try {
      final rangeResp = await client.get<ResponseBody>(
        trimmedUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 6),
          followRedirects: true,
          headers: {...effectiveHeaders, 'Range': 'bytes=0-0'},
          validateStatus: (s) => s != null && s < 600,
        ),
      );
      final sub = rangeResp.data?.stream.listen((_) {}, onError: (_) {});
      try {
        final code = rangeResp.statusCode ?? 0;
        final contentType = rangeResp.headers.value('content-type');
        if (!_isNonMediaContentType(contentType)) {
          final contentRange = rangeResp.headers.value('content-range');
          if (contentRange != null) {
            final total = _parsePositiveHeaderInt(
              _kContentRangeTotalRe.firstMatch(contentRange)?.group(1),
            );
            if (total != null) return total;
          }
          if (code == 200) {
            final len = _parsePositiveHeaderInt(
              rangeResp.headers.value('content-length'),
            );
            if (len != null) return len;
          }
        }
      } finally {
        await sub?.cancel();
      }
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) return null;
    }

    if (durationSeconds != null &&
        durationSeconds > 0 &&
        bandwidth != null &&
        bandwidth > 0) {
      return ((bandwidth / 8.0) * durationSeconds).round();
    }
    return null;
  } catch (_) {
    return null;
  } finally {
    if (ownsDio) {
      client.close(force: true);
    }
  }
}
