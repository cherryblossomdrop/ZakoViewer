import 'dart:convert';
import 'dart:io';

import 'package:zako_viewer/core/logger/logger_api.dart';

import 'js_plugin_manifest.dart';

/// Shared output/input sanitizer and anti-injection utilities exported to
/// downstream player, downloader, and repository modules.
class JsOutputSanitizer {
  JsOutputSanitizer._();

  static const Set<String> _kSafeSchemes = {'http', 'https'};
  static const Set<String> _kDangerSchemes = {
    'file',
    'content',
    'av',
    'edl',
    'lavfi',
    'concat',
    'subfile',
    'pipe',
    'fd',
    'memory',
    'smb',
    'ftp',
    'data',
    'javascript',
    'vbscript',
  };
  static const Set<String> _kBlockedHeaders = {
    'host',
    'content-length',
    'transfer-encoding',
    'proxy-authorization',
    'proxy-connection',
    'connection',
    'keep-alive',
    'upgrade',
    'te',
    'trailer',
  };
  static const Set<String> _kBlockedJsonKeys = {
    '__proto__',
    'constructor',
    'prototype',
  };

  static final RegExp _kControlOrSpace = RegExp(r'[\x00-\x20\x7f]');
  static final RegExp _kEncodedControl = RegExp(
    r'%(?:0[0-9a-f]|1[0-9a-f]|7f)',
    caseSensitive: false,
  );
  static final RegExp _kSchemePrefix = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*):');
  static final RegExp _kHeaderName = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");
  static final RegExp _kWindowsReserved = RegExp(
    r'^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\..*)?$',
    caseSensitive: false,
  );
  static final RegExp _kAnsiEscape = RegExp(
    r'\x1B(?:\[[0-9;?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\)|[@-Z\\-_])',
  );
  static final RegExp _kBidiAndControl = RegExp(
    r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]',
  );
  static final RegExp _kM3u8TagUriAttr = RegExp(
    r'''URI\s*=\s*(?:"([^"]*)"|'([^']*)'|([^,\s]+))''',
    caseSensitive: false,
  );

  /// Validates and normalizes an external media URL before passing it to
  /// `libmpv`, downloaders, or cover caches (blocks `CVE-2026-123095` & SSRF).
  static Uri sanitizeExternalMediaUrl(String raw) =>
      _sanitizeMediaUrlInternal(raw, allowLoopbackForTest: false);

  /// Test-only variant permitting explicit `localhost` / loopback (`127.0.0.0/8`,
  /// `::1`) while retaining all injection, scheme, and private-range checks.
  static Uri sanitizeExternalMediaUrlAllowLoopbackForTest(String raw) =>
      _sanitizeMediaUrlInternal(raw, allowLoopbackForTest: true);

  static Uri _sanitizeMediaUrlInternal(
    String raw, {
    required bool allowLoopbackForTest,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const JsSecurityViolationException('媒体 URL 为空', code: 'UNSAFE_MEDIA_URL');
    }
    if (_kControlOrSpace.hasMatch(trimmed) || _kEncodedControl.hasMatch(trimmed)) {
      throw const JsSecurityViolationException(
        '媒体 URL 含控制字符、空白或编码换行注入',
        code: 'MEDIA_URL_INJECTION',
      );
    }
    if (trimmed.contains(r'\') || trimmed.startsWith('//')) {
      throw const JsSecurityViolationException(
        '媒体 URL 含反斜杠或 UNC/协议相对路径',
        code: 'MEDIA_URL_INJECTION',
      );
    }
    final schemeMatch = _kSchemePrefix.firstMatch(trimmed);
    if (schemeMatch != null) {
      final scheme = schemeMatch.group(1)!.toLowerCase();
      if (_kDangerSchemes.contains(scheme) || !_kSafeSchemes.contains(scheme)) {
        throw JsSecurityViolationException(
          '拦截危险媒体协议 "$scheme:"',
          code: 'DANGEROUS_MEDIA_SCHEME',
        );
      }
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || !_kSafeSchemes.contains(uri.scheme.toLowerCase())) {
      throw const JsSecurityViolationException(
        '媒体 URL 仅允许标准 http/https 协议',
        code: 'UNSAFE_MEDIA_URL',
      );
    }
    if (uri.userInfo.isNotEmpty || _hasAuthorityAtSign(trimmed)) {
      throw const JsSecurityViolationException(
        '媒体 URL 禁止携带内嵌认证凭据 (@)',
        code: 'URL_USERINFO_BLOCKED',
      );
    }
    final host = normalizeHost(uri.host);
    final parsedIp = InternetAddress.tryParse(host);
    final isLoopbackHost =
        host == 'localhost' || (parsedIp != null && parsedIp.isLoopback);
    if (host.isEmpty ||
        isNonConventionalIpHost(host) ||
        (isLocalOrInternalHostname(host) &&
            !(allowLoopbackForTest && isLoopbackHost))) {
      throw JsSecurityViolationException(
        '媒体 URL 目标主机被安全策略拦截: "$host"',
        code: 'UNSAFE_MEDIA_HOST',
      );
    }
    if (parsedIp != null &&
        isBlockedIpAddress(parsedIp) &&
        !(allowLoopbackForTest && parsedIp.isLoopback)) {
      throw JsSecurityViolationException(
        '媒体 URL 禁止指向内网/保留 IP: "$host"',
        code: 'UNSAFE_MEDIA_IP',
      );
    }
    return uri.replace(scheme: uri.scheme.toLowerCase(), host: host);
  }

  /// Audits every segment URI and `#EXT-X-KEY` / `#EXT-X-MAP` / `#EXT-X-MEDIA`
  /// URI inside [m3u8Content] relative to [baseUri].
  static List<Uri> sanitizePlaylistSubUrls(String m3u8Content, Uri baseUri) =>
      _sanitizePlaylistSubUrlsInternal(
        m3u8Content,
        baseUri,
        allowLoopbackForTest: false,
      );

  /// Test-only playlist audit variant permitting explicit loopback hosts.
  static List<Uri> sanitizePlaylistSubUrlsAllowLoopbackForTest(
    String m3u8Content,
    Uri baseUri,
  ) =>
      _sanitizePlaylistSubUrlsInternal(
        m3u8Content,
        baseUri,
        allowLoopbackForTest: true,
      );

  static List<Uri> _sanitizePlaylistSubUrlsInternal(
    String m3u8Content,
    Uri baseUri, {
    required bool allowLoopbackForTest,
  }) {
    _sanitizeMediaUrlInternal(
      baseUri.toString(),
      allowLoopbackForTest: allowLoopbackForTest,
    );
    final validated = <Uri>[];
    for (final rawLine in const LineSplitter().convert(m3u8Content)) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#')) {
        if (line.startsWith('#EXT-X-KEY') ||
            line.startsWith('#EXT-X-MAP') ||
            line.startsWith('#EXT-X-MEDIA') ||
            line.startsWith('#EXT-X-I-FRAME-STREAM-INF')) {
          for (final match in _kM3u8TagUriAttr.allMatches(line)) {
            final rawUri = match.group(1) ?? match.group(2) ?? match.group(3) ?? '';
            validated.add(
              _resolveAndSanitizePlaylistEntry(
                rawUri,
                baseUri,
                allowLoopbackForTest: allowLoopbackForTest,
              ),
            );
          }
        }
        continue;
      }
      validated.add(
        _resolveAndSanitizePlaylistEntry(
          line,
          baseUri,
          allowLoopbackForTest: allowLoopbackForTest,
        ),
      );
    }
    return validated;
  }

  static Uri _resolveAndSanitizePlaylistEntry(
    String rawEntry,
    Uri baseUri, {
    required bool allowLoopbackForTest,
  }) {
    final trimmed = rawEntry.trim();
    if (trimmed.isEmpty ||
        _kControlOrSpace.hasMatch(trimmed) ||
        _kEncodedControl.hasMatch(trimmed) ||
        trimmed.contains(r'\')) {
      throw const JsSecurityViolationException(
        'M3U8 分片或密钥 URI 含注入字符',
        code: 'M3U8_URI_INJECTION',
      );
    }
    final schemeMatch = _kSchemePrefix.firstMatch(trimmed);
    if (schemeMatch != null) {
      final scheme = schemeMatch.group(1)!.toLowerCase();
      if (!_kSafeSchemes.contains(scheme)) {
        throw JsSecurityViolationException(
          'M3U8 内层禁止危险协议 "$scheme:"',
          code: 'M3U8_DANGEROUS_SCHEME',
        );
      }
    }
    final resolved = baseUri.resolve(trimmed);
    return _sanitizeMediaUrlInternal(
      resolved.toString(),
      allowLoopbackForTest: allowLoopbackForTest,
    );
  }

  /// Decodes JSON [raw] after enforcing [maxBytes] and [maxDepth], then strips
  /// prototype-pollution keys (`__proto__`, `constructor`, `prototype`).
  static Object? sanitizeJsonPayload(
    String raw, {
    int maxBytes = 2 * 1024 * 1024,
    int maxDepth = 16,
  }) {
    final encodedLength = utf8.encode(raw).length;
    if (encodedLength > maxBytes) {
      throw JsSecurityViolationException(
        'JSON 载荷 $encodedLength 字节超过上限 $maxBytes 字节',
        code: 'JSON_PAYLOAD_TOO_LARGE',
      );
    }
    _assertJsonDepthWithinLimit(raw, maxDepth);
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (e) {
      throw JsSecurityViolationException(
        'JSON 解析失败: ${e.message}',
        code: 'JSON_MALFORMED',
      );
    }
    return _stripPoisonKeys(decoded, depth: 0, maxDepth: maxDepth);
  }

  static void _assertJsonDepthWithinLimit(String raw, int maxDepth) {
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = 0; i < raw.length; i++) {
      final cu = raw.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (cu == 0x5C) {
          escaped = true;
        } else if (cu == 0x22) {
          inString = false;
        }
        continue;
      }
      if (cu == 0x22) {
        inString = true;
      } else if (cu == 0x7B || cu == 0x5B) {
        depth++;
        if (depth > maxDepth) {
          throw JsSecurityViolationException(
            'JSON 嵌套深度超过上限 $maxDepth',
            code: 'JSON_DEPTH_EXCEEDED',
          );
        }
      } else if (cu == 0x7D || cu == 0x5D) {
        if (depth > 0) depth--;
      }
    }
  }

  static Object? _stripPoisonKeys(
    Object? value, {
    required int depth,
    required int maxDepth,
  }) {
    if (depth > maxDepth) {
      throw JsSecurityViolationException(
        'JSON 嵌套深度超过上限 $maxDepth',
        code: 'JSON_DEPTH_EXCEEDED',
      );
    }
    if (value is List) {
      return [
        for (final item in value)
          _stripPoisonKeys(item, depth: depth + 1, maxDepth: maxDepth),
      ];
    }
    if (value is Map) {
      final clean = <String, Object?>{};
      for (final entry in value.entries) {
        final key = entry.key.toString();
        if (_kBlockedJsonKeys.contains(key)) continue;
        clean[key] = _stripPoisonKeys(
          entry.value,
          depth: depth + 1,
          maxDepth: maxDepth,
        );
      }
      return clean;
    }
    return value;
  }

  /// Neutralizes path traversal (`../`, `/`, `\`) and blocks Windows reserved names.
  static String sanitizeSafeIdentifier(String raw, {int maxLength = 64}) {
    var cleaned = raw
        .replaceAll('\u0000', '')
        .replaceAll('..', '')
        .replaceAll(RegExp(r'[/\\:*?"<>|]'), '_')
        .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '')
        .trim();
    cleaned = cleaned.replaceAll(RegExp(r'^_+|_+$'), '');
    if (cleaned.length > maxLength) {
      cleaned = cleaned.substring(0, maxLength);
    }
    if (cleaned.isEmpty || _kWindowsReserved.hasMatch(cleaned)) {
      throw JsSecurityViolationException(
        '非法或受保留的标识符: "$raw"',
        code: 'UNSAFE_IDENTIFIER',
      );
    }
    return cleaned;
  }

  /// Validates HTTP headers against CRLF injection and strips hop-by-hop/controlled headers.
  static Map<String, String> sanitizeHttpHeaders(
    Map<String, String> headers, {
    int maxHeaders = 24,
    int maxKeyLength = 64,
    int maxValueLength = 2048,
  }) {
    if (headers.length > maxHeaders) {
      throw JsSecurityViolationException(
        'HTTP 请求头数量 ${headers.length} 超过上限 $maxHeaders',
        code: 'TOO_MANY_HEADERS',
      );
    }
    final sanitized = <String, String>{};
    for (final entry in headers.entries) {
      final key = entry.key.trim();
      final value = entry.value;
      if (key.isEmpty || key.length > maxKeyLength || !_kHeaderName.hasMatch(key)) {
        throw JsSecurityViolationException(
          '非法 HTTP 请求头名称: "$key"',
          code: 'INVALID_HEADER_NAME',
        );
      }
      if (value.length > maxValueLength ||
          value.contains('\r') ||
          value.contains('\n') ||
          value.contains('\u0000')) {
        throw JsSecurityViolationException(
          'HTTP 请求头 "$key" 包含 CRLF/空字节或超出长度上限',
          code: 'HEADER_CRLF_INJECTION',
        );
      }
      if (_kBlockedHeaders.contains(key.toLowerCase())) {
        continue;
      }
      sanitized[key] = value;
    }
    return Map<String, String>.unmodifiable(sanitized);
  }

  /// Strips ANSI escape sequences, control characters, and Unicode BiDi overrides.
  static String sanitizeDisplayText(String raw, {int maxLength = 512}) {
    var cleaned = raw.replaceAll(_kAnsiEscape, '').replaceAll(_kBidiAndControl, '');
    if (cleaned.length > maxLength) {
      cleaned = cleaned.substring(0, maxLength);
    }
    return cleaned;
  }

  /// Sanitizes log strings against ANSI/BiDi spoofing, newline forging, and token leaks.
  static String sanitizeLogText(String raw, {int maxLength = 1024}) {
    final singleLine = raw.replaceAll('\r', ' ').replaceAll('\n', ' ');
    final cleaned = sanitizeDisplayText(singleLine, maxLength: maxLength);
    return redactLogMessage(cleaned);
  }

  static bool _hasAuthorityAtSign(String rawUrl) {
    final schemeSep = rawUrl.indexOf('://');
    if (schemeSep == -1) return false;
    final start = schemeSep + 3;
    var end = rawUrl.length;
    for (final sep in const ['/', '?', '#']) {
      final idx = rawUrl.indexOf(sep, start);
      if (idx != -1 && idx < end) end = idx;
    }
    return rawUrl.substring(start, end).contains('@');
  }
}

