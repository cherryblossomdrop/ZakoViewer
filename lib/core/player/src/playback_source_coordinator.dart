import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/models/library_models.dart';
import '../../../data/models/video_models.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'local_stream_proxy.dart';

/// Resolved media target returned by [PlaybackSourceCoordinator].
@immutable
class ResolvedPlaybackSource {
  const ResolvedPlaybackSource({
    required this.uriOrPath,
    required this.isLocalFile,
    required this.selectedNode,
    this.headers = const {},
    this.usesProxy = false,
    this.candidateUrls = const [],
    this.resolvedDurationSeconds,
  });

  final String uriOrPath;
  final bool isLocalFile;
  final CdnNode? selectedNode;
  final Map<String, String> headers;
  final bool usesProxy;
  final List<String> candidateUrls;
  final double? resolvedDurationSeconds;
}

/// Coordinates local offline cache lookup, CDN node selection/probing, embed
/// stream resolution, and optional [LocalStreamProxy] registration.
class PlaybackSourceCoordinator {
  PlaybackSourceCoordinator({
    required this._readCompletedDownloads,
    required this._readSettings,
    required this._readCdnRouter,
    required this._readStreamProxy,
    this.javGuruResolver,
    this.onCandidateCountObserved,
    this.onCandidateNamesObserved,
  });

  static const String _cosAvReferer = 'https://api.cos-dkop.net/';

  final CompletedDownloadsIndex Function() _readCompletedDownloads;
  final AppSettingsState Function() _readSettings;
  final CdnSmartRouter Function() _readCdnRouter;
  final LocalStreamProxy Function() _readStreamProxy;
  final JavGuruStreamResolver? javGuruResolver;
  final void Function(int count)? onCandidateCountObserved;
  final void Function(String sourceId, List<String> names)? onCandidateNamesObserved;

  /// Collects unique valid HTTP stream URLs prioritizing `videoLines`, falling
  /// back to `mp4Lines` only when `videoLines` is empty.
  static List<String> collectCandidateUrls(VideoItem? video) {
    if (video == null) return const [];
    final sourceLines = video.videoLines.isNotEmpty
        ? video.videoLines
        : video.mp4Lines;
    final seen = <String>{};
    final result = <String>[];
    for (final raw in sourceLines) {
      final trimmed = raw.trim();
      if (isHttpUrl(trimmed) && seen.add(trimmed)) {
        result.add(trimmed);
      }
    }
    return result;
  }

  /// Collects unique named stream lines preserving `VideoStreamLine` metadata.
  static List<VideoStreamLine> collectCandidateLines(VideoItem? video) {
    if (video == null) return const [];
    if (video.namedLines.isNotEmpty) {
      final seen = <String>{};
      final lines = <VideoStreamLine>[];
      for (final line in video.namedLines) {
        final trimmedUrl = line.url.trim();
        if (isHttpUrl(trimmedUrl) && seen.add(trimmedUrl)) {
          final cleanName = line.name.trim().isNotEmpty
              ? line.name.trim()
              : '线路 ${lines.length + 1}';
          lines.add(VideoStreamLine(
            name: cleanName,
            url: trimmedUrl,
            headers: line.headers,
            isEmbed: line.isEmbed,
          ));
        }
      }
      if (lines.isNotEmpty) return lines;
    }

    final urls = collectCandidateUrls(video);
    final isJavGuru = video.sourceId == 'javguru';
    return [
      for (var i = 0; i < urls.length; i++)
        VideoStreamLine(
          name: '线路 ${i + 1}',
          url: urls[i],
          isEmbed: isJavGuru && !JavGuruStreamResolver.isDirectMediaUrl(urls[i]),
        ),
    ];
  }

