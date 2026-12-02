import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../shared/widgets/zako_toast.dart';
import '../config/app_version.dart';
import '../platform/platform_providers.dart';
import 'zako_logger.dart';

/// Exports diagnostic [records] (or live [logsProvider] entries) to clipboard
/// and platform public storage, emitting an audit log and toast feedback.
Future<String?> exportDiagnosticLogs({
  required BuildContext context,
  required WidgetRef ref,
  List<LogRecord>? records,
}) async {
  final List<LogRecord> targetRecords = records ?? ref.read(logsProvider);
  final body = targetRecords.map((e) => e.formattedLine).join('\n');
  final formatted = body.isEmpty
      ? '# ZakoViewer v$kAppVersionName+$kAppBuildNumber\n'
      : '# ZakoViewer v$kAppVersionName+$kAppBuildNumber\n$body\n';

  await Clipboard.setData(ClipboardData(text: formatted));

  final now = DateTime.now();
  final stamp =
      '${now.year.toString().padLeft(4, '0')}'
      '${now.month.toString().padLeft(2, '0')}'
      '${now.day.toString().padLeft(2, '0')}_'
      '${now.hour.toString().padLeft(2, '0')}'
      '${now.minute.toString().padLeft(2, '0')}'
      '${now.second.toString().padLeft(2, '0')}';

  final exportedPath = await ref
      .read(platformCapabilitiesBridgeProvider)
      .exportPublicFile(
        fileName: 'zako_logs_v$kAppVersionName+${kAppBuildNumber}_$stamp.txt',
        bytes: utf8.encode(formatted),
        subDir: 'Logs',
        mimeType: 'text/plain',
      );

  ref.read(logsProvider.notifier).info(
        'LogExporter',
        exportedPath != null
            ? 'Exported ${targetRecords.length} diagnostic logs to $exportedPath'
            : 'Copied ${targetRecords.length} diagnostic logs to clipboard',
      );

  if (context.mounted) {
    ZakoToast.show(
      context,
      exportedPath != null
          ? '已导出 ${targetRecords.length} 条日志至 $exportedPath'
          : '已复制 ${targetRecords.length} 条诊断日志到剪贴板',
    );
  }
  return exportedPath;
}
