import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'network_proxy_config.dart';

/// Shared, pure-function diagnostic formatter for upstream non-2xx HTTP
/// responses, network errors, and runtime proxy summaries.
///
/// Guarantees:
/// - Never logs `Cookie`, `Set-Cookie`, `Authorization`, proxy credentials, or
///   URL query secrets (`token`/`key`/`sig` etc. are stripped or `[REDACTED]`).
/// - Extracts error response body previews ONLY for readable text payloads
///   (up to [defaultMaxBodyChars] flattened characters); binary payloads are
///   summarized as `<binary N bytes>`.
class HttpDiagnosticFormatter {
  HttpDiagnosticFormatter._();

  static const int defaultMaxBodyChars = 200;
  static const int defaultMaxBodyBytes = 4096;
  static const Duration defaultBodyReadTimeout = Duration(seconds: 2);

  static final RegExp _kControlCharsRe = RegExp(r'[\x00-\x1f\x7f]+');
  static final RegExp _kMultiSpaceRe = RegExp(r'\s{2,}');

  static const Set<String> _kTextApplicationSubtypes = {
    'json',
    'xml',
    'xhtml+xml',
    'javascript',
    'x-javascript',
    'vnd.apple.mpegurl',
    'x-mpegurl',
    'mpegurl',
    'problem+json',
    'problem+xml',
    'x-www-form-urlencoded',
  };

  static const Set<String> _kBinaryApplicationSubtypes = {
    'octet-stream',
    'pdf',
    'zip',
    'gzip',
    'x-gzip',
    'x-tar',
    'x-7z-compressed',
    'wasm',
  };

  /// Returns the active proxy mode token (`direct` | `system` | `custom`).
  static String formatProxyMode([NetworkProxyConfig? config]) {
    final active = config ?? NetworkProxyRuntime.current;
    return active.mode.name;
  }

  /// Returns a strictly sanitized proxy summary for diagnostic export headers:
  /// `direct`, `system`, or `custom(host:port)` — never username or password.
  static String formatProxyHeaderSummary([NetworkProxyConfig? config]) {
    final active = config ?? NetworkProxyRuntime.current;
    return switch (active.mode) {
      NetworkProxyMode.direct => 'direct',
      NetworkProxyMode.system => 'system',
      NetworkProxyMode.custom =>
        active.isValid ? 'custom(${active.hostPort})' : 'custom(unconfigured)',
    };
  }

  /// Sanitizes a URL (`location`, `referer`, etc.) down to `scheme://host[:port]/path`
  /// (or path-only for relative locations), stripping userInfo, query, and fragment.
  static String sanitizeUrlKeepOriginPath(String? rawUrl) {
    final trimmed = _cleanSingleLine(rawUrl);
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    if (uri == null) {
      final cut = trimmed.split(RegExp(r'[?#]')).first;
      return redactLogMessage(cut);
    }
    if (uri.hasScheme && uri.host.isNotEmpty) {
      final hostPart = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
      final portPart = uri.hasPort ? ':${uri.port}' : '';
      return redactLogMessage('${uri.scheme}://$hostPart$portPart${uri.path}');
    }
    return redactLogMessage(uri.path);
  }

  /// Sanitizes a `Referer` header value to origin + path without query strings.
  static String sanitizeReferer(String? rawReferer) =>
      sanitizeUrlKeepOriginPath(rawReferer);

  /// Extracts only the hostname from a `Referer` header value.
  static String sanitizeRefererHost(String? rawReferer) {
    final trimmed = _cleanSingleLine(rawReferer);
    if (trimmed.isEmpty) return '';
    return extractLogHost(trimmed);
  }

