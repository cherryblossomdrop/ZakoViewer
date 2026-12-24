import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

/// Base exception thrown by the zero-trust JS plugin sandbox.
class JsSandboxException implements Exception {
  const JsSandboxException({
    required this.code,
    required this.message,
    this.pluginId,
  });

  final String code;
  final String message;
  final String? pluginId;

  @override
  String toString() => pluginId == null
      ? 'JsSandboxException($code): $message'
      : 'JsSandboxException($code, plugin=$pluginId): $message';
}

/// Exception thrown when a plugin manifest is missing, malformed, or unsafe.
class JsManifestException extends JsSandboxException {
  const JsManifestException(
    String message, {
    super.code = 'MANIFEST_INVALID',
    super.pluginId,
  }) : super(message: message);
}

/// Exception thrown when a plugin violates sandbox security or quota guardrails.
class JsSecurityViolationException extends JsSandboxException {
  const JsSecurityViolationException(
    String message, {
    super.code = 'SECURITY_VIOLATION',
    super.pluginId,
  }) : super(message: message);
}

/// Exception thrown when plugin execution exceeds [JsSandboxPolicy.callTimeout].
class JsExecutionTimeoutException extends JsSandboxException {
  const JsExecutionTimeoutException(
    this.timeout, {
    super.pluginId,
    super.message = '插件执行超时并已被隔离终止',
  }) : super(code: 'EXECUTION_TIMEOUT');

  final Duration timeout;
}

/// Exception thrown when a plugin's circuit breaker is open after repeated faults.
class JsPluginCircuitOpenException extends JsSandboxException {
  const JsPluginCircuitOpenException({
    required String pluginId,
    required this.failureCount,
  }) : super(
         code: 'PLUGIN_QUARANTINED',
         pluginId: pluginId,
         message: 'PLUGIN_QUARANTINED: 插件 "$pluginId" 连续触发 $failureCount 次严重沙箱故障，已熔断隔离',
       );

  final int failureCount;
}

/// Returns `true` when [error] indicates that a plugin or its sandbox
/// executor has been quarantined (circuit open or isolate terminated).
bool isJsPluginQuarantineError(Object error) =>
    error is JsPluginCircuitOpenException ||
    (error is JsSandboxException &&
        (error.code == 'PLUGIN_QUARANTINED' ||
            error.code == 'EXECUTOR_QUARANTINED'));

/// Content model exposed by a plugin.
enum JsPluginContentType {
  video('video'),
  article('article');

  const JsPluginContentType(this.wireValue);

  final String wireValue;

  static JsPluginContentType? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }
}

/// Content rating declared by a plugin manifest.
/// Strictly Fail-Closed: missing, empty, or unrecognized values default to [nsfw].
enum JsPluginContentRating {
  sfw('sfw'),
  nsfw('nsfw');

  const JsPluginContentRating(this.wireValue);

  final String wireValue;

  bool get isNsfw => this == JsPluginContentRating.nsfw;

  /// Parses [raw] strictly Fail-Closed: only `"sfw"` (case-insensitive)
  /// returns [sfw]; everything else returns [nsfw].
  static JsPluginContentRating parseFailClosed(Object? raw) {
    if (raw is String && raw.trim().toLowerCase() == 'sfw') {
      return JsPluginContentRating.sfw;
    }
    return JsPluginContentRating.nsfw;
  }
}

/// Strictly bounded capability permissions assignable to a JS plugin.
enum JsPluginPermission {
  network('network'),
  webviewChallenge('webviewChallenge'),
  kvStorage('kvStorage');

  const JsPluginPermission(this.wireValue);

  final String wireValue;

  static JsPluginPermission? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim();
    for (final value in values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }
}

