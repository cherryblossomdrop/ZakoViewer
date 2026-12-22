import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'canonical_http_client.dart';
import 'canonical_http_transport.dart';
import 'network_client_provider.dart';
import 'network_proxy_config.dart';

/// Dio [HttpClientAdapter] backed by the pure-Dart RFC 9112 compliant
/// [ZakoCanonicalHttpClient] (`Host:` strictly on line #1, Title-Case headers).
class ZakoCanonicalHttpAdapter implements HttpClientAdapter {
  ZakoCanonicalHttpAdapter({
    ZakoCanonicalHttpClient? client,
    CanonicalDirectDialer? directDialer,
    CanonicalTargetValidator? targetValidator,
    NetworkProxyConfig? proxyConfig,
    NetworkProxyConfig Function()? proxyConfigResolver,
    Map<String, String>? proxyEnvironmentForTest,
    Duration? defaultConnectTimeout,
    Duration idleTimeout = const Duration(seconds: 20),
    int maxConnectionsPerHost = 4,
    String defaultUserAgent = kDefaultNetworkUserAgent,
  }) : _client =
           client ??
           ZakoCanonicalHttpClient(
             directDialer: directDialer,
             targetValidator: targetValidator,
             proxyConfig: proxyConfig,
             proxyConfigResolver: proxyConfigResolver,
             proxyEnvironmentForTest: proxyEnvironmentForTest,
             defaultConnectTimeout: defaultConnectTimeout,
             idleTimeout: idleTimeout,
             maxConnectionsPerHost: maxConnectionsPerHost,
             defaultUserAgent: defaultUserAgent,
           );

  final ZakoCanonicalHttpClient _client;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final headers = <String, List<String>>{};
    int? contentLength;
    options.headers.forEach((key, value) {
      if (value == null) return;
      final lower = key.trim().toLowerCase();
      final values = value is List
          ? value.where((e) => e != null).map((e) => e.toString()).toList()
          : <String>[value.toString()];
      if (values.isEmpty) return;
      if (lower == 'content-length') {
        contentLength = int.tryParse(values.first.trim());
        return;
      }
      headers[key] = values;
    });

    try {
      final resp = await _client.send(
        method: options.method,
        uri: options.uri,
        headers: headers,
        bodyStream: requestStream,
        contentLength: contentLength,
        connectTimeout: options.connectTimeout,
        sendTimeout: options.sendTimeout,
        receiveTimeout: options.receiveTimeout,
        cancelFuture: cancelFuture,
        followRedirects: options.followRedirects,
        maxRedirects: options.maxRedirects,
      );
      return ResponseBody(
        resp.stream,
        resp.statusCode,
        headers: resp.headers,
        statusMessage: resp.reasonPhrase.isEmpty ? null : resp.reasonPhrase,
        isRedirect: resp.redirects.isNotEmpty,
        redirects: [
          for (final r in resp.redirects)
            RedirectRecord(r.statusCode, r.method, r.location),
        ],
      );
    } on CanonicalConnectTimeoutException catch (e) {
      throw DioException.connectionTimeout(
        timeout: e.timeout ?? options.connectTimeout ?? Duration.zero,
        requestOptions: options,
        error: e,
      );
    } on CanonicalSendTimeoutException catch (e) {
      throw DioException.sendTimeout(
        timeout: e.timeout ?? options.sendTimeout ?? Duration.zero,
        requestOptions: options,
      );
    } on CanonicalReceiveTimeoutException catch (e) {
      throw DioException.receiveTimeout(
        timeout: e.timeout ?? options.receiveTimeout ?? Duration.zero,
        requestOptions: options,
        error: e,
      );
    } on CanonicalRequestCancelledException catch (e) {
      throw DioException.requestCancelled(
        requestOptions: options,
        reason: e.message,
      );
    } on TimeoutException catch (e) {
      throw DioException.receiveTimeout(
        timeout: options.receiveTimeout ?? e.duration ?? Duration.zero,
        requestOptions: options,
        error: e,
      );
    } on HandshakeException catch (e) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: e.message,
        error: e,
      );
    } on TlsException catch (e) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: e.message,
        error: e,
      );
    } on SocketException catch (e) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: e.message,
        error: e,
      );
    } on HttpException catch (e) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: e.message,
        error: e,
      );
    }
  }

  @override
  void close({bool force = false}) => _client.close(force: force);
}
