import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'local_hls_proxy_helper.dart';
import 'local_stream_proxy.dart';
import 'player_security_guard.dart';

/// Resolved media target returned by [PlaybackSourceCoordinator].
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

/// Coordinates local offline cache lookup, CDN node selection/probing, embed
/// stream resolution, and optional [LocalStreamProxy] registration.
class PlaybackSourceCoordinator {
  PlaybackSourceCoordinator({
    required this._readCompletedDownloads,
    required this._readSettings,
    required this._readCdnRouter,
    required this._readStreamProxy,
    this.readSupportedEngines,
    this.streamResolver,
    this.readStreamResolver,
    this.readDefaultStreamHeaders,
    this.resolveEquivalentVideoIds,
    this.onCandidateCountObserved,
    this.onCandidateNamesObserved,
    this.onLog,
    this.probeDio,
    @visibleForTesting this.allowLoopbackForTest = false,
  });

  final CompletedDownloadsIndex Function() _readCompletedDownloads;
  final AppSettingsState Function() _readSettings;
  final CdnSmartRouter Function() _readCdnRouter;
  final LocalStreamProxy Function() _readStreamProxy;
  final List<String> Function()? readSupportedEngines;
  final StreamLineResolver? streamResolver;

  bool _isEffectiveSystemEngine(AppSettingsState settings) {
    final supported = readSupportedEngines?.call();
    final effective = supported != null
        ? normalizePlayerEngineForPlatform(settings.defaultEngine, supported)
        : settings.defaultEngine;
    return isSystemPlayerEngine(effective);
  }
  final StreamLineResolver? Function(String sourceId)? readStreamResolver;
  final Map<String, String> Function(String sourceId)? readDefaultStreamHeaders;
  final Set<String> Function(Iterable<String> ids, {String sourceId})?
      resolveEquivalentVideoIds;
  final void Function(int count)? onCandidateCountObserved;
  final void Function(String sourceId, List<String> names)? onCandidateNamesObserved;
  final void Function(ZakoLogLevel level, String tag, String message)? onLog;
  final Dio? probeDio;
  final bool allowLoopbackForTest;

  /// Returns the stream line resolver associated with [sourceId], if any.
  StreamLineResolver? resolverForSource(String sourceId) =>
      readStreamResolver?.call(sourceId) ?? streamResolver;

  /// Collects unique valid HTTP stream URLs prioritizing `videoLines`, falling
  /// back to `mp4Lines` only when `videoLines` is empty.
  static List<String> collectCandidateUrls(VideoItem? video) =>
      collectCandidateStreamUrls(video);

  /// Collects unique named stream lines preserving `VideoStreamLine` metadata.
  static List<VideoStreamLine> collectCandidateLines(
    VideoItem? video, {
    @visibleForTesting bool allowLoopbackForTest = false,
  }) =>
      collectCandidateStreamLines(
        video,
        allowLoopbackForTest: allowLoopbackForTest,
      );

