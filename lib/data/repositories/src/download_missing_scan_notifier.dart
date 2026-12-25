import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'downloads_store_notifier.dart';

/// Physical-existence predicate for a completed download's [DownloadTask.savePath].
///
/// Defaults to the platform layer's [localFileExistsSync] so feature and
/// shared layers never touch `dart:io` directly; tests override this provider
/// with an in-memory fake instead of touching the real disk.
final downloadFileExistsProvider = Provider<bool Function(String)>(
  (ref) => localFileExistsSync,
);

/// Returns the videoIds of completed tasks whose physical file is gone.
///
/// Only completed tasks are judged missing here; non-completed tasks are
/// reconciled against a restored complete file by
/// [MissingDownloadScanNotifier.scan] instead. An empty
/// [DownloadTask.savePath] counts as missing because there is no local
/// file to play.
Set<String> scanMissingCompletedDownloadIds(
  Iterable<DownloadTask> tasks, {
  required bool Function(String path) fileExists,
}) {
  return Set<String>.unmodifiable({
    for (final task in tasks)
      if (task.isCompleted &&
          (task.savePath.trim().isEmpty || !fileExists(task.savePath)))
        task.videoId,
  });
}

/// Returns the videoIds currently being repaired: marked by a missing-file
/// repair enqueue (or previously seen missing) and actively downloading
/// again. Ordinary fresh downloads, paused/failed repairs, and completed
/// tasks never count, so the scan can tell "repairing" apart from both
/// "missing" and "all intact".
Set<String> scanRepairingDownloadIds(
  Iterable<DownloadTask> tasks, {
  required Set<String> repairingVideoIds,
}) {
  return Set<String>.unmodifiable({
    for (final task in tasks)
      if (repairingVideoIds.contains(task.videoId) &&
          !task.isCompleted &&
          !task.isPaused &&
          !task.isError &&
          (task.phase == DownloadTaskPhase.queued ||
              task.phase == DownloadTaskPhase.resolving ||
              task.phase == DownloadTaskPhase.connecting ||
              task.phase == DownloadTaskPhase.downloading))
        task.videoId,
  });
}

/// Toast copy for a finished scan, or null when newly-missing files need
/// the repair-confirmation dialog instead. Repairing files outrank the
/// all-intact message: a repair still downloading is not "all intact".
String? missingScanToastMessage({
  required int missingCount,
  required int repairingCount,
}) {
  if (missingCount > 0) return null;
  if (repairingCount > 0) {
    return '扫描完成，$repairingCount 个文件正在修复中';
  }
  return '扫描完成，全部文件完好';
}

/// Drops ids from [missingVideoIds] that no longer describe a lost file:
/// the task was deleted, left the completed state (repair downloading), or
/// its file exists again (repair finished / externally restored).
Set<String> pruneMissingDownloadIds(
  Set<String> missingVideoIds,
  Iterable<DownloadTask> tasks, {
  required bool Function(String path) fileExists,
}) {
  if (missingVideoIds.isEmpty) return missingVideoIds;
  final stillMissing = scanMissingCompletedDownloadIds(
    tasks.where((task) => missingVideoIds.contains(task.videoId)),
    fileExists: fileExists,
  );
  return stillMissing.length == missingVideoIds.length
      ? missingVideoIds
      : stillMissing;
}

/// Shared missing-file scan state for the offline downloads list.
@immutable
class MissingDownloadScanState {
  const MissingDownloadScanState({
    this.isScanning = false,
    this.missingVideoIds = const <String>{},
    this.repairingVideoIds = const <String>{},
    this.hasScanned = false,
  });

  /// Whether a scan is currently running; re-entrant scans are ignored.
  final bool isScanning;

  /// Completed tasks whose physical file was missing at the last scan,
  /// pruned live as tasks change state or files reappear.
  final Set<String> missingVideoIds;

