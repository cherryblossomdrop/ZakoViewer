import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_toast.dart';

/// Outcome of offering the legacy rename after a scan, so the caller
/// can still surface the unfinished-repair count after a cancel and
/// never falls through to the all-intact toast once a dialog showed.
enum LegacyRenameOfferOutcome { notOffered, cancelled, completed }

/// After a scan-repair pass, offers to rename already-downloaded
/// files that still carry a legacy numeric/id file name to their
/// title name. Shows the count plus up to three examples and only
/// renames on explicit confirmation; the batch itself runs chunked
/// in the repositories layer so the UI stays responsive, and the
/// result (renamed / collision-suffixed / failed / empty-title
/// skipped) is reported by toast. The unfinished-repair count
/// (paused repairs included) is noted in the dialog itself, so it
/// outranks all-intact without blocking the rename offer.
Future<LegacyRenameOfferOutcome> offerLegacyDownloadRename(
  BuildContext context,
  WidgetRef ref, {
  int repairingCount = 0,
  int pausedRepairingCount = 0,
  int unfinishedCount = 0,
  int pausedUnfinishedCount = 0,
  LegacyRenamePlan? plan,
}) async {
  final scanNotifier = ref.read(missingDownloadScanProvider.notifier);
  final LegacyRenamePlan renamePlan =
      plan ?? await scanNotifier.planLegacyRenames();
  if (!context.mounted || renamePlan.isEmpty) {
    return LegacyRenameOfferOutcome.notOffered;
  }
  final examples = renamePlan.items
      .take(3)
      .map((LegacyRenameItem item) => '${item.fromName} → ${item.toName}')
      .join('\n');
  final notes = <String>[
    if (renamePlan.skippedEmptyTitleCount > 0)
      '另有 ${renamePlan.skippedEmptyTitleCount} 个文件因标题为空保持原名。',
    if (pausedRepairingCount > 0 && pausedRepairingCount >= repairingCount)
      '另有 $repairingCount 个文件修复已暂停，继续下载后完成修复。'
    else if (repairingCount > 0)
      '另有 $repairingCount 个文件正在修复中'
          '${pausedRepairingCount > 0 ? '（含 $pausedRepairingCount 个已暂停）' : ''}。',
    if (unfinishedCount > 0)
      '另有 $unfinishedCount 个任务未完成'
          '${pausedUnfinishedCount > 0 ? '（已暂停 $pausedUnfinishedCount 个）' : ''}。',
  ];
  final confirmed = await showZakoConfirmDialog(
    context: context,
    title: '文件改名',
    message:
        '发现 ${renamePlan.items.length} 个已下载文件仍是数字文件名，'
        '可按标题改名：\n$examples\n'
        '只改文件名，不影响播放、收藏与观看记录。'
        '${notes.isEmpty ? '' : '\n${notes.join()}'}',
    cancelLabel: '取消操作',
    confirmLabel: '立即改名',
    isDestructive: false,
  );
  if (!confirmed || !context.mounted) {
    return LegacyRenameOfferOutcome.cancelled;
  }
  final LegacyRenameResult? result = await scanNotifier.renameLegacyDownloads(
    renamePlan,
  );
  if (!context.mounted) return LegacyRenameOfferOutcome.completed;
  if (result == null) {
    ZakoToast.show(context, '正在改名，请稍候再试');
    return LegacyRenameOfferOutcome.completed;
  }
  final parts = <String>['改名完成：成功 ${result.renamedCount} 个'];
  if (result.collisionCount > 0) {
    parts.add('重名加后缀 ${result.collisionCount} 个');
  }
  if (result.failedCount > 0) {
    final LegacyRenameFailure first = result.failures.first;
    parts.add('失败 ${result.failedCount} 个（如 ${first.fromName}）');
  }
  if (result.skippedEmptyTitleCount > 0) {
    parts.add('标题为空跳过 ${result.skippedEmptyTitleCount} 个');
  }
  ZakoToast.show(context, parts.join('，'));
  return LegacyRenameOfferOutcome.completed;
}

