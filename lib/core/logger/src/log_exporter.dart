import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/platform/platform_api.dart';
import 'zako_logger.dart';

/// Pure non-UI result returned by [exportDiagnosticLogs].
@immutable
class DiagnosticLogExportResult {
  const DiagnosticLogExportResult({
    required this.recordCount,
    required this.exportResult,
  });

  final int recordCount;
  final PublicExportResult? exportResult;

  String? get displayPath => exportResult?.displayPath;
}

/// Builds diagnostic export text with version/platform header and log lines.
String buildDiagnosticExportText(
  List<LogRecord> records, {
  required String appVersion,
  required int buildNumber,
}) {
  final header = [
    '# ZakoViewer v$appVersion+$buildNumber (${defaultTargetPlatform.name})',
    '# Exported: ${formatLogTimestamp(DateTime.now())}',
    '# Entries: ${records.length}',
  ].join('\n');
  if (records.isEmpty) return '$header\n';
  final body = records.map((e) => e.formattedLine).join('\n');
  return '$header\n$body\n';
}

/// Exports diagnostic [records] (or live [logsProvider] entries) to clipboard
/// and platform user-accessible storage without coupling to UI widgets.
Future<DiagnosticLogExportResult> exportDiagnosticLogs({
  required WidgetRef ref,
  required String appVersion,
  required int buildNumber,
  List<LogRecord>? records,
}) async {
  final List<LogRecord> targetRecords = records ?? ref.read(logsProvider);
  final formatted = buildDiagnosticExportText(
    targetRecords,
    appVersion: appVersion,
    buildNumber: buildNumber,
  );
  await Clipboard.setData(ClipboardData(text: formatted));

  final now = DateTime.now();
  String p2(int v) => v.toString().padLeft(2, '0');
  final stamp =
      '${now.year.toString().padLeft(4, '0')}${p2(now.month)}${p2(now.day)}_'
      '${p2(now.hour)}${p2(now.minute)}${p2(now.second)}';

  final bridge = ref.read(platformCapabilitiesBridgeProvider);
  final result = await bridge.exportPublicFileDetailed(
    fileName: 'zako_logs_v$appVersion+${buildNumber}_$stamp.txt',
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

  return DiagnosticLogExportResult(
    recordCount: targetRecords.length,
    exportResult: result,
  );
}
