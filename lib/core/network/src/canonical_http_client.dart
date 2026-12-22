import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'canonical_http_transport.dart';
import 'canonical_http_wire.dart';
import 'network_client_provider.dart';
import 'network_proxy_config.dart';

/// Optional fail-closed target validator invoked before every pool lookup, dial,
/// and redirect hop (including proxy-routed requests).
typedef CanonicalTargetValidator = void Function(Uri uri, {required bool viaProxy});

/// Optional direct socket dialer used for DNS-to-socket pinning and strict TLS.
typedef CanonicalDirectDialer = Future<ConnectionTask<Socket>> Function(Uri uri);

/// Streaming response produced by [ZakoCanonicalHttpClient.send].
final class ZakoCanonicalHttpResponse {
  ZakoCanonicalHttpResponse({
    required this.statusCode,
    required this.reasonPhrase,
    required this.finalUri,
    required this.headers,
    required this.stream,
    required this.abort,
    this.redirects = const [],
  });

  final int statusCode;
  final String reasonPhrase;
  final Uri finalUri;
  final Map<String, List<String>> headers;
  final Stream<Uint8List> stream;
  final List<CanonicalRedirectRecord> redirects;
  final void Function() abort;

  int get contentLength {
    final values = headers['content-length'];
    return (values == null || values.isEmpty) ? -1 : (int.tryParse(values.first.trim()) ?? -1);
  }
}

final class _Route {
  const _Route({required this.viaProxy, this.proxyHost = '', this.proxyPort = 0, this.proxyAuth});
  const _Route.direct() : this(viaProxy: false);
  final bool viaProxy;
  final String proxyHost;
  final int proxyPort;
  final String? proxyAuth;
}

final class _PoolKey {
  const _PoolKey(this.proxyRev, this.viaProxy, this.proxyHost, this.proxyPort, this.scheme, this.host, this.port);
  final int proxyRev;
  final bool viaProxy;
  final String proxyHost;
  final int proxyPort;
  final String scheme;
  final String host;
  final int port;

  @override
  bool operator ==(Object o) =>
      o is _PoolKey &&
      proxyRev == o.proxyRev && viaProxy == o.viaProxy &&
      proxyHost == o.proxyHost && proxyPort == o.proxyPort &&
      scheme == o.scheme && host == o.host && port == o.port;

  @override
  int get hashCode => Object.hash(proxyRev, viaProxy, proxyHost, proxyPort, scheme, host, port);
}

final class _PooledConn {
  _PooledConn(this.key, this.reader);
  final _PoolKey key;
  final CanonicalSocketReader reader;
  Timer? idleTimer;
}

const Set<int> _kRedirectStatuses = {301, 302, 303, 307, 308};
const int _kMaxRedirectDrainBytes = 64 * 1024;
final RegExp _kProxyDirectiveRe = RegExp(r'\bPROXY\s+([^\s;]+)', caseSensitive: false);

/// Pure-Dart RFC 9112 compliant HTTP/1.1 client with Host-first encoding,
/// Keep-Alive pooling, HTTP proxy `CONNECT` tunneling, DNS pinning hooks,
/// cancellation, timeouts, and safe redirects.
class ZakoCanonicalHttpClient {
  ZakoCanonicalHttpClient({
    this.directDialer,
    this.targetValidator,
    this.proxyConfig,
    this.proxyConfigResolver,
    this.proxyEnvironmentForTest,
    this.defaultConnectTimeout,
    this.idleTimeout = const Duration(seconds: 20),
    this.maxConnectionsPerHost = 4,
    this.defaultUserAgent = kDefaultNetworkUserAgent,
  });

  final CanonicalDirectDialer? directDialer;
  final CanonicalTargetValidator? targetValidator;
  final NetworkProxyConfig? proxyConfig;
  final NetworkProxyConfig Function()? proxyConfigResolver;
  final Map<String, String>? proxyEnvironmentForTest;
  final Duration? defaultConnectTimeout;
  final Duration idleTimeout;
  final int maxConnectionsPerHost;
  final String defaultUserAgent;

