import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:zako_viewer/core/network/network_api.dart';

import 'js_output_sanitizer.dart';
import 'js_plugin_manifest.dart';

/// Injectable DNS lookup signature used for atomic anti-DNS-rebinding checks.
typedef JsDnsLookup = Future<List<InternetAddress>> Function(String host);

/// Injectable socket connector pinned to a pre-validated [InternetAddress].
typedef JsSocketConnector =
    Future<ConnectionTask<Socket>> Function(
      InternetAddress pinnedAddress,
      int port,
      String sniHost,
      bool isHttps,
    );

/// Controlled outbound HTTP request accepted by [JsNetworkGuard].
@immutable
class JsGuardHttpRequest {
  const JsGuardHttpRequest({
    required this.url,
    this.method = 'GET',
    this.headers = const {},
    this.body,
    this.timeout,
    this.followRedirects = true,
  });

  final String url;
  final String method;
  final Map<String, String> headers;
  final String? body;
  final Duration? timeout;
  final bool followRedirects;
}

/// Bounded HTTP response returned by [JsNetworkGuard].
@immutable
class JsGuardHttpResponse {
  const JsGuardHttpResponse({
    required this.statusCode,
    required this.finalUrl,
    required this.headers,
    required this.bodyBytes,
  });

  final int statusCode;
  final Uri finalUrl;
  final Map<String, String> headers;
  final Uint8List bodyBytes;

  String get bodyText => utf8.decode(bodyBytes, allowMalformed: true);
}

/// Per-plugin isolated in-memory cookie jar (never persisted or shared across plugins).
class JsMemoryCookieJar {
  final Map<String, Map<String, String>> _cookiesByHost = {};

  void storeFromHeaders(String host, List<String> setCookieHeaders) {
    final normalizedHost = normalizeHost(host);
    if (normalizedHost.isEmpty || setCookieHeaders.isEmpty) return;
    final jar = _cookiesByHost.putIfAbsent(normalizedHost, () => <String, String>{});
    for (final rawHeader in setCookieHeaders) {
      final firstSegment = rawHeader.split(';').first.trim();
      final eqIdx = firstSegment.indexOf('=');
      if (eqIdx <= 0) continue;
      final name = firstSegment.substring(0, eqIdx).trim();
      final value = firstSegment.substring(eqIdx + 1).trim();
      if (name.isEmpty) continue;
      if (value.isEmpty) {
        jar.remove(name);
      } else {
        jar[name] = value;
      }
    }
  }

  void storeCookieHeader(String host, String cookieHeader) {
    final normalizedHost = normalizeHost(host);
    if (normalizedHost.isEmpty || cookieHeader.trim().isEmpty) return;
    final jar = _cookiesByHost.putIfAbsent(normalizedHost, () => <String, String>{});
    for (final part in cookieHeader.split(';')) {
      final trimmed = part.trim();
      final eqIdx = trimmed.indexOf('=');
      if (eqIdx <= 0) continue;
      final name = trimmed.substring(0, eqIdx).trim();
      final value = trimmed.substring(eqIdx + 1).trim();
      if (name.isEmpty) continue;
      if (value.isEmpty) {
        jar.remove(name);
      } else {
        jar[name] = value;
      }
    }
  }

  void storeCookieHeaderForDomains(
    Iterable<String> domains,
    String cookieHeader,
  ) {
    if (cookieHeader.trim().isEmpty) return;
    for (final domain in domains) {
      final normalized = normalizeHost(domain);
      if (normalized.isNotEmpty) {
        storeCookieHeader(normalized, cookieHeader);
      }
    }
  }

  String buildCookieHeader(String host) {
    final normalizedHost = normalizeHost(host);
    if (normalizedHost.isEmpty || _cookiesByHost.isEmpty) return '';
    final matchingHosts = <String>[
      for (final domain in _cookiesByHost.keys)
        if (normalizedHost == domain || normalizedHost.endsWith('.$domain'))
          domain,
    ]..sort((a, b) => a.length.compareTo(b.length));
    if (matchingHosts.isEmpty) return '';
    final merged = <String, String>{};
    for (final domain in matchingHosts) {
      final entries = _cookiesByHost[domain];
      if (entries != null) merged.addAll(entries);
    }
    if (merged.isEmpty) return '';
    return merged.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  void clear() => _cookiesByHost.clear();
}

/// Zero-trust outbound HTTP guard enforcing URL canonicalization, domain
/// allowlists, atomic anti-DNS-rebinding, strict TLS, hop-by-hop redirect
/// validation, and streaming response size caps.
class JsNetworkGuard {
  JsNetworkGuard({
    JsDnsLookup? dnsLookup,
    JsSocketConnector? socketConnector,
    this.policy = const JsSandboxPolicy(),
    this.proxyConfig,
    this.proxyConfigResolver,
    this.proxyEnvironmentForTest,
  }) : _dnsLookup = dnsLookup ?? InternetAddress.lookup,
       _socketConnector = socketConnector ?? _defaultSocketConnector;

