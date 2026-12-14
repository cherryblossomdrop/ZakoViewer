import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_adaptive_overlay.dart';
import 'zako_button.dart';
import 'zako_card.dart';
import 'zako_toast.dart';

/// Exports diagnostic [records] (or live [logsProvider] entries) via
/// [exportDiagnosticLogs] and presents the result dialog or toast feedback.
Future<String?> exportDiagnosticLogsWithDialog({
  required BuildContext context,
  required WidgetRef ref,
  List<LogRecord>? records,
  bool showResultDialog = true,
}) async {
  final DiagnosticLogExportResult outcome = await exportDiagnosticLogs(
    ref: ref,
    appVersion: kAppVersionName,
    buildNumber: kAppBuildNumber,
    records: records,
  );
  if (!context.mounted) return outcome.displayPath;
  final result = outcome.exportResult;
  if (result != null && showResultDialog) {
    await showLogExportResultDialog(
      context: context,
      result: result,
      bridge: ref.read(platformCapabilitiesBridgeProvider),
    );
  } else {
    ZakoToast.show(
      context,
      result != null
          ? '已导出 ${outcome.recordCount} 条日志至 ${result.displayPath}'
          : '已复制 ${outcome.recordCount} 条诊断日志到剪贴板',
    );
  }
  return outcome.displayPath;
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
