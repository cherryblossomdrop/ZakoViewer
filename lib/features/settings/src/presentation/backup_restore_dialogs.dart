import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import '../../../../core/platform/platform_capabilities_bridge.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_tokens.dart';
import 'package:zako_viewer/data/backup/backup_api.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../application/backup_restore_notifier.dart';

/// Non-dismissible progress modal blocking accidental back/dismiss during large
/// streaming ZIP export or restore operations (aligned with original Kotlin UX).
class BackupProgressDialog extends ConsumerWidget {
  const BackupProgressDialog({
    super.key,
    required this.title,
  });

  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final statusText = ref.watch(backupRestoreProvider.select((s) => s.statusText));
    final detail = ref.watch(backupRestoreProvider.select((s) => s.progressDetail));
    final progress = ref.watch(backupRestoreProvider.select((s) => s.progress));
    final percent = (progress * 100).clamp(0, 100).round();

    return PopScope(
      canPop: false,
      child: ZakoDialogShell(
        icon: icons.backup,
        title: title,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    statusText.isEmpty ? '正在处理归档…' : statusText,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: tokens.emphasisWeight,
                    ),
                  ),
                ),
                SizedBox(width: tokens.sm),
                Text(
                  '$percent%',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: tokens.headingWeight,
                  ),
                ),
              ],
            ),
            SizedBox(height: tokens.md),
            ZakoProgressBar(value: progress > 0.01 ? progress : null),
            if (detail.trim().isNotEmpty) ...[
              SizedBox(height: tokens.sm),
              Text(
                detail,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFamily: 'monospace',
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            SizedBox(height: tokens.md),
            Text(
              '请勿关闭应用或切换后台，较大归档处理可能需要数十秒…',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: const [],
      ),
    );
  }
}

/// Lets the user select merge or destructive overwrite strategy for [filePath].
Future<String?> showRestoreStrategyDialog({
  required BuildContext context,
  required String filePath,
}) async {
  final tokens = AppTokens.of(context);
  final icons = AppIcons.of(context);
  final theme = Theme.of(context);
  final colorScheme = theme.colorScheme;
  final fileName = path.basename(filePath);

  final picked = await showDialog<String>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => ZakoDialogShell(
      icon: icons.restore,
      title: '选择恢复方式',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ZakoCard(
            borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
            backgroundColor: tokens.controlFillColor,
            padding: EdgeInsets.all(tokens.sm),
            child: Text(
              fileName,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.primary,
                fontWeight: tokens.emphasisWeight,
              ),
            ),
          ),
          SizedBox(height: tokens.md),
          Text(
            '合并导入会保留现有数据并补充归档内容；覆盖恢复将清空当前收藏、历史、稍后再看与下载记录后重建。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          SizedBox(height: tokens.lg),
          ZakoButton(
            label: '合并导入',
            variant: ZakoButtonVariant.filled,
            expand: true,
            onPressed: () => Navigator.of(dialogContext).pop('merge'),
          ),
          SizedBox(height: tokens.sm),
          ZakoButton(
            label: '覆盖恢复',
            variant: ZakoButtonVariant.danger,
            expand: true,
            onPressed: () => Navigator.of(dialogContext).pop('overwrite'),
          ),
        ],
      ),
      actions: [
        ZakoButton(
          label: '取消操作',
          variant: ZakoButtonVariant.ghost,
          compact: true,
          onPressed: () => Navigator.of(dialogContext).pop(),
        ),
      ],
    ),
  );

  if (picked == null || !context.mounted) return null;
  if (picked == 'overwrite') {
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: '确认覆盖恢复',
      message: '覆盖恢复将清空当前本地收藏夹、历史记录与下载记录后再导入所选备份，此操作不可撤销。是否继续？',
      cancelLabel: '取消操作',
      confirmLabel: '确认覆盖',
    );
    if (!confirmed) return null;
  }
  return picked;
}