  static const Set<String> _kAllowedMethods = {
    'GET',
    'POST',
    'HEAD',
    'PUT',
    'DELETE',
    'PATCH',
  };
  static const Set<int> _kRedirectStatuses = {301, 302, 303, 307, 308};

  final JsDnsLookup _dnsLookup;
  final JsSocketConnector _socketConnector;
  final JsSandboxPolicy policy;
  final NetworkProxyConfig? proxyConfig;
  final NetworkProxyConfig Function()? proxyConfigResolver;
  final Map<String, String>? proxyEnvironmentForTest;

  NetworkProxyConfig _resolveEffectiveProxy() =>
      proxyConfigResolver?.call() ?? proxyConfig ?? NetworkProxyRuntime.current;

  /// Canonicalizes [rawUrl], rejects parser-confusion & non-public hosts, and
  /// optionally enforces [allowedDomains] exact/subdomain matching.
  static Uri normalizeAndValidateUrl(
    String rawUrl, {
    Set<String>? allowedDomains,
  }) {
    final uri = JsOutputSanitizer.sanitizeExternalMediaUrl(rawUrl);
    if (allowedDomains != null && allowedDomains.isNotEmpty) {
      final host = normalizeHost(uri.host);
      final allowed = allowedDomains.any((domain) {
        final target = normalizeHost(domain);
        return host == target || host.endsWith('.$target');
      });
      if (!allowed) {
        throw JsSecurityViolationException(
          '目标域名 "$host" 不在插件声明白名单内',
          code: 'DOMAIN_NOT_ALLOWED',
        );
      }
    }
    return uri;
  }

  /// Validates a downstream media, download, cover, or CDN URL.
  ///
  /// Production callers MUST keep [allowLoopbackForTest] as `false` (fail-closed).
  static Uri validateDownstreamUrl(
    String rawUrl, {
    bool allowLoopbackForTest = false,
  }) {
    if (!allowLoopbackForTest) {
      return JsOutputSanitizer.sanitizeExternalMediaUrl(rawUrl);
    }
    return JsOutputSanitizer.sanitizeExternalMediaUrlAllowLoopbackForTest(rawUrl);
  }

  /// Audits all M3U8 playlist sub-URIs (`#EXT-X-KEY`, `#EXT-X-MAP`, variants,
  /// and segments) for downstream downloaders.
  static List<Uri> validatePlaylistForDownstream(
    String m3u8Content,
    Uri baseUri, {
    bool allowLoopbackForTest = false,
  }) {
    if (!allowLoopbackForTest) {
      return JsOutputSanitizer.sanitizePlaylistSubUrls(m3u8Content, baseUri);
    }
    return JsOutputSanitizer.sanitizePlaylistSubUrlsAllowLoopbackForTest(
      m3u8Content,
      baseUri,
    );
  }

