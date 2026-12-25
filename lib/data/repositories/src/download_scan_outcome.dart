import 'package:zako_viewer/data/models/models_api.dart';

/// Scan-result presentation priority and summary copy for the
/// missing-file scan, kept apart from the scan notifier itself.

/// Subset of [repairingVideoIds] whose repair is currently paused.
Set<String> scanPausedRepairingDownloadIds(
  Iterable<DownloadTask> tasks, {
  required Set<String> repairingVideoIds,
}) => Set<String>.unmodifiable({
  for (final task in tasks)
    if (repairingVideoIds.contains(task.videoId) &&
        (task.isPaused || task.phase == DownloadTaskPhase.paused))
      task.videoId,
});

/// Non-completed tasks that are not known repairs: downloading,
/// queued, paused, or failed downloads carrying no persisted repair
/// marker (for example a repair paused before the marker existed).
/// There is no reliable evidence such a task ever completed, so it
/// is never guessed to be a repair; it is reported honestly as
/// unfinished and still blocks the all-intact message.
Set<String> scanUnfinishedDownloadIds(
  Iterable<DownloadTask> tasks, {
  required Set<String> repairingVideoIds,
}) => Set<String>.unmodifiable({
  for (final task in tasks)
    if (!task.isCompleted && !repairingVideoIds.contains(task.videoId))
      task.videoId,
});

/// Subset of [unfinishedVideoIds] currently paused.
Set<String> scanPausedUnfinishedDownloadIds(
  Iterable<DownloadTask> tasks, {
  required Set<String> unfinishedVideoIds,
}) => Set<String>.unmodifiable({
  for (final task in tasks)
    if (unfinishedVideoIds.contains(task.videoId) &&
        (task.isPaused || task.phase == DownloadTaskPhase.paused))
      task.videoId,
});

/// What a finished scan presents first, in priority order: the
/// missing-file dialog, then the unfinished-repair count (paused
/// repairs included), then other unfinished tasks, then the
/// legacy-rename confirmation, and only then the all-intact
/// message. The UI still offers the rename after surfacing the
/// counts, so an unfinished task cannot block the rename offer.
enum MissingScanOutcome {
  missingDialog,
  repairing,
  unfinished,
  legacyRename,
  allIntact,
}

MissingScanOutcome resolveMissingScanOutcome({
  required int missingCount,
  required int repairingCount,
  required int legacyRenameCount,
  int unfinishedCount = 0,
}) {
  if (missingCount > 0) return MissingScanOutcome.missingDialog;
  if (repairingCount > 0) return MissingScanOutcome.repairing;
  if (unfinishedCount > 0) return MissingScanOutcome.unfinished;
  if (legacyRenameCount > 0) return MissingScanOutcome.legacyRename;
  return MissingScanOutcome.allIntact;
}

/// Toast copy for a finished scan, or null when newly-missing files
/// need the repair dialog instead. Unfinished repairs (downloading,
/// paused, or failed) and any other unfinished task outrank
/// all-intact: while anything is unfinished the scan never claims
/// every file is intact.
String? missingScanToastMessage({
  required int missingCount,
  required int repairingCount,
  int pausedRepairingCount = 0,
  int failedRepairingCount = 0,
  int unfinishedCount = 0,
  int pausedUnfinishedCount = 0,
}) {
  if (missingCount > 0) return null;
  final unfinishedNote = unfinishedCount <= 0
      ? ''
      : '$unfinishedCount 个任务未完成'
            '${pausedUnfinishedCount > 0 ? '（已暂停 $pausedUnfinishedCount 个）' : ''}';
  if (repairingCount <= 0) {
    return unfinishedNote.isEmpty
        ? '扫描完成，全部文件完好'
        : '扫描完成，$unfinishedNote';
  }
  final String repairingCore;
  if (pausedRepairingCount >= repairingCount) {
    repairingCore = '$repairingCount 个文件修复已暂停，继续下载后完成修复';
  } else if (failedRepairingCount >= repairingCount) {
    repairingCore = '$repairingCount 个文件修复失败，待重试';
  } else {
    final notes = [
      if (pausedRepairingCount > 0) '含 $pausedRepairingCount 个已暂停',
      if (failedRepairingCount > 0) '含 $failedRepairingCount 个修复失败',
    ];
    repairingCore =
        '$repairingCount 个文件正在修复中'
        '${notes.isEmpty ? '' : '（${notes.join('，')}）'}';
  }
  return '扫描完成，$repairingCore'
      '${unfinishedNote.isEmpty ? '' : '，另有 $unfinishedNote'}';
}