/// Normalizes a hostname by lowercasing, trimming, and stripping a single trailing dot.
String normalizeHost(String host) {
  var h = host.trim().toLowerCase();
  if (h.startsWith('[') && h.endsWith(']') && h.length >= 2) {
    h = h.substring(1, h.length - 1);
  }
  if (h.endsWith('.')) {
    h = h.substring(0, h.length - 1);
  }
  return h;
}

/// Returns `true` for decimal, hex, octal, or shorthand IPv4 representations.
bool isNonConventionalIpHost(String host) {
  final h = normalizeHost(host);
  if (h.isEmpty) return false;
  if (RegExp(r'^(?:\d+|0x[0-9a-f]+)$', caseSensitive: false).hasMatch(h)) {
    return true;
  }
  final parts = h.split('.');
  if (parts.length >= 2 && parts.length <= 4) {
    final allNumeric = parts.every(
      (p) => RegExp(r'^(?:\d+|0x[0-9a-f]+)$', caseSensitive: false).hasMatch(p),
    );
    if (allNumeric) {
      if (parts.length < 4) return true;
      for (final p in parts) {
        if (p.startsWith('0x') || (p.length > 1 && p.startsWith('0'))) {
          return true;
        }
      }
    }
  }
  return false;
}

/// Returns `true` when [host] targets localhost or private/mDNS internal suffixes.
bool isLocalOrInternalHostname(String host) {
  final h = normalizeHost(host);
  if (h.isEmpty) return true;
  return h == 'localhost' ||
      h.endsWith('.localhost') ||
      h.endsWith('.local') ||
      h.endsWith('.internal') ||
      h.endsWith('.lan') ||
      h.endsWith('.home.arpa');
}