  /// Builds a fail-closed [HttpClient] supporting unified `direct` / `system` /
  /// `custom` proxy routing while ALWAYS enforcing target-URL SSRF checks and
  /// strict system CA + SNI TLS validation (never sets `badCertificateCallback`).
  static HttpClient createPinnedHttpClient({
    Duration? connectionTimeout,
    Duration idleTimeout = const Duration(seconds: 5),
    JsDnsLookup? dnsLookup,
    JsSocketConnector? socketConnector,
    bool allowLoopbackForTest = false,
    NetworkProxyConfig? proxyConfig,
    Map<String, String>? proxyEnvironmentForTest,
  }) {
    final lookup = dnsLookup ?? InternetAddress.lookup;
    final connector = socketConnector ?? _defaultSocketConnector;
    final effectiveProxy = proxyConfig ?? NetworkProxyRuntime.current;
    final client = allowLoopbackForTest
        ? HttpOverrides.runWithHttpOverrides(
            HttpClient.new,
            _DirectIoHttpOverrides(),
          )
        : HttpClient();
    client.idleTimeout = idleTimeout;
    client.findProxy = (Uri url) {
      final directive = NetworkProxyRuntime.resolveDartFindProxy(
        url,
        effectiveProxy,
        environmentOverride: proxyEnvironmentForTest,
      );
      final viaProxy = directive.trim().toUpperCase() != 'DIRECT';
      _validateTargetUrl(
        url,
        viaProxy: viaProxy,
        allowLoopbackForTest: allowLoopbackForTest,
        checkLiteralIpForProxy: viaProxy,
      );
      return directive;
    };
    if (effectiveProxy.mode == NetworkProxyMode.custom &&
        effectiveProxy.isValid &&
        effectiveProxy.hasAuth) {
      client.addProxyCredentials(
        effectiveProxy.host,
        effectiveProxy.port,
        '',
        HttpClientBasicCredentials(
          effectiveProxy.username,
          effectiveProxy.password,
        ),
      );
    }
    if (connectionTimeout != null) {
      client.connectionTimeout = connectionTimeout;
    }
    // Strict system CA + SNI validation; never configure badCertificateCallback.
    client.connectionFactory = (Uri url, String? proxyHost, int? proxyPort) async {
      final useProxyTunnel =
          proxyHost != null && proxyHost.trim().isNotEmpty && proxyPort != null;
      _validateTargetUrl(
        url,
        viaProxy: useProxyTunnel,
        allowLoopbackForTest: allowLoopbackForTest,
        checkLiteralIpForProxy: useProxyTunnel,
      );
      if (useProxyTunnel) {
        return Socket.startConnect(proxyHost.trim(), proxyPort);
      }
      return _dialPinnedDirectSocket(
        url,
        lookup: lookup,
        connector: connector,
        allowLoopbackForTest: allowLoopbackForTest,
      );
    };
    return client;
  }

  /// Builds a fail-closed RFC 9112 compliant [ZakoCanonicalHttpClient] with
  /// strict `Host:`-first encoding, unified proxy routing, SSRF defenses, and
  /// atomic DNS-to-socket pinning.
  static ZakoCanonicalHttpClient createPinnedCanonicalClient({
    Duration? connectionTimeout,
    Duration idleTimeout = const Duration(seconds: 20),
    JsDnsLookup? dnsLookup,
    JsSocketConnector? socketConnector,
    bool allowLoopbackForTest = false,
    NetworkProxyConfig? proxyConfig,
    NetworkProxyConfig Function()? proxyConfigResolver,
    Map<String, String>? proxyEnvironmentForTest,
  }) {
    final lookup = dnsLookup ?? InternetAddress.lookup;
    final connector = socketConnector ?? _defaultSocketConnector;
    return ZakoCanonicalHttpClient(
      defaultConnectTimeout: connectionTimeout,
      idleTimeout: idleTimeout,
      proxyConfig: proxyConfig,
      proxyConfigResolver: proxyConfigResolver,
      proxyEnvironmentForTest: proxyEnvironmentForTest,
      targetValidator: (Uri url, {required bool viaProxy}) => _validateTargetUrl(
        url,
        viaProxy: viaProxy,
        allowLoopbackForTest: allowLoopbackForTest,
        checkLiteralIpForProxy: viaProxy,
      ),
      directDialer: (Uri url) => _dialPinnedDirectSocket(
        url,
        lookup: lookup,
        connector: connector,
        allowLoopbackForTest: allowLoopbackForTest,
      ),
    );
  }

  /// Builds a Dio [ZakoCanonicalHttpAdapter] backed by [createPinnedCanonicalClient].
  static ZakoCanonicalHttpAdapter createPinnedCanonicalAdapter({
    Duration? connectionTimeout,
    Duration idleTimeout = const Duration(seconds: 20),
    JsDnsLookup? dnsLookup,
    JsSocketConnector? socketConnector,
    bool allowLoopbackForTest = false,
    NetworkProxyConfig? proxyConfig,
    NetworkProxyConfig Function()? proxyConfigResolver,
    Map<String, String>? proxyEnvironmentForTest,
  }) => ZakoCanonicalHttpAdapter(
    client: createPinnedCanonicalClient(
      connectionTimeout: connectionTimeout,
      idleTimeout: idleTimeout,
      dnsLookup: dnsLookup,
      socketConnector: socketConnector,
      allowLoopbackForTest: allowLoopbackForTest,
      proxyConfig: proxyConfig,
      proxyConfigResolver: proxyConfigResolver,
      proxyEnvironmentForTest: proxyEnvironmentForTest,
    ),
  );