  final Map<_PoolKey, Queue<_PooledConn>> _idlePool = {};
  final Set<CanonicalSocketReader> _activeReaders = {};
  int _lastProxyRev = NetworkProxyRuntime.revision;
  bool _closed = false;

  NetworkProxyConfig _effectiveProxy() =>
      proxyConfigResolver?.call() ?? proxyConfig ?? NetworkProxyRuntime.current;

  void _syncProxyRevision() {
    final rev = NetworkProxyRuntime.revision;
    if (rev == _lastProxyRev) return;
    _lastProxyRev = rev;
    _evictAllIdle();
  }

  _Route _resolveRoute(Uri uri, NetworkProxyConfig config) {
    final directive = NetworkProxyRuntime.resolveDartFindProxy(uri, config, environmentOverride: proxyEnvironmentForTest);
    var hp = _kProxyDirectiveRe.firstMatch(directive)?.group(1)?.trim() ?? '';
    if (hp.isEmpty) return const _Route.direct();
    final sep = hp.indexOf('://');
    if (sep != -1) hp = hp.substring(sep + 3);
    final parsed = Uri.tryParse('http://$hp');
    if (parsed == null || parsed.host.trim().isEmpty || !parsed.hasPort) return const _Route.direct();
    final pHost = _stripBrackets(parsed.host.trim());
    String? pAuth;
    if (config.mode == NetworkProxyMode.custom && config.isValid && config.hasAuth &&
        pHost.toLowerCase() == _stripBrackets(config.host.trim()).toLowerCase() && parsed.port == config.port) {
      pAuth = 'Basic ${base64Encode(utf8.encode('${config.username}:${config.password}'))}';
    }
    return _Route(viaProxy: true, proxyHost: pHost, proxyPort: parsed.port, proxyAuth: pAuth);
  }

  Future<ZakoCanonicalHttpResponse> send({
    required String method,
    required Uri uri,
    Map<String, List<String>> headers = const {},
    Stream<Uint8List>? bodyStream,
    int? contentLength,
    Duration? connectTimeout,
    Duration? sendTimeout,
    Duration? receiveTimeout,
    Future<void>? cancelFuture,
    bool followRedirects = true,
    int maxRedirects = 5,
    bool autoDecompress = true,
  }) async {
    if (_closed) throw const HttpException('ZakoCanonicalHttpClient has been closed');
    _syncProxyRevision();

    var cancelled = false;
    CanonicalSocketReader? activeReader;
    ConnectionTask<Socket>? tcpTask;
    ConnectionTask<RawSocket>? rawTask;
    cancelFuture?.then((_) {
      cancelled = true;
      tcpTask?.cancel();
      rawTask?.cancel();
      activeReader?.dispose();
    });

    var currentUri = uri;
    var currentMethod = method.trim().toUpperCase();
    var currentHeaders = <String, List<String>>{
      for (final e in headers.entries) e.key: List<String>.of(e.value),
    };
    var currentBody = bodyStream;
    var currentLen = contentLength;
    final redirects = <CanonicalRedirectRecord>[];
    final effConnect = connectTimeout ?? defaultConnectTimeout;

    for (var hop = 0; hop <= maxRedirects; hop++) {
      if (cancelled) throw const CanonicalRequestCancelledException('Request cancelled');
      final scheme = currentUri.scheme.toLowerCase();
      if (scheme != 'http' && scheme != 'https') throw HttpException('Unsupported HTTP scheme: "$scheme"');
      final route = _resolveRoute(currentUri, _effectiveProxy());
      targetValidator?.call(currentUri, viaProxy: route.viaProxy);

      final resp = await _executeHop(
        method: currentMethod, uri: currentUri, headers: currentHeaders, route: route,
        bodyStream: currentBody, contentLength: currentLen,
        connectTimeout: effConnect, sendTimeout: sendTimeout, receiveTimeout: receiveTimeout,
        autoDecompress: autoDecompress, isCancelled: () => cancelled,
        onActiveReader: (r) => activeReader = r,
        onTcpTask: (t) => tcpTask = t, onRawTask: (t) => rawTask = t,
      );

      final locValues = resp.headers['location'];
      final location = (locValues != null && locValues.isNotEmpty) ? locValues.first.trim() : '';
      if (!followRedirects || !_kRedirectStatuses.contains(resp.statusCode) || location.isEmpty || hop >= maxRedirects) {
        return ZakoCanonicalHttpResponse(
          statusCode: resp.statusCode, reasonPhrase: resp.reasonPhrase, finalUri: currentUri,
          headers: resp.headers, stream: resp.stream, abort: resp.abort,
          redirects: List<CanonicalRedirectRecord>.unmodifiable(redirects),
        );
      }

      await _drainBounded(resp.stream, resp.abort);
      final nextUri = currentUri.resolve(location);
      final nextScheme = nextUri.scheme.toLowerCase();
      if (nextScheme != 'http' && nextScheme != 'https') {
        throw HttpException('Blocked redirect to non-HTTP scheme: "$nextScheme"');
      }
      if (!_isSameOrigin(currentUri, nextUri)) {
        currentHeaders.removeWhere((k, _) => k.toLowerCase() == 'cookie' || k.toLowerCase() == 'authorization');
      }
      if (scheme == 'https' && nextScheme == 'http') {
        currentHeaders.removeWhere((k, _) => k.toLowerCase() == 'referer');
      }
      if (resp.statusCode == 303 || ((resp.statusCode == 301 || resp.statusCode == 302) && currentMethod == 'POST')) {
        currentMethod = 'GET';
        currentBody = null;
        currentLen = null;
        currentHeaders.removeWhere((k, _) => k.toLowerCase() == 'content-type' || k.toLowerCase() == 'content-length');
      }
      redirects.add(CanonicalRedirectRecord(statusCode: resp.statusCode, method: currentMethod, location: nextUri));
      currentUri = nextUri;
    }
    throw HttpException('Too many redirects (>$maxRedirects)');
  }

