import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_toast.dart';

/// After a scan-repair pass, offers to rename already-downloaded
/// files that still carry a legacy numeric/id file name to their
/// title name. Shows the count plus up to three examples and only
/// renames on explicit confirmation; the batch itself runs chunked
/// in the repositories layer so the UI stays responsive, and the
/// result (renamed / collision-suffixed / failed / empty-title
/// skipped) is reported by toast. Returns true when a rename dialog
/// was presented, so the caller can skip its all-intact toast.
Future<bool> offerLegacyDownloadRename(
  BuildContext context,
  WidgetRef ref, {
  int repairingCount = 0,
}) async {
  final scanNotifier = ref.read(missingDownloadScanProvider.notifier);
  final LegacyRenamePlan plan = await scanNotifier.planLegacyRenames();
  if (!context.mounted || plan.isEmpty) return false;
  final examples = plan.items
      .take(3)
      .map((LegacyRenameItem item) => '${item.fromName} → ${item.toName}')
      .join('\n');
  final notes = <String>[
    if (plan.skippedEmptyTitleCount > 0)
      '另有 ${plan.skippedEmptyTitleCount} 个文件因标题为空保持原名。',
    if (repairingCount > 0) '另有 $repairingCount 个文件正在修复中。',
  ];
  final confirmed = await showZakoConfirmDialog(
    context: context,
    title: '文件改名',
    message:
        '发现 ${plan.items.length} 个已下载文件仍是数字文件名，'
        '可按标题改名：\n$examples\n'
        '只改文件名，不影响播放、收藏与观看记录。'
        '${notes.isEmpty ? '' : '\n${notes.join()}'}',
    cancelLabel: '取消操作',
    confirmLabel: '立即改名',
    isDestructive: false,
  );
  if (!confirmed || !context.mounted) return true;
  final LegacyRenameResult? result = await scanNotifier.renameLegacyDownloads(
    plan,
  );
  if (!context.mounted) return true;
  if (result == null) {
    ZakoToast.show(context, '正在改名，请稍候再试');
    return true;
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
  return true;
}