/// Resource, timeout, and anti-amplification quotas enforced by the host.
@immutable
class JsSandboxPolicy {
  const JsSandboxPolicy({
    this.callTimeout = const Duration(seconds: 8),
    this.memoryLimitBytes = 24 * 1024 * 1024,
    this.maxStackBytes = 512 * 1024,
    this.maxSourceBytes = 512 * 1024,
    this.maxResponseBytes = 4 * 1024 * 1024,
    this.maxRequestBodyBytes = 512 * 1024,
    this.maxHttpRequestsPerCall = 12,
    this.maxRedirects = 5,
    this.maxJsonDepth = 16,
    this.maxJsonPayloadBytes = 2 * 1024 * 1024,
    this.maxHtmlInputBytes = 2 * 1024 * 1024,
    this.maxCssSelectorChars = 256,
    this.maxHtmlNodesPerCall = 500,
    this.maxHtmlCallsPerInvoke = 30,
    this.maxCryptoInputBytes = 1024 * 1024,
    this.maxCryptoCallsPerInvoke = 30,
    this.maxCodecInputBytes = 2 * 1024 * 1024,
    this.maxCodecCallsPerInvoke = 200,
    this.maxHlsInputBytes = 2 * 1024 * 1024,
    this.maxHlsCallsPerInvoke = 30,
    this.maxLogEntryBytes = 1024,
    this.maxLogCallsPerInvoke = 20,
    this.maxKvKeyBytes = 128,
    this.maxKvValueBytes = 32 * 1024,
    this.maxKvTotalBytes = 256 * 1024,
    this.circuitBreakerThreshold = 3,
  });

  final Duration callTimeout;
  final int memoryLimitBytes;
  final int maxStackBytes;
  final int maxSourceBytes;
  final int maxResponseBytes;
  final int maxRequestBodyBytes;
  final int maxHttpRequestsPerCall;
  final int maxRedirects;
  final int maxJsonDepth;
  final int maxJsonPayloadBytes;
  final int maxHtmlInputBytes;
  final int maxCssSelectorChars;
  final int maxHtmlNodesPerCall;
  final int maxHtmlCallsPerInvoke;
  final int maxCryptoInputBytes;
  final int maxCryptoCallsPerInvoke;
  final int maxCodecInputBytes;
  final int maxCodecCallsPerInvoke;
  final int maxHlsInputBytes;
  final int maxHlsCallsPerInvoke;
  final int maxLogEntryBytes;
  final int maxLogCallsPerInvoke;
  final int maxKvKeyBytes;
  final int maxKvValueBytes;
  final int maxKvTotalBytes;
  final int circuitBreakerThreshold;
}

/// Immutable static metadata parsed without executing plugin JavaScript.
@immutable
class JsPluginManifest {
  const JsPluginManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.author,
    required this.description,
    required this.contentType,
    this.contentRating = JsPluginContentRating.nsfw,
    required this.apiVersion,
    required this.allowedDomains,
    required this.permissions,
    required this.sha256,
    this.videoIdPattern,
    this.minHostVersion,
  });

  final String id;
  final String name;
  final String version;
  final String author;
  final String description;
  final JsPluginContentType contentType;
  final JsPluginContentRating contentRating;
  final int apiVersion;
  final String? videoIdPattern;
  final String? minHostVersion;
  final Set<String> allowedDomains;
  final Set<JsPluginPermission> permissions;
  final String sha256;

  bool hasPermission(JsPluginPermission permission) => permissions.contains(permission);
}

/// Pure-Dart zero-execution parser for `@zako-manifest` headers and JSON manifests.
class JsPluginManifestParser {
  JsPluginManifestParser._();

  static const int kSupportedApiVersion = 2;
  static const int kMaxManifestJsonBytes = 32 * 1024;
  static const int kMaxVideoIdPatternLength = 128;

  static final RegExp _idPattern = RegExp(r'^[a-z0-9][a-z0-9._-]{1,63}$');
  static final RegExp _minHostVersionPattern = RegExp(
    r'^[vV]?\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$',
  );
  static final RegExp _windowsReservedNames = RegExp(
    r'^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\..*)?$',
    caseSensitive: false,
  );
  static final RegExp _manifestBlockPattern = RegExp(
    r'/\*\s*@zako-manifest\b([\s\S]*?)\*/',
  );
  static final RegExp _leadingCommentLine = RegExp(r'^\s*(?://[^\n]*(?:\n|$)|\s+)');

