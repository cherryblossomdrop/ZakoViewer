import 'dart:convert';

import 'package:html/parser.dart' as html_parser;
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';

import 'js_host_codec.dart';
import 'js_host_crypto.dart';
import 'js_host_hls.dart';
import 'js_network_guard.dart';
import 'js_output_sanitizer.dart';
import 'js_plugin_manifest.dart';
import 'js_quota_pool.dart';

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

/// Callback invoked when a sandboxed plugin emits a sanitized log line.
typedef JsPluginLogCallback =
    void Function(ZakoLogLevel level, String tag, String message);

/// Host bridge implementing quota-protected `host.*` operations for JS plugins.
class JsHostBridge {
  JsHostBridge({
    required this._networkGuard,
    required this._kvStore,
    this._onLog,
    this.policy = const JsSandboxPolicy(),
  });

  final JsNetworkGuard _networkGuard;
  final JsPluginKvStore _kvStore;
  final JsPluginLogCallback? _onLog;
  final JsSandboxPolicy policy;

  /// Creates an isolated single-invocation quota session for [manifest].
  JsHostCallSession startCallSession({
    required JsPluginManifest manifest,
    required JsMemoryCookieJar cookieJar,
    RequestCancelToken? cancelToken,
    String clearanceUserAgent = '',
    Set<String> clearanceDomains = const {},
  }) => JsHostCallSession(
    bridge: this,
    manifest: manifest,
    cookieJar: cookieJar,
    cancelToken: cancelToken,
    clearanceUserAgent: clearanceUserAgent,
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
    this.clearanceDomains = const {},
  }) : _quota = JsHostQuotaPool(
         pluginId: manifest.id,
         policy: bridge.policy,
         pooled: false,
         singleCancelToken: cancelToken,
         singleClearanceUserAgent: clearanceUserAgent,
         singleClearanceDomains: clearanceDomains,
       );

  JsHostCallSession.pooled({
    required this.bridge,
    required this.manifest,
    required this.cookieJar,
  }) : cancelToken = null,
       clearanceUserAgent = '',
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
  final Set<String> clearanceDomains;
  final JsHostQuotaPool _quota;

  JsSandboxPolicy get _policy => bridge.policy;
  String get _pluginId => manifest.id;

  int get inFlightCount => _quota.inFlightCount;

  Object beginInvocation({
    RequestCancelToken? cancelToken,
    String clearanceUserAgent = '',
    Set<String> clearanceDomains = const {},
  }) => _quota.beginInvocation(
    cancelToken: cancelToken,
    clearanceUserAgent: clearanceUserAgent,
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
      'html.select' => _handleHtmlSelect(args, attr: null),
      'html.selectAttr' => _handleHtmlSelect(
        args,
        attr: _requireString(args, 'attr', maxBytes: 128),
      ),
      'crypto.md5' => _handleHash(args, isSha256: false),
      'crypto.sha256' => _handleHash(args, isSha256: true),
      'crypto.hmacSha256' => _handleHmacSha256(args),
      'crypto.randomHex' => _handleRandomHex(args),
      'crypto.base64Encode' => _handleBase64Encode(args),
      'crypto.base64Decode' => _handleBase64Decode(args),
      'crypto.aesDecrypt' => _handleAesDecrypt(args),
      'codec.base64Encode' => _handleCodecSingleText(
        args,
        'text',
        JsHostCodec.base64EncodeText,
      ),
      'codec.base64Decode' => _handleCodecSingleText(
        args,
        'input',
        (v) => JsHostCodec.base64DecodeText(
          v,
          maxOutputBytes: _policy.maxCodecInputBytes,
          pluginId: _pluginId,
        ),
      ),
      'codec.base64UrlEncode' => _handleCodecSingleText(
        args,
        'text',
        JsHostCodec.base64UrlEncodeText,
      ),
      'codec.base64UrlDecode' => _handleCodecSingleText(
        args,
        'input',
        (v) => JsHostCodec.base64UrlDecodeText(
          v,
          maxOutputBytes: _policy.maxCodecInputBytes,
          pluginId: _pluginId,
        ),
      ),
      'codec.base64ToHex' => _handleCodecSingleText(
        args,
        'input',
        (v) => JsHostCodec.base64ToHex(
          v,
          maxOutputBytes: _policy.maxCodecInputBytes,
          pluginId: _pluginId,
        ),
      ),
      'codec.hexToBase64' => _handleCodecSingleText(
        args,
        'hex',
        (v) => JsHostCodec.hexToBase64(
          v,
          maxOutputBytes: _policy.maxCodecInputBytes,
          pluginId: _pluginId,
        ),
      ),
      'codec.decodeHtmlEntities' => _handleCodecSingleText(
        args,
        'html',
        JsHostCodec.decodeHtmlEntities,
      ),
      'codec.parseSetCookies' => _handleCodecParseSetCookies(args),
      'codec.mergeCookieHeader' => _handleCodecMergeCookieHeader(args),
      'codec.resolveUrl' => _handleCodecResolveUrl(args),
      'hls.parseM3u8' => _handleHlsParseM3u8(args),
      'log' => _handleLog(args),
      'kv.get' => _handleKvGet(args),
      'kv.set' => _handleKvSet(args),
      'kv.remove' => _handleKvRemove(args),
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
    _quota.consumeHttp();
    final url = _requireString(args, 'url', maxBytes: 4096);
    final method = (args['method'] is String ? args['method'] as String : 'GET');
    final followRedirects =
        args['followRedirects'] is bool ? args['followRedirects']! as bool : true;
    final rawBody = args['body'];
    final body = rawBody?.toString();
    final timeoutMs = args['timeoutMs'];
    final requestedTimeout = timeoutMs is int && timeoutMs > 0
        ? Duration(
            milliseconds: timeoutMs.clamp(100, _policy.callTimeout.inMilliseconds),
          )
        : _policy.callTimeout;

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
    final activeUa = _quota.effectiveClearanceUa;
    if (activeUa.isNotEmpty && _matchesClearanceDomain(targetUri.host)) {
      headers.removeWhere((k, _) => k.toLowerCase() == 'user-agent');
      headers['User-Agent'] = activeUa;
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

  List<String> _handleHtmlSelect(
    Map<String, Object?> args, {
    required String? attr,
  }) {
    _quota.consumeHtml();
    final html = _requireString(
      args,
      'html',
      maxBytes: _policy.maxHtmlInputBytes,
      allowEmpty: true,
    );
    final css = _requireString(
      args,
      'css',
      maxBytes: _policy.maxCssSelectorChars * 4,
    );
    if (css.length > _policy.maxCssSelectorChars) {
      throw JsSecurityViolationException(
        'CSS 选择器长度 ${css.length} 超过上限 ${_policy.maxCssSelectorChars}',
        code: 'CSS_SELECTOR_TOO_LONG',
        pluginId: _pluginId,
      );
    }
    final doc = html_parser.parse(html);
    final elements = doc.querySelectorAll(css);
    final limit = elements.length > _policy.maxHtmlNodesPerCall
        ? _policy.maxHtmlNodesPerCall
        : elements.length;
    final out = <String>[];
    for (var i = 0; i < limit; i++) {
      final el = elements[i];
      if (attr == null) {
        out.add(el.text);
      } else {
        out.add(el.attributes[attr] ?? '');
      }
    }
    return out;
  }

  String _handleHash(Map<String, Object?> args, {required bool isSha256}) {
    _bumpCryptoQuota();
    final input = _requireString(
      args,
      'input',
      maxBytes: _policy.maxCryptoInputBytes,
      allowEmpty: true,
    );
    return isSha256 ? JsHostCrypto.sha256Hex(input) : JsHostCrypto.md5Hex(input);
  }

  String _handleHmacSha256(Map<String, Object?> args) {
    _bumpCryptoQuota();
    final key = _requireString(
      args,
      'key',
      maxBytes: _policy.maxCryptoInputBytes,
      allowEmpty: true,
    );
    final message = _requireString(
      args,
      'message',
      maxBytes: _policy.maxCryptoInputBytes,
      allowEmpty: true,
    );
    return JsHostCrypto.hmacSha256Hex(key, message);
  }

  String _handleRandomHex(Map<String, Object?> args) {
    _bumpCryptoQuota();
    final rawLen = args['byteLength'];
    final byteLength = switch (rawLen) {
      int v => v,
      num v when v.isFinite && v == v.roundToDouble() => v.toInt(),
      _ => throw JsSecurityViolationException(
        '宿主接口缺少整数参数 "byteLength"',
        code: 'INVALID_HOST_ARG',
        pluginId: _pluginId,
      ),
    };
    return JsHostCrypto.randomHex(byteLength, pluginId: _pluginId);
  }

  String _handleBase64Encode(Map<String, Object?> args) {
    _bumpCryptoQuota();
    final input = _requireString(
      args,
      'input',
      maxBytes: _policy.maxCryptoInputBytes,
      allowEmpty: true,
    );
    return JsHostCrypto.base64EncodeText(input);
  }

  String _handleBase64Decode(Map<String, Object?> args) {
    _bumpCryptoQuota();
    final input = _requireString(
      args,
      'input',
      maxBytes: _policy.maxCryptoInputBytes * 2,
      allowEmpty: true,
    );
    return JsHostCrypto.base64DecodeText(
      input,
      maxOutputBytes: _policy.maxCryptoInputBytes,
      pluginId: _pluginId,
    );
  }

  String _handleAesDecrypt(Map<String, Object?> args) {
    _bumpCryptoQuota();
    final cipherText = _requireString(
      args,
      'cipherBase64',
      maxBytes: _policy.maxCryptoInputBytes * 2,
    );
    final keyStr = _requireString(args, 'key', maxBytes: 256);
    final ivStr = args['iv'] is String ? args['iv']! as String : '';
    final mode = args['mode'] is String ? args['mode']! as String : 'cbc';
    final opts = args['options'] is Map
        ? args['options']! as Map
        : const <Object?, Object?>{};
    String optStr(String name, String fallback) =>
        opts[name] is String ? opts[name]! as String : fallback;
    final tagBits = opts['tagLengthBits'] is num
        ? (opts['tagLengthBits']! as num).toInt()
        : 128;

    return JsHostCrypto.aesDecrypt(
      cipherText: cipherText,
      key: keyStr,
      iv: ivStr,
      mode: mode,
      cipherEncoding: optStr('cipherEncoding', 'base64'),
      keyEncoding: optStr('keyEncoding', 'utf8'),
      ivEncoding: optStr('ivEncoding', 'utf8'),
      outputEncoding: optStr('outputEncoding', 'utf8'),
      aad: optStr('aad', ''),
      aadEncoding: optStr('aadEncoding', 'utf8'),
      tagLengthBits: tagBits,
      maxOutputBytes: _policy.maxCryptoInputBytes,
      pluginId: _pluginId,
    );
  }

  String _handleCodecSingleText(
    Map<String, Object?> args,
    String key,
    String Function(String value) transform,
  ) {
    _quota.consumeCodec();
    final value = _requireString(
      args,
      key,
      maxBytes: _policy.maxCodecInputBytes,
      allowEmpty: true,
    );
    return transform(value);
  }

  Map<String, String> _handleCodecParseSetCookies(Map<String, Object?> args) {
    _quota.consumeCodec();
    final header = _requireString(
      args,
      'setCookieHeader',
      maxBytes: _policy.maxCodecInputBytes,
      allowEmpty: true,
    );
    return JsHostCodec.parseSetCookies(header);
  }

  String _handleCodecMergeCookieHeader(Map<String, Object?> args) {
    _quota.consumeCodec();
    final existing = _requireString(
      args,
      'existingCookie',
      maxBytes: _policy.maxCodecInputBytes,
      allowEmpty: true,
    );
    final incoming = _requireString(
      args,
      'setCookieHeader',
      maxBytes: _policy.maxCodecInputBytes,
      allowEmpty: true,
    );
    return JsHostCodec.mergeCookieHeader(existing, incoming);
  }

  String _handleCodecResolveUrl(Map<String, Object?> args) {
    _quota.consumeCodec();
    final baseUrl = _requireString(
      args,
      'baseUrl',
      maxBytes: 4096,
      allowEmpty: true,
    );
    final relativeUrl = _requireString(
      args,
      'relativeUrl',
      maxBytes: 4096,
      allowEmpty: true,
    );
    return JsHostCodec.resolveUrl(baseUrl, relativeUrl);
  }

  Map<String, Object?> _handleHlsParseM3u8(Map<String, Object?> args) {
    _quota.consumeHls();
    final content = _requireString(
      args,
      'content',
      maxBytes: _policy.maxHlsInputBytes,
      allowEmpty: true,
    );
    final baseUrl = _requireString(
      args,
      'baseUrl',
      maxBytes: 4096,
      allowEmpty: true,
    );
    final rawDuration = args['durationSec'];
    final durationHint = rawDuration is num && rawDuration.isFinite && rawDuration > 0
        ? rawDuration.toDouble()
        : null;
    return JsHostHls.parseM3u8(
      content,
      baseUrl,
      durationSecHint: durationHint,
    ).toJson();
  }

  void _bumpCryptoQuota() => _quota.consumeCrypto();

  bool _handleLog(Map<String, Object?> args) {
    _quota.consumeLog();
    final rawLevel = args['level'] is String ? args['level'] as String : 'INFO';
    final rawMsg = args['msg'] == null ? '' : args['msg'].toString();
    final safeMsg = JsOutputSanitizer.sanitizeLogText(
      rawMsg,
      maxLength: _policy.maxLogEntryBytes,
    );
    bridge._onLog?.call(
      ZakoLogLevel.fromLabel(rawLevel),
      '[JsPlugin:$_pluginId]',
      safeMsg,
    );
    return true;
  }

  String? _handleKvGet(Map<String, Object?> args) {
    _requireKvPermission();
    final key = _requireString(args, 'key', maxBytes: _policy.maxKvKeyBytes);
    return bridge._kvStore.get(_pluginId, key);
  }

  bool _handleKvSet(Map<String, Object?> args) {
    _requireKvPermission();
    final key = _requireString(args, 'key', maxBytes: _policy.maxKvKeyBytes);
    final rawVal = args['value'];
    if (rawVal is! String) {
      throw JsSecurityViolationException(
        'KV 值必须为字符串',
        code: 'KV_VALUE_INVALID',
        pluginId: _pluginId,
      );
    }
    bridge._kvStore.set(_pluginId, key, rawVal);
    return true;
  }

  bool _handleKvRemove(Map<String, Object?> args) {
    _requireKvPermission();
    final key = _requireString(args, 'key', maxBytes: _policy.maxKvKeyBytes);
    bridge._kvStore.remove(_pluginId, key);
    return true;
  }

  void _requireKvPermission() {
    if (!manifest.hasPermission(JsPluginPermission.kvStorage)) {
      throw JsSecurityViolationException(
        '插件未声明 kvStorage 权限，禁止访问持久化存储',
        code: 'PERMISSION_DENIED',
        pluginId: _pluginId,
      );
    }
  }

  Never _handleThrowChallenge(Map<String, Object?> args) {
    if (!manifest.hasPermission(JsPluginPermission.webviewChallenge)) {
      throw JsSecurityViolationException(
        '插件未声明 webviewChallenge 权限',
        code: 'PERMISSION_DENIED',
        pluginId: _pluginId,
      );
    }
    final rawUrl = _requireString(args, 'url', maxBytes: 4096);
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

  String _requireString(
    Map<String, Object?> args,
    String key, {
    required int maxBytes,
    bool allowEmpty = false,
  }) {
    final val = args[key];
    if (val is! String) {
      throw JsSecurityViolationException(
        '宿主接口缺少字符串参数 "$key"',
        code: 'INVALID_HOST_ARG',
        pluginId: _pluginId,
      );
    }
    if (!allowEmpty && val.isEmpty) {
      throw JsSecurityViolationException(
        '宿主接口参数 "$key" 不能为空',
        code: 'INVALID_HOST_ARG',
        pluginId: _pluginId,
      );
    }
    final byteLen = utf8.encode(val).length;
    if (byteLen > maxBytes) {
      throw JsSecurityViolationException(
        '宿主接口参数 "$key" 体积 $byteLen 字节超过上限 $maxBytes 字节',
        code: 'HOST_ARG_TOO_LARGE',
        pluginId: _pluginId,
      );
    }
    return val;
  }
}
