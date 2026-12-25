import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
    this.hasScanned = false,
  });

  /// Whether a scan is currently running; re-entrant scans are ignored.
  final bool isScanning;

  /// Completed tasks whose physical file was missing at the last scan,
  /// pruned live as tasks change state or files reappear.
  final Set<String> missingVideoIds;

  /// Whether at least one scan has produced [missingVideoIds].
  final bool hasScanned;

  MissingDownloadScanState copyWith({
    bool? isScanning,
    Set<String>? missingVideoIds,
    bool? hasScanned,
  }) {
    return MissingDownloadScanState(
      isScanning: isScanning ?? this.isScanning,
      missingVideoIds: missingVideoIds != null
          ? Set<String>.unmodifiable(missingVideoIds)
          : this.missingVideoIds,
      hasScanned: hasScanned ?? this.hasScanned,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MissingDownloadScanState &&
          isScanning == other.isScanning &&
          hasScanned == other.hasScanned &&
          setEquals(missingVideoIds, other.missingVideoIds);

  @override
  int get hashCode => Object.hash(
    isScanning,
    hasScanned,
    Object.hashAllUnordered(missingVideoIds),
  );
}

/// Owns the missing-file scan over completed downloads.
///
/// The first read scans once so the list can badge lost files immediately;
/// [scan] re-scans on demand and overwrites the previous result. Between
/// scans the downloads stream is listened to so badges disappear as soon as
/// a repair starts downloading, completes, or the file is restored.
class MissingDownloadScanNotifier extends Notifier<MissingDownloadScanState> {
  @override
  MissingDownloadScanState build() {
    ref.listen(downloadsStoreProvider.select((s) => s.tasks), (_, tasks) {
      _pruneAgainst(tasks);
    });
    final tasks = ref.read(downloadsStoreProvider).tasks;
    return MissingDownloadScanState(
      missingVideoIds: scanMissingCompletedDownloadIds(
        tasks,
        fileExists: ref.read(downloadFileExistsProvider),
      ),
      hasScanned: true,
    );
  }

  void _pruneAgainst(List<DownloadTask> tasks) {
    if (state.missingVideoIds.isEmpty) return;
    final pruned = pruneMissingDownloadIds(
      state.missingVideoIds,
      tasks,
      fileExists: ref.read(downloadFileExistsProvider),
    );
    if (!identical(pruned, state.missingVideoIds)) {
      state = state.copyWith(missingVideoIds: pruned);
    }
  }

  /// Scans completed tasks for missing physical files, overwriting the
  /// previous result. While a scan is running, extra calls return the
  /// current set without starting a second scan.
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
    final missing = scanMissingCompletedDownloadIds(
      ref.read(downloadsStoreProvider).tasks,
      fileExists: ref.read(downloadFileExistsProvider),
    );
    state = MissingDownloadScanState(
      missingVideoIds: missing,
      hasScanned: true,
    );
    return missing;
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
    // task list clears their badges immediately and deterministically.
    _pruneAgainst(ref.read(downloadsStoreProvider).tasks);
    return repaired;
  }
}

final missingDownloadScanProvider =
    NotifierProvider<MissingDownloadScanNotifier, MissingDownloadScanState>(
      MissingDownloadScanNotifier.new,
    );