/// Returns `true` if [address] falls into any loopback, private, link-local,
/// CGNAT, unspecified, multicast, reserved, or IPv4-mapped private range.
///
/// When [allowFakeIpRange] is `true`, native IPv4 addresses in `198.18.0.0/15`
/// (RFC 2544 / TUN Fake-IP) are permitted while all IPv6 and mapped ranges stay blocked.
bool isBlockedIpAddress(
  InternetAddress address, {
  bool allowFakeIpRange = false,
}) {
  final bytes = address.rawAddress;
  if (bytes.length == 4) {
    return _isBlockedIpv4Bytes(bytes, allowFakeIpRange: allowFakeIpRange);
  }
  if (bytes.length == 16) {
    final isAllZeroPrefix = _bytesZero(bytes, 0, 10);
    if (isAllZeroPrefix && bytes[10] == 0xff && bytes[11] == 0xff) {
      return _isBlockedIpv4Bytes(bytes.sublist(12, 16));
    }
    if (isAllZeroPrefix && bytes[10] == 0x00 && bytes[11] == 0x00) {
      final isLoopback = _bytesZero(bytes, 12, 15) && bytes[15] == 1;
      final isUnspecified = _bytesZero(bytes, 12, 16);
      if (isUnspecified || isLoopback) return true;
      return _isBlockedIpv4Bytes(bytes.sublist(12, 16));
    }
    // NAT64 well-known prefix 64:ff9b::/96
    if (bytes[0] == 0x00 &&
        bytes[1] == 0x64 &&
        bytes[2] == 0xff &&
        bytes[3] == 0x9b &&
        _bytesZero(bytes, 4, 12)) {
      return _isBlockedIpv4Bytes(bytes.sublist(12, 16));
    }
    // fc00::/7 (Unique Local), fe80::/10 (Link-Local), ff00::/8 (Multicast)
    if ((bytes[0] & 0xfe) == 0xfc) return true;
    if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) return true;
    if (bytes[0] == 0xff) return true;
    return false;
  }
  return true;
}