  static void _validateTargetUrl(
    Uri url, {
    required bool viaProxy,
    required bool allowLoopbackForTest,
    required bool checkLiteralIpForProxy,
  }) {
    final host = normalizeHost(url.host);
    final literalIp = InternetAddress.tryParse(host);
    final isLoopbackHost =
        host == 'localhost' || (literalIp != null && literalIp.isLoopback);
    final scheme = url.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      throw JsSecurityViolationException(
        viaProxy
            ? '禁止通过代理访问非 HTTP(S) 协议: "$scheme"'
            : '禁止访问非 HTTP(S) 协议: "$scheme"',
        code: 'SSRF_BLOCKED',
      );
    }
    if (host.isEmpty ||
        isNonConventionalIpHost(host) ||
        (isLocalOrInternalHostname(host) &&
            !(allowLoopbackForTest && isLoopbackHost))) {
      throw JsSecurityViolationException(
        '禁止连接非公网主机: "$host"',
        code: 'SSRF_BLOCKED',
      );
    }
    if (checkLiteralIpForProxy &&
        literalIp != null &&
        isBlockedIpAddress(literalIp, allowFakeIpRange: false) &&
        !(allowLoopbackForTest && literalIp.isLoopback)) {
      throw JsSecurityViolationException(
        '禁止通过代理访问内网/保留地址 (${literalIp.address})，防 SSRF',
        code: 'SSRF_BLOCKED',
      );
    }
  }

  static Future<ConnectionTask<Socket>> _dialPinnedDirectSocket(
    Uri url, {
    required JsDnsLookup lookup,
    required JsSocketConnector connector,
    required bool allowLoopbackForTest,
  }) async {
    final host = normalizeHost(url.host);
    final literalIp = InternetAddress.tryParse(host);
    final isDomainHost = literalIp == null;
    final List<InternetAddress> resolved = literalIp != null
        ? [literalIp]
        : await lookup(host);
    if (resolved.isEmpty) {
      throw JsSecurityViolationException(
        '域名 "$host" 未解析到有效地址',
        code: 'DNS_EMPTY',
      );
    }
    for (final addr in resolved) {
      // Only permit 198.18.0.0/15 when resolved via DNS for a real domain name
      // (Clash/Mihomo & sing-box TUN Fake-IP mode); literal IPs remain blocked.
      final blocked =
          isBlockedIpAddress(addr, allowFakeIpRange: isDomainHost) &&
          !(allowLoopbackForTest && addr.isLoopback);
      if (blocked) {
        throw JsSecurityViolationException(
          '拦截 DNS 解析出的内网/保留地址 (${addr.address})，防 DNS Rebinding/SSRF',
          code: 'DNS_REBINDING_BLOCKED',
        );
      }
    }
    final pinned = resolved.first;
    final isHttps = url.scheme.toLowerCase() == 'https';
    final port = url.hasPort ? url.port : (isHttps ? 443 : 80);
    return connector(pinned, port, host, isHttps);
  }

