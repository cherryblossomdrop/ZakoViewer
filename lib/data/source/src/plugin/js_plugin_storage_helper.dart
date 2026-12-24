import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';

import 'js_plugin_models.dart';

/// Asset loader callback for bundled default JS plugins (overridable in tests).
typedef JsBundledAssetLoader = Future<Uint8List?> Function(String assetPath);

/// Default loader reading bundled plugin bytes from Flutter's `rootBundle`.
Future<Uint8List?> defaultBundledPluginAssetLoader(String assetPath) async {
  try {
    final data = await rootBundle.load(assetPath);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } on FlutterError {
    return null;
  } catch (_) {
    return null;
  }
}

/// Callback reading plain text from the system clipboard (overridable in tests).
typedef PluginClipboardTextReader = Future<String?> Function();

/// Default reader invoking `Clipboard.getData` only on explicit user action.
Future<String?> defaultPluginClipboardTextReader() async {
  final data = await Clipboard.getData(Clipboard.kTextPlain);
  return data?.text;
}

int _clipboardTempSeq = 0;

/// Deletes a temporary plugin script silently, ignoring missing-file errors.
Future<void> deleteTempPluginFileSilently(String filePath) async {
  final trimmed = filePath.trim();
  if (trimmed.isEmpty) return;
  try {
    final file = File(trimmed);
    if (await file.exists()) {
      await file.delete();
    }
  } on FileSystemException {
    // Already removed or inaccessible; ignore during best-effort cleanup.
  }
}

/// Reads plain text from [readClipboard], validates non-empty & UTF-8 byte cap,
/// writes a unique temporary `.js` file, invokes [onTempFileReady], and always
/// deletes the temporary file in `finally`.
Future<T> runWithClipboardPluginTempFile<T>({
  required PluginClipboardTextReader readClipboard,
  required int maxBytes,
  required Future<T> Function(String tempFilePath) onTempFileReady,
  String? cacheDir,
  String? tempDirOverride,
}) async {
  final String? rawText;
  try {
    rawText = await readClipboard();
  } catch (_) {
    throw const JsSecurityViolationException(
      '读取剪贴板失败或内容过大，请改用本地文件导入',
      code: 'CLIPBOARD_READ_FAILED',
    );
  }

  if (rawText == null || rawText.trim().isEmpty) {
    throw const JsSecurityViolationException(
      '剪贴板中没有可导入的文本内容',
      code: 'CLIPBOARD_EMPTY',
    );
  }

  if (rawText.length > maxBytes) {
    throw JsSecurityViolationException(
      '剪贴板内容过大（上限 $maxBytes 字节），请改用本地文件导入',
      code: 'PLUGIN_TOO_LARGE',
    );
  }

  final encodedBytes = Uint8List.fromList(utf8.encode(rawText));
  if (encodedBytes.length > maxBytes) {
    throw JsSecurityViolationException(
      '剪贴板内容过大（${encodedBytes.length} 字节，上限 $maxBytes 字节），请改用本地文件导入',
      code: 'PLUGIN_TOO_LARGE',
    );
  }

  final override = tempDirOverride?.trim() ?? '';
  final cache = cacheDir?.trim() ?? '';
  final resolvedDir = override.isNotEmpty
      ? override
      : (cache.isNotEmpty
            ? path.join(cache, 'clipboard_import')
            : Directory.systemTemp.path);
  await Directory(resolvedDir).create(recursive: true);

  final seq = ++_clipboardTempSeq;
  final tempFilePath = path.join(
    resolvedDir,
    'zako_clipboard_import_${DateTime.now().microsecondsSinceEpoch}_$seq.js',
  );
  final tempFile = File(tempFilePath);
  try {
    await tempFile.writeAsBytes(encodedBytes, flush: true);
    return await onTempFileReady(tempFile.path);
  } finally {
    await deleteTempPluginFileSilently(tempFile.path);
  }
}

/// Compares plugin semantic versions (`< 0` if a < b, `0` if equal, `> 0` if a > b).
int comparePluginVersions(String a, String b) {
  final pa = _ParsedVersion.parse(a);
  final pb = _ParsedVersion.parse(b);
  final maxCore =
      pa.core.length > pb.core.length ? pa.core.length : pb.core.length;
  for (var i = 0; i < maxCore; i++) {
    final av = i < pa.core.length ? pa.core[i] : 0;
    final bv = i < pb.core.length ? pb.core[i] : 0;
    if (av != bv) return av.compareTo(bv);
  }
  if (pa.pre.isEmpty && pb.pre.isEmpty) return 0;
  if (pa.pre.isEmpty) return 1;
  if (pb.pre.isEmpty) return -1;
  return pa.pre.compareTo(pb.pre);
}

