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

/// What a finished scan presents first, in priority order: the
/// missing-file dialog, then the unfinished-repair count (paused
/// repairs included), then the legacy-rename confirmation, and only
/// then the all-intact message. The UI still offers the rename after
/// surfacing the repair count, so a paused repair cannot block the
/// rename offer indefinitely.
enum MissingScanOutcome { missingDialog, repairing, legacyRename, allIntact }

MissingScanOutcome resolveMissingScanOutcome({
  required int missingCount,
  required int repairingCount,
  required int legacyRenameCount,
}) {
  if (missingCount > 0) return MissingScanOutcome.missingDialog;
  if (repairingCount > 0) return MissingScanOutcome.repairing;
  if (legacyRenameCount > 0) return MissingScanOutcome.legacyRename;
  return MissingScanOutcome.allIntact;
}

/// Toast copy for a finished scan, or null when newly-missing files
/// need the repair dialog instead. Unfinished repairs (downloading,
/// paused, or failed) outrank all-intact.
String? missingScanToastMessage({
  required int missingCount,
  required int repairingCount,
  int pausedRepairingCount = 0,
  int failedRepairingCount = 0,
}) {
  if (missingCount > 0) return null;
  if (repairingCount <= 0) return '扫描完成，全部文件完好';
  if (pausedRepairingCount >= repairingCount) {
    return '扫描完成，$repairingCount 个文件修复已暂停，继续下载后完成修复';
  }
  if (failedRepairingCount >= repairingCount) {
    return '扫描完成，$repairingCount 个文件修复失败，待重试';
  }
  final notes = [
    if (pausedRepairingCount > 0) '含 $pausedRepairingCount 个已暂停',
    if (failedRepairingCount > 0) '含 $failedRepairingCount 个修复失败',
  ];
  return '扫描完成，$repairingCount 个文件正在修复中'
      '${notes.isEmpty ? '' : '（${notes.join('，')}）'}';
}
