import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'network_proxy_config.dart';

/// Default mobile-compatible User-Agent header shared across network clients.
const String kDefaultNetworkUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Mobile) Chrome/120.0.0.0';

/// Returns `true` when [url] is a valid non-empty HTTP or HTTPS URL.
bool isHttpUrl(String? url) {
  if (url == null) return false;
  final normalized = url.trim().toLowerCase();
  return normalized.startsWith('http://') || normalized.startsWith('https://');
}

final RegExp _kDirectMediaExtRe = RegExp(
  r'\.(?:m3u8|mp4|webm|mkv|ts)(?:$|[?#&])',
  caseSensitive: false,
);

/// Returns `true` when [url] already points to a direct media stream/file.
bool isDirectMediaUrl(String url) {
  final trimmed = url.trim();
  if (!isHttpUrl(trimmed)) return false;
  final uri = Uri.tryParse(trimmed);
  return _kDirectMediaExtRe.hasMatch(
    uri != null ? '${uri.path}?${uri.query}' : trimmed,
  );
}

/// Dedicated Dio client instances tuned for API, speed-test, download, and cover traffic.
class NetworkClientBundle {
  NetworkClientBundle({
    Dio? apiDio,
    Dio? speedTestDio,
    Dio? downloadDio,
    Dio? coverDio,
  }) : apiDio =
           apiDio ??
           _createDio(
             connectTimeout: const Duration(seconds: 10),
             receiveTimeout: const Duration(seconds: 15),
             sendTimeout: const Duration(seconds: 10),
           ),
       speedTestDio =
           speedTestDio ??
           _createDio(
             connectTimeout: const Duration(seconds: 5),
             receiveTimeout: const Duration(seconds: 6),
             sendTimeout: const Duration(seconds: 5),
           ),
       downloadDio =
           downloadDio ??
           _createDio(
             connectTimeout: const Duration(seconds: 20),
             receiveTimeout: const Duration(seconds: 45),
             sendTimeout: const Duration(seconds: 15),
           ),
       coverDio =
           coverDio ??
           _createDio(
             connectTimeout: const Duration(seconds: 8),
             receiveTimeout: const Duration(seconds: 15),
             sendTimeout: const Duration(seconds: 8),
           );

  final Dio apiDio;
  final Dio speedTestDio;
  final Dio downloadDio;
  final Dio coverDio;

  static Dio _createDio({
    required Duration connectTimeout,
    required Duration receiveTimeout,
    required Duration sendTimeout,
  }) {
    final dio = Dio(
      BaseOptions(
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
        sendTimeout: sendTimeout,
        headers: const {'User-Agent': kDefaultNetworkUserAgent},
        followRedirects: true,
        maxRedirects: 5,
        validateStatus: (status) => status != null && status < 500,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient()..idleTimeout = const Duration(seconds: 5);
        NetworkProxyRuntime.configureHttpClientProxy(client);
        return client;
      },
    );
    return dio;
  }

  void close({bool force = false}) {
    apiDio.close(force: force);
    speedTestDio.close(force: force);
    downloadDio.close(force: force);
    coverDio.close(force: force);
  }
}

/// Lazily creates and disposes the shared [NetworkClientBundle].
final networkClientsProvider = Provider<NetworkClientBundle>((ref) {
  final bundle = NetworkClientBundle();
  ref.onDispose(bundle.close);
  return bundle;
});

/// Opaque request cancellation token exported to upper layers without exposing Dio.
typedef RequestCancelToken = CancelToken;

/// Creates a standard cancelled-request error compatible with `VideoDataSource` callers.
Object createRequestCancelledError({String path = '', Object? reason}) =>
    DioException.requestCancelled(
      requestOptions: RequestOptions(path: path),
      reason: reason,
    );

/// Creates a standard network receive/connection timeout error so callers and
/// sandbox circuit breakers recognize it as a transient network fault.
Object createNetworkTimeoutError({
  String path = '',
  required Duration timeout,
  String message = 'HTTP 响应读取超时',
}) =>
    DioException.receiveTimeout(
      timeout: timeout,
      requestOptions: RequestOptions(path: path),
      error: message,
    );

/// Returns `true` when [error] represents a cancelled network request.
bool isRequestCancelledError(Object error) =>
    error is DioException && CancelToken.isCancel(error);

/// Returns `true` when [error] is an HTTP 429 rate-limit failure.
bool isRateLimitedError(Object error) =>
    error is DioException && error.response?.statusCode == 429;

/// Returns `true` when [error] is a connection/send/receive timeout failure.
bool isNetworkTimeoutError(Object error) =>
    error is DioException &&
    switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout => true,
      _ => false,
    };

/// Returns `true` when [error] is a low-level network request failure.
bool isNetworkRequestError(Object error) => error is DioException;
