import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_windows/webview_windows.dart' as win_webview;

import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';

import 'js_network_guard.dart';
import 'js_plugin_manifest.dart';
import 'js_webview_transport.dart';

/// Production offscreen WebView transport sharing the exact same cookie store,
/// portable `./data/cache/webview` directory (Windows), and proxy policy as
/// `WebChallengeDialog`.
///
/// All requests execute serially (FIFO) through an internal single-flight queue.
class PlatformJsWebViewTransport implements JsWebViewTransport {
  PlatformJsWebViewTransport({
    required this.storagePaths,
    required this.capabilitiesBridge,
  });

  final AppStoragePaths storagePaths;
  final PlatformCapabilitiesBridge capabilitiesBridge;

  late final SerializedJsWebViewTransport _queue =
      SerializedJsWebViewTransport(_RawPlatformJsWebViewTransport(
        storagePaths: storagePaths,
        capabilitiesBridge: capabilitiesBridge,
      ));

  @override
  Future<JsWebViewTransportResponse> execute(
    JsWebViewTransportRequest request,
  ) => _queue.execute(request);

  @override
  Future<void> dispose() => _queue.dispose();
}

class _RawPlatformJsWebViewTransport implements JsWebViewTransport {
  _RawPlatformJsWebViewTransport({
    required this.storagePaths,
    required this.capabilitiesBridge,
  });

  static const String _kAndroidChannelName = '__zakoTransport';

  final AppStoragePaths storagePaths;
  final PlatformCapabilitiesBridge capabilitiesBridge;

  int _seq = 0;
  final Map<String, Completer<Map<String, Object?>>> _pending = {};

  win_webview.WebviewController? _winController;
  StreamSubscription<dynamic>? _winMsgSub;
  StreamSubscription<win_webview.LoadingState>? _winLoadingSub;
  StreamSubscription<String>? _winUrlSub;
  String? _winOrigin;
  WebChallengeNavGuard? _activeGuard;
  Completer<void>? _winLoadCompleter;

  WebViewController? _androidController;
  String? _androidOrigin;
  Completer<void>? _androidLoadCompleter;
  int _androidSyncedProxyRevision = -1;

  bool _disposed = false;

  @override
  Future<JsWebViewTransportResponse> execute(
    JsWebViewTransportRequest request,
  ) async {
    if (_disposed) {
      throw JsSandboxException(
        code: 'WEBVIEW_TRANSPORT_UNAVAILABLE',
        pluginId: request.pluginId,
        message: '受控 WebView 传输通道已释放',
      );
    }
    if (kIsWeb) {
      throw JsSandboxException(
        code: 'WEBVIEW_TRANSPORT_UNAVAILABLE',
        pluginId: request.pluginId,
        message: '当前平台不支持受控 WebView 传输通道',
      );
    }
    final guard = WebChallengeNavGuard(
      initialUrl: request.url.toString(),
      allowedDomains: request.allowedDomains.toList(growable: false),
    );
    final initDecision = guard.evaluateInitialUrl(request.url.toString());
    if (!initDecision.allowed) {
      throw JsSecurityViolationException(
        initDecision.reason,
        code: 'DOMAIN_NOT_ALLOWED',
        pluginId: request.pluginId,
      );
    }

    if (defaultTargetPlatform == TargetPlatform.windows) {
      return _executeWindows(request, guard);
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      return _executeAndroid(request, guard);
    }
    throw JsSandboxException(
      code: 'WEBVIEW_TRANSPORT_UNAVAILABLE',
      pluginId: request.pluginId,
      message: '当前平台 (${defaultTargetPlatform.name}) 不支持受控 WebView 传输',
    );
  }

  Future<JsWebViewTransportResponse> _executeWindows(
    JsWebViewTransportRequest request,
    WebChallengeNavGuard guard,
  ) async {
    _activeGuard = guard;
    try {
      final controller = await _ensureWindowsController();
      final targetOrigin = '${request.url.scheme}://${request.url.authority}';
      if (_winOrigin != targetOrigin) {
        final loadDone = Completer<void>();
        _winLoadCompleter = loadDone;
        await controller.loadUrl(targetOrigin);
        await loadDone.future.timeout(
          request.timeout,
          onTimeout: () {},
        );
        _winOrigin = targetOrigin;
      }

      final reqId = 'wv_${++_seq}';
      final completer = Completer<Map<String, Object?>>();
      _pending[reqId] = completer;
      try {
        final script = buildHostControlledFetchScript(
          requestId: reqId,
          request: request,
          postMessageExpression: 'window.chrome.webview.postMessage(msg)',
        );
        await controller.executeScript(script);
        final payload = await completer.future.timeout(
          request.timeout + const Duration(seconds: 2),
          onTimeout: () => throw JsSandboxException(
            code: 'WEBVIEW_TRANSPORT_TIMEOUT',
            pluginId: request.pluginId,
            message: 'WebView 同会话请求超时',
          ),
        );
        return _buildValidatedResponse(request, payload);
      } finally {
        _pending.remove(reqId);
      }
    } catch (e) {
      if (e is JsSandboxException || e is JsSecurityViolationException) rethrow;
      await _resetWindowsController();
      throw JsSandboxException(
        code: 'WEBVIEW_TRANSPORT_FETCH_FAILED',
        pluginId: request.pluginId,
        message: 'Windows WebView 同会话抓取失败: $e',
      );
    } finally {
      _activeGuard = null;
      _winLoadCompleter = null;
    }
  }

