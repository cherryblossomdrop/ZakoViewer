import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';

/// File-backed isolated per-plugin KV store persisted under
/// `<pluginsDir>/kv/<sanitizedPluginId>.json` with atomic `.tmp -> rename`
/// writes and strict `256 KiB` total UTF-8 quota enforcement.
class FileJsPluginKvStore implements JsPluginKvStore {
  FileJsPluginKvStore({
    required this.pluginsDir,
    this.policy = const JsSandboxPolicy(),
  });

  final String pluginsDir;
  final JsSandboxPolicy policy;

  final Map<String, Map<String, String>> _cache = {};

  /// Resolves the sanitized KV file path inside `<pluginsDir>/kv/` and guards
  /// against directory traversal or reserved identifiers.
  String resolveKvFilePath(String pluginId) {
    final safeId = sanitizeSafeIdentifier(pluginId);
    final root = pluginsDir.trim();
    if (root.isEmpty) {
      return '$safeId.json';
    }
    final kvDir = path.normalize(path.join(root, 'kv'));
    final filePath = path.normalize(path.join(kvDir, '$safeId.json'));
    if (!path.isWithin(kvDir, filePath)) {
      throw JsSecurityViolationException(
        'KV 存储路径越界被拦截: "$pluginId"',
        code: 'UNSAFE_IDENTIFIER',
        pluginId: pluginId,
      );
    }
    return filePath;
  }

  @override
  String? get(String pluginId, String key) {
    _validateKey(pluginId, key);
    final safeId = sanitizeSafeIdentifier(pluginId);
    final bucket = _loadBucket(pluginId, safeId);
    return bucket[key];
  }

  @override
  void set(String pluginId, String key, String value) {
    final keyBytes = _validateKey(pluginId, key);
    final valBytes = utf8.encode(value).length;
    if (valBytes > policy.maxKvValueBytes) {
      throw JsSecurityViolationException(
        'KV 单值大小 $valBytes 字节超过上限 ${policy.maxKvValueBytes} 字节',
        code: 'KV_VALUE_TOO_LARGE',
        pluginId: pluginId,
      );
    }

    final safeId = sanitizeSafeIdentifier(pluginId);
    final bucket = _loadBucket(pluginId, safeId);
    final existing = bucket[key];
    final existingTotal = _computeBucketBytes(bucket);
    final previousEntryBytes =
        existing == null ? 0 : keyBytes + utf8.encode(existing).length;
    final nextTotal = existingTotal - previousEntryBytes + keyBytes + valBytes;
    if (nextTotal > policy.maxKvTotalBytes) {
      throw JsSecurityViolationException(
        '插件 "$pluginId" KV 总容量 $nextTotal 字节超过上限 ${policy.maxKvTotalBytes} 字节',
        code: 'KV_QUOTA_EXCEEDED',
        pluginId: pluginId,
      );
    }

    bucket[key] = value;
    _persistBucket(pluginId, safeId, bucket);
  }

  @override
  void remove(String pluginId, String key) {
    _validateKey(pluginId, key);
    final safeId = sanitizeSafeIdentifier(pluginId);
    final bucket = _loadBucket(pluginId, safeId);
    if (!bucket.containsKey(key)) return;
    bucket.remove(key);
    _persistBucket(pluginId, safeId, bucket);
  }

  @override
  int totalUtf8Bytes(String pluginId) {
    final safeId = sanitizeSafeIdentifier(pluginId);
    final bucket = _loadBucket(pluginId, safeId);
    return _computeBucketBytes(bucket);
  }

  /// Removes all in-memory and on-disk KV state for [pluginId] on uninstall.
  Future<void> clearPlugin(String pluginId) async {
    final String safeId;
    try {
      safeId = sanitizeSafeIdentifier(pluginId);
    } on JsSecurityViolationException {
      return;
    }
    _cache.remove(safeId);
    if (pluginsDir.trim().isEmpty) return;

    final filePath = resolveKvFilePath(pluginId);
    for (final candidate in [filePath, '$filePath.tmp']) {
      final f = File(candidate);
      if (await f.exists()) {
        await f.delete();
      }
    }
  }

  Map<String, String> _loadBucket(String rawPluginId, String safeId) {
    final cached = _cache[safeId];
    if (cached != null) return cached;

    final loaded = <String, String>{};
    if (pluginsDir.trim().isNotEmpty) {
      final file = File(resolveKvFilePath(rawPluginId));
      if (file.existsSync()) {
        try {
          final rawJson = file.readAsStringSync();
          final decoded = sanitizeJsonPayload(
            rawJson,
            maxBytes: policy.maxKvTotalBytes * 2,
            maxDepth: 4,
          );
          if (decoded is Map<String, Object?>) {
            for (final entry in decoded.entries) {
              if (entry.value is String) {
                loaded[entry.key] = entry.value! as String;
              }
            }
          }
        } catch (_) {
          // Corrupted KV store degrades gracefully to an empty isolated bucket.
        }
      }
    }
    _cache[safeId] = loaded;
    return loaded;
  }

  void _persistBucket(
    String rawPluginId,
    String safeId,
    Map<String, String> bucket,
  ) {
    if (pluginsDir.trim().isEmpty) return;
    final targetPath = resolveKvFilePath(rawPluginId);
    final targetFile = File(targetPath);
    targetFile.parent.createSync(recursive: true);

    final tmpFile = File('$targetPath.tmp');
    final encoded = jsonEncode(bucket);
    tmpFile.writeAsStringSync(encoded, flush: true);
    try {
      tmpFile.renameSync(targetPath);
    } on FileSystemException {
      if (targetFile.existsSync()) {
        targetFile.deleteSync();
      }
      tmpFile.renameSync(targetPath);
    }
  }

  int _computeBucketBytes(Map<String, String> bucket) {
    if (bucket.isEmpty) return 0;
    var sum = 0;
    for (final entry in bucket.entries) {
      sum += utf8.encode(entry.key).length + utf8.encode(entry.value).length;
    }
    return sum;
  }

  int _validateKey(String pluginId, String key) {
    final bytes = utf8.encode(key).length;
    if (key.isEmpty || bytes > policy.maxKvKeyBytes) {
      throw JsSecurityViolationException(
        'KV 键名长度非法（须为 1..${policy.maxKvKeyBytes} 字节）',
        code: 'KV_KEY_INVALID',
        pluginId: pluginId,
      );
    }
    return bytes;
  }
}