  /// Sends a single guarded HTTP request with manual redirect validation and
  /// atomic DNS-to-socket pinning.
  Future<JsGuardHttpResponse> send(
    JsGuardHttpRequest request, {
    Set<String>? allowedDomains,
    JsMemoryCookieJar? cookieJar,
    RequestCancelToken? cancelToken,
    int? maxRedirects,
    int? maxResponseBytes,
  }) async {
    final method = request.method.trim().toUpperCase();
    if (!_kAllowedMethods.contains(method)) {
      throw JsSecurityViolationException(
        '不允许的 HTTP 方法: "$method"',
        code: 'DISALLOWED_HTTP_METHOD',
      );
    }

    final bodyBytes = request.body == null
        ? const <int>[]
        : utf8.encode(request.body!);
    if (bodyBytes.length > policy.maxRequestBodyBytes) {
      throw JsSecurityViolationException(
        'HTTP 请求体 ${bodyBytes.length} 字节超过上限 ${policy.maxRequestBodyBytes} 字节',
        code: 'REQUEST_BODY_TOO_LARGE',
      );
    }

    final sanitizedHeaders = JsOutputSanitizer.sanitizeHttpHeaders(request.headers);
    final effectiveMaxRedirects = maxRedirects ?? policy.maxRedirects;
    final effectiveMaxResponseBytes = maxResponseBytes ?? policy.maxResponseBytes;
    final timeout = request.timeout ?? policy.callTimeout;

    var currentUri = normalizeAndValidateUrl(
      request.url,
      allowedDomains: allowedDomains,
    );
    var currentMethod = method;
    var currentBody = bodyBytes;
    var currentHeaders = Map<String, String>.of(sanitizedHeaders);

    final client = _createPinnedCanonicalClient(timeout);
    try {
      for (var hop = 0; hop <= effectiveMaxRedirects; hop++) {
        _throwIfCancelled(cancelToken);
        final response = await _executeSingleHop(
          client: client,
          uri: currentUri,
          method: currentMethod,
          headers: currentHeaders,
          bodyBytes: currentBody,
          cookieJar: cookieJar,
          cancelToken: cancelToken,
          timeout: timeout,
          maxResponseBytes: effectiveMaxResponseBytes,
        );

        if (!request.followRedirects ||
            !_kRedirectStatuses.contains(response.statusCode)) {
          return response;
        }
        if (hop >= effectiveMaxRedirects) {
          throw JsSecurityViolationException(
            'HTTP 重定向超过上限 $effectiveMaxRedirects 跳',
            code: 'TOO_MANY_REDIRECTS',
          );
        }
        final location = response.headers['location']?.trim() ?? '';
        if (location.isEmpty) {
          return response;
        }
        final nextRaw = currentUri.resolve(location).toString();
        final nextUri = normalizeAndValidateUrl(
          nextRaw,
          allowedDomains: allowedDomains,
        );
        if (normalizeHost(nextUri.host) != normalizeHost(currentUri.host)) {
          currentHeaders.removeWhere((key, _) {
            final lower = key.toLowerCase();
            return lower == 'authorization' || lower == 'cookie';
          });
        }
        if (currentUri.scheme.toLowerCase() == 'https' &&
            nextUri.scheme.toLowerCase() == 'http') {
          currentHeaders.removeWhere((key, _) => key.toLowerCase() == 'referer');
        }
        if (response.statusCode == 303 ||
            ((response.statusCode == 301 || response.statusCode == 302) &&
                currentMethod == 'POST')) {
          currentMethod = 'GET';
          currentBody = const <int>[];
        }
        currentUri = nextUri;
      }
      throw const JsSecurityViolationException(
        'HTTP 重定向次数异常超限',
        code: 'TOO_MANY_REDIRECTS',
      );
    } finally {
      client.close(force: true);
    }
  }

  ZakoCanonicalHttpClient _createPinnedCanonicalClient(Duration timeout) =>
      createPinnedCanonicalClient(
        connectionTimeout: timeout,
        dnsLookup: _dnsLookup,
        socketConnector: _socketConnector,
        proxyConfigResolver: _resolveEffectiveProxy,
        proxyEnvironmentForTest: proxyEnvironmentForTest,
      );