  Future<win_webview.WebviewController> _ensureWindowsController() async {
    final existing = _winController;
    if (existing != null) return existing;

    final userDataDir = await ensureAppCacheSubDir(storagePaths, 'webview');
    await WindowsWebViewEnvironmentManager.ensureInitialized(
      userDataPath: userDataDir,
    );
    final controller = win_webview.WebviewController();
    await controller.initialize();
    await controller.setPopupWindowPolicy(
      win_webview.WebviewPopupWindowPolicy.deny,
    );
    await controller.addScriptToExecuteOnDocumentCreated(
      WebChallengeNavGuard(initialUrl: 'https://example.com').buildWindowsNavGuardScript(),
    );
    _winMsgSub = controller.webMessage.listen(_onWebMessage);
    _winUrlSub = controller.url.listen((url) {
      final guard = _activeGuard;
      if (guard == null) return;
      final decision = guard.evaluateNavigation(url);
      if (!decision.allowed) {
        unawaited(controller.stop());
      }
    });
    _winLoadingSub = controller.loadingState.listen((state) {
      if (state == win_webview.LoadingState.navigationCompleted) {
        final loadDone = _winLoadCompleter;
        if (loadDone != null && !loadDone.isCompleted) loadDone.complete();
      }
    });
    _winController = controller;
    return controller;
  }

  Future<JsWebViewTransportResponse> _executeAndroid(
    JsWebViewTransportRequest request,
    WebChallengeNavGuard guard,
  ) async {
    _activeGuard = guard;
    try {
      await _syncAndroidProxyIfNeeded();
      final controller = _ensureAndroidController();
      final targetOrigin = '${request.url.scheme}://${request.url.authority}';
      if (_androidOrigin != targetOrigin) {
        final loadDone = Completer<void>();
        _androidLoadCompleter = loadDone;
        await controller.loadRequest(Uri.parse(targetOrigin));
        await loadDone.future.timeout(
          request.timeout,
          onTimeout: () {},
        );
        _androidOrigin = targetOrigin;
      }

      final reqId = 'wv_${++_seq}';
      final completer = Completer<Map<String, Object?>>();
      _pending[reqId] = completer;
      try {
        final script = buildHostControlledFetchScript(
          requestId: reqId,
          request: request,
          postMessageExpression:
              'window.$_kAndroidChannelName && window.$_kAndroidChannelName.postMessage(msg)',
        );
        await controller.runJavaScript(script);
        final payload = await completer.future.timeout(
          request.timeout + const Duration(seconds: 2),
          onTimeout: () => throw JsSandboxException(
            code: 'WEBVIEW_TRANSPORT_TIMEOUT',
            pluginId: request.pluginId,
            message: 'WebView 同会话请求超时',
          ),
        );
        return _buildValidatedResponse(request, payload);
      } finally {
        _pending.remove(reqId);
      }
    } catch (e) {
      if (e is JsSandboxException || e is JsSecurityViolationException) rethrow;
      _androidController = null;
      _androidOrigin = null;
      throw JsSandboxException(
        code: 'WEBVIEW_TRANSPORT_FETCH_FAILED',
        pluginId: request.pluginId,
        message: 'Android WebView 同会话抓取失败: $e',
      );
    } finally {
      _activeGuard = null;
      _androidLoadCompleter = null;
    }
  }

  Future<void> _syncAndroidProxyIfNeeded() async {
    final rev = NetworkProxyRuntime.revision;
    if (_androidSyncedProxyRevision == rev) return;
    final config = NetworkProxyRuntime.current;
    await capabilitiesBridge.syncWebViewProxy(
      mode: config.mode.name,
      proxyUrl: config.httpProxyUrl,
    );
    _androidSyncedProxyRevision = rev;
  }

