import 'dart:convert';

import 'js_plugin_manifest.dart';

/// Isolated key-value storage contract scoped strictly per plugin ID.
abstract interface class JsPluginKvStore {
  String? get(String pluginId, String key);

  void set(String pluginId, String key, String value);

  void remove(String pluginId, String key);

  int totalUtf8Bytes(String pluginId);
}

/// Default in-memory per-plugin KV store with strict per-plugin byte quotas.
class InMemoryJsPluginKvStore implements JsPluginKvStore {
  InMemoryJsPluginKvStore({this.policy = const JsSandboxPolicy()});

  final JsSandboxPolicy policy;
  final Map<String, Map<String, String>> _buckets = {};

  @override
  String? get(String pluginId, String key) {
    _validateKey(pluginId, key);
    return _buckets[pluginId]?[key];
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
    final bucket = _buckets.putIfAbsent(pluginId, () => <String, String>{});
    final existing = bucket[key];
    final existingTotal = totalUtf8Bytes(pluginId);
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
  }

  @override
  void remove(String pluginId, String key) {
    _validateKey(pluginId, key);
    _buckets[pluginId]?.remove(key);
  }

  @override
  int totalUtf8Bytes(String pluginId) {
    final bucket = _buckets[pluginId];
    if (bucket == null || bucket.isEmpty) return 0;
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
