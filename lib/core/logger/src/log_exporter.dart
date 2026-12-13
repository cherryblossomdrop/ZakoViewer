import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../shared/widgets/zako_button.dart';
import '../../../shared/widgets/zako_card.dart';
import '../../../shared/widgets/zako_toast.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import '../../platform/platform_capabilities_bridge.dart';
import '../../platform/platform_providers.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_tokens.dart';
import 'zako_logger.dart';

/// Builds diagnostic export text with version/platform header and log lines.
String buildDiagnosticExportText(List<LogRecord> records) {
  final header = [
    '# ZakoViewer v$kAppVersionName+$kAppBuildNumber (${defaultTargetPlatform.name})',
    '# Exported: ${formatLogTimestamp(DateTime.now())}',
    '# Entries: ${records.length}',
  ].join('\n');
  if (records.isEmpty) return '$header\n';
  final body = records.map((e) => e.formattedLine).join('\n');
  return '$header\n$body\n';
}

/// Exports diagnostic [records] (or live [logsProvider] entries) to clipboard
/// and platform user-accessible storage, then shows a result/share dialog.
Future<String?> exportDiagnosticLogs({
  required BuildContext context,
  required WidgetRef ref,
  List<LogRecord>? records,
  bool showResultDialog = true,
}) async {
  final List<LogRecord> targetRecords = records ?? ref.read(logsProvider);
  final formatted = buildDiagnosticExportText(targetRecords);
  await Clipboard.setData(ClipboardData(text: formatted));

  final now = DateTime.now();
  String p2(int v) => v.toString().padLeft(2, '0');
  final stamp =
      '${now.year.toString().padLeft(4, '0')}${p2(now.month)}${p2(now.day)}_'
      '${p2(now.hour)}${p2(now.minute)}${p2(now.second)}';

  final bridge = ref.read(platformCapabilitiesBridgeProvider);
  final result = await bridge.exportPublicFileDetailed(
    fileName: 'zako_logs_v$kAppVersionName+${kAppBuildNumber}_$stamp.txt',
    bytes: utf8.encode(formatted),
    subDir: 'Logs',
    mimeType: 'text/plain',
  );

  ref.read(logsProvider.notifier).info(
    'LogExporter',
    result != null
        ? 'Exported ${targetRecords.length} diagnostic logs to ${result.displayPath}'
        : 'Copied ${targetRecords.length} diagnostic logs to clipboard',
  );

  if (!context.mounted) return result?.displayPath;

  if (result != null && showResultDialog) {
    await showLogExportResultDialog(
      context: context,
      result: result,
      bridge: bridge,
    );
  } else {
    ZakoToast.show(
      context,
      result != null
          ? '已导出 ${targetRecords.length} 条日志至 ${result.displayPath}'
          : '已复制 ${targetRecords.length} 条诊断日志到剪贴板',
    );
  }
  return result?.displayPath;
}

/// Shows the exported log file path with one-tap copy and native share / open folder.
Future<void> showLogExportResultDialog({
  required BuildContext context,
  required PublicExportResult result,
  required PlatformCapabilitiesBridge bridge,
}) {
  final tokens = AppTokens.of(context);
  final icons = AppIcons.of(context);
  final theme = Theme.of(context);
  final colorScheme = theme.colorScheme;
  final shareLabel = bridge.supportsSystemShareSheet ? '分享日志' : '打开目录';

  return showDialog<void>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => ZakoDialogShell(
      icon: icons.exportFile,
      title: '日志导出成功',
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
            '诊断日志已复制并保存至公共目录：',
            style: theme.textTheme.bodyMedium,
          ),
          SizedBox(height: tokens.sm),
          ZakoCard(
            borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
            backgroundColor: tokens.controlFillColor,
            padding: EdgeInsets.all(tokens.sm),
            onTap: () async {
              await Clipboard.setData(ClipboardData(text: result.displayPath));
              if (dialogContext.mounted) {
                ZakoToast.show(dialogContext, '已复制路径');
              }
            },
            child: Row(
              children: [
                Expanded(
                  child: SelectableText(
                    result.displayPath,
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
          SizedBox(height: tokens.xs),
          Text(
            bridge.supportsSystemShareSheet
                ? '可在系统文件管理器的下载目录中直接查看，或点击下方直接分享。'
                : '可在软件便携数据目录中查看，或点击打开目录定位文件。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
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
            await Clipboard.setData(ClipboardData(text: result.displayPath));
            if (dialogContext.mounted) {
              ZakoToast.show(dialogContext, '已复制路径');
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
              shareTarget: result.shareTarget,
              mimeType: 'text/plain',
              title: '分享日志文件',
            );
            if (!ok && context.mounted) {
              ZakoToast.show(context, '未找到可分享日志的系统应用');
            }
          },
        ),
      ],
      singleRowActions: true,
    ),
  );
}