  WebViewController _ensureAndroidController() {
    final existing = _androidController;
    if (existing != null) return existing;

    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        _kAndroidChannelName,
        onMessageReceived: (JavaScriptMessage msg) => _onWebMessage(msg.message),
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (navReq) {
            final guard = _activeGuard;
            if (guard == null) return NavigationDecision.navigate;
            return guard.evaluateNavigation(navReq.url).allowed
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
          onPageFinished: (_) {
            final loadDone = _androidLoadCompleter;
            if (loadDone != null && !loadDone.isCompleted) loadDone.complete();
          },
          onWebResourceError: (err) {
            if (err.isForMainFrame == true) {
              final loadDone = _androidLoadCompleter;
              if (loadDone != null && !loadDone.isCompleted) loadDone.complete();
            }
          },
        ),
      );
    _androidController = controller;
    return controller;
  }

  void _onWebMessage(dynamic rawMessage) {
    Object? decoded = rawMessage;
    if (decoded is String) {
      try {
        decoded = jsonDecode(decoded);
      } catch (_) {
        return;
      }
    }
    if (decoded is! Map) return;
    final id = decoded['id']?.toString() ?? '';
    final completer = _pending.remove(id);
    if (completer == null || completer.isCompleted) return;
    final normalized = <String, Object?>{
      for (final entry in decoded.entries)
        entry.key.toString(): entry.value,
    };
    completer.complete(normalized);
  }

  JsWebViewTransportResponse _buildValidatedResponse(
    JsWebViewTransportRequest request,
    Map<String, Object?> payload,
  ) {
    if (payload['ok'] != true) {
      final code = (payload['code'] ?? 'WEBVIEW_TRANSPORT_FETCH_FAILED').toString();
      final error = (payload['error'] ?? 'WebView 请求失败').toString();
      if (code == 'RESPONSE_TOO_LARGE' ||
          code == 'WEBVIEW_TRANSPORT_MEDIA_BLOCKED') {
        throw JsSecurityViolationException(
          error,
          code: code,
          pluginId: request.pluginId,
        );
      }
      throw JsSandboxException(
        code: code,
        pluginId: request.pluginId,
        message: error,
      );
    }

    final status = payload['status'] is num
        ? (payload['status']! as num).toInt()
        : 0;
    final rawFinalUrl = (payload['url'] ?? request.url.toString()).toString();
    final finalUri = JsNetworkGuard.normalizeAndValidateUrl(
      rawFinalUrl,
      allowedDomains: request.allowedDomains,
    );
    if (finalUri.scheme != 'https') {
      throw JsSecurityViolationException(
        'WebView 抓取最终地址必须为 HTTPS',
        code: 'WEBVIEW_TRANSPORT_REQUIRES_HTTPS',
        pluginId: request.pluginId,
      );
    }

    final rawHeaders = payload['headers'];
    final headers = <String, String>{};
    if (rawHeaders is Map) {
      for (final entry in rawHeaders.entries) {
        if (entry.value != null) {
          headers[entry.key.toString().toLowerCase()] = entry.value.toString();
        }
      }
    }
    if (isBlockedWebViewTransportContentType(headers['content-type'])) {
      throw JsSecurityViolationException(
        'WebView 通道禁止传输音视频或二进制流',
        code: 'WEBVIEW_TRANSPORT_MEDIA_BLOCKED',
        pluginId: request.pluginId,
      );
    }

    final bodyText = (payload['body'] ?? '').toString();
    final bodyBytes = Uint8List.fromList(utf8.encode(bodyText));
    if (bodyBytes.length > request.maxResponseBytes) {
      throw JsSecurityViolationException(
        'WebView 响应体积 ${bodyBytes.length} 字节超过上限 ${request.maxResponseBytes} 字节',
        code: 'RESPONSE_TOO_LARGE',
        pluginId: request.pluginId,
      );
    }

    return JsWebViewTransportResponse(
      statusCode: status,
      finalUrl: finalUri,
      headers: Map<String, String>.unmodifiable(headers),
      bodyBytes: bodyBytes,
      isChallenge: isLikelyWebChallengeResponse(status, bodyText),
    );
  }

  Future<void> _resetWindowsController() async {
    await _winMsgSub?.cancel();
    await _winUrlSub?.cancel();
    await _winLoadingSub?.cancel();
    _winMsgSub = null;
    _winUrlSub = null;
    _winLoadingSub = null;
    final ctrl = _winController;
    _winController = null;
    _winOrigin = null;
    if (ctrl != null) {
      try {
        await ctrl.dispose();
      } catch (_) {}
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.complete(const {
          'ok': false,
          'code': 'WEBVIEW_TRANSPORT_UNAVAILABLE',
          'error': 'WebView 传输已关闭',
        });
      }
    }
    _pending.clear();
    await _resetWindowsController();
    _androidController = null;
    _androidOrigin = null;
  }
}
