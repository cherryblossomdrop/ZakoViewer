import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_task_dialogs.dart';
import 'zako_toast.dart';

/// Exports diagnostic [records] (or live [logsProvider] entries) via
/// [exportDiagnosticLogs] and presents the result dialog or toast feedback.
Future<String?> exportDiagnosticLogsWithDialog({
  required BuildContext context,
  required WidgetRef ref,
  List<LogRecord>? records,
  Map<String, String> contextSummary = const {},
  bool showResultDialog = true,
}) async {
  final DiagnosticLogExportResult outcome = await exportDiagnosticLogs(
    ref: ref,
    appVersion: kAppVersionName,
    buildNumber: kAppBuildNumber,
    records: records,
    contextSummary: contextSummary,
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
  final theme = Theme.of(context);
  return showZakoFileExportResultDialog(
    context: context,
    icon: AppIcons.of(context).exportFile,
    title: '日志导出成功',
    displayPath: result.displayPath,
    shareTarget: result.shareTarget,
    bridge: bridge,
    mimeType: 'text/plain',
    shareSheetLabel: '分享日志',
    shareTitle: '分享日志文件',
    shareFailureToast: '未找到可分享日志的系统应用',
    headerWidget: Text(
      '诊断日志已复制并保存至公共目录：',
      style: theme.textTheme.bodyMedium,
    ),
    footerHint: bridge.supportsSystemShareSheet
        ? '可在系统文件管理器的下载目录中直接查看，或点击下方直接分享。'
        : '可在软件便携数据目录中查看，或点击打开目录定位文件。',
  );
}