/// Scans completed downloads for lost physical files. Presentation
/// priority: missing-file dialog > unfinished-repair count (paused
/// repairs included) > other unfinished tasks (downloading, queued,
/// paused, or failed, noted in dialogs and the summary toast) >
/// legacy numeric-name rename confirmation > all-intact toast. An
/// unfinished task therefore never reads as all-intact, and it does
/// not block the rename offer either.
Future<void> runDownloadScanRepairFlow(
  BuildContext context,
  WidgetRef ref, {
  required VoidCallback onRepairStarted,
}) async {
  final scanNotifier = ref.read(missingDownloadScanProvider.notifier);
  final scanState = ref.read(missingDownloadScanProvider);
  if (scanState.isScanning || scanState.isRenaming) return;
  final missing = await scanNotifier.scan();
  if (!context.mounted) return;
  final repairingIds =
      ref.read(missingDownloadScanProvider).repairingVideoIds;
  final tasks = ref.read(downloadsStoreProvider).tasks;
  final repairingCount = repairingIds.length;
  final pausedCount = scanPausedRepairingDownloadIds(
    tasks,
    repairingVideoIds: repairingIds,
  ).length;
  final failedCount = tasks
      .where((t) => repairingIds.contains(t.videoId) && t.isError)
      .length;
  // Every other non-completed task counts too: an unmarked paused
  // task (e.g. a repair started before the persisted marker) must
  // never let the scan claim all files are intact.
  final unfinishedIds = scanUnfinishedDownloadIds(
    tasks,
    repairingVideoIds: repairingIds,
  );
  final unfinishedCount = unfinishedIds.length;
  final pausedUnfinishedCount = scanPausedUnfinishedDownloadIds(
    tasks,
    unfinishedVideoIds: unfinishedIds,
  ).length;
  String unfinishedNote() => unfinishedCount > 0
      ? '另有 $unfinishedCount 个任务未完成'
            '${pausedUnfinishedCount > 0 ? '（已暂停 $pausedUnfinishedCount 个）' : ''}。'
      : '';
  String repairingNote() =>
      (pausedCount >= repairingCount && repairingCount > 0
          ? '另有 $repairingCount 个文件修复已暂停，继续下载后完成修复。'
          : (repairingCount > 0
                ? '另有 $repairingCount 个文件正在修复中'
                      '${pausedCount > 0 ? '（含 $pausedCount 个已暂停）' : ''}。'
                : '')) +
      unfinishedNote();
  void showScanToast() {
    final message = missingScanToastMessage(
      missingCount: 0,
      repairingCount: repairingCount,
      pausedRepairingCount: pausedCount,
      failedRepairingCount: failedCount,
      unfinishedCount: unfinishedCount,
      pausedUnfinishedCount: pausedUnfinishedCount,
    );
    if (message != null) ZakoToast.show(context, message);
  }

  if (missing.isNotEmpty) {
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: '发现丢失文件',
      message:
          '共 ${missing.length} 个已完成文件已丢失，是否重新下载修复？'
          '${repairingNote()}'
          '修复期间将保留原有标题、封面与画质信息。',
      cancelLabel: '取消操作',
      confirmLabel: '立即修复',
      isDestructive: false,
    );
    if (confirmed && context.mounted) {
      final repaired = scanNotifier.repairMissingDownloads();
      if (!context.mounted) return;
      if (repaired > 0) {
        onRepairStarted();
        ZakoToast.show(context, '已开始修复 $repaired 个丢失文件');
      } else {
        ZakoToast.show(context, '暂无可修复的丢失文件');
      }
    }
    if (!context.mounted) return;
    await offerLegacyDownloadRename(
      context,
      ref,
      repairingCount: repairingCount,
      pausedRepairingCount: pausedCount,
      unfinishedCount: unfinishedCount,
      pausedUnfinishedCount: pausedUnfinishedCount,
    );
    return;
  }
  // No newly missing files: plan the rename first so the outcome
  // priority (repairing > rename > all-intact) is explicit, then
  // offer it with the repair count noted inside the dialog.
  final plan = await scanNotifier.planLegacyRenames();
  if (!context.mounted) return;
  final outcome = resolveMissingScanOutcome(
    missingCount: 0,
    repairingCount: repairingCount,
    legacyRenameCount: plan.items.length,
    unfinishedCount: unfinishedCount,
  );
  if (outcome == MissingScanOutcome.allIntact) {
    showScanToast();
    return;
  }
  final offered = await offerLegacyDownloadRename(
    context,
    ref,
    repairingCount: repairingCount,
    pausedRepairingCount: pausedCount,
    unfinishedCount: unfinishedCount,
    pausedUnfinishedCount: pausedUnfinishedCount,
    plan: plan,
  );
  if (!context.mounted) return;
  // Rename outranks all-intact: cancelling it never falls through to
  // that toast, but unfinished counts are still summarized.
  if (offered == LegacyRenameOfferOutcome.notOffered ||
      (offered == LegacyRenameOfferOutcome.cancelled &&
          (repairingCount > 0 || unfinishedCount > 0))) {
    showScanToast();
  }
}