class _ParsedVersion {
  const _ParsedVersion(this.core, this.pre);

  final List<int> core;
  final String pre;

  static _ParsedVersion parse(String raw) {
    var s = raw.trim();
    if (s.startsWith('v') || s.startsWith('V')) {
      s = s.substring(1);
    }
    final plusIdx = s.indexOf('+');
    if (plusIdx != -1) {
      s = s.substring(0, plusIdx);
    }
    final dashIdx = s.indexOf('-');
    var pre = '';
    if (dashIdx != -1) {
      pre = s.substring(dashIdx + 1).toLowerCase();
      s = s.substring(0, dashIdx);
    }
    final core = <int>[
      for (final part in s.split('.')) int.tryParse(part.trim()) ?? 0,
    ];
    return _ParsedVersion(core, pre);
  }
}

/// Enforces optional `manifest.minHostVersion` compatibility against [hostVersion].
///
/// Plugins omitting `minHostVersion` remain unrestricted for backwards compatibility.
void assertPluginHostVersionCompatible(
  JsPluginManifest manifest, {
  String hostVersion = kAppVersionName,
}) {
  final rawMin = manifest.minHostVersion?.trim();
  if (rawMin == null || rawMin.isEmpty) return;
  final displayRequired = (rawMin.startsWith('v') || rawMin.startsWith('V'))
      ? rawMin.substring(1)
      : rawMin;
  if (compareSemVer(hostVersion, displayRequired) < 0) {
    throw JsSecurityViolationException(
      '该插件需要 ZakoViewer v$displayRequired 及以上版本（当前版本 v$hostVersion）',
      code: 'HOST_VERSION_TOO_LOW',
      pluginId: manifest.id,
    );
  }
}

/// Computes a zero-execution permission, domain, version, and hash diff report.
JsPluginDiffReport computePluginDiffReport(
  JsPluginManifest next,
  JsPluginRecord? existing,
) {
  if (existing == null) {
    return JsPluginDiffReport(
      isUpdate: false,
      previousVersion: null,
      nextVersion: next.version,
      isDowngrade: false,
      addedDomains: next.allowedDomains,
      removedDomains: const <String>{},
      addedPermissions: next.permissions,
      removedPermissions: const <JsPluginPermission>{},
      previousSha256: null,
      nextSha256: next.sha256,
      hasPrivilegeEscalation: false,
    );
  }

  final prev = existing.manifest;
  final addedDomains = next.allowedDomains.difference(prev.allowedDomains);
  final removedDomains = prev.allowedDomains.difference(next.allowedDomains);
  final addedPerms = next.permissions.difference(prev.permissions);
  final removedPerms = prev.permissions.difference(next.permissions);
  final isDowngrade = comparePluginVersions(next.version, prev.version) < 0;

  return JsPluginDiffReport(
    isUpdate: true,
    previousVersion: prev.version,
    nextVersion: next.version,
    isDowngrade: isDowngrade,
    addedDomains: Set<String>.unmodifiable(addedDomains),
    removedDomains: Set<String>.unmodifiable(removedDomains),
    addedPermissions: Set<JsPluginPermission>.unmodifiable(addedPerms),
    removedPermissions: Set<JsPluginPermission>.unmodifiable(removedPerms),
    previousSha256: existing.sha256,
    nextSha256: next.sha256,
    hasPrivilegeEscalation:
        addedDomains.isNotEmpty || addedPerms.isNotEmpty,
  );
}

/// Resolves the canonical `<pluginsDir>/<safeId>.js` path safely.
String resolvePluginScriptPath(String pluginsDir, String pluginId) {
  final root = pluginsDir.trim();
  if (root.isEmpty) return '';
  final safeId = sanitizeSafeIdentifier(pluginId);
  final dir = path.normalize(root);
  final filePath = path.normalize(path.join(dir, '$safeId.js'));
  if (!path.isWithin(dir, filePath)) {
    throw JsSecurityViolationException(
      '插件路径越界被拦截: "$pluginId"',
      code: 'UNSAFE_IDENTIFIER',
      pluginId: pluginId,
    );
  }
  return filePath;
}

