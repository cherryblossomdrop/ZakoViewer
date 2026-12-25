import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'download_candidate_refresh.dart';
import 'download_line_backoff.dart';
import 'download_resolve_diagnostics.dart';
import 'download_runtime_helpers.dart';

/// Owns the live-download launch chain for DownloadsStoreNotifier:
/// stream resolution, candidate-line failover/backoff, HLS 403 self-heal,
/// progress overlays, and epoch/cancel-token guarding. Queue state itself
/// stays in the notifier; this coordinator only drives launches against it
/// through the callbacks below.
class DownloadLaunchCoordinator {
  DownloadLaunchCoordinator({
    required this._ref,
    required this._liveOverlays,
    required this._lineBackoff,
    required this._updateTask,
    required this._onPendingChallenge,
    required this._resolveTaskSource,
  });

  final Ref _ref;
  final Map<String, DownloadLiveOverlay> _liveOverlays;
  final DownloadLineBackoffTracker _lineBackoff;
  final void Function(
    String videoId,
    DownloadTask Function(DownloadTask) transform, {
    bool persist,
  })
  _updateTask;
  final void Function(DownloadPendingChallenge challenge) _onPendingChallenge;
  final VideoDataSource? Function(String videoId, String persistedSourceId)
  _resolveTaskSource;

  final Map<String, int> _launchEpochs = {};
  final Map<String, CancelToken> _resolveTokens = {};
  // Launch epochs cancelled by a user pause whose download may still finish
  // merging/renaming on disk; their late completion must win over the
  // paused state instead of being dropped as a stale epoch. Deleting the
  // task clears the allowance so a removed task is never resurrected.
  final Map<String, Set<int>> _lateCompletionEpochs = {};
  int _challengeSeq = 0;

  /// Cancels every in-flight resolution; called when the notifier disposes.
  void dispose() {
    for (final token in _resolveTokens.values) {
      if (!token.isCancelled) token.cancel('Notifier disposed');
    }
    _resolveTokens.clear();
    _launchEpochs.clear();
    _lateCompletionEpochs.clear();
  }

  void cancelPendingResolve(String videoId, {bool allowLateCompletion = false}) {
    final currentEpoch = _launchEpochs[videoId];
    if (allowLateCompletion && currentEpoch != null) {
      (_lateCompletionEpochs[videoId] ??= <int>{}).add(currentEpoch);
    } else if (!allowLateCompletion) {
      _lateCompletionEpochs.remove(videoId);
    }
    _launchEpochs[videoId] = (_launchEpochs[videoId] ?? 0) + 1;
    final token = _resolveTokens.remove(videoId);
    if (token != null && !token.isCancelled) {
      token.cancel('Download paused or removed');
      _ref.read(logsProvider.notifier).info('DownloadsStore', formatDownloadTransitionLog('cancel', videoId: videoId, extra: const {'reason': 'paused_or_removed'}));
    }
  }

  void launch(
    DownloadTask task,
    File outputFile, {
    bool forceRefreshStream = false,
    String? initialSelectedUrl,
    Map<String, String> initialHeaders = const {},
  }) {
    unawaited(
      _launchAsync(
        task,
        outputFile,
        forceRefreshStream: forceRefreshStream,
        initialSelectedUrl: initialSelectedUrl,
        initialHeaders: initialHeaders,
      ),
    );
  }

