import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

import 'download_enqueue_coordinator.dart';
import 'download_keep_alive_coordinator.dart';
import 'download_launch_coordinator.dart';
import 'download_line_backoff.dart';
import 'download_resolve_diagnostics.dart';
import 'download_runtime_helpers.dart';
import 'library_repositories.dart';
import 'video_id_alias_index.dart';

/// Interactive download queue state.
@immutable
class DownloadsStoreState {
  const DownloadsStoreState({
    required this.tasks,
    this.pendingChallenge,
    this.repairingVideoIds = const <String>{},
  });

  final List<DownloadTask> tasks;
  final DownloadPendingChallenge? pendingChallenge;

  /// Tasks re-enqueued by missing-file repair and not yet completed
  /// again, derived from each task's persisted
  /// [DownloadTask.isRepairing] marker (plus any just-committed repair
  /// ids). Pause/failure/restart keep it; completion or deletion
  /// prunes it. The scan counts paused/failed repairs too, so it never
  /// reports "all intact" while a repair is unfinished.
  final Set<String> repairingVideoIds;

  DownloadsStoreState copyWith({
    List<DownloadTask>? tasks,
    DownloadPendingChallenge? pendingChallenge,
    bool clearPendingChallenge = false,
    Set<String>? repairingVideoIds,
  }) {
    return DownloadsStoreState(
      tasks: tasks ?? this.tasks,
      pendingChallenge: clearPendingChallenge
          ? null
          : (pendingChallenge ?? this.pendingChallenge),
      repairingVideoIds: repairingVideoIds != null
          ? Set<String>.unmodifiable(repairingVideoIds)
          : this.repairingVideoIds,
    );
  }
}

/// Manages active, paused, and completed offline download tasks.
class DownloadsStoreNotifier extends Notifier<DownloadsStoreState> {
  final Map<String, DownloadLiveOverlay> _liveOverlays = {};
  final DownloadLineBackoffTracker _lineBackoff = DownloadLineBackoffTracker();
  late final DownloadLaunchCoordinator _launcher;
  late final DownloadEnqueueCoordinator _enqueuer;
  bool _launcherReady = false;

  @override
  DownloadsStoreState build() {
    if (!_launcherReady) {
      _launcherReady = true;
      _launcher = DownloadLaunchCoordinator(
        ref: ref,
        liveOverlays: _liveOverlays,
        lineBackoff: _lineBackoff,
        updateTask: _updateTask,
        onPendingChallenge: (challenge) =>
            state = state.copyWith(pendingChallenge: challenge),
        resolveTaskSource: _resolveTaskSource,
      );
      _enqueuer = DownloadEnqueueCoordinator(
        ref: ref,
        tasks: () => state.tasks,
        repairingVideoIds: () => state.repairingVideoIds,
        commit: _commit,
        logInfo: _logInfo,
        logWarn: _logWarn,
        takenFileNames: _takenFileNames,
        safeTargetFor: _safeTargetFor,
        preferredRepairTarget: _preferredRepairTarget,
        resolveTaskSource: _resolveTaskSource,
        liveOverlays: _liveOverlays,
        launcher: _launcher,
      );
    }
    final repo = ref.watch(downloadsRepositoryProvider);
    final keepAlive = ref.read(downloadKeepAliveCoordinatorProvider);
    final sub = repo.watchTasks()?.listen((tasks) {
      final merged = mergeDbTasksWithLiveOverlays(tasks, _liveOverlays);
      // Re-derive repairing from the persisted per-task marker so a
      // cold start (empty in-memory set) still knows a paused repair;
      // keep just-committed ids the DB emission may not reflect yet.
      state = state.copyWith(
        tasks: merged,
        repairingVideoIds: _repairingIdsOf(merged, state.repairingVideoIds),
      );
      keepAlive.syncTasks(merged);
    });
    ref.onDispose(() {
      sub?.cancel();
      _launcher.dispose();
      _liveOverlays.clear();
      _lineBackoff.clearAll();
      keepAlive.syncTasks(const []);
    });
    final initialTasks = repo.loadTasks();
    return DownloadsStoreState(
      tasks: initialTasks,
      repairingVideoIds: _repairingIdsOf(initialTasks),
    );
  }

  void _syncKeepAlive(List<DownloadTask> tasks) {
    if (!ref.mounted) return;
    ref.read(downloadKeepAliveCoordinatorProvider).syncTasks(tasks);
  }

  VideoDataSource? _resolveTaskSource(
    String videoId,
    String persistedSourceId,
  ) => resolveDownloadVideoSource(
    ref.read(dataSourceRegistryProvider),
    videoId,
    persistedSourceId,
  );