  /// Extracts and validates a [JsPluginManifest] from raw UTF-8 [rawBytes]
  /// strictly without running any JavaScript code.
  static JsPluginManifest parseFromBytes(
    Uint8List rawBytes, {
    JsSandboxPolicy policy = const JsSandboxPolicy(),
  }) {
    if (rawBytes.isEmpty) {
      throw const JsManifestException('插件内容为空');
    }
    if (rawBytes.length > policy.maxSourceBytes) {
      throw JsManifestException(
        '插件体积 ${rawBytes.length} 字节超过上限 ${policy.maxSourceBytes} 字节',
      );
    }
    if (rawBytes.contains(0)) {
      throw const JsManifestException('插件包含非法空字节，拒绝解析');
    }
    final String source;
    try {
      source = utf8.decode(rawBytes, allowMalformed: false);
    } on FormatException {
      throw const JsManifestException('插件不是合法 UTF-8 文本');
    }
    final digest = sha256.convert(rawBytes).toString();
    return parseFromSource(source, sha256: digest, policy: policy);
  }

  /// Extracts and validates a [JsPluginManifest] from decoded UTF-8 [source].
  static JsPluginManifest parseFromSource(
    String source, {
    required String sha256,
    JsSandboxPolicy policy = const JsSandboxPolicy(),
  }) {
    final jsonText = _extractManifestJsonText(source);
    if (utf8.encode(jsonText).length > kMaxManifestJsonBytes) {
      throw const JsManifestException('静态清单体积超过 32 KiB 上限');
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on FormatException catch (e) {
      throw JsManifestException('静态清单 JSON 解析失败: ${e.message}');
    }
    if (decoded is! Map) {
      throw const JsManifestException('静态清单根节点必须为 JSON 对象');
    }

    final id = _requireNonEmptyString(decoded, 'id', maxLength: 64);
    if (!_idPattern.hasMatch(id) ||
        id.contains('..') ||
        _windowsReservedNames.hasMatch(id)) {
      throw JsManifestException('非法插件 ID: "$id"', pluginId: id);
    }
    final name = _requireNonEmptyString(decoded, 'name', maxLength: 64, pluginId: id);
    final version = _requireNonEmptyString(decoded, 'version', maxLength: 32, pluginId: id);
    final author = _requireNonEmptyString(decoded, 'author', maxLength: 64, pluginId: id);
    final description = _requireNonEmptyString(
      decoded,
      'description',
      maxLength: 256,
      pluginId: id,
    );

    final contentType = JsPluginContentType.tryParse(decoded['contentType']);
    if (contentType == null) {
      throw JsManifestException('无效的 contentType，仅支持 video 或 article', pluginId: id);
    }
    final contentRating = JsPluginContentRating.parseFailClosed(
      decoded['contentRating'],
    );

    final apiVersion = decoded['apiVersion'];
    if (apiVersion is! int || apiVersion != kSupportedApiVersion) {
      final msg = apiVersion == 1
          ? '该插件为旧版 v1 契约，请升级至适配 ZakoViewer v4 的 apiVersion: 2 插件'
          : '不支持的 apiVersion=$apiVersion，当前仅支持 apiVersion: $kSupportedApiVersion（请升级至适配 ZakoViewer v4 的插件）';
      throw JsManifestException(
        msg,
        code: 'UNSUPPORTED_API_VERSION',
        pluginId: id,
      );
    }

    final rawPattern = decoded['videoIdPattern'];
    String? videoIdPattern;
    if (rawPattern != null) {
      if (rawPattern is! String) {
        throw JsManifestException('videoIdPattern 必须为字符串', pluginId: id);
      }
      final trimmed = rawPattern.trim();
      if (trimmed.isNotEmpty) {
        validateSafeRegexPattern(trimmed, pluginId: id);
        videoIdPattern = trimmed;
      }
    }

    final rawMinHost = decoded['minHostVersion'];
    String? minHostVersion;
    if (rawMinHost != null) {
      if (rawMinHost is! String) {
        throw JsManifestException('minHostVersion 必须为字符串', pluginId: id);
      }
      final trimmed = rawMinHost.trim();
      if (trimmed.isNotEmpty) {
        if (trimmed.length > 32 || !_minHostVersionPattern.hasMatch(trimmed)) {
          throw JsManifestException(
            'minHostVersion 必须为合法语义化版本号（如 "3.1.0"）',
            pluginId: id,
          );
        }
        minHostVersion = (trimmed.startsWith('v') || trimmed.startsWith('V'))
            ? trimmed.substring(1)
            : trimmed;
      }
    }

    final rawDomains = decoded['allowedDomains'];
    if (rawDomains is! List || rawDomains.isEmpty) {
      throw JsManifestException('allowedDomains 必须是非空域名白名单数组', pluginId: id);
    }
    final allowedDomains = <String>{};
    for (final entry in rawDomains) {
      if (entry is! String || entry.trim().isEmpty) {
        throw JsManifestException('allowedDomains 包含空项或非字符串项', pluginId: id);
      }
      var normalized = entry.trim().toLowerCase();
      if (normalized.endsWith('.')) {
        normalized = normalized.substring(0, normalized.length - 1);
      }
      if (normalized.isEmpty) {
        throw JsManifestException('allowedDomains 包含无效域名 "$entry"', pluginId: id);
      }
      allowedDomains.add(normalized);
    }

    final rawPermissions = decoded['permissions'];
    if (rawPermissions is! List) {
      throw JsManifestException('permissions 必须为权限列表', pluginId: id);
    }
    final permissions = <JsPluginPermission>{};
    for (final entry in rawPermissions) {
      final parsed = JsPluginPermission.tryParse(entry);
      if (parsed == null) {
        throw JsManifestException(
          '声明了未授权或非法权限 "$entry"（仅允许 network / webviewChallenge / kvStorage）',
          pluginId: id,
        );
      }
      permissions.add(parsed);
    }

    return JsPluginManifest(
      id: id,
      name: name,
      version: version,
      author: author,
      description: description,
      contentType: contentType,
      contentRating: contentRating,
      apiVersion: apiVersion,
      videoIdPattern: videoIdPattern,
      minHostVersion: minHostVersion,
      allowedDomains: Set<String>.unmodifiable(allowedDomains),
      permissions: Set<JsPluginPermission>.unmodifiable(permissions),
      sha256: sha256.toLowerCase(),
    );
  }

  static String _extractManifestJsonText(String source) {
    var trimmed = source.startsWith('\uFEFF') ? source.substring(1) : source;
    trimmed = trimmed.trimLeft();
    if (trimmed.startsWith('{')) {
      return trimmed;
    }

    var cursor = 0;
    while (cursor < trimmed.length) {
      final leading = _leadingCommentLine.matchAsPrefix(trimmed, cursor);
      if (leading != null) {
        cursor = leading.end;
        continue;
      }
      break;
    }
    final match = _manifestBlockPattern.matchAsPrefix(trimmed, cursor);
    if (match == null) {
      throw const JsManifestException(
        '文件头部缺少合法 /* @zako-manifest { ... } */ 静态清单头',
      );
    }
    return match.group(1)!.trim();
  }

  static String _requireNonEmptyString(
    Map<dynamic, dynamic> map,
    String key, {
    required int maxLength,
    String? pluginId,
  }) {
    final value = map[key];
    if (value is! String) {
      throw JsManifestException('清单缺少字符串字段 "$key"', pluginId: pluginId);
    }
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.length > maxLength) {
      throw JsManifestException(
        '清单字段 "$key" 长度非法（须为 1..$maxLength 字符）',
        pluginId: pluginId,
      );
    }
    return trimmed;
  }
}

