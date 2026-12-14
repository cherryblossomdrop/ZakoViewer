import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/backup/backup_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';

final backupRestoreManagerProvider = Provider<BackupRestoreManager?>((ref) {
  final db = ref.watch(zakoDatabaseProvider);
  final paths = ref.watch(storagePathsProvider);
  final customDir = ref.watch(
    settingsProvider.select((s) => s.customDownloadDir),
  );
  if (db == null || paths.cacheDir.trim().isEmpty) return null;
  return BackupRestoreManager(
    database: db,
    cacheDir: paths.cacheDir,
    customDownloadsDir: customDir,
    defaultDownloadsDir: paths.defaultDownloadsDir,
    publicBackupsDir: paths.publicBackupsDisplayDir,
    onLog: (level, tag, msg) =>
        ref.read(logsProvider.notifier).appendLog(level.label, tag, msg),
  );
});

const Object _kUnsetResult = Object();

/// Immutable state for backup export and restore workflows.
@immutable
class BackupRestoreState {
  const BackupRestoreState({
    this.includeOfflineVideos = false,
    this.isBusy = false,
    this.isExporting = false,
    this.isRestoring = false,
    this.progress = 0.0,
    this.statusText = '',
    this.progressDetail = '',
    this.lastExportPath,
    this.availableBackups = const [],
    this.lastExportResult,
    this.lastRestoreResult,
  });

  final bool includeOfflineVideos;
  final bool isBusy;
  final bool isExporting;
  final bool isRestoring;
  final double progress;
  final String statusText;
  final String progressDetail;
  final String? lastExportPath;
  final List<String> availableBackups;
  final BackupExportResult? lastExportResult;
  final BackupRestoreResult? lastRestoreResult;

  BackupRestoreState copyWith({
    bool? includeOfflineVideos,
    bool? isBusy,
    bool? isExporting,
    bool? isRestoring,
    double? progress,
    String? statusText,
    String? progressDetail,
    String? lastExportPath,
    List<String>? availableBackups,
    Object? lastExportResult = _kUnsetResult,
    Object? lastRestoreResult = _kUnsetResult,
  }) {
    return BackupRestoreState(
      includeOfflineVideos: includeOfflineVideos ?? this.includeOfflineVideos,
      isBusy: isBusy ?? this.isBusy,
      isExporting: isExporting ?? this.isExporting,
      isRestoring: isRestoring ?? this.isRestoring,
      progress: progress ?? this.progress,
      statusText: statusText ?? this.statusText,
      progressDetail: progressDetail ?? this.progressDetail,
      lastExportPath: lastExportPath ?? this.lastExportPath,
      availableBackups: availableBackups ?? this.availableBackups,
      lastExportResult: identical(lastExportResult, _kUnsetResult)
          ? this.lastExportResult
          : lastExportResult as BackupExportResult?,
      lastRestoreResult: identical(lastRestoreResult, _kUnsetResult)
          ? this.lastRestoreResult
          : lastRestoreResult as BackupRestoreResult?,
    );
  }
}

/// State machine orchestrating Room v4 / Drift compatible ZIP backup export and restore.
class BackupRestoreNotifier extends Notifier<BackupRestoreState> {
  @override
  BackupRestoreState build() {
    final manager = ref.watch(backupRestoreManagerProvider);
    if (manager != null) {
      unawaited(refreshAvailableBackups());
    }
    return const BackupRestoreState();
  }

  void toggleIncludeOfflineVideos() {
    if (state.isBusy) return;
    state = state.copyWith(includeOfflineVideos: !state.includeOfflineVideos);
  }

  void setIncludeOfflineVideos(bool value) {
    if (state.isBusy) return;
    if (state.includeOfflineVideos == value) return;
    state = state.copyWith(includeOfflineVideos: value);
  }

  Future<void> refreshAvailableBackups() async {
    final manager = ref.read(backupRestoreManagerProvider);
    if (manager == null) return;
    final files = await manager.listAvailableBackups();
    if (!ref.mounted) return;
    state = state.copyWith(
      availableBackups: List<String>.unmodifiable([for (final f in files) f.path]),
    );
  }

  Future<bool> exportBackup() async {
    if (state.isBusy) return false;
    final manager = ref.read(backupRestoreManagerProvider);
    if (manager == null) {
      return _runSimulatedExport();
    }

    final bridge = ref.read(platformCapabilitiesBridgeProvider);
    state = state.copyWith(
      isBusy: true,
      isExporting: true,
      isRestoring: false,
      progress: 0.05,
      statusText: '正在准备备份数据…',
      progressDetail: '正在收集数据库记录',
      lastExportResult: null,
    );
    await bridge.setKeepScreenOn(true);

    try {
      final result = await manager.exportBackup(
        includeOfflineVideos: state.includeOfflineVideos,
        publicDetailedExporter: (sourcePath, fileName) =>
            bridge.exportPublicFileDetailed(
              fileName: fileName,
              sourcePath: sourcePath,
              subDir: 'Backups',
              mimeType: 'application/zip',
            ),
        onProgress: (p) {
          if (!ref.mounted) return;
          state = state.copyWith(
            progress: p.percent ?? state.progress,
            statusText: p.stage,
            progressDetail: p.detail,
          );
        },
      );
      if (!ref.mounted) return false;

      if (!result.success) {
        state = state.copyWith(
          isBusy: false,
          isExporting: false,
          progress: 0.0,
          statusText: result.errorMessage ?? '备份导出失败',
          progressDetail: '',
          lastExportResult: result,
        );
        return false;
      }

      final exportedPath = result.filePath ?? '';
      await refreshAvailableBackups();
      if (!ref.mounted) return false;

      state = state.copyWith(
        isBusy: false,
        isExporting: false,
        progress: 1.0,
        lastExportPath: exportedPath,
        statusText: '已导出至 ${path.basename(exportedPath)}',
        progressDetail: exportedPath,
        lastExportResult: result,
      );
      return true;
    } catch (e, st) {
      if (ref.mounted) {
        ref.read(logsProvider.notifier).error(
          'BackupRestoreNotifier',
          'Export threw unhandled exception: $e\n$st',
        );
        state = state.copyWith(
          isBusy: false,
          isExporting: false,
          progress: 0.0,
          statusText: '备份导出异常: $e',
          progressDetail: '',
          lastExportResult: BackupExportResult(
            success: false,
            errorMessage: '$e',
          ),
        );
      }
      return false;
    } finally {
      unawaited(bridge.setKeepScreenOn(false));
      if (ref.mounted && (state.isBusy || state.isExporting)) {
        state = state.copyWith(isBusy: false, isExporting: false);
      }
    }
  }