  Future<ZakoCanonicalHttpResponse> _executeHop({
    required String method, required Uri uri, required Map<String, List<String>> headers,
    required _Route route, required Stream<Uint8List>? bodyStream, required int? contentLength,
    required Duration? connectTimeout, required Duration? sendTimeout, required Duration? receiveTimeout,
    required bool autoDecompress, required bool Function() isCancelled,
    required void Function(CanonicalSocketReader? reader) onActiveReader,
    required void Function(ConnectionTask<Socket>? task) onTcpTask,
    required void Function(ConnectionTask<RawSocket>? task) onRawTask,
  }) async {
    final isHttps = uri.scheme.toLowerCase() == 'https';
    final port = uri.hasPort ? uri.port : (isHttps ? 443 : 80);
    final key = _PoolKey(_lastProxyRev, route.viaProxy, route.proxyHost.toLowerCase(), route.proxyPort, isHttps ? 'https' : 'http', uri.host.toLowerCase(), port);
    final canRetryStale = (method == 'GET' || method == 'HEAD') && bodyStream == null;

    for (var attempt = 0; attempt < 2; attempt++) {
      if (isCancelled()) throw const CanonicalRequestCancelledException('Request cancelled');
      var pooled = _checkout(key);
      final fromPool = pooled != null;
      pooled ??= await _dial(key, uri, isHttps, port, route, connectTimeout, isCancelled, onTcpTask, onRawTask);
      final reader = pooled.reader;
      _activeReaders.add(reader);
      onActiveReader(reader);
      var handedToBody = false;
      try {
        final useChunked = bodyStream != null && contentLength == null;
        final zeroLen = bodyStream == null && contentLength == null && (method == 'POST' || method == 'PUT' || method == 'PATCH');
        final headBytes = encodeHttp11RequestHead(
          method: method, uri: uri, headers: headers, defaultUserAgent: defaultUserAgent,
          keepAlive: !_closed, absoluteForm: route.viaProxy && !isHttps,
          proxyAuthorization: (route.viaProxy && !isHttps) ? route.proxyAuth : null,
          contentLength: useChunked ? null : (contentLength ?? (zeroLen ? 0 : null)),
          chunkedBody: useChunked,
        );
        reader.transport.writeBytes(headBytes);
        await _withTimeout(reader.transport.flush(), sendTimeout, 'send');
        if (bodyStream != null) await _writeBody(reader.transport, bodyStream, useChunked, sendTimeout, isCancelled);
        if (isCancelled()) throw const CanonicalRequestCancelledException('Request cancelled');
        final parsed = await _withTimeout(readHttpResponseHead(reader), receiveTimeout, 'receive');
        if (isCancelled()) throw const CanonicalRequestCancelledException('Request cancelled');

        var released = false;
        void release(bool reusable) {
          if (released) return;
          released = true;
          _activeReaders.remove(reader);
          onActiveReader(null);
          (reusable && !_closed && !reader.isClosed && !reader.hasBuffered) ? _checkin(pooled!) : reader.dispose();
        }

        final body = createResponseBodyStream(
          reader: reader, head: parsed, method: method, autoDecompress: autoDecompress,
          receiveTimeout: receiveTimeout, onComplete: release,
        );
        handedToBody = true;
        return ZakoCanonicalHttpResponse(
          statusCode: parsed.statusCode, reasonPhrase: parsed.reasonPhrase, finalUri: uri,
          headers: body.effectiveHeaders, stream: body.stream, abort: () => release(false),
        );
      } catch (e) {
        if (!handedToBody) {
          _activeReaders.remove(reader);
          onActiveReader(null);
          reader.dispose();
        }
        final isStaleIo = e is HttpException || e is SocketException;
        if (fromPool && canRetryStale && attempt == 0 && !isCancelled() && isStaleIo) {
          _evictKey(key);
          continue;
        }
        rethrow;
      }
    }
    throw const HttpException('Unexpected retry exhaustion');
  }

