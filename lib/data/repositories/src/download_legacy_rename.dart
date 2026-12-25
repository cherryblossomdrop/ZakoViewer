import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';

/// Batch rename of already-downloaded files that still carry a legacy
/// numeric/id file name (from before title-based naming) to the title
/// name new downloads get. Planning is pure bookkeeping over the task
/// list plus existence checks; execution renames one file at a time in
/// batches, yielding to the event loop so the UI never freezes, and a
/// single failure is reported per item without stopping the rest.

/// One planned rename: [fromPath] (legacy id/numeric name) moves to
/// [toPath] (title name, `-<id>` suffixed when [usedIdSuffix]).
@immutable
class LegacyRenameItem {
  const LegacyRenameItem({
    required this.videoId,
    required this.title,
    required this.fromPath,
    required this.toPath,
    required this.usedIdSuffix,
  });

  final String videoId;
  final String title;
  final String fromPath;
  final String toPath;

  /// True when the plain title name was taken and the `-<id>` (or
  /// `-<id>-N`) collision suffix had to be appended.
  final bool usedIdSuffix;

  String get fromName => path.basename(fromPath);
  String get toName => path.basename(toPath);
}

/// Result of scanning completed downloads for legacy file names.
@immutable
class LegacyRenamePlan {
  const LegacyRenamePlan({
    required this.items,
    required this.skippedEmptyTitleCount,
    required this.skippedAlreadyTitledCount,
    required this.skippedMissingCount,
  });

  /// Renames ready to execute, in task-list order.
  final List<LegacyRenameItem> items;

  /// Legacy-named files kept as-is because the title sanitizes to
  /// empty, so there is no title name to adopt.
  final int skippedEmptyTitleCount;

  /// Completed files already carrying a title-derived name; untouched.
  final int skippedAlreadyTitledCount;

  /// Legacy-named records whose physical file is gone; those belong to
  /// the missing-file repair flow, which adopts the title name itself.
  final int skippedMissingCount;

  bool get isEmpty => items.isEmpty;

  /// Planned renames that needed the `-<id>` collision suffix.
  int get collisionCount => items.where((item) => item.usedIdSuffix).length;
}

/// One failed rename inside a batch; the batch continues past it.
@immutable
class LegacyRenameFailure {
  const LegacyRenameFailure({
    required this.videoId,
    required this.fromPath,
    required this.toPath,
    required this.error,
  });

  final String videoId;
  final String fromPath;
  final String toPath;
  final String error;

  String get fromName => path.basename(fromPath);
}

/// Outcome of executing a [LegacyRenamePlan].
@immutable
class LegacyRenameResult {
  const LegacyRenameResult({
    required this.renamedCount,
    required this.collisionCount,
    required this.skippedEmptyTitleCount,
    required this.failures,
  });

  final int renamedCount;

  /// Successful renames that used the `-<id>` collision suffix.
  final int collisionCount;

  /// Carried over from the plan for the summary report.
  final int skippedEmptyTitleCount;

  /// Per-item failures, in plan order; empty when all renamed.
  final List<LegacyRenameFailure> failures;

  int get failedCount => failures.length;
}

/// Whether [baseName] (no extension) is a legacy fallback name: pure
/// digits, the raw video id, or the sanitized id a title-less download
/// would have been saved under.
bool _isLegacyIdBaseName(String baseName, String videoId) {
  if (RegExp(r'^\d+$').hasMatch(baseName)) return true;
  if (baseName == videoId) return true;
  final idFileName = resolveDownloadFileName(fileKey: videoId);
  return baseName.toLowerCase() ==
      path.basenameWithoutExtension(idFileName).toLowerCase();
}

class _LegacyRenamePlanner {
  _LegacyRenamePlanner(List<DownloadTask> tasks, this._fileExists) {
    for (final task in tasks) {
      final savePath = task.savePath.trim();
      if (savePath.isEmpty) continue;
      final basePath = savePath.replaceFirst(RegExp(r'\.part$'), '');
      _takenByDirectory
          .putIfAbsent(path.dirname(basePath).toLowerCase(), () => <String>{})
          .add(path.basename(basePath));
    }
  }

  final bool Function(String path) _fileExists;
  final Map<String, Set<String>> _takenByDirectory = {};
  final List<LegacyRenameItem> _items = [];
  var _skippedEmptyTitle = 0;
  var _skippedAlreadyTitled = 0;
  var _skippedMissing = 0;

  void add(DownloadTask task) {
    if (!task.isCompleted) return;
    final savePath = task.savePath.trim();
    if (savePath.isEmpty || savePath.endsWith('.part')) {
      _skippedMissing++;
      return;
    }
    final baseName = path.basenameWithoutExtension(savePath);
    if (!_isLegacyIdBaseName(baseName, task.videoId)) {
      _skippedAlreadyTitled++;
      return;
    }
    if (!_fileExists(savePath)) {
      _skippedMissing++;
      return;
    }
    final titleBase = sanitizeDownloadTitleBase(task.title);
    if (titleBase.isEmpty) {
      _skippedEmptyTitle++;
      return;
    }
    if (titleBase.toLowerCase() == baseName.toLowerCase()) {
      // Numeric title already reflected in the file name.
      _skippedAlreadyTitled++;
      return;
    }
    final directory = path.dirname(savePath);
    final taken = _takenByDirectory.putIfAbsent(
      directory.toLowerCase(),
      () => <String>{},
    );
    var targetName = resolveDownloadFileName(
      fileKey: task.videoId,
      title: task.title,
      takenFileNames: taken,
    );
    // A stray file with no task behind it still counts as taken, so it
    // is never overwritten; the `-<id>` suffix chain resolves it.
    var attempts = 0;
    while (attempts < 100 && _fileExists(path.join(directory, targetName))) {
      taken.add(targetName);
      targetName = resolveDownloadFileName(
        fileKey: task.videoId,
        title: task.title,
        takenFileNames: taken,
      );
      attempts++;
    }
    taken.add(targetName);
    _items.add(
      LegacyRenameItem(
        videoId: task.videoId,
        title: task.title,
        fromPath: savePath,
        toPath: path.join(directory, targetName),
        usedIdSuffix:
            targetName.toLowerCase() != '$titleBase.mp4'.toLowerCase(),
      ),
    );
  }