/// Validates [pattern] against catastrophic ReDoS backtracking patterns.
void validateSafeRegexPattern(String pattern, {String? pluginId}) {
  if (pattern.length > JsPluginManifestParser.kMaxVideoIdPatternLength) {
    throw JsManifestException(
      '正则长度 ${pattern.length} 超过 ${JsPluginManifestParser.kMaxVideoIdPatternLength} 上限',
      code: 'REDOS_PATTERN_REJECTED',
      pluginId: pluginId,
    );
  }
  if (RegExp(r'\\[1-9]|\\k<').hasMatch(pattern)) {
    throw JsManifestException(
      '正则禁止使用反向引用以防 ReDoS',
      code: 'REDOS_PATTERN_REJECTED',
      pluginId: pluginId,
    );
  }
  if (pattern.contains('(?<=') || pattern.contains('(?<!')) {
    throw JsManifestException(
      '正则禁止使用后行断言',
      code: 'REDOS_PATTERN_REJECTED',
      pluginId: pluginId,
    );
  }

  final frames = <_RegexGroupFrame>[];
  var inCharClass = false;
  var i = 0;
  while (i < pattern.length) {
    final ch = pattern[i];
    if (ch == r'\') {
      i += 2;
      continue;
    }
    if (inCharClass) {
      if (ch == ']') inCharClass = false;
      i++;
      continue;
    }
    if (ch == '[') {
      inCharClass = true;
      i++;
      continue;
    }
    if (ch == '(') {
      frames.add(_RegexGroupFrame());
      i++;
      continue;
    }
    if (ch == '|') {
      if (frames.isNotEmpty) {
        frames.last.hasAlternation = true;
      }
      i++;
      continue;
    }
    if (ch == ')') {
      if (frames.isEmpty) {
        throw JsManifestException(
          '正则括号不匹配',
          code: 'REDOS_PATTERN_REJECTED',
          pluginId: pluginId,
        );
      }
      final closed = frames.removeLast();
      final quantEnd = _consumeQuantifier(pattern, i + 1);
      if (quantEnd > i + 1 &&
          (closed.hasQuantifier || closed.hasAlternation)) {
        throw JsManifestException(
          '检测到潜在 ReDoS 嵌套量词或带量词分支组: "$pattern"',
          code: 'REDOS_PATTERN_REJECTED',
          pluginId: pluginId,
        );
      }
      if (quantEnd > i + 1 && frames.isNotEmpty) {
        frames.last.hasQuantifier = true;
      }
      i = quantEnd;
      continue;
    }
    if (ch == '*' || ch == '+' || ch == '?' || ch == '{') {
      final quantEnd = _consumeQuantifier(pattern, i);
      if (quantEnd > i) {
        if (frames.isNotEmpty) {
          frames.last.hasQuantifier = true;
        }
        i = quantEnd;
        continue;
      }
    }
    i++;
  }

  if (RegExp(r'\.[+*]\s*\.[+*]').hasMatch(pattern)) {
    throw JsManifestException(
      '检测到相邻无限通配量词以防回溯爆炸: "$pattern"',
      code: 'REDOS_PATTERN_REJECTED',
      pluginId: pluginId,
    );
  }

  try {
    RegExp(pattern);
  } on FormatException catch (e) {
    throw JsManifestException(
      '正则语法无效: ${e.message}',
      code: 'REDOS_PATTERN_REJECTED',
      pluginId: pluginId,
    );
  }
}

class _RegexGroupFrame {
  bool hasQuantifier = false;
  bool hasAlternation = false;
}

int _consumeQuantifier(String pattern, int start) {
  if (start >= pattern.length) return start;
  final ch = pattern[start];
  var end = start;
  if (ch == '*' || ch == '+' || ch == '?') {
    end = start + 1;
  } else if (ch == '{') {
    final closeIdx = pattern.indexOf('}', start + 1);
    if (closeIdx == -1) return start;
    final body = pattern.substring(start + 1, closeIdx);
    if (!RegExp(r'^\d+(?:,\d*)?$').hasMatch(body)) return start;
    end = closeIdx + 1;
  } else {
    return start;
  }
  if (end < pattern.length && (pattern[end] == '?' || pattern[end] == '+')) {
    end++;
  }
  return end;
}
