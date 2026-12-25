import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'download_candidate_refresh.dart';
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

  /// Tasks re-enqueued by missing-file repair and not yet completed again.
  /// The marker survives pause/failure so a later resume still counts as
  /// repairing; it is pruned on completion or deletion. The missing-file
  /// scan intersects it with actively-downloading tasks so it never
  /// reports "all intact" while a repair is still in flight.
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
    }
    final repo = ref.watch(downloadsRepositoryProvider);
    final keepAlive = ref.read(downloadKeepAliveCoordinatorProvider);
    final sub = repo.watchTasks()?.listen((tasks) {
      final merged = mergeDbTasksWithLiveOverlays(tasks, _liveOverlays);
      state = state.copyWith(tasks: merged);
      keepAlive.syncTasks(merged);
    });
    ref.onDispose(() {
      sub?.cancel();
      _launcher.dispose();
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

  void _logWarn(String message) => ref.read(logsProvider.notifier).warn('DownloadsStore', message);

  /// Clears staging residuals (`.hls_tmp`, `.meta`, `.part`) next to a
  /// final file that has landed complete. Failure only warns; it never
  /// blocks the completion transition.
  void _cleanupCompletedArtifacts(File target, String videoId) {
    cleanupCompletedDownloadArtifacts(target, videoId: videoId, onWarn: _logWarn);
  }

  void _commit(List<DownloadTask> nextTasks, {Set<String>? repairingVideoIds}) {
    final marked = repairingVideoIds ?? state.repairingVideoIds;
    final prunedRepairing = <String>{
      for (final t in nextTasks)
        if (!t.isCompleted && marked.contains(t.videoId)) t.videoId,
    };
    state = state.copyWith(tasks: nextTasks, repairingVideoIds: prunedRepairing);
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
    return File(resolveDownloadTargetPath(
      customDownloadDir: ref.read(settingsProvider).customDownloadDir, cacheDir: paths.cacheDir,
      defaultDownloadsDir: paths.defaultDownloadsDir, fileKey: task.videoId, title: task.title,
      takenFileNames: _takenFileNames(excludeVideoId: task.videoId),
    ));
  }

  /// Repair target adopting the title name for legacy numeric-id records.
  File _preferredRepairTarget(DownloadTask task, File current) =>
      resolveRepairTitleTarget(
        current: current,
        videoId: task.videoId,
        title: task.title,
        takenFileNames: _takenFileNames(excludeVideoId: task.videoId),
        onAssetMigrateFailed: (suffix, e) => _logWarn('Repair rename asset migrate failed: ${formatLogFields({'videoId': task.videoId, 'suffix': suffix, 'error': '$e'})}'),
        onRenamed: () => _logInfo('Missing-file repair adopts title file name: ${formatLogFields({'videoId': task.videoId, 'renamed': true})}'),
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
        doneBytes = recordedCompleteFileBytes(safeTarget,
            downloadedBytes: task.downloadedBytes,
            totalBytes: task.totalBytes);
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
      _logInfo(formatDownloadTransitionLog('complete_on_reconcile',
          videoId: task.videoId, sourceId: task.sourceId,
          extra: {'bytes': doneBytes}));
      nextTasks.add(buildCompletedDownloadTask(task,
          filePath: safeTarget.path, bytes: doneBytes,
          sourceId: task.sourceId));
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
    _logInfo(formatDownloadTransitionLog(
      shouldResume ? 'resume' : 'pause', videoId: videoId, sourceId: target.sourceId,
      extra: {'live': isLive, 'wasError': target.isError},
    ));
    if (isLive) {
      if (!shouldResume) {
        _liveOverlays.remove(videoId);
        _launcher.cancelPendingResolve(videoId, allowLateCompletion: true);
        ref.read(multiNodeDownloaderProvider).pauseDownload(videoId);
        // Completion wins over pause: if the validated file already landed
        // at its final path, record COMPLETED instead of PAUSED. A merge
        // still in flight is covered by the late-completion allowance.
        final safeTarget = _safeTargetFor(target);
        final doneBytes = recordedCompleteFileBytes(safeTarget, downloadedBytes: target.downloadedBytes, totalBytes: target.totalBytes);
        if (doneBytes > 0) {
          _cleanupCompletedArtifacts(safeTarget, videoId);
          _updateTask(videoId, (t) => buildCompletedDownloadTask(t, filePath: safeTarget.path, bytes: doneBytes, sourceId: t.sourceId));
        } else {
          _updateTask(videoId, (t) => t.copyWith(phase: DownloadTaskPhase.paused, speedBytesPerSec: 0, isPaused: true, speedLabel: '已暂停', status: 'PAUSED', errorMessage: ''));
        }
      } else {
        final effectiveSourceId = _resolveTaskSource(target.videoId, target.sourceId)?.id ?? target.sourceId.trim();
        final safeTarget = _safeTargetFor(target);
        // Resume must not refetch a file that already landed complete
        // (e.g. its completion raced an earlier pause).
        final doneBytes = recordedCompleteFileBytes(safeTarget, downloadedBytes: target.downloadedBytes, totalBytes: target.totalBytes);
        if (doneBytes > 0) {
          _liveOverlays.remove(videoId);
          ref.read(multiNodeDownloaderProvider).pauseDownload(videoId);
          _cleanupCompletedArtifacts(safeTarget, videoId);
          _logInfo(formatDownloadTransitionLog('complete_on_resume', videoId: videoId, sourceId: target.sourceId, extra: {'bytes': doneBytes}));
          _updateTask(videoId, (t) => buildCompletedDownloadTask(t, filePath: safeTarget.path, bytes: doneBytes, sourceId: effectiveSourceId));
          return;
        }
        final needsResolve = target.cdnUrls.isEmpty || target.cdnUrls.any((u) => !isDirectMediaUrl(u) || u.toLowerCase().contains('.m3u8'));
        final initialPhase = needsResolve ? DownloadTaskPhase.resolving : DownloadTaskPhase.connecting;
        final initialLabel = needsResolve ? '正在解析下载地址…' : '正在连接…';
        final resumed = target.copyWith(phase: initialPhase, speedBytesPerSec: 0, isPaused: false, speedLabel: initialLabel, status: 'DOWNLOADING', errorMessage: '', sourceId: effectiveSourceId, savePath: '${safeTarget.path}.part');
        _liveOverlays[videoId] = DownloadLiveOverlay(phase: initialPhase, downloadedBytes: resumed.downloadedBytes, totalBytes: resumed.totalBytes, progress: resumed.progress, speedBytesPerSec: 0, sizeLabel: resumed.sizeLabel, speedLabel: initialLabel);
        _updateTask(videoId, (_) => resumed);
        _launcher.launch(resumed, safeTarget, forceRefreshStream: true);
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

  /// Re-enqueues completed tasks whose physical file was lost, reusing the
  /// same live launch chain as a fresh enqueue / resume: metadata, quality,
  /// candidate lines, and sourceId are preserved, progress resets, and the
  /// task flips back to the downloading state. Returns the repaired count.
  int repairMissingDownloads(Set<String> videoIds) {
    if (videoIds.isEmpty) return 0;
    final live = ref.read(liveNetworkModeProvider);
    final repaired = <({DownloadTask task, File target})>[];
    final nextTasks = <DownloadTask>[];
    for (final task in state.tasks) {
      if (!videoIds.contains(task.videoId) || !task.isCompleted) {
        nextTasks.add(task);
        continue;
      }
      final preservedSourceId = task.sourceId.trim().isNotEmpty
          ? task.sourceId.trim()
          : (_resolveTaskSource(task.videoId, task.sourceId)?.id ?? '');
      var target = _safeTargetFor(task);
      // Restored complete file needs no re-download; judged on the
      // persisted path before any title rename.
      if (task.savePath.trim().isNotEmpty &&
          recordedCompleteFileBytes(target,
                  downloadedBytes: task.downloadedBytes,
                  totalBytes: task.totalBytes) >
              0) {
        nextTasks.add(task);
        continue;
      }
      target = _preferredRepairTarget(task, target);
      if (sanitizeDownloadTitleBase(task.title).isEmpty) {
        _logWarn('Repair title empty, keeping id file name: ${formatLogFields({'videoId': task.videoId, 'naming': 'id_fallback'})}');
      }
      final needsResolve = task.cdnUrls.isEmpty ||
          task.cdnUrls.any(
            (u) => !isDirectMediaUrl(u) || u.toLowerCase().contains('.m3u8'),
          );
      final phase = !live
          ? DownloadTaskPhase.queued
          : (needsResolve
                ? DownloadTaskPhase.resolving
                : DownloadTaskPhase.connecting);
      final speedLabel = !live
          ? '排队等待'
          : (needsResolve ? '正在解析下载地址…' : '正在连接…');
      final enqueued = task.copyWith(
        phase: phase,
        progress: 0.0,
        downloadedBytes: 0,
        speedBytesPerSec: 0,
        speedLabel: speedLabel,
        sizeLabel: '0 B',
        isCompleted: false,
        isPaused: false,
        status: live ? 'DOWNLOADING' : 'PENDING',
        errorMessage: '',
        savePath: '${target.path}.part',
        sourceId: preservedSourceId,
      );
      if (live) {
        _liveOverlays[task.videoId] = DownloadLiveOverlay(
          phase: phase,
          downloadedBytes: 0,
          totalBytes: enqueued.totalBytes,
          progress: 0.0,
          speedBytesPerSec: 0,
          sizeLabel: enqueued.sizeLabel,
          speedLabel: speedLabel,
          lastLineName: enqueued.lastLineName,
        );
      }
      repaired.add((task: enqueued, target: target));
      nextTasks.add(enqueued);
    }
    if (repaired.isEmpty) return 0;
    _commit(
      nextTasks,
      repairingVideoIds: {
        ...state.repairingVideoIds,
        for (final entry in repaired) entry.task.videoId,
      },
    );
    _logInfo(
      'Missing-file repair enqueue: ${formatLogFields({'count': repaired.length, 'ids': repaired.map((r) => r.task.videoId).take(5).join('|'), 'live': live})}',
    );
    if (live) {
      for (final entry in repaired) {
        _launcher.launch(
          entry.task,
          entry.target,
          forceRefreshStream: true,
        );
      }
    }
    return repaired.length;
  }

  void deleteTasks(Set<String> videoIds) {
    if (videoIds.isNotEmpty) {
      _logInfo('Task delete: ${formatLogFields({'count': videoIds.length, 'ids': videoIds.take(5).join('|')})}');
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
    _commit(state.tasks.where((task) => !videoIds.contains(task.videoId)).toList());
  }

  void addDownload(
    VideoItem video, {
    String resolution = '1080P', String? qualityLabel, String? selectedQualityUrl,
    Map<String, String> extraHeaders = const {}, int? estimatedBytes,
  }) {
    // Re-enqueue is allowed when every matching record is a completed
    // download whose physical file is gone; such stale records (including
    // alias IDs) are replaced below instead of blocking forever. Any
    // intact completed or in-flight match still blocks duplicates.
    final aliasIds = ref
        .read(videoIdAliasIndexProvider)
        .expandAll(
          [video.id, video.effectiveCanonicalId, ...video.aliasIds],
          sourceId: video.sourceId,
        );
    final staleMissingIds = <String>{};
    DownloadTask? staleMissing;
    for (final t in state.tasks) {
      if (!aliasIds.contains(t.videoId.trim())) continue;
      final sourceCompatible =
          video.sourceId.trim().isEmpty ||
          t.sourceId.trim().isEmpty ||
          t.sourceId.trim() == video.sourceId.trim();
      if (t.isCompleted && !localFileExistsSync(t.savePath.trim())) {
        if (sourceCompatible || t.videoId == video.id) {
          staleMissingIds.add(t.videoId);
          staleMissing ??= t;
        }
        continue;
      }
      if (sourceCompatible || t.videoId == video.id) return;
    }
    final extractedUrls = extractVideoCandidateUrls(video);
    final cdnUrls = extractedUrls.isNotEmpty
        ? extractedUrls
        : (staleMissing?.cdnUrls ?? const <String>[]);
    final staleQuality = staleMissing?.quality.trim() ?? '';
    final effectiveQuality =
        (qualityLabel != null && qualityLabel.trim().isNotEmpty)
        ? qualityLabel.trim()
        : (staleQuality.isNotEmpty ? staleQuality : resolution);
    final liveDownload = ref.read(liveNetworkModeProvider) &&
        (cdnUrls.any(isHttpUrl) ||
            (selectedQualityUrl != null && isHttpUrl(selectedQualityUrl)));
    final effectiveSourceId =
        _resolveTaskSource(video.id, video.sourceId)?.id ??
        (video.sourceId.trim().isNotEmpty
            ? video.sourceId.trim()
            : (staleMissing?.sourceId.trim() ?? ''));
    // Preserve stale-record metadata wherever the incoming item is sparse.
    final stale = staleMissing;
    final effectiveVideo = stale == null
        ? video
        : video.copyWith(
            title: video.title.trim().isNotEmpty ? video.title : stale.title,
            coverUrl: video.coverUrl.trim().isNotEmpty
                ? video.coverUrl
                : stale.coverUrl,
            duration: video.duration.trim().isNotEmpty
                ? video.duration
                : stale.duration,
            subtitle: video.subtitle.trim().isNotEmpty
                ? video.subtitle
                : stale.author,
            badges: video.badges.isNotEmpty
                ? video.badges
                : [if (stale.viewsLabel.trim().isNotEmpty) stale.viewsLabel],
            posterSeed: video.posterSeed != 0
                ? video.posterSeed
                : stale.posterSeed,
            isNsfw: video.isNsfw || stale.isNsfw,
            sourceId: effectiveSourceId,
          );
    final paths = ref.read(storagePathsProvider);
    final fileKey = video.effectiveCanonicalId;
    // Title-named by default; numeric id only when the title is unusable.
    if (sanitizeDownloadTitleBase(effectiveVideo.title).isEmpty) {
      _logWarn('Enqueue title empty, falling back to id file name: ${formatLogFields({'videoId': video.id, 'naming': 'id_fallback'})}');
    }
    final taken = _takenFileNames(excludeVideoId: video.id);
    final targetPath = liveDownload
        ? resolveDownloadTargetPath(
            customDownloadDir: ref.read(settingsProvider).customDownloadDir,
            cacheDir: paths.cacheDir,
            defaultDownloadsDir: paths.defaultDownloadsDir,
            fileKey: fileKey,
            title: effectiveVideo.title,
            takenFileNames: taken,
          )
        : './data/cache/downloads/${resolveDownloadFileName(fileKey: fileKey, title: effectiveVideo.title, takenFileNames: taken)}';
    final built = buildEnqueuedDownloadTask(
      video: effectiveVideo, effectiveQuality: effectiveQuality, liveDownload: liveDownload,
      effectiveSourceId: effectiveSourceId, targetPath: targetPath, cdnUrls: cdnUrls,
      estimatedBytes: estimatedBytes ??
          ((stale?.totalBytes ?? 0) > 0 ? stale!.totalBytes : null),
      selectedQualityUrl: selectedQualityUrl,
    );
    final task = built.task;
    if (built.overlay != null) _liveOverlays[video.id] = built.overlay!;
    _commit(
      [
        task,
        ...state.tasks.where((t) => !staleMissingIds.contains(t.videoId)),
      ],
      // Re-downloading a lost completed file is a repair too, even when
      // it was enqueued from the detail page instead of the scan dialog.
      repairingVideoIds: staleMissing == null
          ? state.repairingVideoIds
          : {...state.repairingVideoIds, video.id},
    );
    _logInfo(formatDownloadTransitionLog(
      'enqueue', videoId: video.id, sourceId: effectiveSourceId,
      extra: {'quality': effectiveQuality, 'candidates': cdnUrls.length, 'live': liveDownload},
    ));
    if (liveDownload) {
      if (isHttpUrl(effectiveVideo.coverUrl)) {
        final settings = ref.read(settingsProvider);
        final sourceDefaults =
            ref.read(sourceCoverHeadersProvider)[effectiveSourceId] ??
                const <String, String>{};
        final coverHeaders = CoverCacheManager.buildRequestHeaders(
          videoId: video.id,
          coverUrl: effectiveVideo.coverUrl,
          sourceId: effectiveSourceId,
          sourceCookies: settings.sourceCookies,
          sourceUserAgents: settings.sourceUserAgents,
          sourceDefaultCoverHeaders: sourceDefaults,
          itemCoverHeaders: video.coverHeaders,
        );
        unawaited(ref.read(coverCacheManagerProvider).ensureCoverPersisted(
          video.id, effectiveVideo.coverUrl, headers: coverHeaders,
        ));
      }
      _launcher.launch(task, File(targetPath), initialSelectedUrl: selectedQualityUrl, initialHeaders: extraHeaders);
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
