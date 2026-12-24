import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'download_runtime_helpers.dart';

/// Resolved download options and estimated byte size for a [VideoItem].
@immutable
class DownloadProbeResult {
  const DownloadProbeResult({
    required this.supportsQualitySelection,
    this.qualities = const [],
    this.resolvedUrl,
    this.headers = const {},
    this.estimatedBytes,
    this.resolvedVideo,
  });

  final bool supportsQualitySelection;
  final List<StreamQualityOption> qualities;
  final String? resolvedUrl;
  final Map<String, String> headers;
  final int? estimatedBytes;
  final VideoItem? resolvedVideo;

  List<StreamQualityOption> get concreteQualities =>
      List.unmodifiable([for (final q in qualities) if (!q.isAuto) q]);
}

final RegExp _kQualityDigitsRe = RegExp(r'(\d+)');

/// Matches a persisted [targetQuality] label (e.g. `720P`) against concrete
/// quality variants returned by a freshly resolved [StreamLineResolver] result.
StreamQualityOption? selectQualityOptionFromResolved(
  ResolvedStreamResult resolved,
  String targetQuality,
) {
  final concrete = [for (final q in resolved.qualities) if (!q.isAuto) q];
  if (concrete.isEmpty) return null;

  final normalized = targetQuality.trim().toUpperCase();
  if (normalized.isEmpty) return concrete.first;

  for (final q in concrete) {
    if (q.label.trim().toUpperCase() == normalized ||
        q.id.trim().toUpperCase() == normalized) {
      return q;
    }
  }

  final digitsMatch = _kQualityDigitsRe.firstMatch(normalized);
  final targetHeight =
      digitsMatch != null ? int.tryParse(digitsMatch.group(1)!) : null;
  if (targetHeight != null) {
    for (final q in concrete) {
      if (q.height == targetHeight) return q;
    }
    StreamQualityOption? nearest;
    var bestDiff = 1 << 30;
    for (final q in concrete) {
      final h = q.height;
      if (h == null) continue;
      final diff = (h - targetHeight).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        nearest = q;
      }
    }
    if (nearest != null) return nearest;
  }

  return concrete.first;
}

/// Convenience wrapper returning only the matched quality URL.
String? selectQualityUrlFromResolved(
  ResolvedStreamResult resolved,
  String targetQuality,
) => selectQualityOptionFromResolved(resolved, targetQuality)?.url;

/// Source-agnostic download probe service delegating quality discovery and
/// byte-size estimation strictly through [VideoDataSource] contracts.
class DownloadProbeService {
  DownloadProbeService(
    this._ref, {
    @visibleForTesting this.allowLoopbackForTest = false,
  });

  final Ref _ref;
  final bool allowLoopbackForTest;

  Dio? _resolveProbeDio(VideoDataSource? source) {
    if (source?.probeDio != null) return source!.probeDio;
    return _ref.read(liveNetworkModeProvider)
        ? _ref.read(networkClientsProvider).speedTestDio
        : null;
  }

  VideoDataSource? resolveDataSource(VideoItem video) {
    final registry = _ref.read(dataSourceRegistryProvider);
    final owned = registry.resolveForVideoId(video.id);
    if (owned != null) return owned;
    final explicitId = video.sourceId.trim();
    if (explicitId.isNotEmpty) {
      final byId = registry.findById(explicitId);
      if (byId != null) return byId;
    }
    final activeId = _ref.read(settingsProvider).activeSourceId;
    return registry.findById(activeId);
  }

  bool supportsQualitySelectionFor(VideoItem video) =>
      resolveDataSource(video)?.supportsQualitySelection ?? false;

  /// Collects unique candidate stream lines from [video.lines].
  static List<VideoStreamLine> collectCandidateLines(VideoItem video) {
    final lines = <VideoStreamLine>[];
    final seen = <String>{};
    for (final line in video.lines) {
      final u = line.url.trim();
      if (u.isEmpty || !seen.add(u)) continue;
      lines.add(line);
    }
    return lines;
  }

