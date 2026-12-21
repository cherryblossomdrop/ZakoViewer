import 'dart:convert';

import 'js_plugin_manifest.dart';

/// Pure-Dart zero-network codec, HTML entity, cookie, and safe URL primitives
/// exposed to sandboxed JS plugins via `host.codec.*`.
abstract final class JsHostCodec {
  static final RegExp _whitespaceRe = RegExp(r'\s+');
  static final RegExp _numericHexEntityRe = RegExp(r'&#[xX]([0-9a-fA-F]{1,6});');
  static final RegExp _numericDecEntityRe = RegExp(r'&#(\d{1,7});');
  static final RegExp _namedEntityRe = RegExp(r'&([A-Za-z][A-Za-z0-9]{1,31});');
  static final RegExp _expiresCommaRe = RegExp(
    r'(;\s*expires\s*=\s*(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)[a-z]*),',
    caseSensitive: false,
  );
  static final RegExp _controlCharRe = RegExp(r'[\x00-\x1f\x7f]');
  static final RegExp _hexBytesRe = RegExp(r'^[0-9a-fA-F]*$');

  static const Set<String> _ignoredCookieAttrNames = {
    'path',
    'domain',
    'httponly',
    'secure',
    'samesite',
    'max-age',
    'expires',
    'priority',
    'partitioned',
  };

  static const Map<String, String> _namedHtmlEntities = {
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': "'",
    'nbsp': '\u00A0',
    'hellip': '\u2026',
    'mdash': '\u2014',
    'ndash': '\u2013',
    'copy': '\u00A9',
    'reg': '\u00AE',
    'trade': '\u2122',
    'lsquo': '\u2018',
    'rsquo': '\u2019',
    'ldquo': '\u201C',
    'rdquo': '\u201D',
    'laquo': '\u00AB',
    'raquo': '\u00BB',
    'bull': '\u2022',
    'middot': '\u00B7',
    'times': '\u00D7',
    'divide': '\u00F7',
    'plusmn': '\u00B1',
    'deg': '\u00B0',
    'euro': '\u20AC',
    'pound': '\u00A3',
    'yen': '\u00A5',
    'cent': '\u00A2',
    'sect': '\u00A7',
    'para': '\u00B6',
    'micro': '\u00B5',
    'ensp': '\u2002',
    'emsp': '\u2003',
    'thinsp': '\u2009',
    'zwj': '\u200D',
    'zwnj': '\u200C',
    'lrm': '\u200E',
    'rlm': '\u200F',
    'larr': '\u2190',
    'uarr': '\u2191',
    'rarr': '\u2192',
    'darr': '\u2193',
    'harr': '\u2194',
    'frac14': '\u00BC',
    'frac12': '\u00BD',
    'frac34': '\u00BE',
    'minus': '\u2212',
    'infin': '\u221E',
    'ne': '\u2260',
    'le': '\u2264',
    'ge': '\u2265',
    'asymp': '\u2248',
    'sup1': '\u00B9',
    'sup2': '\u00B2',
    'sup3': '\u00B3',
    'acute': '\u00B4',
    'cedil': '\u00B8',
    'iexcl': '\u00A1',
    'iquest': '\u00BF',
    'not': '\u00AC',
    'shy': '\u00AD',
    'macr': '\u00AF',
    'ordf': '\u00AA',
    'ordm': '\u00BA',
    'sbquo': '\u201A',
    'bdquo': '\u201E',
    'lsaquo': '\u2039',
    'rsaquo': '\u203A',
    'dagger': '\u2020',
    'Dagger': '\u2021',
    'permil': '\u2030',
    'prime': '\u2032',
    'Prime': '\u2033',
    'spades': '\u2660',
    'clubs': '\u2663',
    'hearts': '\u2665',
    'diams': '\u2666',
  };

  /// Encodes UTF-8 [text] as standard padded Base64.
  static String base64EncodeText(String text) =>
      base64.encode(utf8.encode(text));