/// Shows export outcome with human-readable path copy & native share / open folder.
Future<void> showBackupExportResultDialog({
  required BuildContext context,
  required BackupExportResult? result,
  required PlatformCapabilitiesBridge bridge,
}) {
  final tokens = AppTokens.of(context);
  final icons = AppIcons.of(context);
  final theme = Theme.of(context);
  final colorScheme = theme.colorScheme;
  final success = result?.success ?? false;
  final displayPath =
      result?.publicExport?.displayPath ?? result?.filePath ?? '';
  final shareTarget =
      result?.publicExport?.shareTarget ?? result?.filePath ?? '';

  if (!success || displayPath.isEmpty) {
    return showDialog<void>(
      context: context,
      barrierColor: tokens.overlayScrimColor,
      builder: (dialogContext) => ZakoDialogShell(
        icon: icons.warning,
        iconColor: tokens.dangerColor,
        title: '备份导出失败',
        content: Text(
          result?.errorMessage ?? '导出过程中发生未知错误，请前往「运行日志」查看详情。',
          style: theme.textTheme.bodyMedium,
        ),
        actions: [
          ZakoButton(
            label: '确认关闭',
            variant: ZakoButtonVariant.filled,
            compact: true,
            onPressed: () => Navigator.of(dialogContext).pop(),
          ),
        ],
      ),
    );
  }

  final shareLabel = bridge.supportsSystemShareSheet ? '分享备份' : '打开目录';
  return showDialog<void>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => ZakoDialogShell(
      icon: icons.backup,
      title: '备份导出成功',
      titleTrailing: ZakoIconButton(
        icon: icons.close,
        tooltip: '关闭弹窗',
        iconSize: tokens.iconMd,
        iconColor: colorScheme.onSurfaceVariant,
        buttonSize: tokens.filterButtonSize,
        onPressed: () => Navigator.of(dialogContext).pop(),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '收藏目录 ${result!.folderCount} 个 · 收藏视频 ${result.favoriteItemCount} 条 · '
            '封面 ${result.coverCount} 张 · 离线视频 ${result.videoCount} 个',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          SizedBox(height: tokens.sm),
          ZakoCard(
            borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
            backgroundColor: tokens.controlFillColor,
            padding: EdgeInsets.all(tokens.sm),
            onTap: () async {
              await Clipboard.setData(ClipboardData(text: displayPath));
              if (dialogContext.mounted) {
                ZakoToast.show(dialogContext, '已复制备份路径');
              }
            },
            child: Row(
              children: [
                Expanded(
                  child: SelectableText(
                    displayPath,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      color: colorScheme.primary,
                    ),
                  ),
                ),
                SizedBox(width: tokens.xs),
                Icon(icons.copy, size: tokens.iconSm, color: colorScheme.primary),
              ],
            ),
          ),
        ],
      ),
      actions: [
        ZakoButton(
          label: '复制路径',
          variant: ZakoButtonVariant.tonal,
          compact: true,
          expand: true,
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: displayPath));
            if (dialogContext.mounted) {
              ZakoToast.show(dialogContext, '已复制备份路径');
            }
          },
        ),
        ZakoButton(
          label: shareLabel,
          variant: ZakoButtonVariant.filled,
          compact: true,
          expand: true,
          onPressed: () async {
            Navigator.of(dialogContext).pop();
            final ok = await bridge.shareExportedFile(
              shareTarget: shareTarget,
              mimeType: 'application/zip',
              title: '分享备份归档',
            );
            if (!ok && context.mounted) {
              ZakoToast.show(context, '未找到可分享备份的系统应用');
            }
          },
        ),
      ],
      singleRowActions: true,
    ),
  );
}

/// Shows detailed counts restored or exact error diagnostics after restore finishes.
Future<void> showBackupRestoreResultDialog({
  required BuildContext context,
  required BackupRestoreResult? result,
}) {
  final tokens = AppTokens.of(context);
  final icons = AppIcons.of(context);
  final theme = Theme.of(context);
  final colorScheme = theme.colorScheme;
  final success = result?.success ?? false;

  return showDialog<void>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => ZakoDialogShell(
      icon: success ? icons.restore : icons.warning,
      iconColor: success ? colorScheme.primary : tokens.dangerColor,
      title: success ? '备份恢复成功' : '备份恢复失败',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (success && result != null) ...[
            _SummaryRow(label: '收藏夹目录', value: '${result.folderCount} 个'),
            _SummaryRow(label: '收藏视频数', value: '${result.favoriteItemCount} 条'),
            _SummaryRow(label: '观看历史数', value: '${result.historyCount} 条'),
            _SummaryRow(label: '稍后再看数', value: '${result.watchLaterCount} 条'),
            _SummaryRow(label: '封面缓存数', value: '${result.coverCount} 张'),
            _SummaryRow(label: '离线视频数', value: '${result.videoCount} 个'),
          ] else ...[
            Text(
              result?.errorMessage ?? '解析或导入归档失败，请前往「运行日志」查看详细记录。',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: tokens.dangerColor,
              ),
            ),
            SizedBox(height: tokens.xs),
            Text(
              '提示：可在「关于应用 → 运行日志」中查看完整异常堆栈与诊断日志。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
      actions: [
        ZakoButton(
          label: '确认关闭',
          variant: ZakoButtonVariant.filled,
          compact: true,
          onPressed: () => Navigator.of(dialogContext).pop(),
        ),
      ],
    ),
  );
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: tokens.xxs),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Text(
            value,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: tokens.headingWeight,
            ),
          ),
        ],
      ),
    );
  }
}
