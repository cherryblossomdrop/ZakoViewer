import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'player_security_guard.dart';

typedef ProxyDiagnosticLogger =
    void Function(ZakoLogLevel level, String tag, String message);

class _ProxyStreamSession {
  _ProxyStreamSession({
    required this.videoId,
    required this.token,
    required this.cdnUrls,
    required this.headers,
  });

  final String videoId;
  final String token;
  final List<String> cdnUrls;
  final Map<String, String> headers;
  int requests = 0;
  int non2xxCount = 0;
  int bytesRelayed = 0;
  int tsPreambleStrippedCount = 0;
}

/// Pure `dart:io` local HTTP Range proxy supporting multi-CDN failover and
/// immediate upstream cancellation when a downstream seek aborts the socket.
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
  final ProxyDiagnosticLogger? _onDiagnostic;
  final bool allowLoopbackForTest;
  final JsDnsLookup? dnsLookup;
  final JsSocketConnector? socketConnector;
  final Random _random = Random.secure();
  final LogBurstRateLimiter _warnLimiter = LogBurstRateLimiter();
  final Map<String, _ProxyStreamSession> _sessions = {};
  final Map<String, Set<CancelToken>> _activeTokens = {};

  HttpServer? _server;
  Future<int>? _startingFuture;
  bool _disposed = false;

  int? get port => _server?.port;
  bool get isRunning => _server != null;

  Dio get _client {
    final existing = _guardedDio;
    if (existing != null) return existing;
    final base = _dio ??= NetworkClientBundle().downloadDio;
    final wrapped = PlayerSecurityGuard.createGuardedDio(
      base,
      allowLoopbackForTest: allowLoopbackForTest,
      dnsLookup: dnsLookup,
      socketConnector: socketConnector,
    );
    _guardedDio = wrapped.dio;
    _ownsGuardedDio = wrapped.ownsDio;
    return wrapped.dio;
  }

  void _log(ZakoLogLevel level, String message) {
    _onDiagnostic?.call(level, _tag, redactLogMessage(message));
  }

  void _logRateLimitedWarn(String message) {
    final accepted = _warnLimiter.accept(
      sourceKey: 'local_proxy',
      level: ZakoLogLevel.warn.label,
      tag: _tag,
      message: redactLogMessage(message),
    );
    for (final entry in accepted) {
      _onDiagnostic?.call(
        ZakoLogLevel.fromLabel(entry.level),
        entry.tag,
        entry.message,
      );
    }
  }

  /// Lazily binds `127.0.0.1:0` on first use and returns the bound port.
  Future<int> ensureStarted() {
    if (_disposed) {
      throw StateError('LocalStreamProxy has been disposed');
    }
    final existing = _server;
    if (existing != null) {
      return Future<int>.value(existing.port);
    }
    final inFlight = _startingFuture;
    if (inFlight != null) return inFlight;

    final future = _bindServer();
    _startingFuture = future;
    return future;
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
        onError: (Object error) {
          _log(ZakoLogLevel.warn, 'Proxy server error: $error');
        },
      );
      _log(ZakoLogLevel.info, 'Bound local proxy on 127.0.0.1:${server.port}');
      return server.port;
    } finally {
      _startingFuture = null;
    }
  }

  /// Registers or updates a playback session for [videoId] and returns the
  /// loopback URL `http://127.0.0.1:<port>/stream/<videoId>?token=<token>`.
  Future<Uri> registerSession({
    required String videoId,
    required List<String> cdnUrls,
    Map<String, String> headers = const {},
  }) async {
    final validUrls = <String>[];
    JsSecurityViolationException? firstSecurityViolation;
    for (final raw in cdnUrls) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      try {
        final safeUri = JsNetworkGuard.validateDownstreamUrl(
          trimmed,
          allowLoopbackForTest: allowLoopbackForTest,
        );
        validUrls.add(safeUri.toString());
      } on JsSecurityViolationException catch (e) {
        firstSecurityViolation ??= e;
        _log(ZakoLogLevel.warn, 'Blocked unsafe proxy URL for $videoId: ${e.message}');
      }
    }
    if (validUrls.isEmpty) {
      if (firstSecurityViolation != null) throw firstSecurityViolation;
      throw ArgumentError.value(cdnUrls, 'cdnUrls', 'No valid HTTP CDN URLs');
    }
    final safeHeaders = sanitizeHttpHeaders(headers);

    final boundPort = await ensureStarted();
    final staleSession = _sessions[videoId];
    if (staleSession != null) {
      PlayerSecurityGuard.unregisterProxySession(boundPort, staleSession.token);
    }
    final staleTokens = _activeTokens.remove(videoId);
    if (staleTokens != null) {
      for (final t in staleTokens) {
        if (!t.isCancelled) t.cancel('Replaced stream session for $videoId');
      }
    }
    final token = _generateToken();
    PlayerSecurityGuard.registerProxySession(boundPort, token);
    _sessions[videoId] = _ProxyStreamSession(
      videoId: videoId,
      token: token,
      cdnUrls: List<String>.unmodifiable(validUrls),
      headers: safeHeaders,
    );

    return Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: boundPort,
      path: '/stream/${Uri.encodeComponent(videoId)}',
      queryParameters: {'token': token},
    );
  }

  /// Removes [videoId]'s session and cancels any in-flight upstream streams.
  void stopSession(String videoId) {
    final removed = _sessions.remove(videoId);
    final boundPort = _server?.port;
    if (removed != null && boundPort != null) {
      PlayerSecurityGuard.unregisterProxySession(boundPort, removed.token);
      _log(
        ZakoLogLevel.info,
        'Session ended: ${formatLogFields({'videoId': videoId, 'requests': removed.requests, 'non2xx': removed.non2xxCount, 'bytes': removed.bytesRelayed, 'tsPreambleStripped': removed.tsPreambleStrippedCount})}',
      );
    }
    final tokens = _activeTokens.remove(videoId);
    if (tokens != null) {
      for (final token in tokens) {
        if (!token.isCancelled) {
          token.cancel('Session stopped for $videoId');
        }
      }
    }
  }

  /// Shuts down the loopback server and cancels all active upstream requests.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final videoId in _activeTokens.keys.toList()) {
      stopSession(videoId);
    }
    for (final summary in _warnLimiter.flushPending(sourceKey: 'local_proxy')) {
      _onDiagnostic?.call(
        ZakoLogLevel.fromLabel(summary.level),
        summary.tag,
        summary.message,
      );
    }
    _warnLimiter.reset();
    _sessions.clear();
    final server = _server;
    _server = null;
    if (server != null) {
      final stoppedPort = server.port;
      PlayerSecurityGuard.unregisterProxyPort(stoppedPort);
      await server.close(force: true);
      _log(ZakoLogLevel.info, 'Stopped local proxy on 127.0.0.1:$stoppedPort');
    }
    if (_ownsGuardedDio) {
      _guardedDio?.close(force: true);
    }
    _guardedDio = null;
    _ownsGuardedDio = false;
  }

  String _generateToken() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    response.bufferOutput = false;

    final method = request.method.toUpperCase();
    if (method != 'GET' && method != 'HEAD') {
      response.statusCode = HttpStatus.methodNotAllowed;
      await _safeClose(response);
      return;
    }

    final segments = request.uri.pathSegments;
    if (segments.length != 2 || segments.first != 'stream') {
      response.statusCode = HttpStatus.notFound;
      await _safeClose(response);
      return;
    }

    final videoId = Uri.decodeComponent(segments[1]);
    final session = _sessions[videoId];
    if (session == null) {
      response.statusCode = HttpStatus.notFound;
      await _safeClose(response);
      return;
    }

    final token = request.uri.queryParameters['token'];
    if (token == null || token != session.token) {
      response.statusCode = HttpStatus.forbidden;
      await _safeClose(response);
      return;
    }

    await _proxyWithFailover(request, response, session);
  }

  Future<void> _proxyWithFailover(
    HttpRequest request,
    HttpResponse response,
    _ProxyStreamSession session,
  ) async {
    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    final baseHeaders = <String, String>{
      'User-Agent': kDefaultNetworkUserAgent,
      ...session.headers,
      if (rangeHeader != null && rangeHeader.trim().isNotEmpty)
        HttpHeaders.rangeHeader: rangeHeader.trim(),
    };

    var clientDisconnected = false;
    var responseCompletedNormally = false;
    var headersSent = false;
    var securityBlocked = false;
    CancelToken? currentCancelToken;

    unawaited(
      response.done.then(
        (_) {
          if (!responseCompletedNormally) {
            clientDisconnected = true;
            currentCancelToken?.cancel('Downstream client closed connection');
          }
        },
        onError: (_) {
          clientDisconnected = true;
          currentCancelToken?.cancel('Downstream client socket error');
        },
      ),
    );

    session.requests++;
    for (var i = 0; i < session.cdnUrls.length; i++) {
      if (clientDisconnected || _disposed || !_sessions.containsKey(session.videoId)) {
        break;
      }

      final targetUrl = session.cdnUrls[i];
      final targetUri = Uri.tryParse(targetUrl);
      final safeHost = extractLogHost(targetUrl);
      final safePath = targetUri == null
          ? ''
          : redactUrlForLog(
              targetUri.hasQuery
                  ? '${targetUri.path}?${targetUri.query}'
                  : targetUri.path,
            );
      final cancelToken = CancelToken();
      currentCancelToken = cancelToken;
      _trackToken(session.videoId, cancelToken);

      try {
        final upstream = await PlayerSecurityGuard.openGuardedStream(
          dio: _client,
          method: request.method.toUpperCase(),
          url: targetUrl,
          headers: baseHeaders,
          cancelToken: cancelToken,
          allowLoopbackForTest: allowLoopbackForTest,
        );

        final statusCode = upstream.statusCode ?? HttpStatus.badGateway;
        if (statusCode < 200 || statusCode >= 300) {
          session.non2xxCount++;
          _logRateLimitedWarn(
            'Upstream non-2xx: ${formatLogFields({'node': i, 'status': statusCode, 'host': safeHost, 'path': safePath, 'videoId': session.videoId})}',
          );
        }
        if (statusCode >= 500 || statusCode < 200) {
          if (!cancelToken.isCancelled) {
            cancelToken.cancel('Failover on HTTP $statusCode');
          }
          continue;
        }

        final expectedBytes = _copyResponseHeaders(upstream, response, statusCode);
        headersSent = true;

        if (request.method.toUpperCase() == 'HEAD') {
          if (!cancelToken.isCancelled) {
            cancelToken.cancel('HEAD headers satisfied');
          }
          responseCompletedNormally = true;
          await _safeClose(response);
          return;
        }

        var bytesSent = 0;
        final body = upstream.data;
        if (body != null) {
          try {
            await for (final chunk in body.stream) {
              if (clientDisconnected || _disposed) {
                cancelToken.cancel('Client disconnected during stream');
                return;
              }
              response.add(chunk);
              bytesSent += chunk.length;
              session.bytesRelayed += chunk.length;
            }
          } on SocketException {
            clientDisconnected = true;
            cancelToken.cancel('Client socket closed');
            return;
          } on HttpException {
            clientDisconnected = true;
            cancelToken.cancel('Client HTTP connection aborted');
            return;
          }
        }

        if (clientDisconnected || _disposed) {
          return;
        }

        if (expectedBytes != null && bytesSent < expectedBytes) {
          _log(
            ZakoLogLevel.warn,
            'Upstream truncated stream for ${session.videoId}: sent $bytesSent/$expectedBytes bytes; aborting socket',
          );
          await _abortResponse(response);
          return;
        }

        responseCompletedNormally = true;
        await _safeClose(response);
        return;
      } on JsSecurityViolationException catch (e) {
        securityBlocked = true;
        _log(
          ZakoLogLevel.warn,
          'Security blocked upstream node #$i for ${session.videoId}: ${e.message}',
        );
      } on DioException catch (e) {
        if (e.error is JsSecurityViolationException) {
          securityBlocked = true;
          _log(
            ZakoLogLevel.warn,
            'Security blocked upstream node #$i for ${session.videoId}: ${e.error}',
          );
          continue;
        }
        if (CancelToken.isCancel(e) && clientDisconnected) {
          return;
        }
        _log(
          ZakoLogLevel.warn,
          'Upstream node #$i failed for ${session.videoId}: ${e.type.name}',
        );
        if (headersSent) {
          await _abortResponse(response);
          return;
        }
      } catch (e) {
        _log(
          ZakoLogLevel.warn,
          'Unexpected proxy error on node #$i for ${session.videoId}: $e',
        );
        if (headersSent) {
          await _abortResponse(response);
          return;
        }
      } finally {
        _untrackToken(session.videoId, cancelToken);
        if (identical(currentCancelToken, cancelToken)) {
          currentCancelToken = null;
        }
      }
    }

    if (!clientDisconnected) {
      try {
        response.statusCode = securityBlocked
            ? HttpStatus.forbidden
            : HttpStatus.badGateway;
      } catch (_) {}
      await _safeClose(response);
    }
  }

  static final RegExp _contentRangeRegex = RegExp(
    r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
    caseSensitive: false,
  );

  int? _copyResponseHeaders(
    Response<ResponseBody> upstream,
    HttpResponse response,
    int statusCode,
  ) {
    response.statusCode = statusCode;
    final headers = upstream.headers;
    response.headers.set(
      HttpHeaders.acceptRangesHeader,
      headers.value(HttpHeaders.acceptRangesHeader) ?? 'bytes',
    );

    int? rangeExpectedBytes;
    final contentRange = headers.value(HttpHeaders.contentRangeHeader);
    if (contentRange != null && contentRange.isNotEmpty) {
      response.headers.set(HttpHeaders.contentRangeHeader, contentRange);
      final match = _contentRangeRegex.firstMatch(contentRange.trim());
      if (match != null) {
        final start = int.tryParse(match.group(1)!);
        final end = int.tryParse(match.group(2)!);
        if (start != null && end != null && end >= start) {
          rangeExpectedBytes = end - start + 1;
        }
      }
    }

    final contentLengthRaw = headers.value(HttpHeaders.contentLengthHeader);
    final headerLength = contentLengthRaw != null
        ? int.tryParse(contentLengthRaw)
        : null;
    final effectiveLength =
        (statusCode == HttpStatus.partialContent && rangeExpectedBytes != null)
            ? rangeExpectedBytes
            : headerLength;
    if (effectiveLength != null && effectiveLength >= 0) {
      response.contentLength = effectiveLength;
    }

    final upstreamType = headers.value(HttpHeaders.contentTypeHeader);
    if (upstreamType != null &&
        upstreamType.trim().isNotEmpty &&
        upstreamType.toLowerCase().contains('video/')) {
      response.headers.set(HttpHeaders.contentTypeHeader, upstreamType);
    } else {
      response.headers.contentType = ContentType('video', 'mp4');
    }
    return effectiveLength;
  }

  Future<void> _abortResponse(HttpResponse response) async {
    try {
      final socket = await response.detachSocket(writeHeaders: false);
      socket.destroy();
    } catch (_) {
      await _safeClose(response);
    }
  }

  void _trackToken(String videoId, CancelToken token) {
    _activeTokens.putIfAbsent(videoId, () => <CancelToken>{}).add(token);
  }

  void _untrackToken(String videoId, CancelToken token) {
    final set = _activeTokens[videoId];
    if (set == null) return;
    set.remove(token);
    if (set.isEmpty) {
      _activeTokens.remove(videoId);
    }
  }

  Future<void> _safeClose(HttpResponse response) async {
    try {
      await response.close();
    } catch (_) {}
  }
}

/// Lazily started loopback Range HTTP proxy shared by playback coordinators.
final localStreamProxyProvider = Provider<LocalStreamProxy>((ref) {
  final clients = ref.watch(networkClientsProvider);
  final logs = ref.read(logsProvider.notifier);
  final proxy = LocalStreamProxy(
    dio: clients.downloadDio,
    onDiagnostic: (level, tag, message) =>
        logs.appendLog(level.label, tag, message),
  );
  ref.onDispose(() {
    unawaited(proxy.dispose());
  });
  return proxy;
});
