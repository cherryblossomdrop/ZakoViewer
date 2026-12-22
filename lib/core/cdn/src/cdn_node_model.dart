import 'package:flutter/foundation.dart';

/// Probed CDN endpoint metadata and throughput metrics.
@immutable
class CdnNode {
  const CdnNode({
    required this.index,
    required this.name,
    required this.url,
    this.headers = const {},
    this.latencyMs = -1,
    this.speedBps = -1,
    this.isTesting = false,
    this.testSuccess = false,
    this.statusCode,
    this.probedBytes = 0,
    this.probeKind = 'segment',
    this.errorType,
    this.errorDetail,
  });

  final int index;
  final String name;
  final String url;
  final Map<String, String> headers;
  final int latencyMs;
  final int speedBps;
  final bool isTesting;
  final bool testSuccess;
  final int? statusCode;
  final int probedBytes;
  final String probeKind;
  final String? errorType;
  final String? errorDetail;

  String get displayLatency => latencyMs >= 0 ? '${latencyMs}ms' : '--';

  String get displaySpeed {
    if (speedBps < 0) return '--';
    if (speedBps >= 1024 * 1024) {
      return '${(speedBps / (1024 * 1024)).toStringAsFixed(1)} MB/s';
    }
    if (speedBps >= 1024) return '${(speedBps / 1024).round()} KB/s';
    return '$speedBps B/s';
  }

  CdnNode copyWith({
    int? index,
    String? name,
    String? url,
    Map<String, String>? headers,
    int? latencyMs,
    int? speedBps,
    bool? isTesting,
    bool? testSuccess,
    int? statusCode,
    int? probedBytes,
    String? probeKind,
    String? errorType,
    String? errorDetail,
  }) => CdnNode(
    index: index ?? this.index,
    name: name ?? this.name,
    url: url ?? this.url,
    headers: headers ?? this.headers,
    latencyMs: latencyMs ?? this.latencyMs,
    speedBps: speedBps ?? this.speedBps,
    isTesting: isTesting ?? this.isTesting,
    testSuccess: testSuccess ?? this.testSuccess,
    statusCode: statusCode ?? this.statusCode,
    probedBytes: probedBytes ?? this.probedBytes,
    probeKind: probeKind ?? this.probeKind,
    errorType: errorType ?? this.errorType,
    errorDetail: errorDetail ?? this.errorDetail,
  );
}