  Future<_PooledConn> _dial(
    _PoolKey key, Uri uri, bool isHttps, int port, _Route route,
    Duration? connectTimeout, bool Function() isCancelled,
    void Function(ConnectionTask<Socket>? task) onTcpTask,
    void Function(ConnectionTask<RawSocket>? task) onRawTask,
  ) async {
    if (route.viaProxy && isHttps) {
      final reader = await openHttpsConnectTunnel(
        proxyHost: route.proxyHost, proxyPort: route.proxyPort, targetHost: uri.host,
        connectRequestBytes: encodeConnectRequestHead(targetHost: uri.host, targetPort: port, proxyAuthorization: route.proxyAuth),
        connectTimeout: connectTimeout, isCancelled: isCancelled, onRawTask: onRawTask,
        withTimeout: <T>(f, t) => _withTimeout(f, t, 'connect'),
        cancelledError: () => const CanonicalRequestCancelledException('Request cancelled'),
      );
      return _PooledConn(key, reader);
    }
    final useCustomDirect = !route.viaProxy && directDialer != null;
    final task = await _withTimeout(
      route.viaProxy
          ? Socket.startConnect(route.proxyHost, route.proxyPort)
          : (useCustomDirect ? directDialer!(uri) : Socket.startConnect(uri.host, port)),
      connectTimeout, 'connect',
    );
    onTcpTask(task);
    try {
      var socket = await _withTimeout(task.socket, connectTimeout, 'connect');
      if (isCancelled()) {
        socket.destroy();
        throw const CanonicalRequestCancelledException('Request cancelled');
      }
      if (!route.viaProxy && !useCustomDirect && isHttps) {
        socket = await _withTimeout(SecureSocket.secure(socket, host: uri.host), connectTimeout, 'connect');
      }
      return _PooledConn(key, CanonicalSocketReader(IoSocketByteTransport(socket)));
    } catch (_) {
      task.cancel();
      rethrow;
    } finally {
      onTcpTask(null);
    }
  }

  Future<void> _writeBody(CanonicalByteTransport transport, Stream<Uint8List> body, bool chunked, Duration? timeout, bool Function() isCancelled) async {
    await for (final chunk in body) {
      if (isCancelled()) throw const CanonicalRequestCancelledException('Request cancelled');
      if (chunk.isEmpty) continue;
      if (chunked) {
        transport
          ..writeBytes(Uint8List.fromList(ascii.encode('${chunk.length.toRadixString(16)}\r\n')))
          ..writeBytes(chunk)
          ..writeBytes(Uint8List.fromList(const [0x0D, 0x0A]));
      } else {
        transport.writeBytes(chunk);
      }
      await _withTimeout(transport.flush(), timeout, 'send');
    }
    if (chunked) {
      transport.writeBytes(Uint8List.fromList(const [0x30, 0x0D, 0x0A, 0x0D, 0x0A]));
      await _withTimeout(transport.flush(), timeout, 'send');
    }
  }

