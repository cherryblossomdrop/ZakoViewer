import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';

/// Classification of a validated playback target passed to [MediaKitPlayerKernel].
enum PlaybackTargetKind { localFile, remoteNetwork, localProxy }

/// Validated playback open request ready for `libmpv`.
@immutable
class ValidatedPlaybackTarget {
  const ValidatedPlaybackTarget({
    required this.target,
    required this.kind,
    required this.headers,
  });

  final String target;
  final PlaybackTargetKind kind;
  final Map<String, String> headers;

  bool get isLocalFile => kind == PlaybackTargetKind.localFile;
}

/// Zero-trust validation, protocol-whitelist, and anti-SSRF helpers for `core/player`.
class PlayerSecurityGuard {
  PlayerSecurityGuard._();

  static const int maxRedirects = 5;
  static const Set<int> _kRedirectStatuses = {301, 302, 303, 307, 308};

  static final RegExp _kControlOrSpace = RegExp(r'[\x00-\x20\x7f]');
  static final RegExp _kEncodedControl = RegExp(
    r'%(?:0[0-9a-f]|1[0-9a-f]|7f)',
    caseSensitive: false,
  );
  static final RegExp _kWindowsDrivePath = RegExp(r'^[A-Za-z]:[/\\]');
  static final RegExp _kSchemePrefix = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*):');
  static final RegExp _kWindowsReserved = RegExp(
    r'^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\..*)?$',
    caseSensitive: false,
  );

  /// Active loopback `(port -> token)` sessions issued by [LocalStreamProxy].
  static final Map<int, String> _trustedProxySessions = <int, String>{};

  /// Registers an active [LocalStreamProxy] session token for [port].
  static void registerProxySession(int port, String token) {
    if (port <= 0 || token.isEmpty) return;
    _trustedProxySessions[port] = token;
  }

  /// Unregisters [token] on [port] if it is still the active token.
  static void unregisterProxySession(int port, String token) {
    if (_trustedProxySessions[port] == token) {
      _trustedProxySessions.remove(port);
    }
  }

  /// Unregisters any session bound to [port] when [LocalStreamProxy] disposes.
  static void unregisterProxyPort(int port) {
    _trustedProxySessions.remove(port);
  }

  /// Returns `true` only when [uri] targets a live [LocalStreamProxy] session.
  static bool isTrustedLocalProxyUri(Uri uri) {
    if (uri.scheme.toLowerCase() != 'http') return false;
    if (uri.host != '127.0.0.1') return false;
    if (uri.userInfo.isNotEmpty || !uri.hasPort) return false;
    final expectedToken = _trustedProxySessions[uri.port];
    if (expectedToken == null || expectedToken.isEmpty) return false;
    final segments = uri.pathSegments;
    final isStream = segments.length == 2 &&
        segments.first == 'stream' &&
        segments[1].isNotEmpty;
    final isHls = segments.length == 3 &&
        segments.first == 'hls' &&
        segments[1].isNotEmpty &&
        segments[2].isNotEmpty;
    if (!isStream && !isHls) return false;
    return uri.queryParameters['token'] == expectedToken;
  }

  /// Validates a playback [rawTarget] (either safe local file or network URL)
  /// and sanitizes outgoing [headers] against CRLF injection.
  static ValidatedPlaybackTarget validatePlaybackTarget(
    String rawTarget, {
    Map<String, String> headers = const {},
    bool allowLoopbackForTest = false,
    bool requireExistingLocalFile = true,
  }) {
    final trimmed = rawTarget.trim();
    if (trimmed.isEmpty) {
      throw const JsSecurityViolationException(
        '播放目标地址为空',
        code: 'UNSAFE_MEDIA_URL',
      );
    }
    if (RegExp(r'[\r\n\x00]').hasMatch(trimmed) ||
        _kEncodedControl.hasMatch(trimmed)) {
      throw const JsSecurityViolationException(
        '播放地址包含非法换行或控制字符注入',
        code: 'MEDIA_URL_INJECTION',
      );
    }
    if (trimmed.startsWith('//') || trimmed.startsWith(r'\\')) {
      throw const JsSecurityViolationException(
        '禁止打开 UNC 网络共享或协议相对路径',
        code: 'UNC_PATH_BLOCKED',
      );
    }

    final isWindowsDrive = _kWindowsDrivePath.hasMatch(trimmed);
    final schemeMatch = isWindowsDrive ? null : _kSchemePrefix.firstMatch(trimmed);
    if (schemeMatch != null) {
      final scheme = schemeMatch.group(1)!.toLowerCase();
      if (scheme != 'http' && scheme != 'https') {
        throw JsSecurityViolationException(
          '拦截危险媒体协议 "$scheme:"',
          code: 'DANGEROUS_MEDIA_SCHEME',
        );
      }
      if (_kControlOrSpace.hasMatch(trimmed) || trimmed.contains(r'\')) {
        throw const JsSecurityViolationException(
          '媒体 URL 含控制字符、空白或反斜杠注入',
          code: 'MEDIA_URL_INJECTION',
        );
      }
      final uri = Uri.tryParse(trimmed);
      if (uri != null && isTrustedLocalProxyUri(uri)) {
        return ValidatedPlaybackTarget(
          target: uri.toString(),
          kind: PlaybackTargetKind.localProxy,
          headers: sanitizeHttpHeaders(headers),
        );
      }
      final safeUri = JsNetworkGuard.validateDownstreamUrl(
        trimmed,
        allowLoopbackForTest: allowLoopbackForTest,
      );
      return ValidatedPlaybackTarget(
        target: safeUri.toString(),
        kind: PlaybackTargetKind.remoteNetwork,
        headers: sanitizeHttpHeaders(headers),
      );
    }

    final safePath = validateLocalFilePath(
      trimmed,
      requireExists: requireExistingLocalFile,
    );
    return ValidatedPlaybackTarget(
      target: safePath,
      kind: PlaybackTargetKind.localFile,
      headers: const {},
    );
  }

  /// Validates an offline local video file path against UNC/traversal/reserved-name attacks.
  static String validateLocalFilePath(
    String rawPath, {
    bool requireExists = false,
  }) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty || RegExp(r'[\x00-\x1f\x7f]').hasMatch(trimmed)) {
      throw const JsSecurityViolationException(
        '本地视频路径含控制字符或为空',
        code: 'UNSAFE_LOCAL_PATH',
      );
    }
    if (trimmed.startsWith(r'\\') || trimmed.startsWith('//')) {
      throw const JsSecurityViolationException(
        '禁止打开 UNC 网络路径',
        code: 'UNC_PATH_BLOCKED',
      );
    }
    // A URI scheme (e.g. `file:`) is not a plain local path; only a
    // Windows drive prefix (`C:/` or `C:\`) may carry a colon here.
    // Without this, `file:///…` was misclassified as a safe local path
    // and later reported as merely missing instead of unsafe.
    if (!_kWindowsDrivePath.hasMatch(trimmed) &&
        _kSchemePrefix.hasMatch(trimmed)) {
      throw const JsSecurityViolationException(
        '本地视频路径包含非法的协议前缀',
        code: 'UNSAFE_LOCAL_PATH',
      );
    }
    final segments = path.split(trimmed);
    if (segments.contains('..')) {
      throw const JsSecurityViolationException(
        '本地视频路径包含非法的目录穿越段 (..)',
        code: 'PATH_TRAVERSAL_BLOCKED',
      );
    }
    final baseName = path.basename(trimmed);
    if (baseName.isEmpty || _kWindowsReserved.hasMatch(baseName)) {
      throw JsSecurityViolationException(
        '本地视频文件名包含系统保留名称: "$baseName"',
        code: 'RESERVED_FILENAME_BLOCKED',
      );
    }
    if (requireExists && !File(trimmed).existsSync()) {
      throw const JsSecurityViolationException(
        '本地离线视频文件不存在',
        code: 'LOCAL_FILE_NOT_FOUND',
      );
    }
    return trimmed;
  }

  /// Returns `true` when [rawPath] is a safe local path (never throws).
  static bool isSafeLocalFilePath(String rawPath) {
    try {
      validateLocalFilePath(rawPath);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Wraps [baseDio] with pinned DNS-to-socket anti-rebinding and manual redirect
  /// mode when using `IOHttpClientAdapter`.
  static ({Dio dio, bool ownsDio}) createGuardedDio(
    Dio baseDio, {
    bool allowLoopbackForTest = false,
    JsDnsLookup? dnsLookup,
    JsSocketConnector? socketConnector,
  }) {
    final baseOpts = baseDio.options;
    final opts = BaseOptions(
      connectTimeout: baseOpts.connectTimeout,
      receiveTimeout: baseOpts.receiveTimeout,
      sendTimeout: baseOpts.sendTimeout,
      headers: Map<String, dynamic>.of(baseOpts.headers),
      followRedirects: false,
      maxRedirects: 0,
      validateStatus: (status) => status != null && status < 500,
    );
    if (baseDio.httpClientAdapter is! IOHttpClientAdapter &&
        baseDio.httpClientAdapter is! ZakoCanonicalHttpAdapter) {
      return (dio: baseDio, ownsDio: false);
    }
    final guarded = Dio(opts)
      ..httpClientAdapter = JsNetworkGuard.createPinnedCanonicalAdapter(
        connectionTimeout: baseOpts.connectTimeout,
        dnsLookup: dnsLookup,
        socketConnector: socketConnector,
        allowLoopbackForTest: allowLoopbackForTest,
      );
    return (dio: guarded, ownsDio: true);
  }

  /// Streams an upstream proxy node while re-validating every HTTP redirect hop.
  static Future<Response<ResponseBody>> openGuardedStream({
    required Dio dio,
    required String method,
    required String url,
    required Map<String, String> headers,
    required CancelToken cancelToken,
    bool allowLoopbackForTest = false,
  }) async {
    final result = await openGuardedStreamWithFinalUrl(
      dio: dio,
      method: method,
      url: url,
      headers: headers,
      cancelToken: cancelToken,
      allowLoopbackForTest: allowLoopbackForTest,
    );
    return result.response;
  }

  /// Streams an upstream proxy node while returning both the response and the
  /// post-redirect [finalUrl] (needed for relative HLS playlist URI resolution).
  static Future<({Response<ResponseBody> response, Uri finalUrl})>
  openGuardedStreamWithFinalUrl({
    required Dio dio,
    required String method,
    required String url,
    required Map<String, String> headers,
    required CancelToken cancelToken,
    bool allowLoopbackForTest = false,
  }) async {
    var currentUri = JsNetworkGuard.validateDownstreamUrl(
      url,
      allowLoopbackForTest: allowLoopbackForTest,
    );
    var currentHeaders = Map<String, String>.of(sanitizeHttpHeaders(headers));
    var currentMethod = method.toUpperCase();

    for (var hop = 0; hop <= maxRedirects; hop++) {
      final resp = await dio.request<ResponseBody>(
        currentUri.toString(),
        cancelToken: cancelToken,
        options: Options(
          method: currentMethod,
          responseType: ResponseType.stream,
          headers: currentHeaders,
          followRedirects: false,
          maxRedirects: 0,
          validateStatus: (status) => status != null && status < 500,
        ),
      );
      final status = resp.statusCode ?? 0;
      if (!_kRedirectStatuses.contains(status)) {
        return (response: resp, finalUrl: currentUri);
      }
      final location = resp.headers.value('location')?.trim() ?? '';
      await resp.data?.stream.drain<void>().catchError((_) {});
      if (location.isEmpty) {
        return (response: resp, finalUrl: currentUri);
      }
      if (hop >= maxRedirects) {
        throw const JsSecurityViolationException(
          '本地流代理上游重定向超过上限 $maxRedirects 跳',
          code: 'TOO_MANY_REDIRECTS',
        );
      }
      final nextRaw = currentUri.resolve(location).toString();
      final nextUri = JsNetworkGuard.validateDownstreamUrl(
        nextRaw,
        allowLoopbackForTest: allowLoopbackForTest,
      );
      if (nextUri.host.toLowerCase() != currentUri.host.toLowerCase()) {
        currentHeaders.removeWhere((k, _) {
          final lower = k.toLowerCase();
          return lower == 'authorization' || lower == 'cookie';
        });
      }
      if (status == 303) currentMethod = 'GET';
      currentUri = nextUri;
    }
    throw const JsSecurityViolationException(
      '本地流代理重定向次数超限',
      code: 'TOO_MANY_REDIRECTS',
    );
  }
}
