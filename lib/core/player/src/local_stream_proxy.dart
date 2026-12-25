import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'local_hls_proxy_helper.dart';
import 'local_stream_relay.dart';
import 'player_security_guard.dart';

typedef ProxyDiagnosticLogger =
    void Function(ZakoLogLevel level, String tag, String message);

/// Pure `dart:io` local HTTP Range & HLS proxy with multi-CDN failover, header
/// forwarding, spoofed TS `0x47` preamble stripping, and abort-on-disconnect.
class LocalStreamProxy {
  LocalStreamProxy({
    this._dio,
    this._onDiagnostic,
    @visibleForTesting this.allowLoopbackForTest = false,
    @visibleForTesting this.dnsLookup,
    @visibleForTesting this.socketConnector,
  });

  static const String _tag = 'LocalStreamProxy';

  Dio? _dio;
  Dio? _guardedDio;
  bool _ownsGuardedDio = false;
  int _guardedDioProxyRevision = -1;
  final ProxyDiagnosticLogger? _onDiagnostic;
  final bool allowLoopbackForTest;
  final JsDnsLookup? dnsLookup;
  final JsSocketConnector? socketConnector;
  final Random _random = Random.secure();
  final LogBurstRateLimiter _warnLimiter = LogBurstRateLimiter();
  final Map<String, ProxyStreamSession> _sessions = {};
  final Map<String, Set<CancelToken>> _activeTokens = {};
  final Map<String, Set<ProxySegmentStatusListener>> _segmentListeners = {};

  HttpServer? _server;
  Future<int>? _startingFuture;
  bool _disposed = false;

  int? get port => _server?.port;
  bool get isRunning => _server != null;

  void addSegmentStatusListener(String videoId, ProxySegmentStatusListener cb) =>
      _segmentListeners.putIfAbsent(videoId, () => {}).add(cb);

  void removeSegmentStatusListener(String videoId, ProxySegmentStatusListener cb) {
    final set = _segmentListeners[videoId];
    if (set == null) return;
    set.remove(cb);
    if (set.isEmpty) _segmentListeners.remove(videoId);
  }

  void _notifySegmentStatus(String videoId, int status, int consecutive403) {
    final listeners = _segmentListeners[videoId];
    if (listeners == null || listeners.isEmpty) return;
    for (final cb in List<ProxySegmentStatusListener>.of(listeners)) {
      cb(status, consecutive403);
    }
  }

  Dio get _client {
    final currentRevision = NetworkProxyRuntime.revision;
    final existing = _guardedDio;
    if (existing != null && _guardedDioProxyRevision == currentRevision) {
      return existing;
    }
    if (existing != null && _ownsGuardedDio) {
      existing.close(force: true);
    }
    final wrapped = PlayerSecurityGuard.createGuardedDio(
      _dio ??= NetworkClientBundle().downloadDio,
      allowLoopbackForTest: allowLoopbackForTest,
      dnsLookup: dnsLookup,
      socketConnector: socketConnector,
    );
    _ownsGuardedDio = wrapped.ownsDio;
    _guardedDioProxyRevision = currentRevision;
    return _guardedDio = wrapped.dio;
  }

  void _log(ZakoLogLevel level, String message) =>
      _onDiagnostic?.call(level, _tag, redactLogMessage(message));

  void _logRateLimitedWarn(String message) {
    for (final entry in _warnLimiter.accept(
      sourceKey: 'local_proxy',
      level: ZakoLogLevel.warn.label,
      tag: _tag,
      message: redactLogMessage(message),
    )) {
      _onDiagnostic?.call(ZakoLogLevel.fromLabel(entry.level), entry.tag, entry.message);
    }
  }

  Future<int> ensureStarted() {
    if (_disposed) throw StateError('LocalStreamProxy has been disposed');
    final existing = _server;
    if (existing != null) return Future<int>.value(existing.port);
    return _startingFuture ??= _bindServer();
  }

