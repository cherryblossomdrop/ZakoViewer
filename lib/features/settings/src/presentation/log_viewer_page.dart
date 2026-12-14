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
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_search_bar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../application/diagnostics_and_unlock_notifier.dart';

const List<String> _kLogLevels = ['全部', 'DEBUG', 'INFO', 'WARN', 'ERROR'];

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
    await exportDiagnosticLogsWithDialog(
      context: context,
      ref: ref,
      records: logs,
    );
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
    final bottomInset = ZakoShellInsets.bottomOf(context);

    return ZakoScrollUnfocusScope(
      child: Scaffold(
        backgroundColor: tokens.surfaceColor,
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
                    placeholder: '检索日志关键字...',
                  ),
                  SizedBox(height: tokens.sm),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (var i = 0; i < _kLogLevels.length; i++) ...[
                          if (i > 0) SizedBox(width: tokens.sm),
                          _LevelFilterChip(
                            label: _kLogLevels[i],
                            selected:
                                filterState.selectedLevel == _kLogLevels[i],
                            onTap: () =>
                                filterNotifier.setSelectedLevel(_kLogLevels[i]),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (activeLogFileName != null) ...[
                    SizedBox(height: tokens.xs),
                    Text(
                      '当前版本日志：$activeLogFileName',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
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
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            icons.log,
                            size: tokens.iconLargeAction * 1.5,
                            color: colorScheme.onSurfaceVariant.withValues(
                              alpha: 0.5,
                            ),
                          ),
                          SizedBox(height: tokens.md),
                          Text(
                            !hasLogs ? '暂无运行日志' : '没有匹配的日志条目',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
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
                        return ZakoGlassSurface(
                          borderRadius: BorderRadius.circular(
                            tokens.cardInnerRadius,
                          ),
                          padding: EdgeInsets.symmetric(
                            horizontal: tokens.md,
                            vertical: tokens.sm,
                          ),
                          child: SelectableText(
                            entry.formattedLine,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontFamily: 'monospace',
                              color: levelColor,
                              height: 1.35,
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LevelFilterChip extends StatelessWidget {
  const _LevelFilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ZakoCard(
      selected: selected,
      borderRadius: BorderRadius.circular(tokens.controlRadius),
      backgroundColor: selected ? colorScheme.primary : tokens.controlFillColor,
      borderColor: selected ? colorScheme.primary : tokens.borderColor,
      borderWidth: tokens.borderWidth,
      shadows: const [],
      padding: EdgeInsets.symmetric(
        horizontal: tokens.md,
        vertical: tokens.compact,
      ),
      onTap: onTap,
      child: Text(
        label,
        style: theme.textTheme.labelMedium?.copyWith(
          color: selected ? colorScheme.onPrimary : colorScheme.onSurface,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
        ),
      ),
    );
  }
}