  /// Lost files whose repair download is currently in flight. Kept apart
  /// from [missingVideoIds] so the UI never reports all-intact mid-repair.
  final Set<String> repairingVideoIds;

  /// Whether at least one scan has produced [missingVideoIds].
  final bool hasScanned;

  MissingDownloadScanState copyWith({
    bool? isScanning,
    Set<String>? missingVideoIds,
    Set<String>? repairingVideoIds,
    bool? hasScanned,
  }) {
    return MissingDownloadScanState(
      isScanning: isScanning ?? this.isScanning,
      missingVideoIds: missingVideoIds != null
          ? Set<String>.unmodifiable(missingVideoIds)
          : this.missingVideoIds,
      repairingVideoIds: repairingVideoIds != null
          ? Set<String>.unmodifiable(repairingVideoIds)
          : this.repairingVideoIds,
      hasScanned: hasScanned ?? this.hasScanned,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MissingDownloadScanState &&
          isScanning == other.isScanning &&
          hasScanned == other.hasScanned &&
          setEquals(missingVideoIds, other.missingVideoIds) &&
          setEquals(repairingVideoIds, other.repairingVideoIds);

  @override
  int get hashCode => Object.hash(
    isScanning,
    hasScanned,
    Object.hashAllUnordered(missingVideoIds),
    Object.hashAllUnordered(repairingVideoIds),
  );
}

/// Owns the missing-file scan over completed downloads.
///
/// The first read scans once so the list can badge lost files immediately;
/// [scan] re-scans on demand and overwrites the previous result. Between
/// scans the downloads stream is listened to so badges disappear as soon as
/// a repair starts downloading, completes, or the file is restored, while
/// the repairing set tracks repairs still in flight.
class MissingDownloadScanNotifier extends Notifier<MissingDownloadScanState> {
  @override
  MissingDownloadScanState build() {
    ref.listen(downloadsStoreProvider.select((s) => s.tasks), (_, tasks) {
      _pruneAgainst(tasks);
    });
    final store = ref.read(downloadsStoreProvider);
    return MissingDownloadScanState(
      missingVideoIds: scanMissingCompletedDownloadIds(
        store.tasks,
        fileExists: ref.read(downloadFileExistsProvider),
      ),
      repairingVideoIds: scanRepairingDownloadIds(
        store.tasks,
        repairingVideoIds: store.repairingVideoIds,
      ),
      hasScanned: true,
    );
  }

  Set<String> _repairingAgainst(List<DownloadTask> tasks) {
    // A task seen missing that has since left the completed state is a
    // repair in flight even if the store marker was somehow not recorded.
    final marked = <String>{
      ...ref.read(downloadsStoreProvider).repairingVideoIds,
      ...state.missingVideoIds,
      ...state.repairingVideoIds,
    };
    return scanRepairingDownloadIds(tasks, repairingVideoIds: marked);
  }

  void _pruneAgainst(List<DownloadTask> tasks) {
    final prunedMissing = pruneMissingDownloadIds(
      state.missingVideoIds,
      tasks,
      fileExists: ref.read(downloadFileExistsProvider),
    );
    final repairing = _repairingAgainst(tasks);
    if (identical(prunedMissing, state.missingVideoIds) &&
        setEquals(repairing, state.repairingVideoIds)) {
      return;
    }
    state = state.copyWith(
      missingVideoIds: prunedMissing,
      repairingVideoIds: repairing,
    );
  }

  /// Scans completed tasks for missing physical files, overwriting the
  /// previous result. While a scan is running, extra calls return the
  /// current set without starting a second scan.
  ///
  /// Also reconciles restored files and sweeps orphan staging artifacts
  /// (`.hls_tmp` / `.meta` / `.part` with no unfinished task behind them)
  /// from the download directory, so residual garbage cannot accumulate
  /// across move-out / move-back repair cycles.
  Future<Set<String>> scan() async {
    if (state.isScanning) return state.missingVideoIds;
    state = state.copyWith(isScanning: true);
    // Yield once so the scanning state can paint before the synchronous
    // existence checks run.
    await Future<void>.delayed(Duration.zero);
    if (!ref.mounted) return state.missingVideoIds;
    // A non-completed task whose final file is back complete (moved back
    // after a failed repair) reconciles to COMPLETED here, so the scan
    // never reports "all intact" while such a task stays stuck.
    ref.read(downloadsStoreProvider.notifier).reconcileRestoredDownloads();
    if (!ref.mounted) return state.missingVideoIds;
    _sweepOrphanArtifacts();
    if (!ref.mounted) return state.missingVideoIds;
    final tasks = ref.read(downloadsStoreProvider).tasks;
    final missing = scanMissingCompletedDownloadIds(
      tasks,
      fileExists: ref.read(downloadFileExistsProvider),
    );
    state = MissingDownloadScanState(
      missingVideoIds: missing,
      repairingVideoIds: _repairingAgainst(tasks),
      hasScanned: true,
    );
    return missing;
  }

  void _sweepOrphanArtifacts() {
    final logs = ref.read(logsProvider.notifier);
    try {
      final tasks = ref.read(downloadsStoreProvider).tasks;
      final paths = ref.read(storagePathsProvider);
      final directories = <Directory>{
        Directory(
          resolveDownloadDirectory(
            customDownloadDir: ref.read(settingsProvider).customDownloadDir,
            cacheDir: paths.cacheDir,
            defaultDownloadsDir: paths.defaultDownloadsDir,
          ),
        ),
      };
      final protectedBases = <String>{};
      final completedBases = <String>{};
      final protectedArtifacts = <String>{};
      for (final task in tasks) {
        final savePath = task.savePath.trim();
        if (savePath.isEmpty) continue;
        protectedArtifacts.add(savePath);
        final basePath = savePath.replaceFirst(RegExp(r'\.part$'), '');
        directories.add(File(basePath).parent);
        final bases = <String>{basePath};
        try {
          bases.add(
            resolveSafeDownloadFile(
              File(basePath),
              videoId: task.videoId,
            ).path,
          );
        } catch (_) {}
        if (task.isCompleted) {
          completedBases.addAll(bases);
        } else {
          // Downloading / queued / paused / failed: staging files are
          // resume assets and must survive the sweep.
          protectedBases.addAll(bases);
        }
      }
      final result = sweepOrphanDownloadArtifacts(
        directories: directories,
        protectedBasePaths: protectedBases,
        completedBasePaths: completedBases,
        protectedArtifactPaths: protectedArtifacts,
        onWarn: (m) => logs.warn('MissingDownloadScan', m),
      );
      logs.info(
        'MissingDownloadScan',
        'Orphan download artifact sweep: ${formatLogFields({'removed': result.removedCount, 'bytes': result.removedBytes, 'failed': result.failedCount, 'keptProtected': result.skippedProtectedCount, 'truncated': result.truncated, 'dirs': directories.length})}',
      );
    } catch (e) {
      logs.warn('MissingDownloadScan', 'Orphan artifact sweep failed: $e');
    }
  }

  /// Re-enqueues every currently-missing completed task for download via
  /// the downloads store, preserving its metadata and source. Returns how
  /// many tasks actually entered the downloading state.
  int repairMissingDownloads() {
    final requested = state.missingVideoIds;
    if (requested.isEmpty) return 0;
    final repaired = ref
        .read(downloadsStoreProvider.notifier)
        .repairMissingDownloads(requested);
    // Repaired tasks are no longer completed, so pruning against the fresh
    // task list clears their badges and marks them repairing immediately.
    _pruneAgainst(ref.read(downloadsStoreProvider).tasks);
    return repaired;
  }
}

final missingDownloadScanProvider =
    NotifierProvider<MissingDownloadScanNotifier, MissingDownloadScanState>(
      MissingDownloadScanNotifier.new,
    );