/// Reads persisted [JsPluginManagerState] from `<pluginsDir>/plugins_state.json`.
Future<JsPluginManagerState> readPluginManagerState(String pluginsDir) async {
  final root = pluginsDir.trim();
  if (root.isEmpty) {
    return const JsPluginManagerState(initialized: true);
  }
  final stateFile = File(path.join(root, 'plugins_state.json'));
  if (!await stateFile.exists()) {
    return const JsPluginManagerState(initialized: true);
  }
  try {
    final raw = await stateFile.readAsString();
    final decoded = sanitizeJsonPayload(
      raw,
      maxBytes: 1024 * 1024,
      maxDepth: 10,
    );
    if (decoded is! Map<String, Object?>) {
      return const JsPluginManagerState(initialized: true);
    }
    final records = <JsPluginRecord>[];
    final rawRecords = decoded['records'];
    if (rawRecords is List) {
      for (final entry in rawRecords) {
        if (entry is Map) {
          final parsed = JsPluginRecord.fromJson(
            Map<String, Object?>.from(entry),
          );
          if (parsed != null) records.add(parsed);
        }
      }
    }
    final removedIds = <String>{
      if (decoded['removedBundledIds'] is List)
        for (final id in decoded['removedBundledIds']! as List)
          if (id is String && id.trim().isNotEmpty) id.trim(),
    };
    return JsPluginManagerState(
      initialized: true,
      records: List<JsPluginRecord>.unmodifiable(records),
      removedBundledIds: Set<String>.unmodifiable(removedIds),
    );
  } catch (_) {
    return const JsPluginManagerState(initialized: true);
  }
}

/// Atomically persists [state] to `<pluginsDir>/plugins_state.json` via `.tmp -> rename`.
Future<void> writePluginManagerStateAtomic(
  String pluginsDir,
  JsPluginManagerState state,
) async {
  final root = pluginsDir.trim();
  if (root.isEmpty) return;
  final statePath = path.join(root, 'plugins_state.json');
  final payload = jsonEncode({
    'records': [for (final r in state.records) r.toJson()],
    'removedBundledIds': state.removedBundledIds.toList()..sort(),
  });
  await writeBytesAtomic(statePath, Uint8List.fromList(utf8.encode(payload)));
}

/// Atomically writes [bytes] to [targetPath] using `.tmp` flush + rename.
Future<void> writeBytesAtomic(String targetPath, Uint8List bytes) async {
  if (targetPath.trim().isEmpty) return;
  final target = File(targetPath);
  await target.parent.create(recursive: true);
  final tmp = File('$targetPath.tmp');
  await tmp.writeAsBytes(bytes, flush: true);
  try {
    await tmp.rename(targetPath);
  } on FileSystemException {
    if (await target.exists()) {
      await target.delete();
    }
    await tmp.rename(targetPath);
  }
}

/// Copies an existing plugin file to `<targetPath>.bak` before overwriting.
Future<bool> backupPluginFile(String targetPath) async {
  if (targetPath.trim().isEmpty) return false;
  final current = File(targetPath);
  if (!await current.exists()) return false;
  final bytes = await current.readAsBytes();
  await writeBytesAtomic('$targetPath.bak', bytes);
  return true;
}

/// Restores `<targetPath>.bak` on failed health check, or removes [targetPath]
/// if it was newly created.
Future<void> restorePluginBackup(
  String targetPath, {
  required bool hadExisting,
}) async {
  if (targetPath.trim().isEmpty) return;
  final current = File(targetPath);
  final backup = File('$targetPath.bak');
  final tmp = File('$targetPath.tmp');
  if (await tmp.exists()) {
    await tmp.delete();
  }
  if (hadExisting && await backup.exists()) {
    final oldBytes = await backup.readAsBytes();
    await writeBytesAtomic(targetPath, oldBytes);
    await backup.delete();
    return;
  }
  if (!hadExisting && await current.exists()) {
    await current.delete();
  }
  if (await backup.exists()) {
    await backup.delete();
  }
}

/// Deletes `<targetPath>.bak` after commit succeeds.
Future<void> cleanupPluginBackup(String targetPath) async {
  if (targetPath.trim().isEmpty) return;
  final backup = File('$targetPath.bak');
  if (await backup.exists()) {
    await backup.delete();
  }
}

/// Reads raw bytes from a user-selected local `.js` plugin file with size cap.
Future<Uint8List> readLocalPluginFileBytes(
  String filePath, {
  required int maxBytes,
}) async {
  final trimmed = filePath.trim();
  if (trimmed.isEmpty) {
    throw const JsSecurityViolationException(
      '未选择插件文件',
      code: 'PLUGIN_FILE_EMPTY_PATH',
    );
  }
  final file = File(trimmed);
  if (!await file.exists()) {
    throw JsSecurityViolationException(
      '插件文件不存在: $trimmed',
      code: 'PLUGIN_FILE_MISSING',
    );
  }
  final length = await file.length();
  if (length <= 0) {
    throw const JsSecurityViolationException(
      '插件文件内容为空',
      code: 'PLUGIN_FILE_EMPTY',
    );
  }
  if (length > maxBytes) {
    throw JsSecurityViolationException(
      '插件文件体积超出上限 ($length > $maxBytes 字节)',
      code: 'PLUGIN_TOO_LARGE',
    );
  }
  return file.readAsBytes();
}