  Future<void> _launchAsync(
    DownloadTask task, File outputFile, {
    bool forceRefreshStream = false, String? initialSelectedUrl,
    Map<String, String> initialHeaders = const {},
  }) async {
    final epoch = (_launchEpochs[task.videoId] ?? 0) + 1;
    _launchEpochs[task.videoId] = epoch;
    final prevToken = _resolveTokens.remove(task.videoId);
    if (prevToken != null && !prevToken.isCancelled) {
      prevToken.cancel('Superseded by newer download launch');
    }
    final resolveToken = CancelToken();
    _resolveTokens[task.videoId] = resolveToken;

    final logs = _ref.read(logsProvider.notifier);
    final downloader = _ref.read(multiNodeDownloaderProvider);
    final settings = _ref.read(settingsProvider);
    final source = _resolveTaskSource(task.videoId, task.sourceId);
    final effectiveSourceId = source?.id ?? task.sourceId.trim();
    final baseHeaders = buildSourceBaseHeaders(
      settings: settings,
      sourceId: effectiveSourceId,
      source: source,
    );

    final resolver = source?.streamResolver;
    final parsedDur = parsePlaybackDurationSeconds(task.duration);
    final durationHint = parsedDur > 0 ? parsedDur : null;
    final preferredNode = settings.preferredNodeForSource(effectiveSourceId);
    var currentTask = task;
    var currentCdnUrls = task.cdnUrls;
    var currentOrderedLines = buildOrderedCandidateLines(
      currentCdnUrls,
      preferredNode: preferredNode,
    );
    var currentDirectNonHls = <String>[
      for (final u in currentCdnUrls)
        if (isDirectMediaUrl(u) && !u.toLowerCase().contains('.m3u8')) u,
    ];
    var candidateDetailRefreshed = false;
    var failoverSwitchesUsed = 0;
    var hlsSingleLineRefreshCount = 0;

    void setOverlayStage(
      DownloadTaskPhase phase, String speedLabel, {
      int speedBps = 0, int? downloadedBytes, int? totalBytes,
      double? progress, String? sizeLabel, String? lastLineName, bool persist = false,
    }) {
      final prev = _liveOverlays[task.videoId];
      final nextDownloaded = downloadedBytes ?? prev?.downloadedBytes ?? task.downloadedBytes;
      final nextTotal = totalBytes ?? prev?.totalBytes ?? task.totalBytes;
      final nextProgress = progress ?? prev?.progress ?? task.progress;
      final nextSize = sizeLabel ?? prev?.sizeLabel ?? task.sizeLabel;
      final nextLastLine = lastLineName ?? prev?.lastLineName ?? currentTask.lastLineName;
      _liveOverlays[task.videoId] = DownloadLiveOverlay(
        phase: phase, downloadedBytes: nextDownloaded, totalBytes: nextTotal,
        progress: nextProgress, speedBytesPerSec: speedBps,
        sizeLabel: nextSize, speedLabel: speedLabel, lastLineName: nextLastLine,
      );
      _updateTask(
        task.videoId,
        (t) => t.copyWith(
          phase: phase, speedBytesPerSec: speedBps, speedLabel: speedLabel,
          downloadedBytes: nextDownloaded, totalBytes: nextTotal,
          progress: nextProgress, sizeLabel: nextSize, lastLineName: nextLastLine,
          isPaused: false, status: 'DOWNLOADING', errorMessage: '', sourceId: effectiveSourceId,
        ),
        persist: persist,
      );
    }

    void applyRefreshedCandidateLines(List<VideoStreamLine> lines) {
      // Persist the adopted lines' URLs on the task, and keep the lines
      // themselves (new ids/headers) as the live candidates for the retry;
      // rebuilding candidates from URLs alone would restore id=URL and
      // re-enter the stale-candidate resolve loop.
      final urls = <String>{for (final l in lines) l.url}.toList();
      currentCdnUrls = urls;
      currentTask = currentTask.copyWith(cdnUrls: urls, clearLastLineName: true);
      currentOrderedLines = orderCandidateLinesByPreferredNode(lines, preferredNode: preferredNode);
      currentDirectNonHls = [for (final u in urls) if (isDirectMediaUrl(u) && !u.toLowerCase().contains('.m3u8')) u];
      _lineBackoff.clear(task.videoId);
      _updateTask(task.videoId, (t) => t.copyWith(cdnUrls: urls, clearLastLineName: true));
    }

    void failWithResolveSummary(StreamResolveFailureSummary failure) {
      _liveOverlays.remove(task.videoId);
      final update = buildStreamResolveFailureUpdate(
        task: currentTask, effectiveSourceId: effectiveSourceId,
        candidateCount: currentOrderedLines.length, failure: failure,
        nextChallengeSeq: failure.challenge != null ? ++_challengeSeq : 0,
      );
      logs.warn('DownloadsStore', update.logMessage);
      _updateTask(task.videoId, (_) => update.failedTask);
      final challenge = update.challenge;
      if (challenge != null) _onPendingChallenge(challenge);
    }

    bool isCurrentEpoch() =>
        _ref.mounted && _launchEpochs[task.videoId] == epoch && !resolveToken.isCancelled;

    try {
      // A previous launch may have finished renaming the validated file
      // while its completion was lost to a pause; never refetch that.
      final safeOutput = resolveSafeDownloadFile(outputFile, videoId: task.videoId);
      final alreadyBytes = recordedCompleteFileBytes(
        safeOutput,
        downloadedBytes: task.downloadedBytes,
        totalBytes: task.totalBytes,
      );
      if (alreadyBytes > 0) {
        _liveOverlays.remove(task.videoId);
        _lineBackoff.clear(task.videoId);
        _lateCompletionEpochs.remove(task.videoId);
        downloader.pauseDownload(task.videoId);
        cleanupCompletedDownloadArtifacts(safeOutput, videoId: task.videoId, onWarn: (m) => logs.warn('DownloadsStore', m));
        logs.info('DownloadsStore', 'Download already complete on disk, skipping fetch: ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'bytes': alreadyBytes, 'path': safeOutput.path})}');
        _updateTask(task.videoId, (t) => buildCompletedDownloadTask(t, filePath: safeOutput.path, bytes: alreadyBytes, sourceId: effectiveSourceId, lastLineName: t.lastLineName));
        return;
      }
      // Empty candidate lines (e.g. an old completed record whose lines
      // were never persisted) must be refreshed via getVideoDetail before
      // any start; launching with zero URLs only fails instantly in the
      // downloader. A refresh that yields nothing fails honestly here
      // instead of leaving a queued-forever task.
      final hasInitialUrl = !forceRefreshStream &&
          initialSelectedUrl != null && isHttpUrl(initialSelectedUrl);
      if (!hasInitialUrl && !currentCdnUrls.any(isHttpUrl)) {
        setOverlayStage(DownloadTaskPhase.resolving, '正在解析下载地址…');
        if (source == null) {
          failWithResolveSummary(classifyStreamResolveFailure(
            candidateCount: 0, errors: const []));
          return;
        }
        candidateDetailRefreshed = true;
        final detailRefresh = await refreshDownloadCandidateUrlsFromDetail(
          source: source, videoId: task.videoId,
          effectiveSourceId: effectiveSourceId,
          currentCdnUrls: currentCdnUrls, currentLines: currentOrderedLines,
          candidateCount: 0,
          reasonLabel: 'empty_candidates', cancelToken: resolveToken,
          isStillCurrent: isCurrentEpoch,
          onPersistLogInfo: (m) => logs.info('DownloadsStore', m),
          onPersistLogWarn: (m) => logs.warn('DownloadsStore', m),
          onPersistCandidateLines: applyRefreshedCandidateLines,
        );
        if (!isCurrentEpoch()) return;
        if (detailRefresh.terminalFailure != null) {
          failWithResolveSummary(detailRefresh.terminalFailure!);
          return;
        }
        if (!currentCdnUrls.any(isHttpUrl)) {
          failWithResolveSummary(classifyStreamResolveFailure(
            candidateCount: 0, errors: const []));
          return;
        }
      }
      for (var attempt = 0; attempt < 8; attempt++) {
        if (!isCurrentEpoch()) return;
        final useInitialUrl = attempt == 0 && !forceRefreshStream &&
            initialSelectedUrl != null && isHttpUrl(initialSelectedUrl);
        final effectiveForceRefresh = forceRefreshStream || attempt > 0;
        var effectiveUrls = currentCdnUrls;
        final attemptHeaders = Map<String, String>.from(baseHeaders);
        VideoStreamLine? selectedLine;
        final hasResumeAssets = currentTask.downloadedBytes > 0 ||
            (_liveOverlays[task.videoId]?.downloadedBytes ?? 0) > 0 ||
            hasDownloadedHlsSegments(outputFile, videoId: task.videoId);

        if (useInitialUrl) {
          effectiveUrls = [initialSelectedUrl];
          attemptHeaders.addAll(initialHeaders);
          selectedLine = findMatchingCandidateLine(currentOrderedLines, initialSelectedUrl);
        } else {
          final filtered = _lineBackoff.filterCandidates(task.videoId, currentOrderedLines);
          if (filtered.resetAll) {
            logs.info('DownloadsStore', 'All candidates were backed off, resetting exclusions: ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'candidates': currentOrderedLines.length})}');
          } else if (filtered.excluded.isNotEmpty) {
            logs.info('DownloadsStore', 'Skipping backed-off lines: ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'excludedLines': filtered.excluded.map((l) => l.name).join('|'), 'remainingCandidates': filtered.eligible.length})}');
          }
          final eligibleLines = filtered.eligible;
          final preferredResumeLine = selectPreferredResumeLine(hasResumeAssets: hasResumeAssets, lastLineName: currentTask.lastLineName, eligibleLines: eligibleLines);
          if (resolver != null && currentCdnUrls.isNotEmpty) {
            setOverlayStage(DownloadTaskPhase.resolving, '正在解析下载地址…');
            if (preferredResumeLine == null) {
              logs.info('DownloadsStore', 'Resolving stream: ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'candidates': eligibleLines.length, 'excluded': filtered.excluded.length, 'quality': task.quality, 'forceRefresh': effectiveForceRefresh})}');
            }
            final refreshed = await resolveDownloadStreamWithCandidateRefresh(
              source: source, videoId: task.videoId, effectiveSourceId: effectiveSourceId,
              currentCdnUrls: currentCdnUrls, orderedLines: eligibleLines,
              preferredNode: preferredNode, resolver: resolver, targetQuality: task.quality,
              forceRefresh: effectiveForceRefresh, alreadyRefreshed: candidateDetailRefreshed,
              durationSeconds: durationHint, cancelToken: resolveToken, isStillCurrent: isCurrentEpoch,
              onPersistLogInfo: (m) => logs.info('DownloadsStore', m),
              onPersistLogWarn: (m) => logs.warn('DownloadsStore', m),
              onPersistCandidateLines: applyRefreshedCandidateLines,
              preferredResumeLine: preferredResumeLine, backoff: _lineBackoff,
            );
            if (!isCurrentEpoch()) return;
            candidateDetailRefreshed = refreshed.candidateDetailRefreshed;
            final won = refreshed.outcome.stream;
            if (won == null) {
              final failure = refreshed.outcome.failure ??
                  classifyStreamResolveFailure(candidateCount: eligibleLines.length, errors: const []);
              if (filtered.excluded.isNotEmpty &&
                  failure.category != StreamResolveFailureCategory.challengeRequired &&
                  failure.category != StreamResolveFailureCategory.pluginQuarantined) {
                _lineBackoff.clear(task.videoId);
              }
              failWithResolveSummary(failure);
              return;
            }
            selectedLine = won.line;
            logs.info('DownloadsStore', 'Resolved stream in ${won.elapsedMs}ms: ${formatLogFields({'videoId': task.videoId, 'line': won.line.name, 'quality': task.quality, 'matchedQuality': won.matchedQuality})}');
            effectiveUrls = won.isDirectMp4
                ? [won.selectedUrl, for (final u in currentDirectNonHls) if (u != won.selectedUrl && !_lineBackoff.isUrlExcluded(task.videoId, u)) u]
                : [won.selectedUrl];
            attemptHeaders.addAll(won.resolved.headers);
            attemptHeaders.addAll(won.selectedHeaders);
          } else {
            if (preferredResumeLine != null) {
              logs.info('DownloadsStore', 'Resolving stream (preferring lastLine=${preferredResumeLine.name} for resume): ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'lastLine': preferredResumeLine.name, 'candidates': eligibleLines.length})}');
            }
            selectedLine = preferredResumeLine ?? eligibleLines.firstOrNull;
            effectiveUrls = preferredResumeLine != null ? [preferredResumeLine.url] : [for (final l in eligibleLines) l.url];
          }
        }

        if (!isCurrentEpoch()) return;
        // Hard guard: never hand the downloader an empty URL list.
        if (!effectiveUrls.any(isHttpUrl)) {
          failWithResolveSummary(classifyStreamResolveFailure(
            candidateCount: currentOrderedLines.length, errors: const []));
          return;
        }
        final firstUrl = effectiveUrls.firstOrNull ?? '';
        final streamKind = firstUrl.toLowerCase().contains('.m3u8') ? 'hls' : 'direct';
        setOverlayStage(
          DownloadTaskPhase.connecting,
          hasResumeAssets
              ? (streamKind == 'hls' ? '正在校验已下载分片…' : '正在校验已下载数据…')
              : '正在连接…',
        );
        logs.info('DownloadsStore', 'Starting download: ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'stream': streamKind, 'urls': effectiveUrls.length, 'line': selectedLine?.name ?? '', 'quality': task.quality, 'hasHeaders': attemptHeaders.isNotEmpty, 'headerKeys': attemptHeaders.keys.join('|')})}');

        final persistWatch = Stopwatch()..start();
        final startBytes = _liveOverlays[task.videoId]?.downloadedBytes ?? task.downloadedBytes;
        final activeLineName = selectedLine?.name.trim().isNotEmpty == true ? selectedLine!.name.trim() : null;
        var persistedLineName = currentTask.lastLineName;
        var lastPersistMs = 0;
        var lastPersistedBytes = startBytes;
        var hasEnteredDownloading = false;
        var completed = false;
        Object? downloadError;

        await downloader.startDownload(
          videoId: task.videoId, title: task.title, cdnUrls: effectiveUrls,
          outputFile: outputFile, threadCount: settings.downloadThreads.clamp(1, 32),
          sourceId: effectiveSourceId, headers: attemptHeaders,
          targetQuality: task.quality, durationSeconds: durationHint,
          initialEstimatedBytes: task.totalBytes > 0 ? task.totalBytes : 0,
          onOptimalThreadsDetected: (optimal) {
            if (!_ref.mounted || _launchEpochs[task.videoId] != epoch) return;
            _ref.read(settingsProvider.notifier).recordOptimalDownloadThreads(effectiveSourceId, optimal);
          },
        onProgress: (downloaded, total, speedBps, _) {
          if (!_ref.mounted || _launchEpochs[task.videoId] != epoch) return;
          var lineChanged = false;
          if (!hasEnteredDownloading && (speedBps > 0 || downloaded > startBytes)) {
            hasEnteredDownloading = true;
            _lineBackoff.clear(task.videoId);
            if (activeLineName != null && activeLineName != persistedLineName) {
              persistedLineName = activeLineName;
              currentTask = currentTask.copyWith(lastLineName: activeLineName);
              lineChanged = true;
            }
          }
          // Resumed bytes reported at plan-ready already prove verified
          // progress, so the task leaves the connecting state immediately
          // instead of waiting for the first newly fetched byte.
          final m = computeDownloadProgressMetrics(
            hasEnteredDownloading: hasEnteredDownloading || downloaded > 0,
            downloaded: downloaded, reportedTotal: total,
            fallbackTotal: _liveOverlays[task.videoId]?.totalBytes ?? task.totalBytes,
            speedBps: speedBps,
          );
          final nowMs = persistWatch.elapsedMilliseconds;
          final persistNow = lineChanged || (lastPersistMs == 0 && downloaded > 0) || (nowMs - lastPersistMs >= 1800) ||
              ((downloaded - lastPersistedBytes).abs() >= 2 * 1024 * 1024 && nowMs - lastPersistMs >= 1000);
          if (persistNow) {
            lastPersistMs = nowMs;
            lastPersistedBytes = downloaded;
          }
          setOverlayStage(m.phase, m.speedLabel, speedBps: m.speedBps, downloadedBytes: downloaded, totalBytes: m.totalBytes, progress: m.progress, sizeLabel: m.sizeLabel, lastLineName: persistedLineName, persist: persistNow);
        },
        onComplete: (file) {
          if (!_ref.mounted) return;
          final isCurrentEpoch = _launchEpochs[task.videoId] == epoch;
          final isLateCompletion =
              _lateCompletionEpochs[task.videoId]?.contains(epoch) ?? false;
          if (!isCurrentEpoch && !isLateCompletion) return;
          if (!file.existsSync() || file.lengthSync() <= 0) return;
          completed = true;
          _liveOverlays.remove(task.videoId);
          _lineBackoff.clear(task.videoId);
          _lateCompletionEpochs.remove(task.videoId);
          final bytes = file.lengthSync();
          logs.info('DownloadsStore', 'Download complete: ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'bytes': bytes, 'path': file.path, 'lateAfterPause': !isCurrentEpoch})}');
          _updateTask(task.videoId, (t) => t.isCompleted ? t : buildCompletedDownloadTask(t, filePath: file.path, bytes: bytes, sourceId: effectiveSourceId, lastLineName: activeLineName ?? persistedLineName));
          if (!isCurrentEpoch) {
            // A resume already started refetching what just landed complete;
            // stop that redundant launch without touching the completed task.
            cancelPendingResolve(task.videoId);
            downloader.pauseDownload(task.videoId);
          }
          // Normal and late-after-pause completions alike: clear any
          // cross-mode staging residuals next to the landed final file.
          cleanupCompletedDownloadArtifacts(file, videoId: task.videoId, onWarn: (m) => logs.warn('DownloadsStore', m));
        },
          onError: (error) => downloadError = error,
        );

        if (!isCurrentEpoch()) return;
        if (completed || downloadError == null) return;

        final error = downloadError!;
        if (error is CloudflareChallengeException || isJsPluginQuarantineError(error)) {
          failWithResolveSummary(classifyStreamResolveFailure(
            candidateCount: currentOrderedLines.length, errors: [error],
            challenge: error is CloudflareChallengeException ? error : null,
          ));
          return;
        }

        final decision = evaluateDownloadFailover(
          backoff: _lineBackoff, taskKey: task.videoId,
          allCandidates: currentOrderedLines, selectedLine: selectedLine,
          attemptedUrl: firstUrl, error: error, streamKind: streamKind,
          hasResolver: resolver != null, usedInitialUrl: useInitialUrl,
          failoverSwitchesUsed: failoverSwitchesUsed,
          hlsSingleLineRefreshCount: hlsSingleLineRefreshCount,
          canRefreshDetail: !candidateDetailRefreshed && source != null && resolver != null,
        );
        final reason = formatDownloadErrorReason(error);
        switch (decision.action) {
          case DownloadFailoverAction.switchCandidate:
            failoverSwitchesUsed++;
            logs.warn('DownloadsStore', 'Download line failed, excluding and switching: ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'excludedLine': decision.excludedLabel, 'reason': reason, 'remainingCandidates': decision.remainingCandidates, 'attempt': failoverSwitchesUsed, 'maxAttempts': decision.maxFailoverSwitches})}');
            continue;
          case DownloadFailoverAction.refreshSingleLineHls:
            hlsSingleLineRefreshCount++;
            _lineBackoff.clear(task.videoId);
            logs.warn('DownloadsStore', 'HLS 403 detected, refreshing stream: ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'quality': task.quality, 'attempt': hlsSingleLineRefreshCount})}');
            continue;
          case DownloadFailoverAction.refreshDetailCandidates:
            candidateDetailRefreshed = true;
            final detailRefresh = await refreshDownloadCandidateUrlsFromDetail(
              source: source!, videoId: task.videoId, effectiveSourceId: effectiveSourceId,
              currentCdnUrls: currentCdnUrls, currentLines: currentOrderedLines,
              candidateCount: currentOrderedLines.length,
              reasonLabel: reason, cancelToken: resolveToken, isStillCurrent: isCurrentEpoch,
              onPersistLogInfo: (m) => logs.info('DownloadsStore', m),
              onPersistLogWarn: (m) => logs.warn('DownloadsStore', m),
              onPersistCandidateLines: applyRefreshedCandidateLines,
            );
            if (!isCurrentEpoch()) return;
            if (detailRefresh.terminalFailure != null) {
              _lineBackoff.clear(task.videoId);
              failWithResolveSummary(detailRefresh.terminalFailure!);
              return;
            }
            if (detailRefresh.refreshedLines != null) {
              failoverSwitchesUsed = 0;
              hlsSingleLineRefreshCount = 0;
              continue;
            }
            _lineBackoff.clear(task.videoId);
          case DownloadFailoverAction.failExhausted:
            _lineBackoff.clear(task.videoId);
          case DownloadFailoverAction.failKeepBackoff:
          case DownloadFailoverAction.failNonRetryable:
            break;
        }

        _liveOverlays.remove(task.videoId);
        logs.error('DownloadsStore', 'Download failed: ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'reason': reason, 'excludedLine': decision.excludedLabel, 'remainingCandidates': decision.remainingCandidates, 'errorType': error.runtimeType, 'error': error})}');
        _updateTask(task.videoId, (t) => buildFailedDownloadTask(t, reason: reason, sourceId: effectiveSourceId));
        return;
      }
    } finally {
      if (identical(_resolveTokens[task.videoId], resolveToken)) {
        _resolveTokens.remove(task.videoId);
      }
    }
  }
}
