import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'download_candidate_refresh.dart';
import 'download_keep_alive_coordinator.dart';
import 'download_line_backoff.dart';
import 'download_resolve_diagnostics.dart';
import 'download_runtime_helpers.dart';
import 'library_repositories.dart';
import 'video_id_alias_index.dart';

/// Interactive download queue state.
@immutable
class DownloadsStoreState {
  const DownloadsStoreState({required this.tasks, this.pendingChallenge});

  final List<DownloadTask> tasks;
  final DownloadPendingChallenge? pendingChallenge;

  DownloadsStoreState copyWith({
    List<DownloadTask>? tasks,
    DownloadPendingChallenge? pendingChallenge,
    bool clearPendingChallenge = false,
  }) {
    return DownloadsStoreState(
      tasks: tasks ?? this.tasks,
      pendingChallenge: clearPendingChallenge
          ? null
          : (pendingChallenge ?? this.pendingChallenge),
    );
  }
}

/// Manages active, paused, and completed offline download tasks.
class DownloadsStoreNotifier extends Notifier<DownloadsStoreState> {
  final Map<String, int> _launchEpochs = {};
  final Map<String, CancelToken> _resolveTokens = {};
  final Map<String, DownloadLiveOverlay> _liveOverlays = {};
  final DownloadLineBackoffTracker _lineBackoff = DownloadLineBackoffTracker();
  int _challengeSeq = 0;

  @override
  DownloadsStoreState build() {
    final repo = ref.watch(downloadsRepositoryProvider);
    final keepAlive = ref.read(downloadKeepAliveCoordinatorProvider);
    final sub = repo.watchTasks()?.listen((tasks) {
      final merged = mergeDbTasksWithLiveOverlays(tasks, _liveOverlays);
      state = state.copyWith(tasks: merged);
      keepAlive.syncTasks(merged);
    });
    ref.onDispose(() {
      sub?.cancel();
      for (final token in _resolveTokens.values) {
        if (!token.isCancelled) token.cancel('Notifier disposed');
      }
      _resolveTokens.clear();
      _launchEpochs.clear();
      _liveOverlays.clear();
      _lineBackoff.clearAll();
      keepAlive.syncTasks(const []);
    });
    return DownloadsStoreState(tasks: repo.loadTasks());
  }

  void _syncKeepAlive(List<DownloadTask> tasks) {
    if (!ref.mounted) return;
    ref.read(downloadKeepAliveCoordinatorProvider).syncTasks(tasks);
  }

  VideoDataSource? _resolveTaskSource(String videoId, String persistedSourceId) =>
      resolveDownloadVideoSource(ref.read(dataSourceRegistryProvider), videoId, persistedSourceId);

  void _logInfo(String message) => ref.read(logsProvider.notifier).info('DownloadsStore', message);

  void _cancelPendingResolve(String videoId) {
    _launchEpochs[videoId] = (_launchEpochs[videoId] ?? 0) + 1;
    final token = _resolveTokens.remove(videoId);
    if (token != null && !token.isCancelled) {
      token.cancel('Download paused or removed');
      _logInfo(formatDownloadTransitionLog('cancel', videoId: videoId, extra: const {'reason': 'paused_or_removed'}));
    }
  }

  void _commit(List<DownloadTask> nextTasks) {
    state = state.copyWith(tasks: nextTasks);
    _syncKeepAlive(nextTasks);
    unawaited(ref.read(downloadsRepositoryProvider).saveTasks(nextTasks));
  }

  void _updateTask(String videoId, DownloadTask Function(DownloadTask) transform, {bool persist = true}) {
    final next = [for (final t in state.tasks) if (t.videoId == videoId) transform(t) else t];
    if (persist) {
      _commit(next);
    } else {
      state = state.copyWith(tasks: next);
      _syncKeepAlive(next);
    }
  }

  /// Clears the pending download challenge once handled or dismissed by the UI.
  void clearPendingChallenge({int? seq}) {
    final current = state.pendingChallenge;
    if (current == null) return;
    if (seq != null && current.seq != seq) return;
    state = state.copyWith(clearPendingChallenge: true);
  }

  /// Re-triggers download resolution after human verification succeeds.
  void retryTaskAfterChallenge(String videoId) {
    clearPendingChallenge();
    final target = state.tasks.where((t) => t.videoId == videoId).firstOrNull;
    if (target == null || target.isCompleted) return;
    if (target.isError || target.isPaused) togglePause(videoId);
  }

