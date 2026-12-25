import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/platform/platform_api.dart';
import 'log_sanitizer.dart';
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

/// Builds diagnostic export text with version/platform/OS header and log lines,
/// preserving the caller's record order (chronological oldest-to-newest for
/// standard diagnostic exports).
String buildDiagnosticExportText(
  List<LogRecord> records, {
  required String appVersion,
  required int buildNumber,
  String? sessionId,
  Map<String, String> contextSummary = const {},
  List<String>? installedPlugins,
  bool? autoCheckUpdate,
  String? networkProxySummary,
}) {
  final osLabel = kIsWeb
      ? 'web'
      : '${Platform.operatingSystem} ${Platform.operatingSystemVersion}'.trim();
  final hasPluginsInContext = contextSummary.containsKey('InstalledPlugins');
  final hasUpdateInContext = contextSummary.containsKey('AutoCheckUpdate');
  final hasNetworkProxyInContext = contextSummary.containsKey('NetworkProxy');
  final pluginSummary = installedPlugins == null
      ? null
      : (installedPlugins.isEmpty
            ? 'none'
            : installedPlugins
                  .map((p) => p.trim())
                  .where((p) => p.isNotEmpty)
                  .join(', '));
  final versions = <String>[];
  for (final record in records) {
    final label = record.version.isEmpty
        ? 'v$appVersion+$buildNumber'
        : record.version;
    if (!versions.contains(label)) versions.add(label);
  }
  final headerLines = <String>[
    '# ZakoViewer v$appVersion+$buildNumber (${defaultTargetPlatform.name})',
    '# LogFile: ${FileLogSink.unifiedFileName} (retention 14 days, max 5 MB)',
    if (versions.isNotEmpty) '# Versions: ${versions.join(', ')}', 
    '# Platform: ${defaultTargetPlatform.name}',
    '# OS: ${redactLogMessage(osLabel)}',
    if (sessionId != null && sessionId.trim().isNotEmpty)
      '# Session: ${sessionId.trim()}',
    '# Exported: ${formatLogTimestamp(DateTime.now())}',
    '# Entries: ${records.length}',
    if (!hasPluginsInContext && pluginSummary != null)
      '# InstalledPlugins: ${redactLogMessage(pluginSummary.isEmpty ? 'none' : pluginSummary)}',
    if (!hasUpdateInContext && autoCheckUpdate != null)
      '# AutoCheckUpdate: $autoCheckUpdate',
    if (!hasNetworkProxyInContext &&
        networkProxySummary != null &&
        networkProxySummary.trim().isNotEmpty)
      '# NetworkProxy: ${redactLogMessage(networkProxySummary.trim())}',
    for (final entry in contextSummary.entries)
      if (entry.value.trim().isNotEmpty)
        '# ${entry.key}: ${redactLogMessage(entry.value.trim())}',
  ];
  final header = headerLines.join('\n');
  if (records.isEmpty) return '$header\n';
  // Every exported line carries its producing version; version-less legacy
  // records are attributed to the exporting build in the header timeline.
  final body = records
      .map(
        (e) => redactLogMessage(
          (e.version.isEmpty
                  ? e.copyWith(version: 'v$appVersion+$buildNumber')
                  : e)
              .formattedLine,
        ),
      )
      .join('\n'); 
  return '$header\n$body\n';
}

/// Exports diagnostic [records] (or live [logsProvider] entries) to clipboard
/// and platform user-accessible storage without coupling to UI widgets.
Future<DiagnosticLogExportResult> exportDiagnosticLogs({
  required WidgetRef ref,
  required String appVersion,
  required int buildNumber,
  List<LogRecord>? records,
  Map<String, String> contextSummary = const {},
}) async {
  final List<LogRecord> targetRecords = records ?? ref.read(logsProvider);
  final sessionId = ref.read(zakoLogSinkProvider).sessionId;
  final formatted = buildDiagnosticExportText(
    targetRecords,
    appVersion: appVersion,
    buildNumber: buildNumber,
    sessionId: sessionId,
    contextSummary: contextSummary,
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