  /// Resolves the best playable local file path or online stream URI.
  Future<ResolvedPlaybackSource?> resolve({
    required String videoId,
    String localPath = '',
    bool forceOnline = false,
    VideoItem? video,
    bool? useProxy,
    String? overrideCdnNode,
  }) async {
    if (!forceOnline) {
      final completed = _readCompletedDownloads()[videoId]?.savePath.trim() ?? '';
      final candidates = [
        if (localPath.trim().isNotEmpty) localPath.trim(),
        if (completed.isNotEmpty) completed,
      ];
      for (final candidate in candidates) {
        if (File(candidate).existsSync()) {
          return ResolvedPlaybackSource(
            uriOrPath: candidate,
            isLocalFile: true,
            selectedNode: null,
          );
        }
      }
    }

    final lines = collectCandidateLines(video);
    if (lines.isEmpty) return null;
    final settings = _readSettings();
    final sourceId = resolveVideoSourceId(
      video,
      videoId: videoId,
      fallbackActiveSourceId: settings.activeSourceId,
    );
    onCandidateNamesObserved?.call(sourceId, [for (final l in lines) l.name]);
    onCandidateCountObserved?.call(lines.length);

    final shouldUseProxy = useProxy ?? !settings.defaultEngine.contains('libmpv');
    final preferredNode = overrideCdnNode ?? settings.preferredNodeForSource(sourceId);
    final hasEmbedLines = lines.any((l) => l.isEmbed) ||
        (video?.sourceId == 'javguru' &&
            lines.any((l) => !JavGuruStreamResolver.isDirectMediaUrl(l.url)));

    if (hasEmbedLines && javGuruResolver != null) {
      return _resolveEmbedLines(
        videoId: videoId,
        lines: lines,
        preferredLabel: preferredNode,
        shouldUseProxy: shouldUseProxy,
      );
    }

    final urls = [for (final l in lines) l.url];
    final names = [for (final l in lines) l.name];
    final defaultHeaders = <String, String>{
      'User-Agent': kDefaultNetworkUserAgent,
      'Referer': _cosAvReferer,
    };
    final headersList = [
      for (final l in lines)
        Map<String, String>.unmodifiable({...defaultHeaders, ...l.headers}),
    ];

    final CdnNode selectedNode;
    if (overrideCdnNode == null && settings.autoCdnRoute) {
      selectedNode = await _readCdnRouter().selectFastestForStartup(
        urls,
        names: names,
        lineHeaders: headersList,
      );
    } else {
      selectedNode = _selectPreferredNode(
        lines,
        preferredNode,
        headersList: headersList,
      );
    }

    final orderedUrls = <String>[
      selectedNode.url,
      for (final url in urls)
        if (url != selectedNode.url) url,
    ];
    final headers = Map<String, String>.unmodifiable({
      ...defaultHeaders,
      ...selectedNode.headers,
    });

    return _finalizeOnlineSource(
      videoId: videoId,
      selectedNode: selectedNode,
      orderedUrls: orderedUrls,
      headers: headers,
      shouldUseProxy: shouldUseProxy,
    );
  }

  Future<({int idx, VideoStreamLine line, ResolvedStreamResult resolved})?>
  _resolveEmbedWave(List<VideoStreamLine> lines, List<int> wave) async {
    final waveToken = CancelToken();
    final winner = Completer<({int idx, VideoStreamLine line, ResolvedStreamResult resolved})?>();
    final timers = <Timer>[];
    var remaining = wave.length;

    void finish(int idx, VideoStreamLine line, ResolvedStreamResult? resolved) {
      if (resolved != null && !winner.isCompleted) {
        winner.complete((idx: idx, line: line, resolved: resolved));
        if (!waveToken.isCancelled) waveToken.cancel('embed wave won');
        for (final t in timers) {
          t.cancel();
        }
        return;
      }
      remaining--;
      if (remaining == 0 && !winner.isCompleted) winner.complete(null);
    }

    Future<void> launch(int idx) async {
      final line = lines[idx];
      if (winner.isCompleted || waveToken.isCancelled) {
        finish(idx, line, null);
        return;
      }
      ResolvedStreamResult? resolved;
      try {
        resolved = (!line.isEmbed && JavGuruStreamResolver.isDirectMediaUrl(line.url))
            ? (
                url: line.url,
                headers: Map<String, String>.unmodifiable({
                  'User-Agent': kDefaultNetworkUserAgent,
                  ...line.headers,
                }),
              )
            : await javGuruResolver!.resolve(line, cancelToken: waveToken);
      } catch (_) {
        resolved = null;
      }
      finish(idx, line, resolved);
    }

    for (var i = 0; i < wave.length; i++) {
      final idx = wave[i];
      if (i == 0) {
        unawaited(launch(idx));
      } else {
        timers.add(Timer(Duration(milliseconds: 150 * i), () => unawaited(launch(idx))));
      }
    }

    final result = await winner.future;
    for (final t in timers) {
      t.cancel();
    }
    if (!waveToken.isCancelled) waveToken.cancel('wave finished');
    return result;
  }

