import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../shared/widgets/zako_button.dart';
import '../../../shared/widgets/zako_card.dart';
import '../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../shared/widgets/zako_controls.dart';
import '../../../shared/widgets/zako_page_topbar.dart';
import '../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../shared/widgets/zako_text_field.dart';
import '../../../shared/widgets/zako_toast.dart';
import '../application/backup_restore_notifier.dart';
import 'settings_tile_widgets.dart';

/// Backup and restore page supporting Room v4 / Drift compatible ZIP archives.
class BackupRestorePage extends ConsumerWidget {
  const BackupRestorePage({super.key});

  Future<void> _startExport(
    BuildContext context,
    WidgetRef ref,
    bool includeOfflineVideos,
  ) async {
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: '生成备份文件',
      message: includeOfflineVideos
          ? '将打包收藏夹、观看历史、稍后再看、应用设置以及本地离线视频为 Room v4 / Drift 兼容的 .zip 归档。'
          : '将导出收藏夹、观看历史、稍后再看与个人偏好设置为兼容老版本 Room v4 结构的 .zip 归档。',
      cancelLabel: '取消操作',
      confirmLabel: '开始导出',
      isDestructive: false,
    );
    if (!confirmed || !context.mounted) return;

    final ok = await ref.read(backupRestoreProvider.notifier).exportBackup();
    if (ok && context.mounted) {
      ZakoToast.show(context, '已导出备份文件');
    }
  }

  Future<void> _showRestoreModeDialog(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final notifier = ref.read(backupRestoreProvider.notifier);
    await notifier.refreshAvailableBackups();
    if (!context.mounted) return;

    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final backups = ref.read(backupRestoreProvider).availableBackups;
    final pathController = TextEditingController(
      text: backups.isNotEmpty ? backups.first : '',
    );

    final selection = await showDialog<({String mode, String path})>(
      context: context,
      barrierColor: tokens.overlayScrimColor,
      builder: (dialogContext) => ZakoDialogShell(
        icon: icons.restore,
        title: '选择恢复模式',
        content: StatefulBuilder(
          builder: (ctx, setState) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '已兼容解析 Room v4 与 Drift v2 备份结构，请选择文件与导入策略：',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              SizedBox(height: tokens.md),
              ZakoTextField(
                controller: pathController,
                labelText: '备份文件路径',
                hintText: '输入 .zip 或 .json 文件路径',
                onChanged: (_) => setState(() {}),
              ),
              if (backups.isNotEmpty) ...[
                SizedBox(height: tokens.sm),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 140),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: backups.length,
                    separatorBuilder: (_, _) => SizedBox(height: tokens.xs),
                    itemBuilder: (_, index) {
                      final candidate = backups[index];
                      final isSelected = pathController.text == candidate;
                      return ZakoCard(
                        borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
                        backgroundColor: isSelected
                            ? colorScheme.primaryContainer.withValues(alpha: 0.35)
                            : tokens.transparent,
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.md,
                          vertical: tokens.sm,
                        ),
                        onTap: () => setState(() {
                          pathController.text = candidate;
                        }),
                        child: Text(
                          path.basename(candidate),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                      );
                    },
                  ),
                ),
              ],
              SizedBox(height: tokens.lg),
              ZakoButton(
                label: '合并导入',
                variant: ZakoButtonVariant.filled,
                expand: true,
                onPressed: () => Navigator.of(dialogContext).pop((
                  mode: 'merge',
                  path: pathController.text.trim(),
                )),
              ),
              SizedBox(height: tokens.sm),
              ZakoButton(
                label: '覆盖恢复',
                variant: ZakoButtonVariant.danger,
                expand: true,
                onPressed: () => Navigator.of(dialogContext).pop((
                  mode: 'overwrite',
                  path: pathController.text.trim(),
                )),
              ),
            ],
          ),
        ),
        actions: [
          ZakoButton(
            label: '取消操作',
            variant: ZakoButtonVariant.outlined,
            onPressed: () => Navigator.of(dialogContext).pop(),
          ),
        ],
      ),
    );
    pathController.dispose();

    if (selection == null || !context.mounted) return;
    final ok = await notifier.restoreBackup(
      selection.mode,
      filePath: selection.path,
    );
    if (ok && context.mounted) {
      ZakoToast.show(
        context,
        selection.mode == 'merge' ? '已完成合并导入' : '已完成覆盖恢复',
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final backupState = ref.watch(backupRestoreProvider);
    final notifier = ref.read(backupRestoreProvider.notifier);
    final bottomInset = ZakoShellInsets.bottomOf(context);

    return Scaffold(
      backgroundColor: tokens.surfaceColor,
      appBar: const ZakoPageTopBar(title: '备份还原'),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          tokens.lg,
          tokens.md,
          tokens.lg,
          bottomInset + tokens.xl,
        ),
        children: [
          SettingsGroupColumn(
            title: '导出备份',
            children: [
              SettingsSegmentedCard(
                borderRadius: segmentedSettingsRadius(tokens, 0, 1),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '导出兼容归档 (.zip)',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: tokens.xs),
                    Text(
                      '生成向后兼容老版本 Room v4 的 ZIP 备份包，完整保留收藏夹目录树、观看历史、稍后再看、duration 元数据与偏好设置。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    SizedBox(height: tokens.md),
                    ZakoCard(
                      borderRadius: BorderRadius.circular(
                        tokens.cardInnerRadius,
                      ),
                      backgroundColor: tokens.transparent,
                      borderWidth: 0.0,
                      shadows: const [],
                      onTap: backupState.isBusy
                          ? null
                          : notifier.toggleIncludeOfflineVideos,
                      child: Row(
                        children: [
                          ZakoCheckbox(
                            value: backupState.includeOfflineVideos,
                            onChanged: backupState.isBusy
                                ? null
                                : notifier.setIncludeOfflineVideos,
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '同时包含离线视频文件',
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: tokens.emphasisWeight,
                                  ),
                                ),
                                Text(
                                  '体积较大，建议仅在跨设备完整迁移时勾选',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(height: tokens.md),
                    ZakoButton(
                      label: '生成备份',
                      icon: icons.backup,
                      variant: ZakoButtonVariant.filled,
                      expand: true,
                      onPressed: backupState.isBusy
                          ? null
                          : () => _startExport(
                                context,
                                ref,
                                backupState.includeOfflineVideos,
                              ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: tokens.sectionGap),
          SettingsGroupColumn(
            title: '恢复备份',
            children: [
              SettingsSegmentedCard(
                borderRadius: segmentedSettingsRadius(tokens, 0, 1),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '从备份文件恢复',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: tokens.xs),
                    Text(
                      backupState.availableBackups.isEmpty
                          ? '支持读取 .zip 或 .json 备份，自动兼容老版本 Room v4 与新版本 Drift 数据库结构。'
                          : '已检测到 ${backupState.availableBackups.length} 份本地备份归档，支持 .zip 与 .json 恢复。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    SizedBox(height: tokens.md),
                    ZakoButton(
                      label: '选择备份',
                      icon: icons.restore,
                      variant: ZakoButtonVariant.outlined,
                      expand: true,
                      onPressed: backupState.isBusy
                          ? null
                          : () => _showRestoreModeDialog(context, ref),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (backupState.isBusy || backupState.statusText.isNotEmpty) ...[
            SizedBox(height: tokens.sectionGap),
            SettingsSegmentedCard(
              borderRadius: segmentedSettingsRadius(tokens, 0, 1),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    backupState.statusText,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.primary,
                      fontWeight: tokens.emphasisWeight,
                    ),
                  ),
                  if (backupState.isBusy) ...[
                    SizedBox(height: tokens.sm),
                    ZakoProgressBar(value: backupState.progress),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
