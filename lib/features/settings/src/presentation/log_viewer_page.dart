import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import '../../../../shared/widgets/log_export_result_dialog.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_dropdown.dart'; 
import '../../../../shared/widgets/zako_empty_state.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_search_bar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../application/diagnostics_and_unlock_notifier.dart';

const List<String> _kLogLevels = ['全部', 'DEBUG', 'INFO', 'WARN', 'ERROR', 'FATAL'];

/// Diagnostic log viewer with level filters, search box, export, and clear.
class LogViewerPage extends ConsumerWidget {
  const LogViewerPage({super.key});

  Color _colorForLevel(AppTokens tokens, String level) {
    return switch (level) {
      'ERROR' || 'FATAL' => tokens.logErrorColor,
      'WARN' => tokens.logWarnColor,
      _ => tokens.logInfoColor,
    };
  }

  Future<void> _exportLogs(
    BuildContext context,
    WidgetRef ref,
    List<LogRecord> logs,
  ) async {
    // `filteredLogsProvider` is newest-first for UI display; restore
    // chronological order so exported files match AboutPage and disk `.log`s.
    await exportDiagnosticLogsWithDialog(
      context: context,
      ref: ref,
      records: logs.reversed.toList(growable: false),
      contextSummary: buildDiagnosticContextSummary(ref),
    );
  }

  Future<void> _copyLogLine(BuildContext context, LogRecord entry) async {
    await Clipboard.setData(ClipboardData(text: entry.formattedLine));
    if (context.mounted) {
      ZakoToast.show(context, '已复制该条日志');
    }
  }

  Future<void> _confirmClearLogs(BuildContext context, WidgetRef ref) async {
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: '清空运行日志',
      message: '确定要清空当前会话的运行日志吗？此操作不可恢复。',
      cancelLabel: '取消操作',
      confirmLabel: '确认清空',
    );
    if (!confirmed || !context.mounted) return;
    ref.read(logViewerFilterProvider.notifier).clearAllLogs();
    ZakoToast.show(context, '已清空运行日志');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final filterState = ref.watch(logViewerFilterProvider);
    final filterNotifier = ref.read(logViewerFilterProvider.notifier);
    final hasLogs = ref.watch(logsProvider.select((list) => list.isNotEmpty));
    final activeLogFileName = ref.watch(
      zakoLogSinkProvider.select((sink) => sink.activeLogFileName),
    );
    final storagePaths = ref.watch(storagePathsProvider);
    final logDirHint = storagePaths.publicLogsDisplayDir.trim().isNotEmpty
        ? storagePaths.publicLogsDisplayDir.trim()
        : storagePaths.logsDir.trim();
    final filtered = ref.watch(filteredLogsProvider);
    final availableVersions = ref.watch(availableLogVersionsProvider); 
    final bottomInset = ZakoShellInsets.bottomOf(context);

    return ZakoScrollUnfocusScope(
      child: ZakoAmbientHaloBackdrop(
        child: Scaffold(
          backgroundColor:
              tokens.isFluent ? tokens.surfaceColor : tokens.transparent,
          appBar: ZakoPageTopBar(
          title: '运行日志',
          actions: [
            ZakoIconButton(
              tooltip: '导出日志',
              onPressed: filtered.isEmpty
                  ? null
                  : () => _exportLogs(context, ref, filtered),
              icon: icons.exportFile,
              iconSize: tokens.iconMd,
            ),
            ZakoIconButton(
              tooltip: '清空日志',
              onPressed: hasLogs ? () => _confirmClearLogs(context, ref) : null,
              icon: icons.deleteFile,
              iconSize: tokens.iconMd,
            ),
          ],
        ),
        body: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                tokens.lg,
                tokens.sm,
                tokens.lg,
                tokens.sm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ZakoSearchBar(
                    value: filterState.query,
                    onChanged: filterNotifier.setQuery,
                    placeholder: '检索关键字、Tag 或版本号...', 
                  ),
                  SizedBox(height: tokens.sm),
                  Row(
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (var i = 0; i < _kLogLevels.length; i++) ...[
                                if (i > 0) SizedBox(width: tokens.sm),
                                ZakoChip(
                                  label: _kLogLevels[i],
                                  selected:
                                      filterState.selectedLevel ==
                                      _kLogLevels[i],
                                  onTap: () => filterNotifier
                                      .setSelectedLevel(_kLogLevels[i]),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      if (availableVersions.length > 1) ...[
                        SizedBox(width: tokens.sm),
                        ZakoDropdown<String>(
                          maxButtonWidth: tokens.compactRailWidth * 2.4,
                          options: [
                            const ZakoDropdownOption(
                              value: kAllLogVersions,
                              label: kAllLogVersions,
                            ),
                            for (final version in availableVersions)
                              ZakoDropdownOption(
                                value: version,
                                label: version,
                              ),
                          ],
                          selectedValue: filterState.selectedVersion,
                          onSelected: filterNotifier.setSelectedVersion,
                        ),
                      ],
                    ],
                  ),
                  SizedBox(height: tokens.xs),
                  Text(
                    '统一日志文件：${activeLogFileName ?? FileLogSink.unifiedFileName}'
                    '（保留14天，上限5MB，每行标注版本）',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ), 
                  if (logDirHint.isNotEmpty) ...[
                    SizedBox(height: tokens.xs),
                    ZakoCard(
                      borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
                      backgroundColor: tokens.controlFillColor,
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.sm,
                        vertical: tokens.compact,
                      ),
                      onTap: () async {
                        await Clipboard.setData(ClipboardData(text: logDirHint));
                        if (context.mounted) {
                          ZakoToast.show(context, '已复制导出目录路径');
                        }
                      },
                      child: Row(
                        children: [
                          Icon(
                            icons.folder,
                            size: tokens.iconSm,
                            color: colorScheme.primary,
                          ),
                          SizedBox(width: tokens.xs),
                          Expanded(
                            child: Text(
                              '导出目录：$logDirHint',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontFamily: 'monospace',
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          SizedBox(width: tokens.xs),
                          Icon(
                            icons.copy,
                            size: tokens.iconSm,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: filtered.isEmpty
                  ? ZakoEmptyState(
                      icon: icons.log,
                      iconSize: tokens.iconLargeAction * 1.5,
                      message: !hasLogs ? '暂无运行日志' : '没有匹配的日志条目',
                    )
                  : ListView.separated(
                      scrollCacheExtent: ScrollCacheExtent.pixels(
                        tokens.scrollCacheExtent,
                      ),
                      padding: EdgeInsets.fromLTRB(
                        tokens.lg,
                        tokens.xs,
                        tokens.lg,
                        bottomInset + tokens.xl,
                      ),
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => SizedBox(height: tokens.xs),
                      itemBuilder: (context, index) {
                        final entry = filtered[index];
                        final levelColor = _colorForLevel(tokens, entry.level);
                        return ZakoCard(
                          borderRadius: BorderRadius.circular(
                            tokens.cardInnerRadius,
                          ),
                          backgroundColor: tokens.layer1SurfaceColor,
                          padding: EdgeInsets.symmetric(
                            horizontal: tokens.md,
                            vertical: tokens.sm,
                          ),
                          onTap: () => _copyLogLine(context, entry),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Text(
                                  entry.formattedLine,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontFamily: 'monospace',
                                    color: levelColor,
                                    height: 1.35,
                                  ),
                                ),
                              ),
                              SizedBox(width: tokens.xs),
                              Icon(
                                icons.copy,
                                size: tokens.iconSm,
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}