  _PooledConn? _checkout(_PoolKey key) {
    final queue = _idlePool[key];
    if (queue == null) return null;
    while (queue.isNotEmpty) {
      final entry = queue.removeLast()..idleTimer?.cancel();
      entry.idleTimer = null;
      entry.reader.clearIdleCallback();
      if (!entry.reader.isClosed && !entry.reader.hasBuffered) {
        if (queue.isEmpty) _idlePool.remove(key);
        return entry;
      }
      entry.reader.dispose();
    }
    _idlePool.remove(key);
    return null;
  }

  void _checkin(_PooledConn entry) {
    if (_closed || maxConnectionsPerHost <= 0 || idleTimeout <= Duration.zero) {
      entry.reader.dispose();
      return;
    }
    final queue = _idlePool.putIfAbsent(entry.key, Queue<_PooledConn>.new);
    if (queue.length >= maxConnectionsPerHost) {
      final oldest = queue.removeFirst()..idleTimer?.cancel();
      oldest.reader.dispose();
    }
    entry.reader.setIdleCallback(() => _removeIdle(entry));
    entry.idleTimer = Timer(idleTimeout, () => _removeIdle(entry));
    queue.addLast(entry);
  }

  void _removeIdle(_PooledConn entry) {
    entry.idleTimer?.cancel();
    entry.idleTimer = null;
    final queue = _idlePool[entry.key];
    queue?.remove(entry);
    if (queue != null && queue.isEmpty) _idlePool.remove(entry.key);
    entry.reader.dispose();
  }

  void _evictKey(_PoolKey key) {
    final queue = _idlePool.remove(key);
    if (queue == null) return;
    for (final e in queue) {
      e.idleTimer?.cancel();
      e.reader.dispose();
    }
  }

  void _evictAllIdle() {
    for (final key in _idlePool.keys.toList()) {
      _evictKey(key);
    }
  }

  void close({bool force = false}) {
    if (_closed && !force) return;
    _closed = true;
    _evictAllIdle();
    if (force) {
      for (final r in _activeReaders.toList()) {
        r.dispose();
      }
      _activeReaders.clear();
    }
  }

  static Future<T> _withTimeout<T>(Future<T> future, Duration? timeout, String phase) =>
      timeout == null
          ? future
          : future.timeout(
              timeout,
              onTimeout: () => throw switch (phase) {
                'connect' => CanonicalConnectTimeoutException('HTTP connection timed out', timeout),
                'send' => CanonicalSendTimeoutException('HTTP send timed out', timeout),
                _ => CanonicalReceiveTimeoutException('HTTP receive timed out', timeout),
              },
            );

  static Future<void> _drainBounded(Stream<Uint8List> stream, void Function() abort) async {
    var total = 0;
    final sub = stream.listen((_) {}, onError: (_) {});
    final done = Completer<void>();
    sub
      ..onData((c) {
        total += c.length;
        if (total > _kMaxRedirectDrainBytes) {
          abort();
          unawaited(sub.cancel());
          if (!done.isCompleted) done.complete();
        }
      })
      ..onError((_) { if (!done.isCompleted) done.complete(); })
      ..onDone(() { if (!done.isCompleted) done.complete(); });
    await done.future.timeout(const Duration(seconds: 2), onTimeout: () {
      abort();
      unawaited(sub.cancel());
    });
  }

  static bool _isSameOrigin(Uri a, Uri b) {
    final pA = a.hasPort ? a.port : (a.scheme.toLowerCase() == 'https' ? 443 : 80);
    final pB = b.hasPort ? b.port : (b.scheme.toLowerCase() == 'https' ? 443 : 80);
    return a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
        a.host.toLowerCase() == b.host.toLowerCase() &&
        pA == pB;
  }

  static String _stripBrackets(String host) =>
      (host.startsWith('[') && host.endsWith(']') && host.length >= 2) ? host.substring(1, host.length - 1) : host;
}