  Future<int> _bindServer() async {
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      if (_disposed) {
        await server.close(force: true);
        throw StateError('LocalStreamProxy disposed during startup');
      }
      _server = server;
      server.listen(
        _handleRequest,
        onError: (Object error) => _log(ZakoLogLevel.warn, 'Proxy server error: $error'),
      );
      _log(ZakoLogLevel.info, 'Bound local proxy on 127.0.0.1:${server.port}');
      return server.port;
    } finally {
      _startingFuture = null;
    }
  }

  /// Registers a playback session returning `/stream/<id>?token=...` or
  /// `/hls/<id>/master.m3u8?token=...` when [isHls] is `true`.
  Future<Uri> registerSession({
    required String videoId,
    required List<String> cdnUrls,
    Map<String, String> headers = const {},
    bool isHls = false,
  }) async {
    final validUrls = <String>[];
    JsSecurityViolationException? firstViolation;
    for (final raw in cdnUrls) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      try {
        validUrls.add(
          JsNetworkGuard.validateDownstreamUrl(
            trimmed,
            allowLoopbackForTest: allowLoopbackForTest,
          ).toString(),
        );
      } on JsSecurityViolationException catch (e) {
        firstViolation ??= e;
        _log(ZakoLogLevel.warn, 'Blocked unsafe proxy URL for $videoId: ${e.message}');
      }
    }
    if (validUrls.isEmpty) {
      if (firstViolation != null) throw firstViolation;
      throw ArgumentError.value(cdnUrls, 'cdnUrls', 'No valid HTTP CDN URLs');
    }
    final safeHeaders = sanitizeHttpHeaders(headers);
    final boundPort = await ensureStarted();
    final stale = _sessions[videoId];
    if (stale != null) PlayerSecurityGuard.unregisterProxySession(boundPort, stale.token);
    _cancelAllTokens(videoId, 'Replaced stream session for $videoId');
    final token = _generateToken();
    PlayerSecurityGuard.registerProxySession(boundPort, token);
    final session = ProxyStreamSession(
      videoId: videoId,
      token: token,
      cdnUrls: List<String>.unmodifiable(validUrls),
      headers: safeHeaders,
      isHls: isHls,
    );
    _sessions[videoId] = session;
    if (isHls) session.hls.resetForMaster(validUrls.first);
    return Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: boundPort,
      path: isHls
          ? '/hls/${Uri.encodeComponent(videoId)}/master.m3u8'
          : '/stream/${Uri.encodeComponent(videoId)}',
      queryParameters: {'token': token},
    );
  }

  void stopSession(String videoId) {
    final removed = _sessions.remove(videoId);
    _segmentListeners.remove(videoId);
    final boundPort = _server?.port;
    if (removed != null && boundPort != null) {
      PlayerSecurityGuard.unregisterProxySession(boundPort, removed.token);
      _log(
        ZakoLogLevel.info,
        'Session ended: ${formatLogFields({'videoId': videoId, 'hls': removed.isHls, 'requests': removed.requests, 'non2xx': removed.non2xxCount, 'status403': removed.hls.status403Count, 'bytes': removed.bytesRelayed, 'tsPreambleStripped': removed.tsPreambleStrippedCount, 'tsPreambleBytes': removed.hls.tsPreambleStrippedBytes})}',
      );
    }
    _cancelAllTokens(videoId, 'Session stopped for $videoId');
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final videoId in _activeTokens.keys.toList()) {
      stopSession(videoId);
    }
    for (final s in _warnLimiter.flushPending(sourceKey: 'local_proxy')) {
      _onDiagnostic?.call(ZakoLogLevel.fromLabel(s.level), s.tag, s.message);
    }
    _warnLimiter.reset();
    _sessions.clear();
    _segmentListeners.clear();
    final server = _server;
    _server = null;
    if (server != null) {
      final stoppedPort = server.port;
      PlayerSecurityGuard.unregisterProxyPort(stoppedPort);
      await server.close(force: true);
      _log(ZakoLogLevel.info, 'Stopped local proxy on 127.0.0.1:$stoppedPort');
    }
    if (_ownsGuardedDio) _guardedDio?.close(force: true);
    _guardedDio = null;
    _ownsGuardedDio = false;
  }

  void _cancelAllTokens(String videoId, String reason) {
    final tokens = _activeTokens.remove(videoId);
    if (tokens == null) return;
    for (final t in tokens) {
      if (!t.isCancelled) t.cancel(reason);
    }
  }

  String _generateToken() => List<int>.generate(16, (_) => _random.nextInt(256))
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response..bufferOutput = false;
    final method = request.method.toUpperCase();
    if (method != 'GET' && method != 'HEAD') {
      response.statusCode = HttpStatus.methodNotAllowed;
      return _safeClose(response);
    }
    final segs = request.uri.pathSegments;
    final isStream = segs.length == 2 && segs.first == 'stream';
    final isHlsReq = segs.length == 3 && segs.first == 'hls';
    if (!isStream && !isHlsReq) {
      response.statusCode = HttpStatus.notFound;
      return _safeClose(response);
    }
    final session = _sessions[Uri.decodeComponent(segs[1])];
    if (session == null) {
      response.statusCode = HttpStatus.notFound;
      return _safeClose(response);
    }
    if (request.uri.queryParameters['token'] != session.token) {
      response.statusCode = HttpStatus.forbidden;
      return _safeClose(response);
    }
    if (isHlsReq) {
      final asset = session.hls.assets[segs[2]];
      if (asset == null) {
        response.statusCode = HttpStatus.notFound;
        return _safeClose(response);
      }
      return _handleHlsAssetRequest(request, response, session, asset);
    }
    await proxyStreamWithFailover(
      client: () => _client,
      request: request,
      response: response,
      session: session,
      allowLoopbackForTest: allowLoopbackForTest,
      isDisposed: () => _disposed,
      sessionStillRegistered: () => _sessions.containsKey(session.videoId),
      trackToken: (token) => _trackToken(session.videoId, token),
      untrackToken: (token) => _untrackToken(session.videoId, token),
      log: _log,
      logRateLimitedWarn: _logRateLimitedWarn,
      safeClose: _safeClose,
      abortResponse: _abortResponse,
    );
  }

  Future<void> _handleHlsAssetRequest(
    HttpRequest request,
    HttpResponse response,
    ProxyStreamSession session,
    HlsProxyAsset asset,
  ) async {
    final cancelToken = CancelToken();
    _trackToken(session.videoId, cancelToken);
    session.requests++;
    try {
      await serveHlsProxyAsset(
        dio: _client,
        request: request,
        response: response,
        asset: asset,
        headers: session.headers,
        allowLoopbackForTest: allowLoopbackForTest,
        cancelToken: cancelToken,
        registerAsset: (child) => session.hls.registerAsset(
          videoId: session.videoId,
          token: session.token,
          port: _server!.port,
          asset: child,
        ),
        onBytesRelayed: (n) => session.bytesRelayed += n,
        shouldReadErrorBody: (status) {
          if (status != HttpStatus.forbidden) return true;
          final next403 = session.hls.consecutiveSegment403Count + 1;
          return next403 == 1 || next403 % 5 == 0;
        },
        onNon2xx: (
          status,
          url, {
          responseHeaders,
          requestHeaders = const {},
          bodyPreview,
        }) {
          session.non2xxCount++;
          if (status == HttpStatus.forbidden) {
            session.hls.status403Count++;
            session.hls.consecutiveSegment403Count++;
          }
          _logRateLimitedWarn(
            'Upstream HLS non-2xx: ${HttpDiagnosticFormatter.formatUpstreamNon2xx(statusCode: status, responseHeaders: responseHeaders, requestHeaders: requestHeaders, bodyPreview: bodyPreview, extraFields: {'status': status, 'kind': asset.kind.name, 'host': extractLogHost(url), 'videoId': session.videoId, 'consecutive403': session.hls.consecutiveSegment403Count})}',
          );
          _notifySegmentStatus(session.videoId, status, session.hls.consecutiveSegment403Count);
        },
        on2xxSegment: () {
          session.hls.consecutiveSegment403Count = 0;
          _notifySegmentStatus(session.videoId, HttpStatus.ok, 0);
        },
        onTsPreambleStripped: (stripped) {
          session.tsPreambleStrippedCount++;
          session.hls.tsPreambleStrippedBytes += stripped;
        },
        onLog: _log,
        safeClose: _safeClose,
        abortResponse: _abortResponse,
      );
    } finally {
      _untrackToken(session.videoId, cancelToken);
    }
  }

  Future<void> _abortResponse(HttpResponse response) async {
    try {
      (await response.detachSocket(writeHeaders: false)).destroy();
    } catch (_) {
      await _safeClose(response);
    }
  }

  void _trackToken(String videoId, CancelToken token) =>
      _activeTokens.putIfAbsent(videoId, () => {}).add(token);

  void _untrackToken(String videoId, CancelToken token) {
    final set = _activeTokens[videoId];
    if (set == null) return;
    set.remove(token);
    if (set.isEmpty) _activeTokens.remove(videoId);
  }

  Future<void> _safeClose(HttpResponse response) async {
    try {
      await response.close();
    } catch (_) {}
  }
}

/// Lazily started loopback Range/HLS HTTP proxy shared by playback coordinators.
final localStreamProxyProvider = Provider<LocalStreamProxy>((ref) {
  final clients = ref.watch(networkClientsProvider);
  final logs = ref.read(logsProvider.notifier);
  final proxy = LocalStreamProxy(
    dio: clients.downloadDio,
    onDiagnostic: (level, tag, message) => logs.appendLog(level.label, tag, message),
  );
  ref.onDispose(() => unawaited(proxy.dispose()));
  return proxy;
});
