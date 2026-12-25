import 'package:flutter/foundation.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

/// Resolved media target returned by the playback source coordinator.
@immutable
class ResolvedPlaybackSource {
  const ResolvedPlaybackSource({
    required this.uriOrPath,
    required this.isLocalFile,
    required this.selectedNode,
    this.headers = const {},
    this.usesProxy = false,
    this.proxyReason = '',
    this.candidateUrls = const [],
    this.resolvedDurationSeconds,
    this.qualities = const [],
    this.capabilities = const StreamLineCapabilities(),
    this.estimatedBytes,
  });

  final String uriOrPath;
  final bool isLocalFile;
  final CdnNode? selectedNode;
  final Map<String, String> headers;
  final bool usesProxy;
  final String proxyReason;
  final List<String> candidateUrls;
  final double? resolvedDurationSeconds;
  final List<StreamQualityOption> qualities;
  final StreamLineCapabilities capabilities;
  final int? estimatedBytes;

  ResolvedPlaybackSource copyWith({
    String? uriOrPath,
    bool? isLocalFile,
    CdnNode? selectedNode,
    Map<String, String>? headers,
    bool? usesProxy,
    String? proxyReason,
    List<String>? candidateUrls,
    double? resolvedDurationSeconds,
    List<StreamQualityOption>? qualities,
    StreamLineCapabilities? capabilities,
    int? estimatedBytes,
  }) => ResolvedPlaybackSource(
    uriOrPath: uriOrPath ?? this.uriOrPath,
    isLocalFile: isLocalFile ?? this.isLocalFile,
    selectedNode: selectedNode ?? this.selectedNode,
    headers: headers ?? this.headers,
    usesProxy: usesProxy ?? this.usesProxy,
    proxyReason: proxyReason ?? this.proxyReason,
    candidateUrls: candidateUrls ?? this.candidateUrls,
    resolvedDurationSeconds: resolvedDurationSeconds ?? this.resolvedDurationSeconds,
    qualities: qualities ?? this.qualities,
    capabilities: capabilities ?? this.capabilities,
    estimatedBytes: estimatedBytes ?? this.estimatedBytes,
  );
}
