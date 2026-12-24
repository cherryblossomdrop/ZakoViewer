import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../application/backup_restore_notifier.dart';
import 'backup_restore_dialogs.dart';
import 'settings_tile_widgets.dart';

/// Backup and restore page supporting Room v4 / Drift compatible ZIP archives.
class BackupRestorePage extends ConsumerStatefulWidget {
  const BackupRestorePage({super.key});

  @override
  ConsumerState<BackupRestorePage> createState() => _BackupRestorePageState();
}

class _BackupRestorePageState extends ConsumerState<BackupRestorePage>
    with WidgetsBindingObserver {
  bool _hasStoragePermission = true;
  bool _checkingPermission = false;
  bool _pickingBackup = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refreshPermissionStatus());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshPermissionStatus());
    }
  }

  Future<void> _refreshPermissionStatus() async {
    final granted = await ref
        .read(platformCapabilitiesBridgeProvider)
        .checkStoragePermission();
    if (!mounted) return;
    if (_hasStoragePermission != granted) {
      setState(() => _hasStoragePermission = granted);
    }
    await ref.read(backupRestoreProvider.notifier).refreshAvailableBackups();
  }

  Future<void> _requestStoragePermission() async {
    if (_checkingPermission) return;
    setState(() => _checkingPermission = true);
    final granted = await ref
        .read(platformCapabilitiesBridgeProvider)
        .requestStoragePermission();
    if (!mounted) return;
    setState(() {
      _hasStoragePermission = granted;
      _checkingPermission = false;
    });
    if (granted) {
      await ref.read(backupRestoreProvider.notifier).refreshAvailableBackups();
    }
    if (!mounted) return;
    ZakoToast.show(
      context,
      granted ? '存储权限已授权' : '请在系统设置中授予所有文件访问权限',
    );
  }

  Future<void> _startExport(bool includeOfflineVideos) async {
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
    if (!confirmed || !mounted) return;

    final notifier = ref.read(backupRestoreProvider.notifier);
    final bridge = ref.read(platformCapabilitiesBridgeProvider);
    final rootNav = Navigator.of(context, rootNavigator: true);
    var modalClosed = false;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        useRootNavigator: true,
        barrierColor: AppTokens.of(context).overlayScrimColor,
        builder: (_) => const BackupProgressDialog(title: '正在导出备份'),
      ).whenComplete(() => modalClosed = true),
    );

    try {
      await notifier.exportBackup();
    } finally {
      if (!modalClosed && rootNav.canPop()) {
        rootNav.pop();
      }
    }
    if (!mounted) return;

    final result = ref.read(backupRestoreProvider).lastExportResult;
    await showBackupExportResultDialog(
      context: context,
      result: result,
      bridge: bridge,
    );
  }

  Future<void> _startRestore() async {
    if (_pickingBackup || ref.read(backupRestoreProvider).isBusy) return;
    setState(() => _pickingBackup = true);

    final paths = ref.read(storagePathsProvider);
    final initialDir = paths.publicBackupsDisplayDir.trim().isNotEmpty
        ? paths.publicBackupsDisplayDir.trim()
        : '${paths.cacheDir}/backups';

    String? selectedPath;
    try {
      try {
        selectedPath = await ref
            .read(storageBridgeProvider)
            .pickFile(
              allowedExtensions: const ['.zip', '.json'],
              initialDirectory: initialDir.isEmpty ? null : initialDir,
              dialogTitle: '选择备份文件',
            );
      } on PlatformException catch (e) {
        if (e.code == 'already_active') return;
        if (mounted) {
          ZakoToast.show(context, '无法打开系统文件选择器，请重试');
        }
        return;
      } catch (_) {
        if (mounted) {
          ZakoToast.show(context, '无法打开系统文件选择器，请重试');
        }
        return;
      }

      if (selectedPath == null || !mounted) return;

      final strategy = await showRestoreStrategyDialog(
        context: context,
        filePath: selectedPath,
      );
      if (strategy == null || !mounted) return;

      final notifier = ref.read(backupRestoreProvider.notifier);
      final rootNav = Navigator.of(context, rootNavigator: true);
      var modalClosed = false;
      unawaited(
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          useRootNavigator: true,
          barrierColor: AppTokens.of(context).overlayScrimColor,
          builder: (_) => const BackupProgressDialog(title: '正在恢复备份'),
        ).whenComplete(() => modalClosed = true),
      );

      try {
        await notifier.restoreBackup(strategy, filePath: selectedPath);
      } finally {
        if (!modalClosed && rootNav.canPop()) {
          rootNav.pop();
        }
      }
      if (!mounted) return;

      final result = ref.read(backupRestoreProvider).lastRestoreResult;
      await showBackupRestoreResultDialog(context: context, result: result);
    } finally {
      if (selectedPath != null) {
        unawaited(
          cleanupStagedPickedFile(selectedPath, cacheDir: paths.cacheDir),
        );
      }
      if (mounted) {
        setState(() => _pickingBackup = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final storageBridge = ref.watch(storageBridgeProvider);
    final paths = ref.watch(storagePathsProvider);
    final backupState = ref.watch(backupRestoreProvider);
    final notifier = ref.read(backupRestoreProvider.notifier);
    final displayBackupDir = paths.publicBackupsDisplayDir.trim().isNotEmpty
        ? paths.publicBackupsDisplayDir.trim()
        : (paths.cacheDir.isNotEmpty
              ? '${paths.cacheDir}/backups'
              : './data/exports/Backups');

    return SettingsPageScaffold(
      title: '备份还原',
      children: [
        if (!storageBridge.isPortableMode && !_hasStoragePermission)
          SettingsGroupColumn(
            title: '存储权限',
            children: [
              SettingsSegmentedCard(
                borderRadius: segmentedSettingsRadius(tokens, 0, 1),
                child: Row(
                  children: [
                    Icon(
                      icons.warning,
                      size: tokens.iconMd,
                      color: tokens.dangerColor,
                    ),
                    SizedBox(width: tokens.sm),
                    Expanded(
                      child: Text(
                        '读取公共下载目录中的备份文件需要授予存储访问权限',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    SizedBox(width: tokens.sm),
                    ZakoButton(
                      label: '授权访问',
                      variant: ZakoButtonVariant.filled,
                      compact: true,
                      onPressed: _checkingPermission
                          ? null
                          : _requestStoragePermission,
                    ),
                  ],
                ),
              ),
            ],
          ),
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
                    SizedBox(height: tokens.sm),
                    ZakoCard(
                      borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
                      backgroundColor: tokens.controlFillColor,
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.sm,
                        vertical: tokens.compact,
                      ),
                      onTap: () async {
                        await Clipboard.setData(
                          ClipboardData(text: displayBackupDir),
                        );
                        if (context.mounted) {
                          ZakoToast.show(context, '已复制备份导出目录');
                        }
                      },
                      child: Row(
                        children: [
                          Icon(
                            icons.folderOpen,
                            size: tokens.iconSm,
                            color: colorScheme.primary,
                          ),
                          SizedBox(width: tokens.xs),
                          Expanded(
                            child: Text(
                              '导出目录：$displayBackupDir',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          Icon(
                            icons.copy,
                            size: tokens.iconSm,
                            color: colorScheme.primary,
                          ),
                        ],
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
                          : () => _startExport(backupState.includeOfflineVideos),
                    ),
                  ],
                ),
              ),
            ],
          ),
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
                          ? '支持浏览目录选择 .zip 或 .json 备份，自动兼容老版本 Room v4 与新版本 Drift 数据库结构。'
                          : '已在公共及缓存目录检测到 ${backupState.availableBackups.length} 份备份归档，点击下方通过系统文件选择器导入。',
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
                      onPressed: (backupState.isBusy || _pickingBackup)
                          ? null
                          : _startRestore,
                    ),
                  ],
                ),
              ),
            ],
          ),
      ],
    );
  }
}