  Future<ResolvedPlaybackSource?> _resolveEmbedLines({
    required String videoId,
    required List<VideoStreamLine> lines,
    required String preferredLabel,
    required bool shouldUseProxy,
  }) async {
    final normalizedPref = preferredLabel.trim();
    final prefIdx = lines.indexWhere(
      (l) => l.name == normalizedPref || l.url == normalizedPref,
    );
    final orderedIndices = <int>[
      if (prefIdx >= 0) prefIdx,
      for (var i = 0; i < lines.length; i++)
        if (i != prefIdx) i,
    ];

    for (var start = 0; start < orderedIndices.length; start += 3) {
      final wave = orderedIndices.sublist(
        start,
        math.min(start + 3, orderedIndices.length),
      );
      final won = await _resolveEmbedWave(lines, wave);
      if (won == null) continue;

      final selectedNode = CdnNode(
        index: won.idx,
        name: won.line.name,
        url: won.resolved.url,
        headers: won.resolved.headers,
        testSuccess: true,
      );
      _readCdnRouter().selectNode(selectedNode);

      final orderedUrls = <String>[
        won.resolved.url,
        for (final other in lines)
          if (other.url != won.line.url &&
              !other.isEmbed &&
              JavGuruStreamResolver.isDirectMediaUrl(other.url))
            other.url,
      ];
      return _finalizeOnlineSource(
        videoId: videoId,
        selectedNode: selectedNode,
        orderedUrls: orderedUrls,
        headers: won.resolved.headers,
        shouldUseProxy: shouldUseProxy,
        resolvedDurationSeconds:
            javGuruResolver!.lookupCachedDurationSeconds(won.line.url),
      );
    }
    return null;
  }

  Future<ResolvedPlaybackSource> _finalizeOnlineSource({
    required String videoId,
    required CdnNode selectedNode,
    required List<String> orderedUrls,
    required Map<String, String> headers,
    required bool shouldUseProxy,
    double? resolvedDurationSeconds,
  }) async {
    if (shouldUseProxy) {
      final proxyUri = await _readStreamProxy().registerSession(
        videoId: videoId,
        cdnUrls: orderedUrls,
        headers: headers,
      );
      return ResolvedPlaybackSource(
        uriOrPath: proxyUri.toString(),
        isLocalFile: false,
        selectedNode: selectedNode,
        headers: headers,
        usesProxy: true,
        candidateUrls: orderedUrls,
        resolvedDurationSeconds: resolvedDurationSeconds,
      );
    }
    return ResolvedPlaybackSource(
      uriOrPath: selectedNode.url,
      isLocalFile: false,
      selectedNode: selectedNode,
      headers: headers,
      usesProxy: false,
      candidateUrls: orderedUrls,
      resolvedDurationSeconds: resolvedDurationSeconds,
    );
  }

  CdnNode _selectPreferredNode(
    List<VideoStreamLine> lines,
    String preferredLabel, {
    required List<Map<String, String>> headersList,
  }) {
    final normalized = preferredLabel.trim();
    for (var i = 0; i < lines.length; i++) {
      if (normalized == lines[i].name || normalized == lines[i].url) {
        return CdnNode(
          index: i,
          name: lines[i].name,
          url: lines[i].url,
          headers: headersList[i],
        );
      }
    }
    return CdnNode(
      index: 0,
      name: lines.first.name,
      url: lines.first.url,
      headers: headersList.first,
    );
  }
}

/// Lazily creates [PlaybackSourceCoordinator] reading live Riverpod dependencies.
final playbackSourceCoordinatorProvider = Provider<PlaybackSourceCoordinator>((
  ref,
) {
  final clients = ref.watch(networkClientsProvider);
  final logs = ref.read(logsProvider.notifier);
  final resolver = JavGuruStreamResolver(
    dio: clients.apiDio,
    clearanceReader: () {
      final s = ref.read(settingsProvider);
      return (
        cookie: s.sourceCookies['javguru'] ?? '',
        userAgent: s.sourceUserAgents['javguru'] ?? '',
      );
    },
    onLog: (level, tag, message) => logs.appendLog(level.label, tag, message),
  );
  return PlaybackSourceCoordinator(
    readCompletedDownloads: () => ref.read(completedDownloadsProvider),
    readSettings: () => ref.read(settingsProvider),
    readCdnRouter: () => ref.read(cdnSmartRouterProvider),
    readStreamProxy: () => ref.read(localStreamProxyProvider),
    javGuruResolver: resolver,
    onCandidateNamesObserved: (sourceId, names) => ref
        .read(sourceLineCacheProvider.notifier)
        .recordLines(sourceId, names),
  );
});