  // Async cleanup callbacks may land after this notifier is disposed;
  // logging must never read a dead ref.
  void _logInfo(String message) {
    if (!ref.mounted) return;
    ref.read(logsProvider.notifier).info('DownloadsStore', message);
  }

  void _logWarn(String message) {
    if (!ref.mounted) return;
    ref.read(logsProvider.notifier).warn('DownloadsStore', message);
  }

  /// Clears staging residuals (`.hls_tmp`, `.meta`, `.part`) next to a
  /// final file that has landed complete. Failure only warns; it never
  /// blocks the completion transition.
  void _cleanupCompletedArtifacts(File target, String videoId) {
    unawaited(
      cleanupCompletedDownloadArtifactsAsync(
        target,
        videoId: videoId,
        onWarn: _logWarn,
      ),
    );
  }

  /// Repairing ids among [tasks]: unfinished tasks carrying the
  /// persisted marker, plus unfinished [extra] ids committed in the
  /// same turn before their task flag was stamped.
  static Set<String> _repairingIdsOf(
    List<DownloadTask> tasks, [
    Set<String> extra = const {},
  ]) => {
    for (final t in tasks)
      if (!t.isCompleted && (t.isRepairing || extra.contains(t.videoId)))
        t.videoId,
  };

  void _commit(List<DownloadTask> nextTasks, {Set<String>? repairingVideoIds}) {
    final marked = repairingVideoIds ?? state.repairingVideoIds;
    // Stamp the persisted marker onto just-enqueued repairs so the
    // database write below carries it across pause and restart;
    // completed/deleted tasks drop out of the derived set.
    final stamped = [
      for (final t in nextTasks)
        if (!t.isCompleted && !t.isRepairing && marked.contains(t.videoId))
          t.copyWith(isRepairing: true)
        else
          t,
    ];
    state = state.copyWith(
      tasks: stamped,
      repairingVideoIds: _repairingIdsOf(stamped, marked),
    );
    _syncKeepAlive(stamped);
    unawaited(ref.read(downloadsRepositoryProvider).saveTasks(stamped));
  }

