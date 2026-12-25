import 'dart:convert';

import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';

import 'js_host_codec.dart';
import 'js_host_primitive_ops.dart';
import 'js_network_guard.dart';
import 'js_output_sanitizer.dart';
import 'js_plugin_kv_store.dart';
import 'js_plugin_manifest.dart';
import 'js_quota_pool.dart';
import 'js_webview_transport.dart';

export 'js_host_primitive_ops.dart' show JsPluginLogCallback;
export 'js_plugin_kv_store.dart';

/// Host bridge implementing quota-protected `host.*` operations for JS plugins.
class JsHostBridge {
  JsHostBridge({
    required this._networkGuard,
    required this._kvStore,
    this._onLog,
    this._webViewTransport,
    this.policy = const JsSandboxPolicy(),
  });

  final JsNetworkGuard _networkGuard;
  final JsPluginKvStore _kvStore;
  final JsPluginLogCallback? _onLog;
  final JsWebViewTransport? _webViewTransport;
  final JsSandboxPolicy policy;

  /// Creates an isolated single-invocation quota session for [manifest].
  JsHostCallSession startCallSession({
    required JsPluginManifest manifest,
    required JsMemoryCookieJar cookieJar,
    RequestCancelToken? cancelToken,
    String clearanceUserAgent = '',
    Map<String, String> clearanceClientHints = const {},
    Set<String> clearanceDomains = const {},
  }) => JsHostCallSession(
    bridge: this,
    manifest: manifest,
    cookieJar: cookieJar,
    cancelToken: cancelToken,
    clearanceUserAgent: clearanceUserAgent,
    clearanceClientHints: clearanceClientHints,
    clearanceDomains: clearanceDomains,
  );

  /// Creates a reference-counted pooled session shared across concurrent
  /// invocations of the same plugin isolate.
  JsHostCallSession startPooledSession({
    required JsPluginManifest manifest,
    required JsMemoryCookieJar cookieJar,
  }) => JsHostCallSession.pooled(
    bridge: this,
    manifest: manifest,
    cookieJar: cookieJar,
  );
}

/// Host bridge session enforcing anti-amplification quotas either per single
/// invocation or via a concurrency-safe reference-counted pool.
class JsHostCallSession {
  JsHostCallSession({
    required this.bridge,
    required this.manifest,
    required this.cookieJar,
    this.cancelToken,
    this.clearanceUserAgent = '',
    this.clearanceClientHints = const {},
    this.clearanceDomains = const {},
  }) : _quota = JsHostQuotaPool(
         pluginId: manifest.id,
         policy: bridge.policy,
         pooled: false,
         singleCancelToken: cancelToken,
         singleClearanceUserAgent: clearanceUserAgent,
         singleClearanceClientHints: clearanceClientHints,
         singleClearanceDomains: clearanceDomains,
       );

  JsHostCallSession.pooled({
    required this.bridge,
    required this.manifest,
    required this.cookieJar,
  }) : cancelToken = null,
       clearanceUserAgent = '',
       clearanceClientHints = const {},
       clearanceDomains = const {},
       _quota = JsHostQuotaPool(
         pluginId: manifest.id,
         policy: bridge.policy,
         pooled: true,
       );

  final JsHostBridge bridge;
  final JsPluginManifest manifest;
  final JsMemoryCookieJar cookieJar;
  final RequestCancelToken? cancelToken;
  final String clearanceUserAgent;
  final Map<String, String> clearanceClientHints;
  final Set<String> clearanceDomains;
  final JsHostQuotaPool _quota;
  late final JsHostPrimitiveOps _primitives = JsHostPrimitiveOps(
    manifest: manifest,
    policy: bridge.policy,
    quota: _quota,
    kvStore: bridge._kvStore,
    onLog: bridge._onLog,
  );

  JsSandboxPolicy get _policy => bridge.policy;
  String get _pluginId => manifest.id;

  int get inFlightCount => _quota.inFlightCount;

  Object beginInvocation({
    RequestCancelToken? cancelToken,
    String clearanceUserAgent = '',
    Map<String, String> clearanceClientHints = const {},
    Set<String> clearanceDomains = const {},
  }) => _quota.beginInvocation(
    cancelToken: cancelToken,
    clearanceUserAgent: clearanceUserAgent,
    clearanceClientHints: clearanceClientHints,
    clearanceDomains: clearanceDomains,
  );

