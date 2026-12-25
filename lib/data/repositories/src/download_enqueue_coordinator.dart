import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

import 'download_candidate_refresh.dart';
import 'download_launch_coordinator.dart';
import 'download_resolve_diagnostics.dart';
import 'download_runtime_helpers.dart';
import 'video_id_alias_index.dart';

/// Owns both enqueue paths for DownloadsStoreNotifier: fresh downloads
/// and missing-file repair re-enqueues. Queue state itself stays in the
/// notifier; this coordinator reads it and commits through the callbacks
/// below, then hands live tasks to the launch coordinator.
class DownloadEnqueueCoordinator {
  DownloadEnqueueCoordinator({
    required this._ref,
    required this._tasks,
    required this._repairingVideoIds,
    required this._commit,
    required this._logInfo,
    required this._logWarn,
    required this._takenFileNames,
    required this._safeTargetFor,
    required this._preferredRepairTarget,
    required this._resolveTaskSource,
    required this._liveOverlays,
    required this._launcher,
  });

  final Ref _ref;
  final List<DownloadTask> Function() _tasks;
  final Set<String> Function() _repairingVideoIds;
  final void Function(
    List<DownloadTask> nextTasks, {
    Set<String>? repairingVideoIds,
  })
  _commit;
  final void Function(String message) _logInfo;
  final void Function(String message) _logWarn;
  final Set<String> Function({String? excludeVideoId}) _takenFileNames;
  final File Function(DownloadTask task) _safeTargetFor;
  final File Function(DownloadTask task, File current) _preferredRepairTarget;
  final VideoDataSource? Function(String videoId, String persistedSourceId)
  _resolveTaskSource;
  final Map<String, DownloadLiveOverlay> _liveOverlays;
  final DownloadLaunchCoordinator _launcher;

  /// Re-enqueues completed tasks whose physical file was lost, reusing the
  /// same live launch chain as a fresh enqueue / resume: metadata, quality,
  /// candidate lines, and sourceId are preserved, progress resets, and the
  /// task flips back to the downloading state. Returns the repaired count.
  int repairMissingDownloads(Set<String> videoIds) {
    if (videoIds.isEmpty) return 0;
    final live = _ref.read(liveNetworkModeProvider);
    final repaired = <({DownloadTask task, File target})>[];
    final nextTasks = <DownloadTask>[];
    for (final task in _tasks()) {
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
          recordedCompleteFileBytes(
                target,
                downloadedBytes: task.downloadedBytes,
                totalBytes: task.totalBytes,
              ) >
              0) {
        nextTasks.add(task);
        continue;
      }
      target = _preferredRepairTarget(task, target);
      if (sanitizeDownloadTitleBase(task.title).isEmpty) {
        _logWarn(
          'Repair title empty, keeping id file name: ${formatLogFields({'videoId': task.videoId, 'naming': 'id_fallback'})}',
        );
      }
      final needsResolve =
          task.cdnUrls.isEmpty ||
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
        // Persisted repair marker: survives pause/restart until the
        // repair completes or the record is deleted.
        isRepairing: true,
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
        ..._repairingVideoIds(),
        for (final entry in repaired) entry.task.videoId,
      },
    );
    _logInfo(
      'Missing-file repair enqueue: ${formatLogFields({'count': repaired.length, 'ids': repaired.map((r) => r.task.videoId).take(5).join('|'), 'live': live})}',
    );
    if (live) {
      for (final entry in repaired) {
        _launcher.launch(entry.task, entry.target, forceRefreshStream: true);
      }
    }
    return repaired.length;
  }

  /// Enqueues [video] for download, replacing a stale completed record
  /// whose physical file is gone (alias-aware) while preserving its
  /// metadata; intact or in-flight duplicates are ignored.
  void addDownload(
    VideoItem video, {
    String resolution = '1080P',
    String? qualityLabel,
    String? selectedQualityUrl,
    Map<String, String> extraHeaders = const {},
    int? estimatedBytes,
  }) {
    // Re-enqueue is allowed when every matching record is a completed
    // download whose physical file is gone; such stale records (including
    // alias IDs) are replaced below instead of blocking forever. Any
    // intact completed or in-flight match still blocks duplicates.
    final aliasIds = _ref.read(videoIdAliasIndexProvider).expandAll([
      video.id,
      video.effectiveCanonicalId,
      ...video.aliasIds,
    ], sourceId: video.sourceId);
    final staleMissingIds = <String>{};
    DownloadTask? staleMissing;
    for (final t in _tasks()) {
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
    final liveDownload =
        _ref.read(liveNetworkModeProvider) &&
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
    final paths = _ref.read(storagePathsProvider);
    final fileKey = video.effectiveCanonicalId;
    // Title-named by default; numeric id only when the title is unusable.
    if (sanitizeDownloadTitleBase(effectiveVideo.title).isEmpty) {
      _logWarn(
        'Enqueue title empty, falling back to id file name: ${formatLogFields({'videoId': video.id, 'naming': 'id_fallback'})}',
      );
    }
    final taken = _takenFileNames(excludeVideoId: video.id);
    final targetPath = liveDownload
        ? resolveDownloadTargetPath(
            customDownloadDir: _ref.read(settingsProvider).customDownloadDir,
            cacheDir: paths.cacheDir,
            defaultDownloadsDir: paths.defaultDownloadsDir,
            fileKey: fileKey,
            title: effectiveVideo.title,
            takenFileNames: taken,
          )
        : './data/cache/downloads/${resolveDownloadFileName(fileKey: fileKey, title: effectiveVideo.title, takenFileNames: taken)}';
    final built = buildEnqueuedDownloadTask(
      video: effectiveVideo,
      effectiveQuality: effectiveQuality,
      liveDownload: liveDownload,
      effectiveSourceId: effectiveSourceId,
      targetPath: targetPath,
      cdnUrls: cdnUrls,
      estimatedBytes:
          estimatedBytes ??
          ((stale?.totalBytes ?? 0) > 0 ? stale!.totalBytes : null),
      selectedQualityUrl: selectedQualityUrl,
    );
    // Re-downloading a lost completed file from the detail page is a
    // repair too: stamp the persisted marker on the fresh task.
    final task = built.task.copyWith(isRepairing: staleMissing != null);
    if (built.overlay != null) _liveOverlays[video.id] = built.overlay!;
    _commit(
      [task, ..._tasks().where((t) => !staleMissingIds.contains(t.videoId))],
      // Re-downloading a lost completed file is a repair too, even when
      // it was enqueued from the detail page instead of the scan dialog.
      repairingVideoIds: staleMissing == null
          ? _repairingVideoIds()
          : {..._repairingVideoIds(), video.id},
    );
    _logInfo(
      formatDownloadTransitionLog(
        'enqueue',
        videoId: video.id,
        sourceId: effectiveSourceId,
        extra: {
          'quality': effectiveQuality,
          'candidates': cdnUrls.length,
          'live': liveDownload,
        },
      ),
    );
    if (liveDownload) {
      if (isHttpUrl(effectiveVideo.coverUrl)) {
        final settings = _ref.read(settingsProvider);
        final sourceDefaults =
            _ref.read(sourceCoverHeadersProvider)[effectiveSourceId] ??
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
        unawaited(
          _ref
              .read(coverCacheManagerProvider)
              .ensureCoverPersisted(
                video.id,
                effectiveVideo.coverUrl,
                headers: coverHeaders,
              ),
        );
      }
      _launcher.launch(
        task,
        File(targetPath),
        initialSelectedUrl: selectedQualityUrl,
        initialHeaders: extraHeaders,
      );
    }
  }
}