  void _updateTask(
    String videoId,
    DownloadTask Function(DownloadTask) transform, {
    bool persist = true,
  }) {
    final next = [
      for (final t in state.tasks)
        if (t.videoId == videoId) transform(t) else t,
    ];
    if (persist) {
      _commit(next);
    } else {
      state = state.copyWith(
        tasks: next,
        repairingVideoIds: _repairingIdsOf(next, state.repairingVideoIds),
      );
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

  Set<String> _takenFileNames({String? excludeVideoId}) => {
    for (final t in state.tasks)
      if (t.videoId != excludeVideoId && t.savePath.trim().isNotEmpty)
        path.basename(t.savePath.trim().replaceFirst(RegExp(r'\.part$'), '')),
  };

  /// Final (non-`.part`) target for [task]; title-named fallback when no
  /// path was ever persisted.
  File _safeTargetFor(DownloadTask task) {
    final trimmed = task.savePath.trim();
    if (trimmed.isNotEmpty) {
      return resolveSafeDownloadFile(
        File(trimmed.replaceFirst(RegExp(r'\.part$'), '')),
        videoId: task.videoId,
      );
    }
    final paths = ref.read(storagePathsProvider);
    return File(
      resolveDownloadTargetPath(
        customDownloadDir: ref.read(settingsProvider).customDownloadDir,
        cacheDir: paths.cacheDir,
        defaultDownloadsDir: paths.defaultDownloadsDir,
        fileKey: task.videoId,
        title: task.title,
        takenFileNames: _takenFileNames(excludeVideoId: task.videoId),
      ),
    );
  }

  /// Repair target adopting the title name for legacy numeric-id records.
  File _preferredRepairTarget(
    DownloadTask task,
    File current,
  ) => resolveRepairTitleTarget(
    current: current,
    videoId: task.videoId,
    title: task.title,
    takenFileNames: _takenFileNames(excludeVideoId: task.videoId),
    onAssetMigrateFailed: (suffix, e) => _logWarn(
      'Repair rename asset migrate failed: ${formatLogFields({'videoId': task.videoId, 'suffix': suffix, 'error': '$e'})}',
    ),
    onRenamed: () => _logInfo(
      'Missing-file repair adopts title file name: ${formatLogFields({'videoId': task.videoId, 'renamed': true})}',
    ),
  );

  /// Reconciles non-completed tasks whose final file is already complete
  /// on disk (e.g. moved back after a missing-file repair failed): marks
  /// them COMPLETED instead of leaving them downloading/paused forever.
  /// The `.part` staging suffix is stripped before judging, and the size
  /// tolerance is the recorded-complete guard. Returns the count fixed.
  int reconcileRestoredDownloads() {
    var reconciled = 0;
    final nextTasks = <DownloadTask>[];
    for (final task in state.tasks) {
      if (task.isCompleted || task.savePath.trim().isEmpty) {
        nextTasks.add(task);
        continue;
      }
      File? safeTarget;
      var doneBytes = 0;
      try {
        safeTarget = _safeTargetFor(task);
        doneBytes = recordedCompleteFileBytes(
          safeTarget,
          downloadedBytes: task.downloadedBytes,
          totalBytes: task.totalBytes,
        );
      } catch (_) {
        doneBytes = 0;
      }
      if (doneBytes <= 0 || safeTarget == null) {
        nextTasks.add(task);
        continue;
      }
      reconciled++;
      _liveOverlays.remove(task.videoId);
      _launcher.cancelPendingResolve(task.videoId);
      if (ref.read(liveNetworkModeProvider)) {
        ref.read(multiNodeDownloaderProvider).pauseDownload(task.videoId);
      }
      _cleanupCompletedArtifacts(safeTarget, task.videoId);
      _logInfo(
        formatDownloadTransitionLog(
          'complete_on_reconcile',
          videoId: task.videoId,
          sourceId: task.sourceId,
          extra: {'bytes': doneBytes},
        ),
      );
      nextTasks.add(
        buildCompletedDownloadTask(
          task,
          filePath: safeTarget.path,
          bytes: doneBytes,
          sourceId: task.sourceId,
        ),
      );
    }
    if (reconciled > 0) _commit(nextTasks);
    return reconciled;
  }

  void togglePause(String videoId) {
    final target = state.tasks.where((t) => t.videoId == videoId).firstOrNull;
    if (target == null || target.isCompleted) return;
    final shouldResume = target.isPaused || target.isError;
    // Live mode alone decides: a task with empty candidate lines must
    // still launch (the launcher refreshes lines via getVideoDetail or
    // fails honestly). Gating on cdnUrls here left such tasks in a fake
    // queued/downloading state with no launcher behind them.
    final isLive = ref.read(liveNetworkModeProvider);
    _logInfo(
      formatDownloadTransitionLog(
        shouldResume ? 'resume' : 'pause',
        videoId: videoId,
        sourceId: target.sourceId,
        extra: {'live': isLive, 'wasError': target.isError},
      ),
    );
    if (isLive) {
      if (!shouldResume) {
        _liveOverlays.remove(videoId);
        _launcher.cancelPendingResolve(videoId, allowLateCompletion: true);
        ref.read(multiNodeDownloaderProvider).pauseDownload(videoId);
        // Completion wins over pause: if the validated file already landed
        // at its final path, record COMPLETED instead of PAUSED. A merge
        // still in flight is covered by the late-completion allowance.
        final safeTarget = _safeTargetFor(target);
        final doneBytes = recordedCompleteFileBytes(
          safeTarget,
          downloadedBytes: target.downloadedBytes,
          totalBytes: target.totalBytes,
        );
        if (doneBytes > 0) {
          _cleanupCompletedArtifacts(safeTarget, videoId);
          _updateTask(
            videoId,
            (t) => buildCompletedDownloadTask(
              t,
              filePath: safeTarget.path,
              bytes: doneBytes,
              sourceId: t.sourceId,
            ),
          );
        } else {
          _updateTask(
            videoId,
            (t) => t.copyWith(
              phase: DownloadTaskPhase.paused,
              speedBytesPerSec: 0,
              isPaused: true,
              speedLabel: '已暂停',
              status: 'PAUSED',
              errorMessage: '',
            ),
          );
        }
      } else {
        final effectiveSourceId =
            _resolveTaskSource(target.videoId, target.sourceId)?.id ??
            target.sourceId.trim();
        final safeTarget = _safeTargetFor(target);
        // Resume must not refetch a file that already landed complete
        // (e.g. its completion raced an earlier pause).
        final doneBytes = recordedCompleteFileBytes(
          safeTarget,
          downloadedBytes: target.downloadedBytes,
          totalBytes: target.totalBytes,
        );
        if (doneBytes > 0) {
          _liveOverlays.remove(videoId);
          ref.read(multiNodeDownloaderProvider).pauseDownload(videoId);
          _cleanupCompletedArtifacts(safeTarget, videoId);
          _logInfo(
            formatDownloadTransitionLog(
              'complete_on_resume',
              videoId: videoId,
              sourceId: target.sourceId,
              extra: {'bytes': doneBytes},
            ),
          );
          _updateTask(
            videoId,
            (t) => buildCompletedDownloadTask(
              t,
              filePath: safeTarget.path,
              bytes: doneBytes,
              sourceId: effectiveSourceId,
            ),
          );
          return;
        }
        final needsResolve =
            target.cdnUrls.isEmpty ||
            target.cdnUrls.any(
              (u) => !isDirectMediaUrl(u) || u.toLowerCase().contains('.m3u8'),
            );
        final initialPhase = needsResolve
            ? DownloadTaskPhase.resolving
            : DownloadTaskPhase.connecting;
        final initialLabel = needsResolve ? '正在解析下载地址…' : '正在连接…';
        final resumed = target.copyWith(
          phase: initialPhase,
          speedBytesPerSec: 0,
          isPaused: false,
          speedLabel: initialLabel,
          status: 'DOWNLOADING',
          errorMessage: '',
          sourceId: effectiveSourceId,
          savePath: '${safeTarget.path}.part',
        );
        _liveOverlays[videoId] = DownloadLiveOverlay(
          phase: initialPhase,
          downloadedBytes: resumed.downloadedBytes,
          totalBytes: resumed.totalBytes,
          progress: resumed.progress,
          speedBytesPerSec: 0,
          sizeLabel: resumed.sizeLabel,
          speedLabel: initialLabel,
        );
        _updateTask(videoId, (_) => resumed);
        _launcher.launch(resumed, safeTarget, forceRefreshStream: true);
      }
      return;
    }
    _updateTask(
      videoId,
      (t) => t.copyWith(
        isPaused: !shouldResume,
        phase: !shouldResume
            ? DownloadTaskPhase.paused
            : DownloadTaskPhase.queued,
        speedLabel: !shouldResume ? '已暂停' : '7.2 MB/s',
        status: !shouldResume ? 'PAUSED' : 'DOWNLOADING',
        errorMessage: '',
      ),
    );
  }

  void updateProgress(String videoId, double progress) => _updateTask(
    videoId,
    (t) => t.isCompleted ? t : t.copyWith(progress: progress.clamp(0.0, 0.99)),
  );

  void completeTask(String videoId) {
    final target = state.tasks.where((t) => t.videoId == videoId).firstOrNull;
    if (target == null || target.isCompleted) return;
    try {
      _cleanupCompletedArtifacts(_safeTargetFor(target), videoId);
    } catch (e) {
      _logWarn('Completed-artifact cleanup skipped for $videoId: $e');
    }
    _updateTask(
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
  }

  Future<void> updateTaskSavePath(String videoId, String newSavePath) async =>
      _updateTask(videoId, (t) => t.copyWith(savePath: newSavePath));

  /// Batch savePath sync for legacy-file renames: one state commit and
  /// one database write per batch instead of one per renamed file.
  void updateTaskSavePaths(Map<String, String> newSavePathsByVideoId) {
    if (newSavePathsByVideoId.isEmpty) return;
    _commit([
      for (final t in state.tasks)
        if (newSavePathsByVideoId.containsKey(t.videoId))
          t.copyWith(savePath: newSavePathsByVideoId[t.videoId])
        else
          t,
    ]);
  }

  /// Re-enqueues missing completed tasks; see DownloadEnqueueCoordinator.
  int repairMissingDownloads(Set<String> videoIds) =>
      _enqueuer.repairMissingDownloads(videoIds);

  void deleteTasks(Set<String> videoIds) {
    if (videoIds.isNotEmpty) {
      _logInfo(
        'Task delete: ${formatLogFields({'count': videoIds.length, 'ids': videoIds.take(5).join('|')})}',
      );
    }
    for (final id in videoIds) {
      _liveOverlays.remove(id);
      _lineBackoff.clear(id);
      _launcher.cancelPendingResolve(id);
    }
    if (ref.read(liveNetworkModeProvider)) {
      final downloader = ref.read(multiNodeDownloaderProvider);
      for (final id in videoIds) {
        downloader.pauseDownload(id);
      }
    }
    _commit(
      state.tasks.where((task) => !videoIds.contains(task.videoId)).toList(),
    );
  }

  /// Enqueues [video] for download; see DownloadEnqueueCoordinator.
  void addDownload(
    VideoItem video, {
    String resolution = '1080P',
    String? qualityLabel,
    String? selectedQualityUrl,
    Map<String, String> extraHeaders = const {},
    int? estimatedBytes,
  }) => _enqueuer.addDownload(
    video,
    resolution: resolution,
    qualityLabel: qualityLabel,
    selectedQualityUrl: selectedQualityUrl,
    extraHeaders: extraHeaders,
    estimatedBytes: estimatedBytes,
  );
}

final downloadsStoreProvider =
    NotifierProvider<DownloadsStoreNotifier, DownloadsStoreState>(
      DownloadsStoreNotifier.new,
    );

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