  /// Sanitizes an `Origin` header value while intentionally preserving any
  /// trailing `/` so anti-hotlink trailing-slash bugs are immediately visible.
  static String sanitizeOrigin(String? rawOrigin) {
    final trimmed = _cleanSingleLine(rawOrigin);
    if (trimmed.isEmpty) return '';
    final noQueryOrFrag = trimmed.split(RegExp(r'[?#]')).first;
    final uri = Uri.tryParse(noQueryOrFrag);
    if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
      final hostPart = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
      final portPart = uri.hasPort ? ':${uri.port}' : '';
      return redactLogMessage('${uri.scheme}://$hostPart$portPart${uri.path}');
    }
    return redactLogMessage(noQueryOrFrag);
  }

  /// Returns `true` when [contentType] identifies a human-readable text payload.
  static bool isReadableTextContentType(String? contentType) {
    final mime = _extractMimeType(contentType);
    if (mime.isEmpty) return false;
    if (mime.startsWith('text/')) return true;
    if (mime.startsWith('application/')) {
      final subtype = mime.substring('application/'.length);
      if (_kTextApplicationSubtypes.contains(subtype)) return true;
      if (subtype.endsWith('+json') || subtype.endsWith('+xml')) return true;
    }
    return false;
  }

  /// Returns `true` when [contentType] explicitly identifies a binary payload.
  static bool isKnownBinaryContentType(String? contentType) {
    final mime = _extractMimeType(contentType);
    if (mime.isEmpty) return false;
    if (mime.startsWith('video/') ||
        mime.startsWith('audio/') ||
        mime.startsWith('image/') ||
        mime.startsWith('font/')) {
      return true;
    }
    if (mime.startsWith('application/')) {
      final subtype = mime.substring('application/'.length);
      return _kBinaryApplicationSubtypes.contains(subtype);
    }
    return false;
  }

  /// Formats an error response body preview.
  ///
  /// - Readable text payloads are flattened, redacted, and truncated to
  ///   [maxChars] characters.
  /// - Binary payloads are summarized as `<binary N bytes>`.
  static String formatBodyPreview(
    List<int> bytes, {
    String? contentType,
    int? declaredByteLength,
    int maxChars = defaultMaxBodyChars,
  }) {
    if (isKnownBinaryContentType(contentType)) {
      final len = declaredByteLength ?? bytes.length;
      return len > 0 ? '<binary $len bytes>' : '';
    }
    if (bytes.isEmpty) {
      return '';
    }
    if (isReadableTextContentType(contentType)) {
      final decoded = utf8.decode(bytes, allowMalformed: true);
      return _sanitizeAndTruncateText(decoded, maxChars: maxChars);
    }
    // Unknown or omitted Content-Type: only emit text if strictly valid UTF-8
    // without NUL bytes or excessive control characters.
    try {
      final decoded = utf8.decode(bytes, allowMalformed: false);
      if (!_looksLikeReadableText(decoded)) {
        final len = declaredByteLength ?? bytes.length;
        return '<binary $len bytes>';
      }
      return _sanitizeAndTruncateText(decoded, maxChars: maxChars);
    } on FormatException {
      final len = declaredByteLength ?? bytes.length;
      return '<binary $len bytes>';
    }
  }

  /// Safely reads up to [maxBytes] from an error response [stream] and returns
  /// a sanitized preview via [formatBodyPreview]. Never throws.
  static Future<String> readBodyPreviewFromStream(
    Stream<List<int>>? stream, {
    String? contentType,
    int? declaredByteLength,
    int maxBytes = defaultMaxBodyBytes,
    int maxChars = defaultMaxBodyChars,
    Duration timeout = defaultBodyReadTimeout,
  }) async {
    if (isKnownBinaryContentType(contentType)) {
      if (declaredByteLength != null && declaredByteLength >= 0) {
        await stream?.drain<void>().catchError((_) {});
        return declaredByteLength > 0 ? '<binary $declaredByteLength bytes>' : '';
      }
    }
    if (stream == null) return '';
    final builder = BytesBuilder(copy: false);
    final iter = StreamIterator<List<int>>(stream);
    try {
      while (builder.length < maxBytes) {
        final hasNext = await iter.moveNext().timeout(timeout);
        if (!hasNext) break;
        final chunk = iter.current;
        if (chunk.isEmpty) continue;
        final remaining = maxBytes - builder.length;
        if (chunk.length <= remaining) {
          builder.add(chunk);
        } else {
          builder.add(chunk.sublist(0, remaining));
          break;
        }
      }
    } catch (_) {
      // Best-effort diagnostic read: swallow timeouts/socket resets.
    } finally {
      try {
        await iter.cancel();
      } catch (_) {}
    }
    return formatBodyPreview(
      builder.takeBytes(),
      contentType: contentType,
      declaredByteLength: declaredByteLength,
      maxChars: maxChars,
    );
  }

  /// Extracts safe upstream diagnostic headers (`server`, `cf-mitigated`,
  /// `cf-ray`, `content-type`, `content-length`, sanitized `location`) and
  /// optional [bodyPreview]. Never extracts `Cookie` or `Set-Cookie`.
  static Map<String, Object?> extractResponseDiagnosticFields({
    Headers? responseHeaders,
    String? bodyPreview,
  }) {
    final fields = <String, Object?>{};
    if (responseHeaders != null) {
      final server = _cleanSingleLine(responseHeaders.value('server'));
      final cfMitigated = _cleanSingleLine(responseHeaders.value('cf-mitigated'));
      final cfRay = _cleanSingleLine(responseHeaders.value('cf-ray'));
      final contentType = _cleanSingleLine(responseHeaders.value('content-type'));
      final contentLength = _cleanSingleLine(responseHeaders.value('content-length'));
      final location = sanitizeUrlKeepOriginPath(responseHeaders.value('location'));
      if (server.isNotEmpty) fields['server'] = server;
      if (cfMitigated.isNotEmpty) fields['cfMitigated'] = cfMitigated;
      if (cfRay.isNotEmpty) fields['cfRay'] = cfRay;
      if (contentType.isNotEmpty) fields['contentType'] = contentType;
      if (contentLength.isNotEmpty) fields['contentLength'] = contentLength;
      if (location.isNotEmpty) fields['location'] = location;
    }
    final cleanBody = bodyPreview?.trim() ?? '';
    if (cleanBody.isNotEmpty) {
      fields['body'] = cleanBody;
    }
    return fields;
  }

  /// Extracts safe outbound anti-hotlink & proxy context fields from
  /// [requestHeaders] (`referer`/`refererHost`, `origin`, `hasUa`, `hasCookie`,
  /// `proxyMode`). Never outputs `Cookie`, `Authorization`, or raw UA values.
  static Map<String, Object?> extractRequestContextFields({
    Map<String, String> requestHeaders = const {},
    NetworkProxyConfig? proxyConfig,
    bool includeHasFlags = true,
    bool useRefererHostOnly = false,
  }) {
    String? rawReferer;
    String? rawOrigin;
    var hasUa = false;
    var hasCookie = false;
    for (final entry in requestHeaders.entries) {
      final key = entry.key.trim().toLowerCase();
      final val = entry.value.trim();
      if (val.isEmpty) continue;
      switch (key) {
        case 'referer':
          rawReferer = val;
        case 'origin':
          rawOrigin = val;
        case 'user-agent':
          hasUa = true;
        case 'cookie':
          hasCookie = true;
      }
    }
    final fields = <String, Object?>{};
    if (useRefererHostOnly) {
      final refHost = sanitizeRefererHost(rawReferer);
      if (refHost.isNotEmpty) fields['refererHost'] = refHost;
    } else {
      final ref = sanitizeReferer(rawReferer);
      if (ref.isNotEmpty) fields['referer'] = ref;
    }
    final origin = sanitizeOrigin(rawOrigin);
    if (origin.isNotEmpty) fields['origin'] = origin;
    if (includeHasFlags) {
      fields['hasUa'] = hasUa;
      fields['hasCookie'] = hasCookie;
    }
    fields['proxyMode'] = formatProxyMode(proxyConfig);
    return fields;
  }

  /// Formats a complete, sanitized single-line diagnostic string for an
  /// upstream non-2xx HTTP response.
  static String formatUpstreamNon2xx({
    int? statusCode,
    Headers? responseHeaders,
    Map<String, String> requestHeaders = const {},
    String? bodyPreview,
    NetworkProxyConfig? proxyConfig,
    Map<String, Object?> extraFields = const {},
    bool includeHasFlags = true,
  }) {
    final merged = <String, Object?>{
      ...extraFields,
      if (statusCode != null && !extraFields.containsKey('status'))
        'status': statusCode,
      ...extractResponseDiagnosticFields(
        responseHeaders: responseHeaders,
        bodyPreview: null,
      ),
      ...extractRequestContextFields(
        requestHeaders: requestHeaders,
        proxyConfig: proxyConfig,
        includeHasFlags: includeHasFlags,
      ),
      if (bodyPreview != null && bodyPreview.trim().isNotEmpty)
        'body': bodyPreview.trim(),
    };
    return redactLogMessage(formatLogFields(merged));
  }

  /// Formats compact upstream diagnostic clues (`server=...`, `cf=...`,
  /// `ct=...`, `body=...`) for dense multi-node summaries such as CDN probes.
  static String formatCompactUpstreamClues({
    Headers? responseHeaders,
    String? bodyPreview,
    int maxBodyChars = 120,
  }) {
    final fields = <String, Object?>{};
    if (responseHeaders != null) {
      final server = _cleanSingleLine(responseHeaders.value('server'));
      final cfMitigated = _cleanSingleLine(responseHeaders.value('cf-mitigated'));
      final ct = _extractMimeType(responseHeaders.value('content-type'));
      if (server.isNotEmpty) fields['server'] = server;
      if (cfMitigated.isNotEmpty) fields['cf'] = cfMitigated;
      if (ct.isNotEmpty) fields['ct'] = ct;
    }
    final body = bodyPreview?.trim() ?? '';
    if (body.isNotEmpty) {
      fields['body'] = _truncate(body, maxBodyChars);
    }
    if (fields.isEmpty) return '';
    return redactLogMessage(
      fields.entries
          .map((e) => '${e.key}=${e.value.toString().replaceAll(';', ' ')}')
          .join(','),
    );
  }

  /// Formats a network/transport exception into `errorType` + concise reason.
  static String formatNetworkException(Object error) {
    if (error is DioException) {
      final status = error.response?.statusCode;
      final detail = _cleanSingleLine(error.message ?? error.error?.toString());
      return redactLogMessage(
        formatLogFields({
          'errorType': status != null ? 'HttpStatus($status)' : 'Dio(${error.type.name})',
          if (detail.isNotEmpty) 'reason': _truncate(detail, 120),
        }),
      );
    }
    final detail = _cleanSingleLine(error.toString());
    return redactLogMessage(
      formatLogFields({
        'errorType': error.runtimeType.toString(),
        if (detail.isNotEmpty) 'reason': _truncate(detail, 120),
      }),
    );
  }

  static String _extractMimeType(String? contentType) {
    if (contentType == null) return '';
    final semi = contentType.indexOf(';');
    final base = semi == -1 ? contentType : contentType.substring(0, semi);
    return base.trim().toLowerCase();
  }

  static String _cleanSingleLine(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    return raw
        .replaceAll(_kControlCharsRe, ' ')
        .replaceAll(_kMultiSpaceRe, ' ')
        .trim();
  }

  static bool _looksLikeReadableText(String text) {
    if (text.isEmpty) return true;
    var suspicious = 0;
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit == 0x00) return false;
      if (unit < 0x20 && unit != 0x09 && unit != 0x0A && unit != 0x0D) {
        suspicious++;
      } else if (unit == 0x7F || unit == 0xFFFD) {
        suspicious++;
      }
    }
    return suspicious * 50 <= text.length; // <= 2% control/replacement chars
  }

  static String _sanitizeAndTruncateText(String text, {required int maxChars}) {
    final flattened = _cleanSingleLine(text);
    if (flattened.isEmpty) return '';
    final redacted = redactLogMessage(flattened);
    return _truncate(redacted, maxChars);
  }

  static String _truncate(String value, int maxChars) {
    if (maxChars <= 0 || value.length <= maxChars) return value;
    if (maxChars <= 3) return value.substring(0, maxChars);
    return '${value.substring(0, maxChars - 3)}...';
  }
}
