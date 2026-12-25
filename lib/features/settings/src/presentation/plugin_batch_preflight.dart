import 'package:flutter/foundation.dart';

import 'package:zako_viewer/data/source/source_api.dart';

/// Preflight outcome status for a single file in a batch local plugin import.
enum PluginBatchPreflightStatus { ready, failed, duplicateSkipped }

/// Result of zero-execution preflight auditing for one local `.js` file.
@immutable
class PluginBatchPreflightItem {
  const PluginBatchPreflightItem.ready({
    required this.filePath,
    required this.fileName,
    required JsPluginInstallPreview this.preview,
  }) : status = PluginBatchPreflightStatus.ready,
       errorMessage = null;

  const PluginBatchPreflightItem.failed({
    required this.filePath,
    required this.fileName,
    required String this.errorMessage,
  }) : status = PluginBatchPreflightStatus.failed,
       preview = null;

  const PluginBatchPreflightItem.duplicateSkipped({
    required this.filePath,
    required this.fileName,
    required String this.errorMessage,
  }) : status = PluginBatchPreflightStatus.duplicateSkipped,
       preview = null;

  final String filePath;
  final String fileName;
  final PluginBatchPreflightStatus status;
  final JsPluginInstallPreview? preview;
  final String? errorMessage;

  bool get isSelectable =>
      status == PluginBatchPreflightStatus.ready && preview != null;
}

/// Extracts a display file name from a POSIX or Windows file path without
/// importing `dart:io`.
String extractBatchFileName(String rawPath) {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) return 'unknown.js';
  final normalized = trimmed.replaceAll('\\', '/');
  final slashIndex = normalized.lastIndexOf('/');
  if (slashIndex < 0 || slashIndex == normalized.length - 1) {
    return normalized;
  }
  return normalized.substring(slashIndex + 1);
}

/// Deduplicates multiple preflight-passed files sharing the same `manifest.id`
/// within one batch: keeps the last selected file as installable and marks
/// earlier duplicates as skipped conflicts so files never silently overwrite
/// each other within the same batch.
List<PluginBatchPreflightItem> resolveBatchPreflightDuplicates(
  List<PluginBatchPreflightItem> items,
) {
  final lastIndexById = <String, int>{};
  for (var i = 0; i < items.length; i++) {
    final preview = items[i].preview;
    if (items[i].isSelectable && preview != null) {
      lastIndexById[preview.manifest.id] = i;
    }
  }

  final resolved = <PluginBatchPreflightItem>[];
  for (var i = 0; i < items.length; i++) {
    final item = items[i];
    final preview = item.preview;
    if (item.isSelectable && preview != null) {
      final keptIndex = lastIndexById[preview.manifest.id];
      if (keptIndex != null && keptIndex != i) {
        final keptName = items[keptIndex].fileName;
        resolved.add(
          PluginBatchPreflightItem.duplicateSkipped(
            filePath: item.filePath,
            fileName: item.fileName,
            errorMessage:
                '同批次存在重复插件 ID（${preview.manifest.id}），已保留后选文件 $keptName',
          ),
        );
        continue;
      }
    }
    resolved.add(item);
  }
  return List<PluginBatchPreflightItem>.unmodifiable(resolved);
}