  void endInvocation(Object handle) => _quota.endInvocation(handle);

  void resetAll() => _quota.resetAll();

  /// Dispatches a JSON-serialized `host.*` operation and returns a JSON string.
  Future<String> dispatch(String op, String payloadJson) async {
    final decoded = JsOutputSanitizer.sanitizeJsonPayload(
      payloadJson,
      maxBytes: _policy.maxJsonPayloadBytes,
      maxDepth: _policy.maxJsonDepth,
    );
    final args = decoded is Map<String, Object?>
        ? decoded
        : const <String, Object?>{};

    final Object? result = switch (op) {
      'http.request' => await _handleHttpRequest(args),
      'html.select' => _primitives.handleHtmlSelect(args, attr: null),
      'html.selectAttr' => _primitives.handleHtmlSelect(
        args,
        attr: _primitives.requireString(args, 'attr', maxBytes: 128),
      ),
      'crypto.md5' => _primitives.handleHash(args, isSha256: false),
      'crypto.sha256' => _primitives.handleHash(args, isSha256: true),
      'crypto.hmacSha256' => _primitives.handleHmacSha256(args),
      'crypto.randomHex' => _primitives.handleRandomHex(args),
      'crypto.base64Encode' => _primitives.handleBase64Encode(args),
      'crypto.base64Decode' => _primitives.handleBase64Decode(args),
      'crypto.aesDecrypt' => _primitives.handleAesDecrypt(args),
      'codec.base64Encode' => _primitives.handleCodecSingleText(
        args,
        'text',
        JsHostCodec.base64EncodeText,
      ),
      'codec.base64Decode' => _primitives.handleCodecSingleText(
        args,
        'input',
        (v) => JsHostCodec.base64DecodeText(
          v,
          maxOutputBytes: _policy.maxCodecInputBytes,
          pluginId: _pluginId,
        ),
      ),
      'codec.base64UrlEncode' => _primitives.handleCodecSingleText(
        args,
        'text',
        JsHostCodec.base64UrlEncodeText,
      ),
      'codec.base64UrlDecode' => _primitives.handleCodecSingleText(
        args,
        'input',
        (v) => JsHostCodec.base64UrlDecodeText(
          v,
          maxOutputBytes: _policy.maxCodecInputBytes,
          pluginId: _pluginId,
        ),
      ),
      'codec.base64ToHex' => _primitives.handleCodecSingleText(
        args,
        'input',
        (v) => JsHostCodec.base64ToHex(
          v,
          maxOutputBytes: _policy.maxCodecInputBytes,
          pluginId: _pluginId,
        ),
      ),
      'codec.hexToBase64' => _primitives.handleCodecSingleText(
        args,
        'hex',
        (v) => JsHostCodec.hexToBase64(
          v,
          maxOutputBytes: _policy.maxCodecInputBytes,
          pluginId: _pluginId,
        ),
      ),
      'codec.decodeHtmlEntities' => _primitives.handleCodecSingleText(
        args,
        'html',
        JsHostCodec.decodeHtmlEntities,
      ),
      'codec.parseSetCookies' => _primitives.handleCodecParseSetCookies(args),
      'codec.mergeCookieHeader' =>
          _primitives.handleCodecMergeCookieHeader(args),
      'codec.resolveUrl' => _primitives.handleCodecResolveUrl(args),
      'hls.parseM3u8' => _primitives.handleHlsParseM3u8(args),
      'log' => _primitives.handleLog(args),
      'kv.get' => _primitives.handleKvGet(args),
      'kv.set' => _primitives.handleKvSet(args),
      'kv.remove' => _primitives.handleKvRemove(args),
      'challenge.throw' => _handleThrowChallenge(args),
      _ => throw JsSecurityViolationException(
        '未知宿主接口操作: "$op"',
        code: 'UNKNOWN_HOST_OP',
        pluginId: _pluginId,
      ),
    };
    return jsonEncode(result);
  }

