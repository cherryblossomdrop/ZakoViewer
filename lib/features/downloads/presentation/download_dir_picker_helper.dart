import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import '../../../core/config/app_settings_state.dart';
import '../../../core/download/download_migration_helper.dart';
import '../../../core/logger/zako_logger.dart';
import '../../../core/platform/platform_providers.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../data/repositories/library_notifiers.dart';
import '../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../shared/widgets/zako_controls.dart';
import '../../../shared/widgets/zako_file_browser_dialog.dart';
import '../../../shared/widgets/zako_toast.dart';

/// Opens [showZakoFolderBrowserDialog] and migrates existing download files if changed.
Future<void> pickAndMigrateDownloadDirectory(
  BuildContext context,
  WidgetRef ref, {
  required String currentPath,
}) async {
  final selected = await showZakoFolderBrowserDialog(
    context: context,
    ref: ref,
    initialPath: currentPath,
    title: '选择下载目录',
  );
  if (selected == null || !context.mounted) return;

  final normalizedSelected = path.normalize(selected.trim());
  final normalizedCurrent = path.normalize(currentPath.trim());
  if (normalizedSelected == normalizedCurrent) {
    ref.read(settingsProvider.notifier).setCustomDownloadDir(normalizedSelected);
    ZakoToast.show(context, '已确认当前下载目录');
    return;
  }

  final logs = ref.read(logsProvider.notifier);
  final helper = DownloadMigrationHelper(
    database: ref.read(zakoDatabaseProvider),
    onLog: (level, tag, msg) => logs.appendLog(level.label, tag, msg),
  );

  var dialogDismissed = false;
  final navigator = Navigator.of(context, rootNavigator: true);
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: AppTokens.of(context).overlayScrimColor,
      builder: (dialogContext) {
        final dialogTokens = AppTokens.of(dialogContext);
        return PopScope(
          canPop: false,
          child: ZakoDialogShell(
            title: '正在迁移下载目录…',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('正在安全移动已缓存的离线视频文件，请稍候…'),
                SizedBox(height: dialogTokens.md),
                const ZakoProgressBar(),
              ],
            ),
            actions: const [],
          ),
        );
      },
    ).whenComplete(() => dialogDismissed = true),
  );

  late final MigrationResult result;
  try {
    result = await helper.migrateDirectory(
      oldPath: normalizedCurrent,
      newPath: normalizedSelected,
      tasks: ref.read(downloadsStoreProvider).tasks,
      onUpdateSavePath: (id, newPath) =>
          ref.read(downloadsStoreProvider.notifier).updateTaskSavePath(id, newPath),
      onUpdateDownloadDir: (dir) async =>
          ref.read(settingsProvider.notifier).setCustomDownloadDir(dir),
    );
  } finally {
    if (!dialogDismissed && navigator.canPop()) {
      navigator.pop();
    }
  }

  if (!context.mounted) return;
  ZakoToast.show(
    context,
    result.totalCount > 0
        ? '已切换目录并迁移 ${result.successCount}/${result.totalCount} 个文件'
        : '已切换下载目录',
  );
}