/// Removes `.js`, `.bak`, and `.tmp` files for an uninstalled plugin.
Future<void> deletePluginFiles(String targetPath) async {
  if (targetPath.trim().isEmpty) return;
  for (final candidate in [targetPath, '$targetPath.bak', '$targetPath.tmp']) {
    final f = File(candidate);
    if (await f.exists()) {
      await f.delete();
    }
  }
}

const Set<String> _kRequiredVideoExports = {
  'getFeed',
  'getDetail',
};

const Set<String> _kRequiredArticleExports = {
  'getCategories',
  'getArticles',
  'getArticleDetail',
};

/// Validates that a cold-started plugin exports every required interface method.
void validatePluginExports(Object? rawExports, JsPluginManifest manifest) {
  if (rawExports is! List) {
    throw JsSandboxException(
      code: 'MISSING_EXPORTS',
      pluginId: manifest.id,
      message: '插件未导出合法的函数接口表',
    );
  }
  final exported = {for (final item in rawExports) item.toString()};
  final required = manifest.contentType == JsPluginContentType.video
      ? _kRequiredVideoExports
      : _kRequiredArticleExports;
  final missing = required.difference(exported);
  if (missing.isNotEmpty) {
    throw JsSandboxException(
      code: 'MISSING_EXPORTS',
      pluginId: manifest.id,
      message: '插件缺少必要导出方法: ${missing.join(', ')}',
    );
  }
}

/// Audits [rawBytes], writes the script file (or invokes [onInMemory]), and builds
/// a bundled default [JsPluginRecord], returning `null` if static audit fails.
Future<JsPluginRecord?> stageBundledPluginRecord({
  required String pluginsDir,
  required Uint8List rawBytes,
  required JsSandboxPolicy policy,
  required void Function(String pluginId, Uint8List bytes) onInMemory,
}) async {
  final report = auditPluginSource(rawBytes, policy: policy);
  final manifest = report.manifest;
  if (!report.passed || manifest == null) return null;
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final targetPath = resolvePluginScriptPath(pluginsDir, manifest.id);
  if (targetPath.isNotEmpty) {
    await writeBytesAtomic(targetPath, rawBytes);
  } else {
    onInMemory(manifest.id, Uint8List.fromList(rawBytes));
  }
  return JsPluginRecord(
    manifest: manifest,
    filePath: targetPath,
    sha256: manifest.sha256,
    enabled: true,
    isBundledDefault: true,
    installedAtMs: nowMs,
    updatedAtMs: nowMs,
  );
}

/// Checks whether an already-installed bundled plugin [existing] should be
/// refreshed in-place from [rawBytes] (newer version, hash mismatch, or rating
/// change) while strictly preserving the user's [existing.enabled] state.
/// Returns the upgraded [JsPluginRecord], or `null` if no refresh is needed.
Future<JsPluginRecord?> upgradeBundledPluginRecordIfNeeded({
  required JsPluginRecord existing,
  required String pluginsDir,
  required Uint8List rawBytes,
  required JsSandboxPolicy policy,
  required void Function(String pluginId, Uint8List bytes) onInMemory,
}) async {
  final report = auditPluginSource(rawBytes, policy: policy);
  final manifest = report.manifest;
  if (!report.passed || manifest == null || manifest.id != existing.id) {
    return null;
  }
  final isNewerVersion =
      compareSemVer(manifest.version, existing.manifest.version) > 0;
  final hashChanged = manifest.sha256 != existing.sha256;
  final ratingChanged =
      manifest.contentRating != existing.manifest.contentRating;
  final apiVersionChanged =
      manifest.apiVersion != existing.manifest.apiVersion;
  if (!isNewerVersion && !hashChanged && !ratingChanged && !apiVersionChanged) {
    return null;
  }
  final targetPath = existing.filePath.trim().isNotEmpty
      ? existing.filePath
      : resolvePluginScriptPath(pluginsDir, manifest.id);
  if (targetPath.isNotEmpty) {
    await writeBytesAtomic(targetPath, rawBytes);
  } else {
    onInMemory(manifest.id, Uint8List.fromList(rawBytes));
  }
  return existing.copyWith(
    manifest: manifest,
    filePath: targetPath,
    sha256: manifest.sha256,
    isBundledDefault: true,
    updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    clearLastError: true,
    quarantined: false,
  );
}

/// Returns the first 8 characters of a SHA-256 hex string for concise logs.
String shortPluginSha(String sha256) {
  final trimmed = sha256.trim();
  return trimmed.length <= 8 ? trimmed : trimmed.substring(0, 8);
}
