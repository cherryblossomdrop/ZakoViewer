import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/config/config_api.dart';
import '../../../../core/cover/cover_api.dart';
import '../../../../core/download/download_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../../shared/widgets/zako_task_dialogs.dart';
import '../../../../shared/widgets/zako_toast.dart';

bool _pickingDownloadDirectory = false;

/// Opens the native directory picker and migrates existing download files if
/// the selected directory changed.
Future<void> pickAndMigrateDownloadDirectory(
  BuildContext context,
  WidgetRef ref, {
  required String currentPath,
}) async {
  if (_pickingDownloadDirectory) return;
  _pickingDownloadDirectory = true;
  try {
    String? selected;
    try {
      final trimmedCurrent = currentPath.trim();
      selected = await ref
          .read(storageBridgeProvider)
          .pickDirectory(
            initialDirectory: trimmedCurrent.isEmpty ? null : trimmedCurrent,
            dialogTitle: '选择下载目录',
          );
    } on PlatformException catch (e) {
      if (e.code == 'already_active') return;
      if (context.mounted) {
        ZakoToast.show(context, '无法打开系统目录选择器，请重试');
      }
      return;
    } on UnsupportedError {
      if (context.mounted) {
        ZakoToast.show(context, '当前目录暂不支持直接选择，请换选本地文件夹');
      }
      return;
    } catch (_) {
      if (context.mounted) {
        ZakoToast.show(context, '无法打开系统目录选择器，请重试');
      }
      return;
    }
    if (selected == null || !context.mounted) return;

    final normalizedSelected = path.normalize(selected.trim());
    final normalizedCurrent = path.normalize(currentPath.trim());
    if (normalizedSelected == normalizedCurrent) {
      await ref
          .read(settingsProvider.notifier)
          .setCustomDownloadDir(normalizedSelected);
      if (!context.mounted) return;
      ZakoToast.show(context, '已确认当前下载目录');
      return;
    }

    final logs = ref.read(logsProvider.notifier);
    final capsBridge = ref.read(platformCapabilitiesBridgeProvider);
    final helper = DownloadMigrationHelper(
      database: ref.read(zakoDatabaseProvider),
      onLog: (level, tag, msg) => logs.appendLog(level.label, tag, msg),
    );
    final progressNotifier = ValueNotifier<MigrationProgress>(
      const MigrationProgress(
        stage: '正在准备迁移…',
        completedFiles: 0,
        totalFiles: 0,
        transferredBytes: 0,
        totalBytes: 0,
      ),
    );

    var dialogDismissed = false;
    final navigator = Navigator.of(context, rootNavigator: true);
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        barrierColor: AppTokens.of(context).overlayScrimColor,
        builder: (_) => _DownloadMigrationProgressDialog(
          progressListenable: progressNotifier,
        ),
      ).whenComplete(() => dialogDismissed = true),
    );

    late final MigrationResult result;
    try {
      await capsBridge.setKeepScreenOn(true);
      result = await helper.migrateDirectory(
        oldPath: normalizedCurrent,
        newPath: normalizedSelected,
        tasks: ref.read(downloadsStoreProvider).tasks,
        onUpdateSavePath: (id, newPath) => ref
            .read(downloadsStoreProvider.notifier)
            .updateTaskSavePath(id, newPath),
        onUpdateDownloadDir: (dir) =>
            ref.read(settingsProvider.notifier).setCustomDownloadDir(dir),
        onProgress: (progress) {
          if (!dialogDismissed) {
            progressNotifier.value = progress;
          }
        },
      );
    } finally {
      await capsBridge.setKeepScreenOn(false);
      if (!dialogDismissed && navigator.canPop()) {
        navigator.pop();
      }
      progressNotifier.dispose();
    }

    if (!context.mounted) return;
    if (result.errorMessage != null && result.errorMessage!.isNotEmpty) {
      ZakoToast.show(context, '迁移失败：${result.errorMessage}');
      return;
    }
    if (result.totalCount == 0) {
      ZakoToast.show(context, '已切换下载目录');
      return;
    }
    if (result.successCount < result.totalCount) {
      ZakoToast.show(
        context,
        '已切换目录，迁移 ${result.successCount}/${result.totalCount} 个文件（部分失败，请查看运行日志）',
      );
      return;
    }
    ZakoToast.show(
      context,
      '已切换目录并迁移 ${result.successCount}/${result.totalCount} 个文件',
    );
  } finally {
    _pickingDownloadDirectory = false;
  }
}

class _DownloadMigrationProgressDialog extends StatelessWidget {
  const _DownloadMigrationProgressDialog({
    required this.progressListenable,
  });

  final ValueNotifier<MigrationProgress> progressListenable;

  @override
  Widget build(BuildContext context) {
    final icons = AppIcons.of(context);

    return ValueListenableBuilder<MigrationProgress>(
      valueListenable: progressListenable,
      builder: (context, progress, _) {
        final hasKnownProgress =
            progress.totalBytes > 0 || progress.totalFiles > 0;
        final percent = (progress.fraction * 100).clamp(0, 100).round();
        final detailParts = <String>[
          if (progress.totalFiles > 0)
            '文件 ${progress.completedFiles}/${progress.totalFiles}'
                '${progress.currentFileName.isNotEmpty ? ' · ${progress.currentFileName}' : ''}',
          if (progress.totalBytes > 0)
            '已传输 ${StorageByteFormatter.formatBytes(progress.transferredBytes)} / '
                '${StorageByteFormatter.formatBytes(progress.totalBytes)}',
        ];
        return ZakoBlockingProgressDialog(
          icon: icons.driveFileMove,
          title: '正在迁移下载目录',
          stageText: progress.stage,
          trailingLabel: hasKnownProgress ? '$percent%' : '准备中',
          progressValue: hasKnownProgress ? progress.fraction : null,
          detailText: detailParts.join('\n'),
          footerHint: '请勿关闭应用，跨盘大文件迁移可能需要一些时间…',
        );
      },
    );
  }
}
