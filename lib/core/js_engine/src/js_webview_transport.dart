import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'js_plugin_manifest.dart';

/// Default timeout applied to a single `transport: "webview"` fetch.
const int kDefaultWebViewTransportTimeoutMs = 10000;

/// Hard upper bound timeout applied to a single `transport: "webview"` fetch.
const int kMaxWebViewTransportTimeoutMs = 15000;

/// Canonical allowlist of Client Hints headers permitted for capture/injection.
const Map<String, String> _kClientHintCanonicalMap = {
  'sec-ch-ua': 'Sec-CH-UA',
  'sec-ch-ua-mobile': 'Sec-CH-UA-Mobile',
  'sec-ch-ua-platform': 'Sec-CH-UA-Platform',
  'sec-ch-ua-platform-version': 'Sec-CH-UA-Platform-Version',
  'sec-ch-ua-full-version-list': 'Sec-CH-UA-Full-Version-List',
  'sec-ch-ua-arch': 'Sec-CH-UA-Arch',
  'sec-ch-ua-bitness': 'Sec-CH-UA-Bitness',
  'sec-ch-ua-model': 'Sec-CH-UA-Model',
};

final RegExp _kControlCharsRe = RegExp(r'[\x00-\x1f\x7f]');

/// Filters and sanitizes Client Hints headers (`Sec-CH-UA*`) against the strict
/// allowlist and CRLF / control-character injection.
Map<String, String> sanitizeClientHintHeaders(Map<String, String> rawHints) {
  if (rawHints.isEmpty) return const {};
  final out = <String, String>{};
  for (final entry in rawHints.entries) {
    final canonical = _kClientHintCanonicalMap[entry.key.trim().toLowerCase()];
    if (canonical == null) continue;
    final value = entry.value.trim();
    if (value.isEmpty ||
        value.length > 1024 ||
        _kControlCharsRe.hasMatch(value)) {
      continue;
    }
    out[canonical] = value;
  }
  return out.isEmpty ? const {} : Map<String, String>.unmodifiable(out);
}

/// Returns `true` when an HTTP status & body strongly resemble an interactive
/// WAF / human-verification challenge page so callers return cleanly without
/// hanging or spinning inside the offscreen WebView.
bool isLikelyWebChallengeResponse(int statusCode, String body) {
  if (statusCode != 403 && statusCode != 503 && statusCode != 429) {
    return false;
  }
  if (body.isEmpty) return false;
  final sample = body.length > 8192 ? body.substring(0, 8192) : body;
  final lower = sample.toLowerCase();
  return lower.contains('cf-challenge') ||
      lower.contains('cf-turnstile') ||
      lower.contains('__cf_chl_') ||
      lower.contains('just a moment...') ||
      lower.contains('attention required! | cloudflare') ||
      lower.contains('checking your browser before accessing') ||
      lower.contains('challenges.cloudflare.com/turnstile');
}

/// Structured, script-free request executed inside the controlled WebView session.
@immutable
class JsWebViewTransportRequest {
  const JsWebViewTransportRequest({
    required this.pluginId,
    required this.url,
    required this.method,
    required this.headers,
    this.body,
    required this.timeout,
    required this.followRedirects,
    required this.allowedDomains,
    required this.maxResponseBytes,
  });

  final String pluginId;
  final Uri url;
  final String method;
  final Map<String, String> headers;
  final String? body;
  final Duration timeout;
  final bool followRedirects;
  final Set<String> allowedDomains;
  final int maxResponseBytes;
}

/// Structured response returned by [JsWebViewTransport].
@immutable
class JsWebViewTransportResponse {
  const JsWebViewTransportResponse({
    required this.statusCode,
    required this.finalUrl,
    required this.headers,
    required this.bodyBytes,
    this.isChallenge = false,
  });

  final int statusCode;
  final Uri finalUrl;
  final Map<String, String> headers;
  final Uint8List bodyBytes;
  final bool isChallenge;

  String get bodyText => utf8.decode(bodyBytes, allowMalformed: true);
}

/// Injectable controlled same-session WebView fetch transport used by
/// `host.http.request({ ..., transport: "webview" })`.
///
/// Implementations MUST:
/// - NEVER evaluate plugin-supplied JavaScript inside the page context;
/// - enforce HTTPS-only and `allowedDomains` on every navigation/redirect;
/// - serialize concurrent calls to avoid offscreen WebView thrashing;
/// - cap response bodies at [JsWebViewTransportRequest.maxResponseBytes];
/// - return 403/503/429 challenge responses cleanly without hanging.
abstract interface class JsWebViewTransport {
  Future<JsWebViewTransportResponse> execute(JsWebViewTransportRequest request);

  Future<void> dispose();
}

/// FIFO single-flight serializer wrapping any [JsWebViewTransport] so
/// concurrent plugin calls share one controlled WebView session cleanly.
class SerializedJsWebViewTransport implements JsWebViewTransport {
  SerializedJsWebViewTransport(this._delegate);

  final JsWebViewTransport _delegate;
  Future<void> _tail = Future<void>.value();
  bool _disposed = false;

