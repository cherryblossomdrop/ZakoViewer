import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';

import 'download_legacy_rename.dart';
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

/// Chunked async variant of [scanMissingCompletedDownloadIds]: existence
/// checks run in batches with event-loop yields so a library of thousands
/// of completed downloads never blocks the UI isolate in one pass.
/// [onProgress] reports (checked, total) once per batch.
Future<Set<String>> scanMissingCompletedDownloadIdsAsync(
  List<DownloadTask> tasks, {
  required bool Function(String path) fileExists,
  int batchSize = 64,
  void Function(int checked, int total)? onProgress,
}) async {
  final missing = <String>{};
  final safeBatch = batchSize < 1 ? 1 : batchSize;
  var checked = 0;
  for (final task in tasks) {
    if (task.isCompleted &&
        (task.savePath.trim().isEmpty || !fileExists(task.savePath))) {
      missing.add(task.videoId);
    }
    if (++checked % safeBatch == 0) {
      onProgress?.call(checked, tasks.length);
      await Future<void>.delayed(Duration.zero);
    }
  }
  onProgress?.call(tasks.length, tasks.length);
  return Set<String>.unmodifiable(missing);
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
    this.scanCheckedCount = 0,
    this.scanTotalCount = 0,
    this.isRenaming = false,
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

  /// Entries checked so far by the running scan (progress display).
  final int scanCheckedCount;

  /// Entries the running scan expects to check; 0 when unknown/idle.
  final int scanTotalCount;

  /// Whether a legacy numeric-name rename batch is currently running;
  /// scans and further renames are ignored until it finishes.
  final bool isRenaming;

  MissingDownloadScanState copyWith({
    bool? isScanning,
    Set<String>? missingVideoIds,
    Set<String>? repairingVideoIds,
    bool? hasScanned,
    int? scanCheckedCount,
    int? scanTotalCount,
    bool? isRenaming,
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
      scanCheckedCount: scanCheckedCount ?? this.scanCheckedCount,
      scanTotalCount: scanTotalCount ?? this.scanTotalCount,
      isRenaming: isRenaming ?? this.isRenaming,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MissingDownloadScanState &&
          isScanning == other.isScanning &&
          hasScanned == other.hasScanned &&
          scanCheckedCount == other.scanCheckedCount &&
          scanTotalCount == other.scanTotalCount &&
          isRenaming == other.isRenaming &&
          setEquals(missingVideoIds, other.missingVideoIds) &&
          setEquals(repairingVideoIds, other.repairingVideoIds);

  @override
  int get hashCode => Object.hash(
    isScanning,
    hasScanned,
    scanCheckedCount,
    scanTotalCount,
    isRenaming,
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
  bool _pruneInFlight = false;
  List<DownloadTask>? _pendingPruneTasks;
  int _scanGeneration = 0;
  bool _explicitScanInFlight = false;
  final LegacyDownloadRenamer _legacyRenamer = LegacyDownloadRenamer();

  @override
  MissingDownloadScanState build() {
    ref.listen(downloadsStoreProvider.select((s) => s.tasks), (_, tasks) {
      _pruneAgainst(tasks);
    });
    final store = ref.read(downloadsStoreProvider);
    // Never stat thousands of files synchronously in build(): the first
    // missing-file pass runs chunked off the first frame instead.
    Future.microtask(() => unawaited(_refreshMissingChunked()));
    return MissingDownloadScanState(
      isScanning: true,
      repairingVideoIds: scanRepairingDownloadIds(
        store.tasks,
        repairingVideoIds: store.repairingVideoIds,
      ),
      scanTotalCount: store.tasks.length,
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

  /// Synchronous prune transition, no file stats: a missing id whose
  /// task was deleted or left the completed state (repair re-enqueued)
  /// drops its badge and marks repairing in the same turn, so the UI
  /// never shows a lost badge for a task already downloading again.
  void _applyPruneSync(List<DownloadTask> tasks) {
    final repairing = _repairingAgainst(tasks);
    final completedIds = {
      for (final task in tasks)
        if (task.isCompleted) task.videoId,
    };
    final nextMissing = state.missingVideoIds
        .where(completedIds.contains)
        .toSet();
    if (!setEquals(nextMissing, state.missingVideoIds) ||
        !setEquals(repairing, state.repairingVideoIds)) {
      state = state.copyWith(
        missingVideoIds: nextMissing,
        repairingVideoIds: repairing,
      );
    }
  }

  /// Coalesced, chunked prune: the state transition above is immediate,
  /// while restored-file verification (stat per still-missing id) runs
  /// in batches so task-stream emissions during downloads never re-stat
  /// every missing file synchronously per emission.
  void _pruneAgainst(List<DownloadTask> tasks) {
    if (_explicitScanInFlight) return;
    _applyPruneSync(tasks);
    if (_pruneInFlight) {
      _pendingPruneTasks = tasks;
      return;
    }
    _pruneInFlight = true;
    unawaited(() async {
      var current = tasks;
      try {
        while (true) {
          _pendingPruneTasks = null;
          if (!ref.mounted) return;
          final missingBefore = state.missingVideoIds;
          final stillMissing = missingBefore.isEmpty
              ? missingBefore
              : await scanMissingCompletedDownloadIdsAsync(
                  current
                      .where((t) => missingBefore.contains(t.videoId))
                      .toList(),
                  fileExists: ref.read(downloadFileExistsProvider),
                );
          if (!ref.mounted) return;
          // Removal-only merge: ids dropped by a synchronous transition
          // (repair/delete) or added by a newer scan while this pass
          // statted must not be resurrected or clobbered.
          final restored = missingBefore.difference(stillMissing);
          final nextMissing = state.missingVideoIds.difference(restored);
          final repairing = _repairingAgainst(_pendingPruneTasks ?? current);
          if (!setEquals(nextMissing, state.missingVideoIds) ||
              !setEquals(repairing, state.repairingVideoIds)) {
            state = state.copyWith(
              missingVideoIds: nextMissing,
              repairingVideoIds: repairing,
            );
          }
          final pending = _pendingPruneTasks;
          if (pending == null) break;
          current = pending;
        }
      } finally {
        _pruneInFlight = false;
      }
    }());
  }

  /// First-read missing pass (no orphan sweep): chunked, progress-bearing,
  /// and superseded by an explicit [scan] via the generation guard.
  Future<void> _refreshMissingChunked() async {
    // The first-read refresh is scheduled from build() as a microtask; an
    // explicit scan() started in the same turn must win. Bumping the
    // generation here would supersede that scan before it reconciles.
    if (_explicitScanInFlight) return;
    final gen = ++_scanGeneration;
    try {
      final tasks = ref.read(downloadsStoreProvider).tasks;
      final missing = await scanMissingCompletedDownloadIdsAsync(
        tasks,
        fileExists: ref.read(downloadFileExistsProvider),
        onProgress: (checked, total) {
          if (ref.mounted && gen == _scanGeneration && state.isScanning) {
            state = state.copyWith(
              scanCheckedCount: checked,
              scanTotalCount: total,
            );
          }
        },
      );
      if (!ref.mounted || gen != _scanGeneration) return;
      state = MissingDownloadScanState(
        missingVideoIds: missing,
        repairingVideoIds: _repairingAgainst(tasks),
        hasScanned: true,
      );
    } catch (_) {
      if (ref.mounted && gen == _scanGeneration) {
        state = state.copyWith(isScanning: false);
      }
    }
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
    // Re-entrant calls share the running scan; an explicit scan may
    // supersede the chunked first-read refresh (generation guard).
    if (_explicitScanInFlight || _legacyRenamer.isRunning) {
      return state.missingVideoIds;
    }
    _explicitScanInFlight = true;
    final gen = ++_scanGeneration;
    state = state.copyWith(
      isScanning: true,
      scanCheckedCount: 0,
      scanTotalCount: ref.read(downloadsStoreProvider).tasks.length,
    );
    try {
      // Yield once so the scanning state can paint before any work runs.
      await Future<void>.delayed(Duration.zero);
      if (!ref.mounted || gen != _scanGeneration) {
        return state.missingVideoIds;
      }
      // A non-completed task whose final file is back complete (moved back
      // after a failed repair) reconciles to COMPLETED here, so the scan
      // never reports "all intact" while such a task stays stuck.
      ref.read(downloadsStoreProvider.notifier).reconcileRestoredDownloads();
      await Future<void>.delayed(Duration.zero);
      if (!ref.mounted || gen != _scanGeneration) {
        return state.missingVideoIds;
      }
      await _sweepOrphanArtifactsAsync(gen);
      if (!ref.mounted || gen != _scanGeneration) {
        return state.missingVideoIds;
      }
      final tasks = ref.read(downloadsStoreProvider).tasks;
      final missing = await scanMissingCompletedDownloadIdsAsync(
        tasks,
        fileExists: ref.read(downloadFileExistsProvider),
        onProgress: (checked, total) {
          if (ref.mounted && gen == _scanGeneration) {
            state = state.copyWith(
              scanCheckedCount: checked,
              scanTotalCount: total,
            );
          }
        },
      );
      if (!ref.mounted || gen != _scanGeneration) {
        return state.missingVideoIds;
      }
      state = MissingDownloadScanState(
        missingVideoIds: missing,
        repairingVideoIds: _repairingAgainst(tasks),
        hasScanned: true,
      );
      return missing;
    } finally {
      _explicitScanInFlight = false;
      // Never leave the UI stuck in "scanning" after a failure.
      if (ref.mounted && state.isScanning && gen == _scanGeneration) {
        state = state.copyWith(isScanning: false);
      }
    }
  }

  Future<void> _sweepOrphanArtifactsAsync(int gen) async {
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
      var sinceYield = 0;
      for (final task in tasks) {
        final savePath = task.savePath.trim();
        if (savePath.isEmpty) continue;
        protectedArtifacts.add(savePath);
        final basePath = savePath.replaceFirst(RegExp(r'\.part$'), '');
        directories.add(File(basePath).parent);
        final bases = <String>{basePath};
        try {
          bases.add(
            resolveSafeDownloadFile(File(basePath), videoId: task.videoId).path,
          );
        } catch (_) {}
        if (task.isCompleted) {
          completedBases.addAll(bases);
        } else {
          // Downloading / queued / paused / failed: staging files are
          // resume assets and must survive the sweep.
          protectedBases.addAll(bases);
        }
        if (++sinceYield >= 256) {
          sinceYield = 0;
          await Future<void>.delayed(Duration.zero);
          if (!ref.mounted || gen != _scanGeneration) return;
        }
      }
      final result = await sweepOrphanDownloadArtifactsAsync(
        directories: directories,
        protectedBasePaths: protectedBases,
        completedBasePaths: completedBases,
        protectedArtifactPaths: protectedArtifacts,
        onProgress: (scanned, removed) {
          if (ref.mounted && gen == _scanGeneration) {
            state = state.copyWith(
              scanCheckedCount: scanned,
              scanTotalCount: 0,
            );
          }
        },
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

  /// Plans renames for completed downloads still carrying a legacy
  /// numeric/id file name, chunked so a large library stays smooth.
  /// The caller confirms with the user before [renameLegacyDownloads].
  Future<LegacyRenamePlan> planLegacyRenames() =>
      planLegacyDownloadRenamesAsync(
        ref.read(downloadsStoreProvider).tasks,
        fileExists: ref.read(downloadFileExistsProvider),
      );

  /// Executes a confirmed legacy rename [plan]: files and their
  /// resume assets move to the title name in batches, save paths sync
  /// to the database per batch, and per-item failures are logged and
  /// returned without stopping the rest. Returns null when a scan or
  /// another rename batch is already running.
  Future<LegacyRenameResult?> renameLegacyDownloads(
    LegacyRenamePlan plan,
  ) async {
    if (state.isScanning || _legacyRenamer.isRunning) return null;
    final logs = ref.read(logsProvider.notifier);
    state = state.copyWith(isRenaming: true);
    try {
      final result = await _legacyRenamer.renameAll(
        plan,
        syncSavePaths: (paths) => ref
            .read(downloadsStoreProvider.notifier)
            .updateTaskSavePaths(paths),
        onAssetMigrateFailed: (videoId, suffix, error) => logs.warn(
          'LegacyRename',
          'Asset migrate failed: ${formatLogFields({
            'videoId': videoId,
            'suffix': suffix,
            'error': '$error',
          })}',
        ),
      );
      if (result != null) {
        for (final failure in result.failures) {
          logs.warn(
            'LegacyRename',
            'Rename failed: ${formatLogFields({
              'videoId': failure.videoId,
              'from': failure.fromName,
              'error': failure.error,
            })}',
          );
        }
        logs.info(
          'LegacyRename',
          'Legacy rename finished: ${formatLogFields({
            'renamed': result.renamedCount,
            'collisions': result.collisionCount,
            'failed': result.failedCount,
            'skippedEmptyTitle': result.skippedEmptyTitleCount,
          })}',
        );
      }
      return result;
    } finally {
      if (ref.mounted) state = state.copyWith(isRenaming: false);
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
    // task list clears their badges and marks them repairing immediately,
    // even while an explicit scan is still in flight.
    final tasks = ref.read(downloadsStoreProvider).tasks;
    _applyPruneSync(tasks);
    _pruneAgainst(tasks);
    return repaired;
  }
}

final missingDownloadScanProvider =
    NotifierProvider<MissingDownloadScanNotifier, MissingDownloadScanState>(
      MissingDownloadScanNotifier.new,
    );