  LegacyRenamePlan finish() => LegacyRenamePlan(
    items: List<LegacyRenameItem>.unmodifiable(_items),
    skippedEmptyTitleCount: _skippedEmptyTitle,
    skippedAlreadyTitledCount: _skippedAlreadyTitled,
    skippedMissingCount: _skippedMissing,
  );
}

/// Builds the legacy-rename plan over [tasks] in batches with
/// event-loop yields, so scanning a large library never blocks the UI.
/// Only completed tasks whose file exists and still carries an
/// id/numeric name with a usable title enter the plan; title naming,
/// sanitization, and collision suffixes reuse the same resolvers as
/// fresh downloads and missing-file repair.
Future<LegacyRenamePlan> planLegacyDownloadRenamesAsync(
  List<DownloadTask> tasks, {
  required bool Function(String path) fileExists,
  int batchSize = 64,
  void Function(int checked, int total)? onProgress,
}) async {
  final planner = _LegacyRenamePlanner(tasks, fileExists);
  final safeBatch = batchSize < 1 ? 1 : batchSize;
  var checked = 0;
  for (final task in tasks) {
    planner.add(task);
    if (++checked % safeBatch == 0) {
      onProgress?.call(checked, tasks.length);
      await Future<void>.delayed(Duration.zero);
    }
  }
  onProgress?.call(tasks.length, tasks.length);
  return planner.finish();
}

/// Executes legacy rename plans one file at a time. A second
/// [renameAll] while one is running returns null instead of
/// interleaving renames over the same plan.
class LegacyDownloadRenamer {
  bool _running = false;

  bool get isRunning => _running;

  /// Renames every item in [plan], migrating `.part` / `.meta` /
  /// `.meta.tmp` / `.hls_tmp` assets with each file, and reports the
  /// new save paths through [syncSavePaths] once per batch so the
  /// database stays in step without a write per file. Yields to the
  /// event loop between batches; per-item failures are collected in
  /// the result and never stop the remaining renames. Returns null
  /// when a rename batch is already running.
  Future<LegacyRenameResult?> renameAll(
    LegacyRenamePlan plan, {
    required void Function(Map<String, String> newSavePathsByVideoId)
    syncSavePaths,
    int batchSize = 8,
    void Function(int done, int total)? onProgress,
    void Function(String videoId, String suffix, Object error)?
    onAssetMigrateFailed,
  }) async {
    if (_running) return null;
    _running = true;
    var renamed = 0;
    var collisions = 0;
    final failures = <LegacyRenameFailure>[];
    final pendingSync = <String, LegacyRenameItem>{};

    void flushSync() {
      if (pendingSync.isEmpty) return;
      final batch = Map<String, LegacyRenameItem>.of(pendingSync);
      pendingSync.clear();
      try {
        syncSavePaths({
          for (final entry in batch.entries) entry.key: entry.value.toPath,
        });
      } catch (e) {
        // Files already moved; surface the unsynced records per item
        // instead of pretending the batch fully succeeded.
        for (final item in batch.values) {
          failures.add(
            LegacyRenameFailure(
              videoId: item.videoId,
              fromPath: item.fromPath,
              toPath: item.toPath,
              error: 'savePath sync failed: $e',
            ),
          );
        }
      }
    }

    try {
      final safeBatch = batchSize < 1 ? 1 : batchSize;
      var done = 0;
      for (final item in plan.items) {
        try {
          renameCompletedDownloadFile(
            current: File(item.fromPath),
            target: File(item.toPath),
            onAssetMigrateFailed: (suffix, error) =>
                onAssetMigrateFailed?.call(item.videoId, suffix, error),
          );
          renamed++;
          if (item.usedIdSuffix) collisions++;
          pendingSync[item.videoId] = item;
        } catch (e) {
          failures.add(
            LegacyRenameFailure(
              videoId: item.videoId,
              fromPath: item.fromPath,
              toPath: item.toPath,
              error: '$e',
            ),
          );
        }
        done++;
        onProgress?.call(done, plan.items.length);
        if (done % safeBatch == 0) {
          flushSync();
          await Future<void>.delayed(Duration.zero);
        }
      }
      flushSync();
    } finally {
      _running = false;
    }
    return LegacyRenameResult(
      renamedCount: renamed,
      collisionCount: collisions,
      skippedEmptyTitleCount: plan.skippedEmptyTitleCount,
      failures: List<LegacyRenameFailure>.unmodifiable(failures),
    );
  }
}