  void _launchLiveDownload(
    DownloadTask task,
    File outputFile, {
    bool forceRefreshStream = false,
    String? initialSelectedUrl,
    Map<String, String> initialHeaders = const {},
  }) {
    unawaited(
      _launchLiveDownloadAsync(
        task,
        outputFile,
        forceRefreshStream: forceRefreshStream,
        initialSelectedUrl: initialSelectedUrl,
        initialHeaders: initialHeaders,
      ),
    );
  }

  Future<void> _launchLiveDownloadAsync(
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

    final logs = ref.read(logsProvider.notifier);
    final downloader = ref.read(multiNodeDownloaderProvider);
    final settings = ref.read(settingsProvider);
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

    void applyRefreshedCandidateUrls(List<String> urls) {
      currentCdnUrls = urls;
      currentTask = currentTask.copyWith(cdnUrls: urls, clearLastLineName: true);
      currentOrderedLines = buildOrderedCandidateLines(urls, preferredNode: preferredNode);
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
      if (update.challenge != null) {
        state = state.copyWith(pendingChallenge: update.challenge);
      }
    }

    bool isCurrentEpoch() =>
        ref.mounted && _launchEpochs[task.videoId] == epoch && !resolveToken.isCancelled;

    try {
      for (var attempt = 0; attempt < 8; attempt++) {
        if (!isCurrentEpoch()) return;
        final useInitialUrl = attempt == 0 && !forceRefreshStream &&
            initialSelectedUrl != null && isHttpUrl(initialSelectedUrl);
        final effectiveForceRefresh = forceRefreshStream || attempt > 0;
        var effectiveUrls = currentCdnUrls;
        final attemptHeaders = Map<String, String>.from(baseHeaders);
        VideoStreamLine? selectedLine;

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
          final hasResumeAssets = currentTask.downloadedBytes > 0 || (_liveOverlays[task.videoId]?.downloadedBytes ?? 0) > 0 || hasDownloadedHlsSegments(outputFile, videoId: task.videoId);
          final preferredResumeLine = selectPreferredResumeLine(hasResumeAssets: hasResumeAssets, lastLineName: currentTask.lastLineName, eligibleLines: eligibleLines);
          if (resolver != null && currentCdnUrls.any((u) => !isDirectMediaUrl(u) || u.toLowerCase().contains('.m3u8'))) {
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
              onPersistCandidateUrls: applyRefreshedCandidateUrls,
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
          } else {
            if (preferredResumeLine != null) {
              logs.info('DownloadsStore', 'Resolving stream (preferring lastLine=${preferredResumeLine.name} for resume): ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'lastLine': preferredResumeLine.name, 'candidates': eligibleLines.length})}');
            }
            selectedLine = preferredResumeLine ?? eligibleLines.firstOrNull;
            effectiveUrls = preferredResumeLine != null ? [preferredResumeLine.url] : [for (final l in eligibleLines) l.url];
          }
        }

        if (!isCurrentEpoch()) return;
        final firstUrl = effectiveUrls.firstOrNull ?? '';
        final streamKind = firstUrl.toLowerCase().contains('.m3u8') ? 'hls' : 'direct';
        setOverlayStage(DownloadTaskPhase.connecting, '正在连接…');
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
            if (!ref.mounted || _launchEpochs[task.videoId] != epoch) return;
            ref.read(settingsProvider.notifier).recordOptimalDownloadThreads(effectiveSourceId, optimal);
          },
        onProgress: (downloaded, total, speedBps, _) {
          if (!ref.mounted || _launchEpochs[task.videoId] != epoch) return;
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
          final m = computeDownloadProgressMetrics(
            hasEnteredDownloading: hasEnteredDownloading,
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
          if (!ref.mounted || _launchEpochs[task.videoId] != epoch) return;
          completed = true;
          _liveOverlays.remove(task.videoId);
          _lineBackoff.clear(task.videoId);
          final bytes = file.existsSync() ? file.lengthSync() : task.totalBytes;
          logs.info('DownloadsStore', 'Download complete: ${formatLogFields({'videoId': task.videoId, 'sourceId': effectiveSourceId, 'bytes': bytes, 'path': file.path})}');
          _updateTask(task.videoId, (t) => buildCompletedDownloadTask(t, filePath: file.path, bytes: bytes, sourceId: effectiveSourceId, lastLineName: activeLineName ?? persistedLineName));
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
              currentCdnUrls: currentCdnUrls, candidateCount: currentOrderedLines.length,
              reasonLabel: reason, cancelToken: resolveToken, isStillCurrent: isCurrentEpoch,
              onPersistLogInfo: (m) => logs.info('DownloadsStore', m),
              onPersistLogWarn: (m) => logs.warn('DownloadsStore', m),
              onPersistCandidateUrls: applyRefreshedCandidateUrls,
            );
            if (!isCurrentEpoch()) return;
            if (detailRefresh.terminalFailure != null) {
              _lineBackoff.clear(task.videoId);
              failWithResolveSummary(detailRefresh.terminalFailure!);
              return;
            }
            if (detailRefresh.refreshedUrls != null) {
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

  void togglePause(String videoId) {
    final target = state.tasks.where((t) => t.videoId == videoId).firstOrNull;
    if (target == null || target.isCompleted) return;
    final shouldResume = target.isPaused || target.isError;
    final isLive = ref.read(liveNetworkModeProvider) && target.cdnUrls.any(isHttpUrl);
    _logInfo(formatDownloadTransitionLog(
      shouldResume ? 'resume' : 'pause', videoId: videoId, sourceId: target.sourceId,
      extra: {'live': isLive, 'wasError': target.isError},
    ));
    if (isLive) {
      if (!shouldResume) {
        _liveOverlays.remove(videoId);
        _cancelPendingResolve(videoId);
        ref.read(multiNodeDownloaderProvider).pauseDownload(videoId);
        _updateTask(videoId, (t) => t.copyWith(phase: DownloadTaskPhase.paused, speedBytesPerSec: 0, isPaused: true, speedLabel: '已暂停', status: 'PAUSED', errorMessage: ''));
      } else {
        final effectiveSourceId = _resolveTaskSource(target.videoId, target.sourceId)?.id ?? target.sourceId.trim();
        final safeTarget = resolveSafeDownloadFile(File(target.savePath.replaceFirst(RegExp(r'\.part$'), '')), videoId: target.videoId);
        final needsResolve = target.cdnUrls.any((u) => !isDirectMediaUrl(u) || u.toLowerCase().contains('.m3u8'));
        final initialPhase = needsResolve ? DownloadTaskPhase.resolving : DownloadTaskPhase.connecting;
        final initialLabel = needsResolve ? '正在解析下载地址…' : '正在连接…';
        final resumed = target.copyWith(phase: initialPhase, speedBytesPerSec: 0, isPaused: false, speedLabel: initialLabel, status: 'DOWNLOADING', errorMessage: '', sourceId: effectiveSourceId, savePath: '${safeTarget.path}.part');
        _liveOverlays[videoId] = DownloadLiveOverlay(phase: initialPhase, downloadedBytes: resumed.downloadedBytes, totalBytes: resumed.totalBytes, progress: resumed.progress, speedBytesPerSec: 0, sizeLabel: resumed.sizeLabel, speedLabel: initialLabel);
        _updateTask(videoId, (_) => resumed);
        _launchLiveDownload(resumed, safeTarget, forceRefreshStream: true);
      }
      return;
    }
    _updateTask(
      videoId,
      (t) => t.copyWith(
        isPaused: !shouldResume,
        speedLabel: !shouldResume ? '已暂停' : '7.2 MB/s',
        status: !shouldResume ? 'PAUSED' : 'DOWNLOADING',
        errorMessage: '',
      ),
    );
  }

  void updateProgress(String videoId, double progress) =>
      _updateTask(videoId, (t) => t.isCompleted ? t : t.copyWith(progress: progress.clamp(0.0, 0.99)));

  void completeTask(String videoId) => _updateTask(
    videoId,
    (t) => t.isCompleted
        ? t
        : t.copyWith(
            progress: 1.0,
            speedLabel: '已完成',
            isCompleted: true,
            isPaused: false,
            savePath: t.savePath.replaceFirst('.part', ''),
          ),
  );

  Future<void> updateTaskSavePath(String videoId, String newSavePath) async =>
      _updateTask(videoId, (t) => t.copyWith(savePath: newSavePath));

  void deleteTasks(Set<String> videoIds) {
    if (videoIds.isNotEmpty) {
      _logInfo('Task delete: ${formatLogFields({'count': videoIds.length, 'ids': videoIds.take(5).join('|')})}');
    }
    for (final id in videoIds) {
      _liveOverlays.remove(id);
      _lineBackoff.clear(id);
      _cancelPendingResolve(id);
    }
    if (ref.read(liveNetworkModeProvider)) {
      final downloader = ref.read(multiNodeDownloaderProvider);
      for (final id in videoIds) {
        downloader.pauseDownload(id);
      }
    }
    _commit(state.tasks.where((task) => !videoIds.contains(task.videoId)).toList());
  }

  void addDownload(
    VideoItem video, {
    String resolution = '1080P', String? qualityLabel, String? selectedQualityUrl,
    Map<String, String> extraHeaders = const {}, int? estimatedBytes,
  }) {
    if (state.tasks.any((t) => t.videoId == video.id)) return;
    final cdnUrls = extractVideoCandidateUrls(video);
    final effectiveQuality =
        (qualityLabel != null && qualityLabel.trim().isNotEmpty)
        ? qualityLabel.trim()
        : resolution;
    final liveDownload = ref.read(liveNetworkModeProvider) &&
        (cdnUrls.any(isHttpUrl) ||
            (selectedQualityUrl != null && isHttpUrl(selectedQualityUrl)));
    final effectiveSourceId =
        _resolveTaskSource(video.id, video.sourceId)?.id ??
        video.sourceId.trim();
    final paths = ref.read(storagePathsProvider);
    final fileKey = video.barcode.isNotEmpty ? video.barcode : video.id;
    final targetPath = liveDownload
        ? resolveDownloadTargetPath(
            customDownloadDir: ref.read(settingsProvider).customDownloadDir,
            cacheDir: paths.cacheDir,
            defaultDownloadsDir: paths.defaultDownloadsDir,
            fileKey: fileKey,
          )
        : './data/cache/downloads/${CoverCacheManager.sanitizeVideoId(fileKey)}.mp4';
    final built = buildEnqueuedDownloadTask(
      video: video, effectiveQuality: effectiveQuality, liveDownload: liveDownload,
      effectiveSourceId: effectiveSourceId, targetPath: targetPath, cdnUrls: cdnUrls,
      estimatedBytes: estimatedBytes, selectedQualityUrl: selectedQualityUrl,
    );
    final task = built.task;
    if (built.overlay != null) _liveOverlays[video.id] = built.overlay!;
    _commit([task, ...state.tasks]);
    _logInfo(formatDownloadTransitionLog(
      'enqueue', videoId: video.id, sourceId: effectiveSourceId,
      extra: {'quality': effectiveQuality, 'candidates': cdnUrls.length, 'live': liveDownload},
    ));
    if (liveDownload) {
      if (isHttpUrl(video.coverUrl)) {
        final settings = ref.read(settingsProvider);
        final sourceDefaults =
            ref.read(sourceCoverHeadersProvider)[effectiveSourceId] ??
                const <String, String>{};
        final coverHeaders = CoverCacheManager.buildRequestHeaders(
          videoId: video.id,
          coverUrl: video.coverUrl,
          sourceId: effectiveSourceId,
          sourceCookies: settings.sourceCookies,
          sourceUserAgents: settings.sourceUserAgents,
          sourceDefaultCoverHeaders: sourceDefaults,
          itemCoverHeaders: video.coverHeaders,
        );
        unawaited(ref.read(coverCacheManagerProvider).ensureCoverPersisted(
          video.id, video.coverUrl, headers: coverHeaders,
        ));
      }
      _launchLiveDownload(task, File(targetPath), initialSelectedUrl: selectedQualityUrl, initialHeaders: extraHeaders);
    }
  }
}

final downloadsStoreProvider =
    NotifierProvider<DownloadsStoreNotifier, DownloadsStoreState>(DownloadsStoreNotifier.new);

/// Derived index of completed downloads with structural equality and
/// bidirectional alias lookup.
final completedDownloadsProvider = Provider<CompletedDownloadsIndex>((ref) {
  final tasks = ref.watch(downloadsStoreProvider.select((s) => s.tasks));
  final aliasIndex = ref.watch(videoIdAliasIndexProvider);
  final map = <String, DownloadTask>{};
  for (final task in tasks) {
    if (!task.isCompleted) continue;
    map[task.videoId] = task;
    for (final eqId in aliasIndex.equivalentIds(
      task.videoId,
      sourceId: task.sourceId,
    )) {
      map.putIfAbsent(eqId, () => task);
    }
  }
  return CompletedDownloadsIndex(map);
});