  Future<Map<String, Object?>> _handleHttpRequest(
    Map<String, Object?> args,
  ) async {
    if (!manifest.hasPermission(JsPluginPermission.network)) {
      throw JsSecurityViolationException(
        '插件未声明 network 权限，禁止发起网络请求',
        code: 'PERMISSION_DENIED',
        pluginId: _pluginId,
      );
    }
    final rawTransport = args['transport'];
    final transport = rawTransport == null
        ? 'http'
        : (rawTransport is String ? rawTransport.trim().toLowerCase() : '');
    if (transport != 'http' && transport != 'webview') {
      throw JsSecurityViolationException(
        '不支持的传输通道: "$rawTransport"（仅支持 "http" 或 "webview"）',
        code: 'INVALID_HTTP_TRANSPORT',
        pluginId: _pluginId,
      );
    }

    if (transport == 'webview' &&
        !manifest.hasPermission(JsPluginPermission.webviewChallenge)) {
      throw JsSecurityViolationException(
        '插件未声明 webviewChallenge 权限，禁止使用 transport: "webview"',
        code: 'PERMISSION_DENIED',
        pluginId: _pluginId,
      );
    }

    // Shared 12-request quota pool across both HTTP and WebView transports.
    _quota.consumeHttp();
    final url = _primitives.requireString(args, 'url', maxBytes: 4096);
    final method = (args['method'] is String ? args['method'] as String : 'GET')
        .trim()
        .toUpperCase();
    final followRedirects =
        args['followRedirects'] is bool ? args['followRedirects']! as bool : true;
    final rawBody = args['body'];
    final body = rawBody?.toString();
    final timeoutMs = args['timeoutMs'];
    final maxTimeoutMs = transport == 'webview'
        ? kMaxWebViewTransportTimeoutMs
        : _policy.callTimeout.inMilliseconds;
    final defaultTimeoutMs = transport == 'webview'
        ? kDefaultWebViewTransportTimeoutMs
        : _policy.callTimeout.inMilliseconds;
    final requestedTimeout = timeoutMs is int && timeoutMs > 0
        ? Duration(milliseconds: timeoutMs.clamp(100, maxTimeoutMs))
        : Duration(milliseconds: defaultTimeoutMs);

    final rawHeaders = args['headers'];
    final headers = <String, String>{};
    if (rawHeaders is Map) {
      for (final entry in rawHeaders.entries) {
        if (entry.value != null) {
          headers[entry.key.toString()] = entry.value.toString();
        }
      }
    }

    final targetUri = JsNetworkGuard.normalizeAndValidateUrl(
      url,
      allowedDomains: manifest.allowedDomains,
    );
    if (_matchesClearanceDomain(targetUri.host)) {
      final activeUa = _quota.effectiveClearanceUa;
      if (activeUa.isNotEmpty) {
        headers.removeWhere((k, _) => k.toLowerCase() == 'user-agent');
        headers['User-Agent'] = activeUa;
      }
      final safeHints = sanitizeClientHintHeaders(
        _quota.effectiveClearanceClientHints,
      );
      if (safeHints.isNotEmpty) {
        final lowerKeys = safeHints.keys.map((k) => k.toLowerCase()).toSet();
        headers.removeWhere((k, _) => lowerKeys.contains(k.toLowerCase()));
        headers.addAll(safeHints);
      }
    }

    if (transport == 'webview') {
      return _dispatchWebViewTransport(
        targetUri: targetUri,
        method: method,
        headers: headers,
        body: body,
        timeout: requestedTimeout,
        followRedirects: followRedirects,
      );
    }

    final response = await bridge._networkGuard.send(
      JsGuardHttpRequest(
        url: targetUri.toString(),
        method: method,
        headers: headers,
        body: body,
        timeout: requestedTimeout,
        followRedirects: followRedirects,
      ),
      allowedDomains: manifest.allowedDomains,
      cookieJar: cookieJar,
      cancelToken: _quota.effectiveCancelToken(),
    );
    return {
      'status': response.statusCode,
      'url': response.finalUrl.toString(),
      'headers': response.headers,
      'body': response.bodyText,
    };
  }