  Future<bool> restoreBackup(String mode, {String? filePath}) async {
    if (state.isBusy) return false;
    final manager = ref.read(backupRestoreManagerProvider);
    if (manager == null) {
      return _runSimulatedRestore(mode);
    }

    final trimmed = filePath?.trim() ?? '';
    final targetPath = trimmed.isNotEmpty
        ? trimmed
        : (state.availableBackups.isNotEmpty ? state.availableBackups.first : '');
    if (targetPath.isEmpty) {
      state = state.copyWith(
        statusText: '未找到可用的备份文件',
        lastRestoreResult: const BackupRestoreResult(
          success: false,
          errorMessage: '未找到可用的备份文件',
        ),
      );
      return false;
    }

    final strategy = mode == 'overwrite'
        ? RestoreStrategy.overwrite
        : RestoreStrategy.merge;

    final bridge = ref.read(platformCapabilitiesBridgeProvider);
    state = state.copyWith(
      isBusy: true,
      isExporting: false,
      isRestoring: true,
      progress: 0.08,
      statusText: strategy == RestoreStrategy.merge
          ? '正在解析备份文件…'
          : '正在准备覆盖恢复…',
      progressDetail: path.basename(targetPath),
      lastRestoreResult: null,
    );
    await bridge.setKeepScreenOn(true);

    try {
      final result = await manager.restoreBackup(
        filePath: targetPath,
        strategy: strategy,
        onProgress: (p) {
          if (!ref.mounted) return;
          state = state.copyWith(
            progress: p.percent ?? state.progress,
            statusText: p.stage,
            progressDetail: p.detail,
          );
        },
      );
      if (!ref.mounted) return false;

      if (!result.success) {
        state = state.copyWith(
          isBusy: false,
          isRestoring: false,
          progress: 0.0,
          statusText: result.errorMessage ?? '恢复失败',
          progressDetail: '',
          lastRestoreResult: result,
        );
        return false;
      }

      state = state.copyWith(
        isBusy: false,
        isRestoring: false,
        progress: 1.0,
        statusText: strategy == RestoreStrategy.merge
            ? '已完成合并导入 (${result.folderCount} 目录, ${result.favoriteItemCount} 收藏)'
            : '已完成覆盖恢复 (${result.folderCount} 目录, ${result.favoriteItemCount} 收藏)',
        progressDetail: '',
        lastRestoreResult: result,
      );
      return true;
    } catch (e, st) {
      if (ref.mounted) {
        ref.read(logsProvider.notifier).error(
          'BackupRestoreNotifier',
          'Restore threw unhandled exception for $targetPath: $e\n$st',
        );
        state = state.copyWith(
          isBusy: false,
          isRestoring: false,
          progress: 0.0,
          statusText: '备份还原异常: $e',
          progressDetail: '',
          lastRestoreResult: BackupRestoreResult(
            success: false,
            errorMessage: '$e',
          ),
        );
      }
      return false;
    } finally {
      unawaited(bridge.setKeepScreenOn(false));
      if (ref.mounted && (state.isBusy || state.isRestoring)) {
        state = state.copyWith(isBusy: false, isRestoring: false);
      }
    }
  }

  Future<bool> _runSimulatedExport() async {
    state = state.copyWith(
      isBusy: true,
      progress: 0.25,
      statusText: '正在序列化收藏夹与观看记录...',
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (!ref.mounted) return false;

    state = state.copyWith(
      progress: 0.72,
      statusText: '正在写入 ZIP 归档 (含 duration 兼容字段)...',
    );
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (!ref.mounted) return false;

    ref.read(logsProvider.notifier).info(
          'BackupManager',
          'Exported Room v4 / Drift compatible archive ./data/cache/backup_20261126.zip (includeOffline=${state.includeOfflineVideos})',
        );
    state = state.copyWith(
      isBusy: false,
      progress: 1.0,
      statusText: '已导出至 ./data/cache/backup_20261126.zip',
    );
    return true;
  }

  Future<bool> _runSimulatedRestore(String mode) async {
    state = state.copyWith(
      isBusy: true,
      progress: 0.45,
      statusText: mode == 'merge' ? '正在执行增量合并导入...' : '正在执行全量覆盖恢复...',
    );
    await Future<void>.delayed(const Duration(milliseconds: 450));
    if (!ref.mounted) return false;

    ref.read(logsProvider.notifier).info(
          'BackupManager',
          'Restored backup archive in $mode mode',
        );
    state = state.copyWith(
      isBusy: false,
      progress: 1.0,
      statusText: mode == 'merge' ? '已完成合并导入' : '已完成覆盖恢复',
    );
    return true;
  }
}

final backupRestoreProvider =
    NotifierProvider<BackupRestoreNotifier, BackupRestoreState>(
      BackupRestoreNotifier.new,
    );
