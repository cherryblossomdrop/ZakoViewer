import 'dart:io';
import 'dart:typed_data';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';

import 'js_plugin_clearance_sync.dart';
import 'js_plugin_models.dart';
import 'js_plugin_providers.dart';

/// Optional export capabilities detected from `__zakoInspectExports`.
({bool supportsHomeSections, bool supportsPaginatedComments}) pluginExportCaps(
  Object? rawExports,
) {
  bool has(String name) =>
      rawExports is List && rawExports.any((e) => e?.toString() == name);
  return (
    supportsHomeSections: has('getHomeSections'),
    supportsPaginatedComments: has('getComments'),
  );
}

/// Cold-load pipeline for one installed plugin: record guards, source byte
/// resolution (file / in-memory / bundled asset), SHA-verified sandbox load,
/// persisted clearance re-apply, and optional export capability detection.
///
/// The manager owns initialization and the operation queue; this loader is
/// constructed per call with the manager's current runtime and callbacks.
class JsPluginLoader {
  JsPluginLoader({
    required this.runtime,
    required this.clearance,
    required this.inMemorySources,
    required this.loadBundledBytes,
    required this.findRecord,
    required this.updateRecord,
  });

  final JsSandboxRuntime runtime;
  final JsPluginClearanceSync clearance;
  final Map<String, Uint8List> inMemorySources;
  final Future<Uint8List?> Function() loadBundledBytes;
  final JsPluginRecord? Function(String pluginId) findRecord;
  final Future<void> Function(
    JsPluginRecord updated, {
    required bool bumpRevision,
  })
  updateRecord;

  Future<void> ensureLoaded(String pluginId) async {
    final record = findRecord(pluginId);
    if (record == null) {
      throw JsSandboxException(code: 'PLUGIN_NOT_INSTALLED', pluginId: pluginId, message: '插件 "$pluginId" 未安装');
    }
    if (!record.enabled) {
      throw JsSandboxException(code: 'PLUGIN_DISABLED', pluginId: pluginId, message: '插件 "$pluginId" 已禁用');
    }
    if (record.quarantined) {
      throw JsSandboxException(code: 'PLUGIN_QUARANTINED', pluginId: pluginId, message: '插件 "$pluginId" 已被安全隔离');
    }
    if (record.manifest.apiVersion !=
        JsPluginManifestParser.kSupportedApiVersion) {
      const msg = '该插件为旧版 v1 契约，请升级至适配 ZakoViewer v4 的 apiVersion: 2 插件';
      await updateRecord(record.copyWith(lastError: msg), bumpRevision: true);
      throw JsSandboxException(
        code: 'UNSUPPORTED_API_VERSION',
        pluginId: pluginId,
        message: msg,
      );
    }
    final loaded = runtime.loadedManifest(pluginId);
    if (loaded != null && loaded.sha256 == record.sha256) {
      return;
    }

    try {
      final bytes = await _readPluginBytes(record);
      await runtime.loadPlugin(bytes, expectedSha256: record.sha256);
      clearance.applyPersisted(record.id, record.manifest);
      var detectedHomeSections = record.supportsHomeSections;
      var detectedPaginatedComments = record.supportsPaginatedComments;
      try {
        final rawExports = await runtime.invoke(
          record.id,
          '__zakoInspectExports',
        );
        if (rawExports is List) {
          final caps = pluginExportCaps(rawExports);
          detectedHomeSections = caps.supportsHomeSections;
          detectedPaginatedComments = caps.supportsPaginatedComments;
        }
      } catch (_) {
        // Optional export inspection on cold load; keep persisted capability flag.
      }
      final capsChanged =
          detectedHomeSections != record.supportsHomeSections ||
          detectedPaginatedComments != record.supportsPaginatedComments;
      if (record.lastError != null || capsChanged) {
        await updateRecord(
          record.copyWith(
            clearLastError: true,
            supportsHomeSections: detectedHomeSections,
            supportsPaginatedComments: detectedPaginatedComments,
          ),
          bumpRevision: capsChanged,
        );
      }
    } catch (e) {
      await updateRecord(
        record.copyWith(lastError: e.toString()),
        bumpRevision: true,
      );
      rethrow;
    }
  }

  Future<Uint8List> _readPluginBytes(JsPluginRecord record) async {
    if (record.filePath.isNotEmpty) {
      final file = File(record.filePath);
      if (!await file.exists()) {
        throw JsSandboxException(
          code: 'PLUGIN_FILE_MISSING',
          pluginId: record.id,
          message: '插件脚本文件不存在: ${record.filePath}',
        );
      }
      return file.readAsBytes();
    }
    final mem = inMemorySources[record.id];
    if (mem != null) return mem;
    if (record.id == kBundledMsnPluginId) {
      final bundled = await loadBundledBytes();
      if (bundled != null) return bundled;
    }
    throw JsSandboxException(
      code: 'PLUGIN_FILE_MISSING',
      pluginId: record.id,
      message: '未找到插件源码字节',
    );
  }
}