  Future<DownloadProbeResult> probeForDownload({
    required VideoItem video,
    List<StreamQualityOption> preResolvedQualities = const [],
    String? preResolvedUrl,
    Map<String, String> preResolvedHeaders = const {},
    int? preResolvedEstimatedBytes,
    CancelToken? cancelToken,
  }) async {
    final source = resolveDataSource(video);
    final supportsQuality = source?.supportsQualitySelection ?? false;
    final settings = _ref.read(settingsProvider);
    final effectiveSourceId = source?.id ??
        (video.sourceId.trim().isNotEmpty
            ? video.sourceId.trim()
            : settings.activeSourceId);
    final parsedDur = parsePlaybackDurationSeconds(video.duration);
    final durationSeconds = parsedDur > 0 ? parsedDur : null;

    final baseHeaders = <String, String>{};
    final cookie = settings.sourceCookies[effectiveSourceId] ?? '';
    if (cookie.isNotEmpty) baseHeaders['Cookie'] = cookie;
    final ua = settings.sourceUserAgents[effectiveSourceId] ?? '';
    if (ua.isNotEmpty) baseHeaders['User-Agent'] = ua;
    if (source != null) {
      for (final e in source.defaultStreamHeaders.entries) {
        baseHeaders.putIfAbsent(e.key, () => e.value);
      }
    }

    final preConcrete = [
      for (final q in preResolvedQualities)
        if (!q.isAuto) q,
    ];
    if (supportsQuality && preConcrete.length > 1) {
      final merged = Map<String, String>.unmodifiable({
        ...baseHeaders,
        ...preResolvedHeaders,
      });
      return DownloadProbeResult(
        supportsQualitySelection: true,
        qualities: preResolvedQualities,
        resolvedUrl: preConcrete.first.url,
        headers: merged,
        estimatedBytes:
            preConcrete.first.estimatedBytes ?? preResolvedEstimatedBytes,
      );
    }

    if (preResolvedUrl != null && isHttpUrl(preResolvedUrl)) {
      final merged = Map<String, String>.unmodifiable({
        ...baseHeaders,
        ...preResolvedHeaders,
      });
      final expanded = await expandMasterM3u8IfNeeded(
        resolved: ResolvedStreamResult(
          url: preResolvedUrl,
          headers: merged,
          estimatedBytes: preResolvedEstimatedBytes,
        ),
        dio: _resolveProbeDio(source),
        headers: merged,
        durationSeconds: durationSeconds,
        cancelToken: cancelToken,
        allowLoopbackForTest: allowLoopbackForTest,
      );
      final expandedConcrete = [
        for (final q in expanded.qualities)
          if (!q.isAuto) q,
      ];
      if (expandedConcrete.length > 1) {
        return DownloadProbeResult(
          supportsQualitySelection: true,
          qualities: expanded.qualities,
          resolvedUrl: expandedConcrete.first.url,
          headers: merged,
          estimatedBytes:
              expandedConcrete.first.estimatedBytes ?? expanded.estimatedBytes,
        );
      }
      final est = preResolvedEstimatedBytes ??
          expanded.estimatedBytes ??
          await source?.estimateStreamBytes(
            url: preResolvedUrl,
            headers: merged,
            durationSeconds: durationSeconds,
            cancelToken: cancelToken,
          );
      return DownloadProbeResult(
        supportsQualitySelection: false,
        resolvedUrl: preResolvedUrl,
        headers: merged,
        estimatedBytes: est,
      );
    }

    var effectiveVideo = video;
    var lines = collectCandidateLines(effectiveVideo);
    if (lines.isEmpty && source != null && _ref.read(liveNetworkModeProvider)) {
      try {
        final detail = await source.getDetail(
          video.id,
          cancelToken: cancelToken,
        );
        if (detail != null) {
          effectiveVideo = detail;
          lines = collectCandidateLines(detail);
        }
      } catch (_) {}
    }
    if (lines.isEmpty) {
      return DownloadProbeResult(
        supportsQualitySelection: supportsQuality,
        resolvedVideo: effectiveVideo,
      );
    }

    final preferred = settings.preferredNodeForSource(effectiveSourceId).trim();
    final ordered = <VideoStreamLine>[
      for (final l in lines)
        if (l.name == preferred || l.url == preferred) l,
      for (final l in lines)
        if (l.name != preferred && l.url != preferred) l,
    ];

    final resolver = source?.streamResolver;
    if (resolver != null) {
      final outcome = await resolveStreamLineFastWin(
        lines: ordered,
        resolver: resolver,
        durationSeconds: durationSeconds,
        cancelToken: cancelToken,
      );
      final won = outcome.stream;
      if (won != null) {
        final merged = Map<String, String>.unmodifiable({
          ...baseHeaders,
          ...won.resolved.headers,
        });
        final resolved = await expandMasterM3u8IfNeeded(
          resolved: won.resolved,
          dio: _resolveProbeDio(source),
          headers: merged,
          durationSeconds: durationSeconds,
          cancelToken: cancelToken,
          allowLoopbackForTest: allowLoopbackForTest,
        );
        final concrete = [
          for (final q in resolved.qualities)
            if (!q.isAuto) q,
        ];
        if (concrete.length > 1) {
          final firstHeaders = Map<String, String>.unmodifiable({
            ...merged,
            ...concrete.first.headers,
          });
          final firstEst = concrete.first.estimatedBytes ??
              resolved.estimatedBytes ??
              await source?.estimateStreamBytes(
                url: concrete.first.url,
                headers: firstHeaders,
                durationSeconds: durationSeconds,
                cancelToken: cancelToken,
              );
          return DownloadProbeResult(
            supportsQualitySelection: true,
            qualities: resolved.qualities,
            resolvedUrl: concrete.first.url,
            headers: firstHeaders,
            estimatedBytes: firstEst,
            resolvedVideo: effectiveVideo,
          );
        }
        final singleHeaders = concrete.length == 1
            ? Map<String, String>.unmodifiable({
                ...merged,
                ...concrete.first.headers,
              })
            : merged;
        final singleUrl = concrete.length == 1
            ? concrete.first.url
            : resolved.url;
        final est = (concrete.length == 1 ? concrete.first.estimatedBytes : null) ??
            resolved.estimatedBytes ??
            await source?.estimateStreamBytes(
              url: singleUrl,
              headers: singleHeaders,
              durationSeconds: durationSeconds,
              cancelToken: cancelToken,
            );
        return DownloadProbeResult(
          supportsQualitySelection: false,
          qualities: resolved.qualities,
          resolvedUrl: singleUrl,
          headers: singleHeaders,
          estimatedBytes: est,
          resolvedVideo: effectiveVideo,
        );
      }
    }

    final directLine = ordered
        .where((l) => isHttpUrl(l.url) && (l.isDirect || isDirectMediaUrl(l.url)))
        .firstOrNull;
    if (directLine == null) {
      return DownloadProbeResult(
        supportsQualitySelection: false,
        resolvedVideo: effectiveVideo,
      );
    }
    final directHeaders = Map<String, String>.unmodifiable({
      ...baseHeaders,
      ...directLine.headers,
    });
    final est = await source?.estimateStreamBytes(
      url: directLine.url,
      headers: directHeaders,
      durationSeconds: durationSeconds,
      cancelToken: cancelToken,
    );
    return DownloadProbeResult(
      supportsQualitySelection: false,
      resolvedUrl: directLine.url,
      headers: directHeaders,
      estimatedBytes: est,
      resolvedVideo: effectiveVideo,
    );
  }
}

final downloadProbeServiceProvider = Provider<DownloadProbeService>(
  DownloadProbeService.new,
);