  Future<JsGuardHttpResponse> _executeSingleHop({
    required ZakoCanonicalHttpClient client,
    required Uri uri,
    required String method,
    required Map<String, String> headers,
    required List<int> bodyBytes,
    required JsMemoryCookieJar? cookieJar,
    required RequestCancelToken? cancelToken,
    required Duration timeout,
    required int maxResponseBytes,
  }) async {
    final outgoingHeaders = <String, List<String>>{};
    headers.forEach((key, value) {
      outgoingHeaders[key] = <String>[value];
    });
    if (!headers.keys.any((k) => k.toLowerCase() == 'user-agent')) {
      outgoingHeaders['User-Agent'] = const [kDefaultNetworkUserAgent];
    }
    if (cookieJar != null) {
      final jarCookie = cookieJar.buildCookieHeader(uri.host);
      if (jarCookie.isNotEmpty) {
        final existingCookieKey = headers.keys
            .where((k) => k.toLowerCase() == 'cookie')
            .firstOrNull;
        final existingCookie = existingCookieKey == null
            ? ''
            : (headers[existingCookieKey] ?? '');
        final mergedCookie = existingCookie.trim().isEmpty
            ? jarCookie
            : _mergeCookieStrings(existingCookie, jarCookie);
        outgoingHeaders.removeWhere((k, _) => k.toLowerCase() == 'cookie');
        outgoingHeaders['Cookie'] = <String>[mergedCookie];
      }
    }

    _throwIfCancelled(cancelToken);
    final ZakoCanonicalHttpResponse res;
    try {
      res = await client.send(
        method: method,
        uri: uri,
        headers: outgoingHeaders,
        bodyStream: bodyBytes.isEmpty
            ? null
            : Stream<Uint8List>.value(Uint8List.fromList(bodyBytes)),
        contentLength: bodyBytes.isEmpty ? null : bodyBytes.length,
        connectTimeout: timeout,
        sendTimeout: timeout,
        receiveTimeout: timeout,
        cancelFuture: cancelToken?.whenCancel,
        followRedirects: false,
        maxRedirects: 0,
      );
    } on TimeoutException {
      throw createNetworkTimeoutError(
        path: uri.toString(),
        timeout: timeout,
        message: 'HTTP 响应头超时',
      );
    } on CanonicalRequestCancelledException catch (e) {
      throw createRequestCancelledError(path: uri.toString(), reason: e.message);
    } on CanonicalHttpControlException catch (e) {
      throw createNetworkTimeoutError(
        path: uri.toString(),
        timeout: e.timeout ?? timeout,
        message: e.message,
      );
    }

    final setCookies = res.headers['set-cookie'];
    if (cookieJar != null && setCookies != null && setCookies.isNotEmpty) {
      cookieJar.storeFromHeaders(uri.host, setCookies);
    }

    final responseHeaders = <String, String>{};
    res.headers.forEach((name, values) {
      if (values.isNotEmpty) {
        responseHeaders[name.toLowerCase()] = values.join(', ');
      }
    });

    final declaredLength = res.contentLength;
    if (declaredLength > maxResponseBytes) {
      res.abort();
      throw JsSecurityViolationException(
        '响应体积 $declaredLength 字节超过上限 $maxResponseBytes 字节',
        code: 'RESPONSE_TOO_LARGE',
      );
    }

    final builder = BytesBuilder(copy: false);
    final completer = Completer<Uint8List>();
    late final StreamSubscription<Uint8List> sub;
    sub = res.stream.listen(
      (chunk) {
        if (cancelToken?.isCancelled ?? false) {
          unawaited(sub.cancel());
          if (!completer.isCompleted) {
            completer.completeError(
              createRequestCancelledError(path: uri.toString()),
            );
          }
          return;
        }
        if (builder.length + chunk.length > maxResponseBytes) {
          unawaited(sub.cancel());
          if (!completer.isCompleted) {
            completer.completeError(
              JsSecurityViolationException(
                '流式响应体积超出上限 $maxResponseBytes 字节，已立即中止',
                code: 'RESPONSE_TOO_LARGE',
              ),
            );
          }
          return;
        }
        builder.add(chunk);
      },
      onError: (Object err, StackTrace st) {
        if (!completer.isCompleted) completer.completeError(err, st);
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.complete(builder.takeBytes());
        }
      },
      cancelOnError: true,
    );

    final bytes = await completer.future.timeout(
      timeout,
      onTimeout: () {
        unawaited(sub.cancel());
        res.abort();
        throw createNetworkTimeoutError(
          path: uri.toString(),
          timeout: timeout,
          message: 'HTTP 响应读取超时',
        );
      },
    );

    return JsGuardHttpResponse(
      statusCode: res.statusCode,
      finalUrl: uri,
      headers: Map<String, String>.unmodifiable(responseHeaders),
      bodyBytes: bytes,
    );
  }

  static String _mergeCookieStrings(String base, String overlay) {
    final jar = <String, String>{};
    for (final raw in [base, overlay]) {
      for (final part in raw.split(';')) {
        final trimmed = part.trim();
        final eq = trimmed.indexOf('=');
        if (eq <= 0) continue;
        final name = trimmed.substring(0, eq).trim();
        final value = trimmed.substring(eq + 1).trim();
        if (name.isNotEmpty) jar[name] = '$name=$value';
      }
    }
    return jar.values.join('; ');
  }

  static void _throwIfCancelled(RequestCancelToken? cancelToken) {
    if (cancelToken != null && cancelToken.isCancelled) {
      throw createRequestCancelledError(reason: cancelToken.cancelError);
    }
  }

  static Future<ConnectionTask<Socket>> _defaultSocketConnector(
    InternetAddress pinnedAddress,
    int port,
    String sniHost,
    bool isHttps,
  ) async {
    final tcpTask = await Socket.startConnect(pinnedAddress, port);
    if (!isHttps) {
      return tcpTask;
    }
    final secureFuture = tcpTask.socket.then((rawSocket) {
      return SecureSocket.secure(rawSocket, host: sniHost);
    });
    return ConnectionTask.fromSocket<Socket>(secureFuture, tcpTask.cancel);
  }
}

final class _DirectIoHttpOverrides extends HttpOverrides {}