  Future<Map<String, Object?>> _dispatchWebViewTransport({
    required Uri targetUri,
    required String method,
    required Map<String, String> headers,
    required String? body,
    required Duration timeout,
    required bool followRedirects,
  }) async {
    if (targetUri.scheme != 'https') {
      throw JsSecurityViolationException(
        'transport: "webview" 仅允许 HTTPS 协议',
        code: 'WEBVIEW_TRANSPORT_REQUIRES_HTTPS',
        pluginId: _pluginId,
      );
    }
    if (method != 'GET' && method != 'POST' && method != 'HEAD') {
      throw JsSecurityViolationException(
        'transport: "webview" 不支持 HTTP 方法 "$method"',
        code: 'DISALLOWED_HTTP_METHOD',
        pluginId: _pluginId,
      );
    }
    final sanitizedHeaders = JsOutputSanitizer.sanitizeHttpHeaders(headers);
    if (body != null && utf8.encode(body).length > _policy.maxRequestBodyBytes) {
      throw JsSecurityViolationException(
        'WebView 请求体体积超过上限 ${_policy.maxRequestBodyBytes} 字节',
        code: 'REQUEST_BODY_TOO_LARGE',
        pluginId: _pluginId,
      );
    }
    final webViewTransport = bridge._webViewTransport;
    if (webViewTransport == null) {
      throw JsSandboxException(
        code: 'WEBVIEW_TRANSPORT_UNAVAILABLE',
        pluginId: _pluginId,
        message: '当前运行环境未启用受控 WebView 抓取通道',
      );
    }
    final response = await webViewTransport.execute(
      JsWebViewTransportRequest(
        pluginId: _pluginId,
        url: targetUri,
        method: method,
        headers: sanitizedHeaders,
        body: body,
        timeout: timeout,
        followRedirects: followRedirects,
        allowedDomains: manifest.allowedDomains,
        maxResponseBytes: _policy.maxResponseBytes,
      ),
    );
    final finalUri = JsNetworkGuard.normalizeAndValidateUrl(
      response.finalUrl.toString(),
      allowedDomains: manifest.allowedDomains,
    );
    if (finalUri.scheme != 'https') {
      throw JsSecurityViolationException(
        'WebView 抓取最终地址必须为 HTTPS',
        code: 'WEBVIEW_TRANSPORT_REQUIRES_HTTPS',
        pluginId: _pluginId,
      );
    }
    if (response.bodyBytes.length > _policy.maxResponseBytes) {
      throw JsSecurityViolationException(
        'WebView 响应体积 ${response.bodyBytes.length} 字节超过上限 ${_policy.maxResponseBytes} 字节',
        code: 'RESPONSE_TOO_LARGE',
        pluginId: _pluginId,
      );
    }
    return {
      'status': response.statusCode,
      'url': finalUri.toString(),
      'headers': response.headers,
      'body': response.bodyText,
    };
  }

  Never _handleThrowChallenge(Map<String, Object?> args) {
    if (!manifest.hasPermission(JsPluginPermission.webviewChallenge)) {
      throw JsSecurityViolationException(
        '插件未声明 webviewChallenge 权限',
        code: 'PERMISSION_DENIED',
        pluginId: _pluginId,
      );
    }
    final rawUrl = _primitives.requireString(args, 'url', maxBytes: 4096);
    final uri = JsNetworkGuard.normalizeAndValidateUrl(
      rawUrl,
      allowedDomains: manifest.allowedDomains,
    );
    if (uri.scheme != 'https') {
      throw JsSecurityViolationException(
        '人机验证目标地址必须使用 HTTPS 协议',
        code: 'CHALLENGE_REQUIRES_HTTPS',
        pluginId: _pluginId,
      );
    }
    throw CloudflareChallengeException(
      sourceId: _pluginId,
      targetUrl: uri.toString(),
      allowedDomains: List<String>.unmodifiable(
        manifest.allowedDomains.toList()..sort(),
      ),
    );
  }

  bool _matchesClearanceDomain(String host) {
    final normalizedHost = normalizeHost(host);
    if (normalizedHost.isEmpty) return false;
    final activeDomains = _quota.effectiveClearanceDomains;
    final scope = activeDomains.isNotEmpty
        ? activeDomains
        : manifest.allowedDomains;
    return scope.any((raw) {
      final target = normalizeHost(raw);
      return target.isNotEmpty &&
          (normalizedHost == target || normalizedHost.endsWith('.$target'));
    });
  }

}