  @override
  Future<JsWebViewTransportResponse> execute(
    JsWebViewTransportRequest request,
  ) {
    if (_disposed) {
      return Future<JsWebViewTransportResponse>.error(
        JsSandboxException(
          code: 'WEBVIEW_TRANSPORT_UNAVAILABLE',
          pluginId: request.pluginId,
          message: '受控 WebView 传输通道已释放',
        ),
      );
    }
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;

    return () async {
      await previous;
      try {
        if (_disposed) {
          throw JsSandboxException(
            code: 'WEBVIEW_TRANSPORT_UNAVAILABLE',
            pluginId: request.pluginId,
            message: '受控 WebView 传输通道已释放',
          );
        }
        return await _delegate.execute(request);
      } finally {
        if (!done.isCompleted) done.complete();
      }
    }();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _tail;
    await _delegate.dispose();
  }
}

/// Returns `true` when [contentType] identifies binary/media streaming content
/// forbidden on `transport: "webview"`.
bool isBlockedWebViewTransportContentType(String? contentType) {
  if (contentType == null) return false;
  final lower = contentType.trim().toLowerCase();
  if (lower.isEmpty) return false;
  return lower.startsWith('video/') ||
      lower.startsWith('audio/') ||
      lower.startsWith('application/octet-stream') ||
      lower.startsWith('application/vnd.apple.mpegurl') ||
      lower.startsWith('application/x-mpegurl');
}

/// Builds the host-owned, fixed-template same-origin `fetch()` script.
///
/// Plugin code NEVER controls the script body; all arguments are JSON-encoded.
String buildHostControlledFetchScript({
  required String requestId,
  required JsWebViewTransportRequest request,
  required String postMessageExpression,
}) {
  final filteredHeaders = <String, String>{};
  for (final entry in request.headers.entries) {
    final lower = entry.key.trim().toLowerCase();
    // Browser fetch forbids setting these headers; WebView attaches Cookie/UA/CH natively.
    if (const {
      'host',
      'content-length',
      'cookie',
      'user-agent',
      'origin',
      'referer',
      'accept-encoding',
      'connection',
    }.contains(lower)) {
      continue;
    }
    if (lower.startsWith('sec-ch-ua') || lower.startsWith('sec-fetch-')) {
      continue;
    }
    filteredHeaders[entry.key] = entry.value;
  }

  final configJson = jsonEncode({
    'id': requestId,
    'url': request.url.toString(),
    'method': request.method,
    'headers': filteredHeaders,
    'body': request.body,
    'timeoutMs': request.timeout.inMilliseconds.clamp(
      500,
      kMaxWebViewTransportTimeoutMs,
    ),
    'redirect': request.followRedirects ? 'follow' : 'manual',
    'maxBytes': request.maxResponseBytes,
  });

  return '''
(async () => {
  const cfg = $configJson;
  const send = (payload) => {
    try {
      const msg = JSON.stringify(payload);
      $postMessageExpression;
    } catch (_) {}
  };
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), cfg.timeoutMs);
  try {
    const init = {
      method: cfg.method,
      headers: cfg.headers,
      credentials: 'include',
      redirect: cfg.redirect,
      signal: controller.signal,
    };
    if (cfg.method !== 'GET' && cfg.method !== 'HEAD' && cfg.body !== null && cfg.body !== undefined) {
      init.body = String(cfg.body);
    }
    const resp = await fetch(cfg.url, init);
    const outHeaders = {};
    try {
      resp.headers.forEach((v, k) => {
        outHeaders[String(k).toLowerCase()] = String(v);
      });
    } catch (_) {}
    const ct = String(outHeaders['content-type'] || '').toLowerCase();
    if (ct.startsWith('video/') || ct.startsWith('audio/') || ct.startsWith('application/octet-stream')) {
      controller.abort();
      send({ id: cfg.id, ok: false, code: 'WEBVIEW_TRANSPORT_MEDIA_BLOCKED', error: 'WebView 通道禁止传输音视频或二进制流' });
      return;
    }
    const declaredLen = parseInt(outHeaders['content-length'] || '', 10);
    if (Number.isFinite(declaredLen) && declaredLen > cfg.maxBytes) {
      controller.abort();
      send({ id: cfg.id, ok: false, code: 'RESPONSE_TOO_LARGE', error: 'WebView 响应体积超过上限' });
      return;
    }
    let bodyText = '';
    if (cfg.method !== 'HEAD' && resp.body && typeof resp.body.getReader === 'function') {
      const reader = resp.body.getReader();
      const decoder = new TextDecoder('utf-8', { fatal: false });
      let total = 0;
      while (true) {
        const chunk = await reader.read();
        if (chunk.done) break;
        const val = chunk.value;
        if (val) {
          total += val.byteLength;
          if (total > cfg.maxBytes) {
            try { await reader.cancel(); } catch (_) {}
            send({ id: cfg.id, ok: false, code: 'RESPONSE_TOO_LARGE', error: 'WebView 流式响应体积超过上限' });
            return;
          }
          bodyText += decoder.decode(val, { stream: true });
        }
      }
      bodyText += decoder.decode();
    } else if (cfg.method !== 'HEAD') {
      bodyText = await resp.text();
    }
    send({
      id: cfg.id,
      ok: true,
      status: resp.status,
      url: resp.url || cfg.url,
      headers: outHeaders,
      body: bodyText,
    });
  } catch (err) {
    const isAbort = err && (err.name === 'AbortError' || String(err).toLowerCase().includes('abort'));
    send({
      id: cfg.id,
      ok: false,
      code: isAbort ? 'WEBVIEW_TRANSPORT_TIMEOUT' : 'WEBVIEW_TRANSPORT_FETCH_FAILED',
      error: err && err.message ? String(err.message) : String(err),
    });
  } finally {
    clearTimeout(timer);
  }
})();
''';
}