bool _bytesZero(List<int> bytes, int start, int endExclusive) {
  for (var i = start; i < endExclusive; i++) {
    if (bytes[i] != 0) return false;
  }
  return true;
}

bool _isBlockedIpv4Bytes(List<int> b, {bool allowFakeIpRange = false}) {
  final o0 = b[0];
  final o1 = b[1];
  if (o0 == 0 || o0 == 10 || o0 == 127) return true; // 0/8, 10/8, 127/8
  if (o0 == 100 && o1 >= 64 && o1 <= 127) return true; // 100.64.0.0/10 CGNAT
  if (o0 == 169 && o1 == 254) return true; // 169.254.0.0/16 Link-local
  if (o0 == 172 && o1 >= 16 && o1 <= 31) return true; // 172.16.0.0/12
  if (o0 == 192 && o1 == 168) return true; // 192.168.0.0/16
  if (o0 == 192 && o1 == 0 && (b[2] == 0 || b[2] == 2)) return true; // IETF/TEST-NET-1
  if (!allowFakeIpRange && o0 == 198 && (o1 == 18 || o1 == 19)) {
    return true; // 198.18.0.0/15 Benchmark / TUN Fake-IP
  }
  if (o0 >= 224) return true; // 224.0.0.0/4 Multicast & 240.0.0.0/4 Reserved
  return false;
}