  /// Resolves the best playable local file path or online stream URI.
  Future<ResolvedPlaybackSource?> resolve({
    required String videoId,
    String localPath = '',
    bool forceOnline = false,
    VideoItem? video,
    bool? useProxy,
    String? overrideCdnNode,
    Set<String> excludedLineNames = const {},
    Set<String> excludedLineUrls = const {},
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) return null;
    if (!forceOnline) {
      final completedIndex = _readCompletedDownloads();
      final canonicalId = video?.id.trim() ?? '';
      final resolvedSourceId = video?.sourceId.trim() ?? '';
      final baseIds = <String>{
        if (videoId.trim().isNotEmpty) videoId.trim(),
        if (canonicalId.isNotEmpty) canonicalId,
      };
      final equivalentIds = <String>{
        ...baseIds,
        ...?resolveEquivalentVideoIds?.call(baseIds, sourceId: resolvedSourceId),
        if (video != null)
          ...discoverOfflineAliasIdsForVideo(
            video: video,
            downloadTasks: completedIndex.byVideoId.values,
          ),
      };
      final candidates = <String>{
        if (localPath.trim().isNotEmpty) localPath.trim(),
        if ((completedIndex[videoId]?.savePath.trim() ?? '').isNotEmpty)
          completedIndex[videoId]!.savePath.trim(),
        if (canonicalId.isNotEmpty &&
            canonicalId != videoId &&
            (completedIndex[canonicalId]?.savePath.trim() ?? '').isNotEmpty)
          completedIndex[canonicalId]!.savePath.trim(),
        for (final eqId in equivalentIds)
          if ((completedIndex[eqId]?.savePath.trim() ?? '').isNotEmpty)
            completedIndex[eqId]!.savePath.trim(),
      };
      for (final candidate in candidates) {
        final isSafe = PlayerSecurityGuard.isSafeLocalFilePath(candidate);
        final exists = isSafe && File(candidate).existsSync();
        if (!exists) {
          // Honest diagnostics: a recorded offline file that is unsafe or
          // physically missing must not be silently skipped, otherwise the
          // failure later masquerades as an online line-resolution error.
          // Only the videoId and reason are logged (no local path).
          onLog?.call(
            ZakoLogLevel.warn,
            'PlaybackSource',
            'local candidate rejected: ${formatLogFields({'videoId': videoId, 'reason': isSafe ? 'local_file_missing' : 'unsafe_local_path'})}',
          );
          continue;
        }
        {
          String? matchedId;
          for (final eqId in equivalentIds) {
            if (completedIndex[eqId]?.savePath.trim() == candidate) {
              matchedId = eqId;
              break;
            }
          }
          final aliasMapped =
              completedIndex[videoId]?.savePath.trim() != candidate &&
              matchedId != null &&
              matchedId != videoId;
          onLog?.call(
            ZakoLogLevel.info,
            'PlaybackSource',
            'hit=local_file: ${formatLogFields({'videoId': videoId, if (aliasMapped) 'aliasMapped': '$videoId->$matchedId'})}',
          );
          return ResolvedPlaybackSource(
            uriOrPath: candidate, isLocalFile: true, selectedNode: null, proxyReason: 'local_file',
          );
        }
      }
    }

    final allLines = _filterLines(
      collectCandidateStreamLines(video, allowLoopbackForTest: allowLoopbackForTest),
    );
    final lines = [
      for (final l in allLines)
        if (!excludedLineNames.contains(l.name) &&
            !excludedLineUrls.contains(l.url))
          l,
    ];
    if (lines.isEmpty) {
      onLog?.call(
        ZakoLogLevel.warn,
        'PlaybackSource',
        'No playable lines: ${formatLogFields({'videoId': videoId, 'excluded': excludedLineNames.length + excludedLineUrls.length})}',
      );
      return null;
    }
    final settings = _readSettings();
    final sourceId = resolveVideoSourceId(video, videoId: videoId, fallbackActiveSourceId: settings.activeSourceId);
    onCandidateNamesObserved?.call(sourceId, [for (final l in allLines) l.name]);
    onCandidateCountObserved?.call(allLines.length);

    final isSystemEngine = _isEffectiveSystemEngine(settings);
    final preferProxyBySetting = useProxy ?? isSystemEngine;
    final baseProxyReason = useProxy != null
        ? (useProxy ? 'caller_forced_proxy' : 'caller_forced_direct')
        : (isSystemEngine ? 'system_engine_proxy' : 'libmpv_direct');
    final allowAutoHlsProxy = useProxy == null;
    final preferredNode = overrideCdnNode ?? settings.preferredNodeForSource(sourceId);
    final resolver = resolverForSource(sourceId);
    final parsedDuration = parsePlaybackDurationSeconds(video?.duration ?? '');
    final hintDurationSeconds = parsedDuration > 0 ? parsedDuration : null;
    if (resolver != null) {
      return _resolveEmbedLines(
        videoId: videoId, lines: lines, preferredLabel: preferredNode,
        shouldUseProxy: preferProxyBySetting, proxyReason: baseProxyReason,
        allowAutoHlsProxy: allowAutoHlsProxy,
        resolver: resolver, durationSeconds: hintDurationSeconds, cancelToken: cancelToken,
      );
    }

    final urls = [for (final l in lines) l.url];
    final names = [for (final l in lines) l.name];
    final sourceHeaders = readDefaultStreamHeaders?.call(sourceId) ?? const {};
    final defaultHeaders = <String, String>{
      'User-Agent': kDefaultNetworkUserAgent,
      ...sourceHeaders,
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
      if (cancelToken?.isCancelled == true) return null;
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
    final headers = sanitizeHttpHeaders({
      ...defaultHeaders,
      ...selectedNode.headers,
    });
    final expanded = (probeDio != null && isHlsStreamUrl(selectedNode.url))
        ? await expandMasterM3u8IfNeeded(
            resolved: ResolvedStreamResult(
              url: selectedNode.url,
              headers: headers,
            ),
            dio: probeDio,
            headers: headers,
            durationSeconds: hintDurationSeconds,
            cancelToken: cancelToken,
            allowLoopbackForTest: allowLoopbackForTest,
          )
        : null;

    return _finalizeOnlineSource(
      videoId: videoId, selectedNode: selectedNode, orderedUrls: orderedUrls,
      headers: headers, shouldUseProxy: preferProxyBySetting,
      proxyReason: baseProxyReason, allowAutoHlsProxy: allowAutoHlsProxy,
      qualities: expanded?.qualities ?? const [],
      capabilities: expanded?.capabilities ?? const StreamLineCapabilities(),
      estimatedBytes: expanded?.estimatedBytes,
    );
  }

  Future<({int idx, VideoStreamLine line, ResolvedStreamResult resolved})?>
  _resolveEmbedWave(
    List<VideoStreamLine> lines,
    List<int> wave,
    StreamLineResolver resolver, {
    int? durationSeconds,
    CancelToken? cancelToken,
    void Function()? onQuarantined,
  }) async {
    if (cancelToken?.isCancelled == true) return null;
    final waveToken = CancelToken();
    final winner = Completer<({int idx, VideoStreamLine line, ResolvedStreamResult resolved})?>();
    final timers = <Timer>[];
    var remaining = wave.length;

    void abortWave() {
      if (!waveToken.isCancelled) waveToken.cancel('parent cancelled');
      for (final t in timers) {
        t.cancel();
      }
      if (!winner.isCompleted) winner.complete(null);
    }

    if (cancelToken != null) {
      unawaited(cancelToken.whenCancel.then((_) => abortWave()));
    }

    void finish(int idx, VideoStreamLine line, ResolvedStreamResult? resolved) {
      if (resolved != null &&
          cancelToken?.isCancelled != true &&
          !winner.isCompleted) {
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
      if (winner.isCompleted ||
          waveToken.isCancelled ||
          cancelToken?.isCancelled == true) {
        finish(idx, line, null);
        return;
      }
      ResolvedStreamResult? resolved;
      try {
        resolved = await resolver.resolve(
          line,
          cancelToken: waveToken,
          durationSeconds: durationSeconds,
        );
      } catch (e) {
        if (isJsPluginQuarantineError(e)) {
          onQuarantined?.call();
          abortWave();
          return;
        }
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
    required String proxyReason,
    required bool allowAutoHlsProxy,
    required StreamLineResolver resolver,
    int? durationSeconds,
    CancelToken? cancelToken,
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
      if (cancelToken?.isCancelled == true) return null;
      final wave = orderedIndices.sublist(
        start,
        math.min(start + 3, orderedIndices.length),
      );
      var quarantined = false;
      final won = await _resolveEmbedWave(
        lines,
        wave,
        resolver,
        durationSeconds: durationSeconds,
        cancelToken: cancelToken,
        onQuarantined: () => quarantined = true,
      );
      if (cancelToken?.isCancelled == true || quarantined) return null;
      if (won == null) continue;
      final safeResolvedUrl = _tryValidateUrl(won.resolved.url);
      if (safeResolvedUrl == null) continue;
      final safeHeaders = _trySanitizeHeaders(won.resolved.headers);

      final selectedNode = CdnNode(
        index: won.idx,
        name: won.line.name,
        url: safeResolvedUrl,
        headers: safeHeaders,
        testSuccess: true,
      );
      _readCdnRouter().selectNode(selectedNode);

      final orderedUrls = <String>[
        safeResolvedUrl,
        for (final other in lines)
          if (other.url != won.line.url &&
              other.isDirect &&
              isDirectMediaUrl(other.url))
            other.url,
      ];
      final cachedDur = resolver.lookupCachedDurationSeconds(won.line.url);
      final effectiveDurationSec = (cachedDur != null && cachedDur > 0)
          ? cachedDur.round()
          : durationSeconds;
      final expanded = await expandMasterM3u8IfNeeded(
        resolved: won.resolved.copyWith(
          url: safeResolvedUrl,
          headers: safeHeaders,
        ),
        dio: probeDio,
        headers: safeHeaders,
        durationSeconds: effectiveDurationSec,
        cancelToken: cancelToken,
        allowLoopbackForTest: allowLoopbackForTest,
      );
      return _finalizeOnlineSource(
        videoId: videoId, selectedNode: selectedNode, orderedUrls: orderedUrls,
        headers: safeHeaders, shouldUseProxy: shouldUseProxy, proxyReason: proxyReason,
        allowAutoHlsProxy: allowAutoHlsProxy,
        resolvedDurationSeconds: cachedDur,
        qualities: expanded.qualities, capabilities: expanded.capabilities,
        estimatedBytes: expanded.estimatedBytes,
      );
    }
    return null;
  }

  /// Re-targets an active [currentSource] to a user-selected [quality] variant.
  Future<ResolvedPlaybackSource> buildQualityOverrideSource({
    required String videoId,
    required ResolvedPlaybackSource currentSource,
    required StreamQualityOption quality,
  }) async {
    final safeQualityUrl = JsNetworkGuard.validateDownstreamUrl(
      quality.url,
      allowLoopbackForTest: allowLoopbackForTest,
    ).toString();
    final safeHeaders = sanitizeHttpHeaders({
      ...currentSource.headers,
      ...quality.headers,
    });
    final orderedUrls = _validateOrderedUrls([
      safeQualityUrl,
      ...currentSource.candidateUrls,
    ]);
    final nextNode = currentSource.selectedNode != null
        ? CdnNode(
            index: currentSource.selectedNode!.index,
            name: currentSource.selectedNode!.name,
            url: safeQualityUrl,
            headers: safeHeaders,
            testSuccess: true,
          )
        : null;
    final forceSystemProxy =
        !currentSource.usesProxy && _isEffectiveSystemEngine(_readSettings());
    final autoHls = !currentSource.usesProxy &&
        !forceSystemProxy &&
        shouldEnableHlsProxy(url: safeQualityUrl, headers: safeHeaders);
    final useProxy = currentSource.usesProxy || forceSystemProxy || autoHls;
    final proxyReason = forceSystemProxy
        ? 'system_engine_proxy'
        : (autoHls ? 'hls_header_proxy' : currentSource.proxyReason);
    if (useProxy) {
      final proxyUri = await _readStreamProxy().registerSession(
        videoId: videoId,
        cdnUrls: orderedUrls,
        headers: safeHeaders,
        isHls: isHlsStreamUrl(safeQualityUrl),
      );
      return currentSource.copyWith(
        uriOrPath: proxyUri.toString(),
        selectedNode: nextNode,
        headers: safeHeaders,
        usesProxy: true,
        proxyReason: proxyReason,
        candidateUrls: orderedUrls,
        estimatedBytes: quality.estimatedBytes,
      );
    }
    return currentSource.copyWith(
      uriOrPath: safeQualityUrl,
      selectedNode: nextNode,
      headers: safeHeaders,
      candidateUrls: orderedUrls,
      estimatedBytes: quality.estimatedBytes,
    );
  }

  Future<ResolvedPlaybackSource> _finalizeOnlineSource({
    required String videoId, required CdnNode selectedNode, required List<String> orderedUrls,
    required Map<String, String> headers, required bool shouldUseProxy, required String proxyReason,
    bool allowAutoHlsProxy = true,
    double? resolvedDurationSeconds, List<StreamQualityOption> qualities = const [],
    StreamLineCapabilities capabilities = const StreamLineCapabilities(), int? estimatedBytes,
  }) async {
    final safeSelectedUrl = JsNetworkGuard.validateDownstreamUrl(selectedNode.url, allowLoopbackForTest: allowLoopbackForTest).toString();
    final safeHeaders = sanitizeHttpHeaders(headers);
    final safeUrls = _validateOrderedUrls([safeSelectedUrl, ...orderedUrls]);
    final safeNode = selectedNode.copyWith(url: safeSelectedUrl, headers: safeHeaders);
    final autoHls = !shouldUseProxy && allowAutoHlsProxy &&
        shouldEnableHlsProxy(url: safeSelectedUrl, headers: safeHeaders);
    final effectiveProxy = shouldUseProxy || autoHls;
    final effectiveReason = autoHls ? 'hls_header_proxy' : proxyReason;
    final uriOrPath = effectiveProxy
        ? (await _readStreamProxy().registerSession(
            videoId: videoId,
            cdnUrls: safeUrls,
            headers: safeHeaders,
            isHls: isHlsStreamUrl(safeSelectedUrl),
          )).toString()
        : safeSelectedUrl;
    return ResolvedPlaybackSource(
      uriOrPath: uriOrPath, isLocalFile: false, selectedNode: safeNode, headers: safeHeaders,
      usesProxy: effectiveProxy, proxyReason: effectiveReason, candidateUrls: safeUrls,
      resolvedDurationSeconds: resolvedDurationSeconds, qualities: qualities,
      capabilities: capabilities, estimatedBytes: estimatedBytes,
    );
  }

  List<VideoStreamLine> _filterLines(List<VideoStreamLine> lines) {
    final safe = <VideoStreamLine>[];
    for (final line in lines) {
      final validUrl = _tryValidateUrl(line.url);
      if (validUrl == null) continue;
      safe.add(VideoStreamLine(
        id: line.id,
        name: line.name,
        url: validUrl,
        headers: _trySanitizeHeaders(line.headers),
        isDirect: line.isDirect,
      ));
    }
    return safe;
  }

  List<String> _validateOrderedUrls(List<String> urls) {
    final seen = <String>{};
    final out = <String>[];
    for (final u in urls) {
      final valid = _tryValidateUrl(u);
      if (valid != null && seen.add(valid)) out.add(valid);
    }
    return out;
  }

  String? _tryValidateUrl(String raw) {
    try {
      return JsNetworkGuard.validateDownstreamUrl(
        raw,
        allowLoopbackForTest: allowLoopbackForTest,
      ).toString();
    } catch (_) {
      return null;
    }
  }

  Map<String, String> _trySanitizeHeaders(Map<String, String> headers) {
    try {
      return sanitizeHttpHeaders(headers);
    } catch (_) {
      return const {};
    }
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
  return PlaybackSourceCoordinator(
    readCompletedDownloads: () => ref.read(completedDownloadsProvider),
    readSettings: () => ref.read(settingsProvider),
    readCdnRouter: () => ref.read(cdnSmartRouterProvider),
    readStreamProxy: () => ref.read(localStreamProxyProvider),
    readSupportedEngines: () => ref.read(effectivePlayerEnginesProvider),
    readStreamResolver: (sourceId) =>
        ref.read(dataSourceRegistryProvider).findById(sourceId)?.streamResolver,
    readDefaultStreamHeaders: (sourceId) =>
        ref.read(dataSourceRegistryProvider).findById(sourceId)?.defaultStreamHeaders ??
        const {},
    resolveEquivalentVideoIds: (ids, {String sourceId = ''}) =>
        ref.read(videoIdAliasIndexProvider).expandAll(ids, sourceId: sourceId),
    onCandidateNamesObserved: (sourceId, names) => ref
        .read(sourceLineCacheProvider.notifier)
        .recordLines(sourceId, names),
    onLog: (level, tag, message) =>
        ref.read(logsProvider.notifier).appendLog(level.label, tag, message),
    probeDio: ref.read(networkClientsProvider).speedTestDio,
  );
});