  /// Decodes standard Base64 [input] (tolerating whitespace and missing `=`)
  /// into UTF-8 text (malformed byte sequences replaced).
  static String base64DecodeText(
    String input, {
    int maxOutputBytes = 2 * 1024 * 1024,
    String? pluginId,
  }) {
    final bytes = decodeBase64Bytes(
      input,
      maxOutputBytes: maxOutputBytes,
      pluginId: pluginId,
      allowUrlSafe: false,
    );
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// Encodes UTF-8 [text] as URL-safe unpadded Base64URL.
  static String base64UrlEncodeText(String text) =>
      base64Url.encode(utf8.encode(text)).replaceAll('=', '');

  /// Decodes URL-safe Base64URL [input] (tolerating `-`/`_`, whitespace, and
  /// missing `=`) into UTF-8 text (malformed byte sequences replaced).
  static String base64UrlDecodeText(
    String input, {
    int maxOutputBytes = 2 * 1024 * 1024,
    String? pluginId,
  }) {
    final bytes = decodeBase64Bytes(
      input,
      maxOutputBytes: maxOutputBytes,
      pluginId: pluginId,
      allowUrlSafe: true,
    );
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// Decodes standard Base64 or Base64URL [input] to raw lowercase hex.
  static String base64ToHex(
    String input, {
    int maxOutputBytes = 2 * 1024 * 1024,
    String? pluginId,
  }) {
    final bytes = decodeBase64Bytes(
      input,
      maxOutputBytes: maxOutputBytes,
      pluginId: pluginId,
      allowUrlSafe: true,
    );
    return bytesToHex(bytes);
  }

  /// Decodes [hex] (tolerating whitespace and optional `0x` prefix) into
  /// standard padded Base64.
  static String hexToBase64(
    String hex, {
    int maxOutputBytes = 2 * 1024 * 1024,
    String? pluginId,
  }) {
    final bytes = decodeHexBytes(
      hex,
      maxOutputBytes: maxOutputBytes,
      pluginId: pluginId,
    );
    return base64.encode(bytes);
  }

  /// Decodes Base64 (or Base64URL when [allowUrlSafe]) with whitespace
  /// stripping, padding repair, and output size guard.
  static List<int> decodeBase64Bytes(
    String input, {
    required int maxOutputBytes,
    String? pluginId,
    bool allowUrlSafe = true,
  }) {
    var normalized = input.replaceAll(_whitespaceRe, '');
    if (normalized.isEmpty) return const <int>[];
    if (allowUrlSafe) {
      normalized = normalized.replaceAll('-', '+').replaceAll('_', '/');
    }
    if (normalized.contains('=')) {
      final firstPad = normalized.indexOf('=');
      if (firstPad == 0 ||
          normalized.substring(firstPad).replaceAll('=', '').isNotEmpty) {
        throw JsSecurityViolationException(
          'Base64 填充字符位置非法',
          code: 'CODEC_INVALID_BASE64',
          pluginId: pluginId,
        );
      }
    }
    final mod = normalized.length % 4;
    if (mod == 1) {
      throw JsSecurityViolationException(
        'Base64 字符串长度非法',
        code: 'CODEC_INVALID_BASE64',
        pluginId: pluginId,
      );
    }
    if (mod == 2) {
      normalized = '$normalized==';
    } else if (mod == 3) {
      normalized = '$normalized=';
    }

    final estimatedBytes = (normalized.length ~/ 4) * 3;
    if (estimatedBytes > maxOutputBytes + 2) {
      throw JsSecurityViolationException(
        'Base64 解码输出超过上限 $maxOutputBytes 字节',
        code: 'CODEC_OUTPUT_TOO_LARGE',
        pluginId: pluginId,
      );
    }
    final List<int> decoded;
    try {
      decoded = base64.decode(normalized);
    } on FormatException catch (e) {
      throw JsSecurityViolationException(
        'Base64 解码失败: ${e.message}',
        code: 'CODEC_INVALID_BASE64',
        pluginId: pluginId,
      );
    }
    if (decoded.length > maxOutputBytes) {
      throw JsSecurityViolationException(
        'Base64 解码输出超过上限 $maxOutputBytes 字节',
        code: 'CODEC_OUTPUT_TOO_LARGE',
        pluginId: pluginId,
      );
    }
    return decoded;
  }

  /// Decodes hex bytes (tolerating whitespace and optional `0x` prefix).
  static List<int> decodeHexBytes(
    String hex, {
    required int maxOutputBytes,
    String? pluginId,
  }) {
    var cleaned = hex.replaceAll(_whitespaceRe, '');
    if (cleaned.startsWith('0x') || cleaned.startsWith('0X')) {
      cleaned = cleaned.substring(2);
    }
    if (cleaned.isEmpty) return const <int>[];
    if (cleaned.length.isOdd || !_hexBytesRe.hasMatch(cleaned)) {
      throw JsSecurityViolationException(
        '十六进制字符串格式非法（须为偶数位 0-9a-f）',
        code: 'CODEC_INVALID_HEX',
        pluginId: pluginId,
      );
    }
    final byteCount = cleaned.length ~/ 2;
    if (byteCount > maxOutputBytes) {
      throw JsSecurityViolationException(
        '十六进制解码输出超过上限 $maxOutputBytes 字节',
        code: 'CODEC_OUTPUT_TOO_LARGE',
        pluginId: pluginId,
      );
    }
    final out = List<int>.filled(byteCount, 0);
    for (var i = 0; i < byteCount; i++) {
      out[i] = int.parse(cleaned.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  /// Converts raw bytes to a lowercase hexadecimal string.
  static String bytesToHex(List<int> bytes) {
    final buf = StringBuffer();
    for (final b in bytes) {
      buf.write((b & 0xFF).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  /// Decodes common named HTML entities and numeric decimal/hex entities
  /// without stripping tags. Invalid numeric code points fall back verbatim.
  static String decodeHtmlEntities(String html) {
    if (!html.contains('&')) return html;
    var result = html.replaceAllMapped(_numericHexEntityRe, (m) {
      final cp = int.tryParse(m.group(1)!, radix: 16);
      return _decodeValidCodePoint(cp) ?? m.group(0)!;
    });
    result = result.replaceAllMapped(_numericDecEntityRe, (m) {
      final cp = int.tryParse(m.group(1)!);
      return _decodeValidCodePoint(cp) ?? m.group(0)!;
    });
    result = result.replaceAllMapped(_namedEntityRe, (m) {
      final name = m.group(1)!;
      final direct = _namedHtmlEntities[name];
      if (direct != null) return direct;
      final lower = _namedHtmlEntities[name.toLowerCase()];
      return lower ?? m.group(0)!;
    });
    return result;
  }

  static String? _decodeValidCodePoint(int? cp) {
    if (cp == null || cp < 1 || cp > 0x10FFFF) return null;
    if (cp >= 0xD800 && cp <= 0xDFFF) return null;
    return String.fromCharCode(cp);
  }

  /// Parses one or more RFC `Set-Cookie` header values (joined by `,` or `\n`)
  /// into a `{name: value}` map, preserving commas inside `Expires=Wed, ...`.
  static Map<String, String> parseSetCookies(String setCookieHeader) {
    final result = <String, String>{};
    if (setCookieHeader.trim().isEmpty) return result;
    final sanitized = setCookieHeader.replaceAllMapped(
      _expiresCommaRe,
      (m) => m.group(1)!,
    );
    final entries = _splitCookieEntries(sanitized);
    for (final rawEntry in entries) {
      final entry = rawEntry.trim();
      if (entry.isEmpty) continue;
      final pair = entry.split(';').first.trim();
      final eqIdx = pair.indexOf('=');
      if (eqIdx <= 0) continue;
      final name = pair.substring(0, eqIdx).trim();
      final value = pair.substring(eqIdx + 1).trim();
      if (name.isEmpty ||
          _controlCharRe.hasMatch(name) ||
          _controlCharRe.hasMatch(value)) {
        continue;
      }
      if (_ignoredCookieAttrNames.contains(name.toLowerCase())) continue;
      result[name] = value;
    }
    return result;
  }

  static List<String> _splitCookieEntries(String header) {
    final parts = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < header.length; i++) {
      final ch = header[i];
      if (ch == '"' && (i == 0 || header[i - 1] != r'\')) {
        inQuotes = !inQuotes;
        buf.write(ch);
        continue;
      }
      if (!inQuotes && (ch == ',' || ch == '\n' || ch == '\r')) {
        final piece = buf.toString().trim();
        if (piece.isNotEmpty) parts.add(piece);
        buf.clear();
        continue;
      }
      buf.write(ch);
    }
    final tail = buf.toString().trim();
    if (tail.isNotEmpty) parts.add(tail);
    return parts;
  }

  /// Merges [setCookieHeader] onto [existingCookie] and emits canonical
  /// `k1=v1; k2=v2` format (empty new cookie values delete existing keys).
  static String mergeCookieHeader(
    String existingCookie,
    String setCookieHeader,
  ) {
    final merged = <String, String>{};
    if (existingCookie.trim().isNotEmpty) {
      for (final rawPart in existingCookie.split(';')) {
        final part = rawPart.trim();
        final eqIdx = part.indexOf('=');
        if (eqIdx <= 0) continue;
        final name = part.substring(0, eqIdx).trim();
        final value = part.substring(eqIdx + 1).trim();
        if (name.isEmpty ||
            _controlCharRe.hasMatch(name) ||
            _controlCharRe.hasMatch(value)) {
          continue;
        }
        if (value.isEmpty) {
          merged.remove(name);
        } else {
          merged[name] = value;
        }
      }
    }
    final incoming = parseSetCookies(setCookieHeader);
    for (final entry in incoming.entries) {
      if (entry.value.isEmpty) {
        merged.remove(entry.key);
      } else {
        merged[entry.key] = entry.value;
      }
    }
    if (merged.isEmpty) return '';
    return merged.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  /// Safely resolves [relativeUrl] against [baseUrl], permitting only `http`
  /// and `https` results and returning `""` for dangerous/invalid URLs.
  static String resolveUrl(String baseUrl, String relativeUrl) {
    final baseTrimmed = baseUrl.trim();
    final relTrimmed = relativeUrl.trim();
    if (relTrimmed.isEmpty) return '';
    if (_controlCharRe.hasMatch(baseTrimmed) ||
        _controlCharRe.hasMatch(relTrimmed) ||
        baseTrimmed.contains(r'\') ||
        relTrimmed.contains(r'\')) {
      return '';
    }
    try {
      final Uri resolved;
      if (baseTrimmed.isEmpty) {
        resolved = Uri.parse(relTrimmed);
      } else {
        final baseUri = Uri.parse(baseTrimmed);
        if (!_isAllowedHttpUri(baseUri)) return '';
        resolved = baseUri.resolve(relTrimmed);
      }
      return _isAllowedHttpUri(resolved) ? resolved.toString() : '';
    } on FormatException {
      return '';
    }
  }

  static bool _isAllowedHttpUri(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
  }
}