// Top-level convenience aliases for direct facade exports.
Uri sanitizeExternalMediaUrl(String raw) =>
    JsOutputSanitizer.sanitizeExternalMediaUrl(raw);

List<Uri> sanitizePlaylistSubUrls(String m3u8Content, Uri baseUri) =>
    JsOutputSanitizer.sanitizePlaylistSubUrls(m3u8Content, baseUri);

Object? sanitizeJsonPayload(
  String raw, {
  int maxBytes = 2 * 1024 * 1024,
  int maxDepth = 16,
}) => JsOutputSanitizer.sanitizeJsonPayload(raw, maxBytes: maxBytes, maxDepth: maxDepth);

String sanitizeSafeIdentifier(String raw, {int maxLength = 64}) =>
    JsOutputSanitizer.sanitizeSafeIdentifier(raw, maxLength: maxLength);

Map<String, String> sanitizeHttpHeaders(
  Map<String, String> headers, {
  int maxHeaders = 24,
  int maxKeyLength = 64,
  int maxValueLength = 2048,
}) => JsOutputSanitizer.sanitizeHttpHeaders(
  headers,
  maxHeaders: maxHeaders,
  maxKeyLength: maxKeyLength,
  maxValueLength: maxValueLength,
);

String sanitizeDisplayText(String raw, {int maxLength = 512}) =>
    JsOutputSanitizer.sanitizeDisplayText(raw, maxLength: maxLength);

String sanitizeLogText(String raw, {int maxLength = 1024}) =>
    JsOutputSanitizer.sanitizeLogText(raw, maxLength: maxLength);
