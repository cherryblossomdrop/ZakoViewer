import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'hls_playlist_rewriter.dart';
import 'http_byte_range.dart';
import 'player_security_guard.dart';

export 'hls_playlist_rewriter.dart'
    show
        HlsProxyAsset,
        HlsProxyAssetKind,
        HlsProxySessionState,
        hasAntiHotlinkHeaders,
        hlsAssetExtension,
        isHlsStreamUrl,
        kMaxSpoofedTsPreambleScanBytes,
        rewriteHlsPlaylistForProxy,
        shouldEnableHlsProxy,
        stripSpoofedTsPreamble;
export 'http_byte_range.dart'
    show HttpByteRangeResult, parseHttpByteRange, parseRequestedRangeStart;

/// Callback invoked whenever an HLS proxy segment fetch finishes with an HTTP status.
typedef ProxySegmentStatusListener =
    void Function(int statusCode, int consecutive403Count);

const int _kMaxBufferedSegmentBytes = 16 * 1024 * 1024;
const Duration _kHlsUpstreamIdleTimeout = Duration(seconds: 15);
const int _kMaxHlsUpstreamAttempts = 2;

void _applyAssetContentType(
  HttpResponse response,
  HlsProxyAsset asset,
  Response<ResponseBody> upstream,
) {
  final upstreamType = upstream.headers.value(HttpHeaders.contentTypeHeader);
  if (asset.kind == HlsProxyAssetKind.segment) {
    response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp2t');
  } else if (upstreamType != null && upstreamType.trim().isNotEmpty) {
    response.headers.set(HttpHeaders.contentTypeHeader, upstreamType);
  }
}

class _UpstreamTruncatedException implements Exception {
  const _UpstreamTruncatedException(this.received, this.expected);
  final int received;
  final int expected;
  @override
  String toString() => 'Upstream truncated ($received/$expected bytes)';
}

bool _isRetryableUpstreamError(Object error, CancelToken cancelToken) {
  if (cancelToken.isCancelled) return false;
  if (error is _UpstreamTruncatedException ||
      error is TimeoutException ||
      error is SocketException ||
      error is HttpException) {
    return true;
  }
  return error is DioException && !CancelToken.isCancel(error);
}

/// Relays one upstream HLS playlist, key, init map, or media segment request
/// through [dio] while forwarding custom headers, enforcing exact `Content-Length`
/// and RFC 7233 `Range` semantics, and stripping spoofed TS preambles.
Future<void> serveHlsProxyAsset({
  required Dio dio,
  required HttpRequest request,
  required HttpResponse response,
  required HlsProxyAsset asset,
  required Map<String, String> headers,
  required bool allowLoopbackForTest,
  required CancelToken cancelToken,
  required String Function(HlsProxyAsset child) registerAsset,
  required void Function(int bytes) onBytesRelayed,
  required void Function(
    int statusCode,
    String url, {
    Headers? responseHeaders,
    Map<String, String> requestHeaders,
    String? bodyPreview,
  })
  onNon2xx,
  bool Function(int statusCode)? shouldReadErrorBody,
  required void Function() on2xxSegment,
  required void Function(int strippedBytes) onTsPreambleStripped,
  required void Function(ZakoLogLevel level, String message) onLog,
  required Future<void> Function(HttpResponse response) safeClose,
  required Future<void> Function(HttpResponse response) abortResponse,
}) async {
  final isPlaylist = asset.kind == HlsProxyAssetKind.playlist;
  final method = request.method.toUpperCase();
  final rangeHeader = isPlaylist ? null : request.headers.value(HttpHeaders.rangeHeader)?.trim();
  final hasRange = rangeHeader != null && rangeHeader.isNotEmpty;
  final shouldStripPreamble =
      asset.kind == HlsProxyAssetKind.segment && !asset.encrypted && !asset.hasInitMap;
  final forwardRange = !isPlaylist && hasRange && !shouldStripPreamble;
  final outHeaders = <String, String>{
    'User-Agent': kDefaultNetworkUserAgent,
    ...headers,
    if (forwardRange) HttpHeaders.rangeHeader: rangeHeader,
  };
  var clientDisconnected = false, completed = false, headersSent = false;
  unawaited(
    response.done.then(
      (_) {
        if (!completed) {
          clientDisconnected = true;
          if (!cancelToken.isCancelled) cancelToken.cancel('Client closed HLS response');
        }
      },
      onError: (_) {
        clientDisconnected = true;
        if (!cancelToken.isCancelled) cancelToken.cancel('Client HLS socket error');
      },
    ),
  );

  for (var attempt = 0; attempt < _kMaxHlsUpstreamAttempts; attempt++) {
    if (clientDisconnected || cancelToken.isCancelled) return;
    try {
      final result = await PlayerSecurityGuard.openGuardedStreamWithFinalUrl(
        dio: dio,
        method: (isPlaylist || shouldStripPreamble) && method == 'HEAD' ? 'GET' : method,
        url: asset.url,
        headers: outHeaders,
        cancelToken: cancelToken,
        allowLoopbackForTest: allowLoopbackForTest,
      );
      final upstream = result.response;
      final status = upstream.statusCode ?? HttpStatus.badGateway;
      if (status == HttpStatus.requestedRangeNotSatisfiable) {
        final upstreamCr = upstream.headers.value(HttpHeaders.contentRangeHeader);
        await upstream.data?.stream.drain<void>().catchError((_) {});
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          (upstreamCr != null && upstreamCr.trim().isNotEmpty) ? upstreamCr.trim() : 'bytes */0',
        );
        response.contentLength = 0;
        completed = true;
        await safeClose(response);
        return;
      }
      if (status < 200 || status >= 300) {
        final readBody = shouldReadErrorBody?.call(status) ?? true;
        final bodyPreview = readBody
            ? await HttpDiagnosticFormatter.readBodyPreviewFromStream(
                upstream.data?.stream,
                contentType: upstream.headers.value(HttpHeaders.contentTypeHeader),
                declaredByteLength: int.tryParse(
                  upstream.headers.value(HttpHeaders.contentLengthHeader) ?? '',
                ),
              )
            : '';
        if (!readBody) {
          await upstream.data?.stream.drain<void>().catchError((_) {});
        }
        onNon2xx(
          status,
          asset.url,
          responseHeaders: upstream.headers,
          requestHeaders: outHeaders,
          bodyPreview: bodyPreview,
        );
        response.statusCode = status;
        completed = true;
        await safeClose(response);
        return;
      }
      final expectedLen = expectedUpstreamBodyLength(upstream, status);
      if (isPlaylist) {
        final buf = await _readUpstreamBody(upstream.data, expectedLen, cancelToken);
        final rewritten = rewriteHlsPlaylistForProxy(
          content: utf8.decode(buf.takeBytes(), allowMalformed: true),
          baseUri: result.finalUrl,
          allowLoopbackForTest: allowLoopbackForTest,
          registerAsset: registerAsset,
        );
        final encoded = utf8.encode(rewritten);
        response.statusCode = HttpStatus.ok;
        response.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/vnd.apple.mpegurl; charset=utf-8',
        );
        response.contentLength = encoded.length;
        headersSent = true;
        if (method != 'HEAD') {
          response.add(encoded);
          onBytesRelayed(encoded.length);
        }
        completed = true;
        await safeClose(response);
        return;
      }

      on2xxSegment();
      _applyAssetContentType(response, asset, upstream);
      if (method == 'HEAD' && !shouldStripPreamble) {
        response.statusCode = status;
        final cr = upstream.headers.value(HttpHeaders.contentRangeHeader);
        if (cr != null && cr.trim().isNotEmpty) {
          response.headers.set(HttpHeaders.contentRangeHeader, cr.trim());
        }
        if (expectedLen != null) {
          response.contentLength = expectedLen;
        } else {
          response.contentLength = -1;
          response.headers.chunkedTransferEncoding = true;
        }
        if (!cancelToken.isCancelled) cancelToken.cancel('HEAD satisfied');
        headersSent = true;
        completed = true;
        await safeClose(response);
        return;
      }

      if (!shouldStripPreamble && hasRange && status == HttpStatus.ok && expectedLen != null) {
        final check = parseHttpByteRange(rangeHeader, expectedLen);
        if (check != null && !check.isSatisfiable) {
          if (!cancelToken.isCancelled) cancelToken.cancel('Range not satisfiable');
          await sendRangeNotSatisfiable(response, expectedLen, safeClose);
          completed = true;
          return;
        }
      }

      final body = upstream.data;
      final buffered = BytesBuilder(copy: false);
      var overflowed = false;
      var totalRead = 0;
      if (body != null) {
        final iter = StreamIterator<Uint8List>(body.stream);
        try {
          while (await iter.moveNext().timeout(_kHlsUpstreamIdleTimeout)) {
            if (clientDisconnected || cancelToken.isCancelled) return;
            final chunk = iter.current;
            totalRead += chunk.length;
            if (!overflowed) {
              buffered.add(chunk);
              if (buffered.length <= _kMaxBufferedSegmentBytes) continue;
              overflowed = true;
              final prefix = buffered.takeBytes();
              final ok = await _streamOverflowHlsAsset(
                response: response,
                prefix: prefix,
                iter: iter,
                status: status,
                upstream: upstream,
                method: method,
                hasRange: hasRange,
                rangeHeader: rangeHeader,
                shouldStripPreamble: shouldStripPreamble,
                expectedLen: expectedLen,
                initialRead: totalRead,
                cancelToken: cancelToken,
                isDisconnected: () => clientDisconnected,
                onTsPreambleStripped: onTsPreambleStripped,
                onBytesRelayed: onBytesRelayed,
                onHeadersSent: () => headersSent = true,
                safeClose: safeClose,
                abortResponse: abortResponse,
              );
              completed = ok;
              return;
            }
          }
        } finally {
          await iter.cancel();
        }
      }
      if (clientDisconnected || cancelToken.isCancelled) return;
      if (expectedLen != null && totalRead < expectedLen) {
        throw _UpstreamTruncatedException(totalRead, expectedLen);
      }

      var payload = buffered.takeBytes();
      if (shouldStripPreamble) {
        final stripped = stripSpoofedTsPreamble(payload);
        if (stripped.strippedBytes > 0) onTsPreambleStripped(stripped.strippedBytes);
        payload = stripped.bytes;
      }
      headersSent = true;
      if (!shouldStripPreamble && status == HttpStatus.partialContent) {
        final cr = upstream.headers.value(HttpHeaders.contentRangeHeader);
        response.statusCode = HttpStatus.partialContent;
        if (cr != null && cr.trim().isNotEmpty) {
          response.headers.set(HttpHeaders.contentRangeHeader, cr.trim());
        }
        response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        response.contentLength = payload.length;
        if (method != 'HEAD') {
          response.add(payload);
          onBytesRelayed(payload.length);
        }
        completed = true;
        await safeClose(response);
        return;
      }
      await writeExactAssetResponse(
        response: response,
        bytes: payload,
        method: method,
        rangeHeader: rangeHeader,
        onBytesRelayed: onBytesRelayed,
        safeClose: safeClose,
      );
      completed = true;
      return;
    } on JsSecurityViolationException catch (e) {
      onLog(ZakoLogLevel.warn, 'HLS proxy blocked unsafe upstream: ${e.message}');
      if (headersSent) {
        await abortResponse(response);
      } else {
        response.statusCode = HttpStatus.forbidden;
        completed = true;
        await safeClose(response);
      }
      return;
    } catch (e) {
      if (clientDisconnected || (e is DioException && CancelToken.isCancel(e))) return;
      if (!headersSent &&
          attempt + 1 < _kMaxHlsUpstreamAttempts &&
          _isRetryableUpstreamError(e, cancelToken)) {
        onLog(ZakoLogLevel.warn, 'HLS proxy retrying upstream (${attempt + 1}): $e');
        await Future<void>.delayed(const Duration(milliseconds: 150));
        continue;
      }
      onLog(ZakoLogLevel.warn, 'HLS proxy upstream error: $e');
      if (headersSent) {
        await abortResponse(response);
      } else {
        response.statusCode = HttpStatus.badGateway;
        completed = true;
        await safeClose(response);
      }
      return;
    }
  }
}

Future<BytesBuilder> _readUpstreamBody(
  ResponseBody? body,
  int? expectedLen,
  CancelToken cancelToken,
) async {
  final out = BytesBuilder(copy: false);
  var total = 0;
  if (body != null) {
    final iter = StreamIterator<Uint8List>(body.stream);
    try {
      while (await iter.moveNext().timeout(_kHlsUpstreamIdleTimeout)) {
        if (cancelToken.isCancelled) break;
        final chunk = iter.current;
        total += chunk.length;
        out.add(chunk);
      }
    } finally {
      await iter.cancel();
    }
  }
  if (!cancelToken.isCancelled && expectedLen != null && total < expectedLen) {
    throw _UpstreamTruncatedException(total, expectedLen);
  }
  return out;
}

Future<bool> _streamOverflowHlsAsset({
  required HttpResponse response,
  required Uint8List prefix,
  required StreamIterator<Uint8List> iter,
  required int status,
  required Response<ResponseBody> upstream,
  required String method,
  required bool hasRange,
  required String? rangeHeader,
  required bool shouldStripPreamble,
  required int? expectedLen,
  required int initialRead,
  required CancelToken cancelToken,
  required bool Function() isDisconnected,
  required void Function(int strippedBytes) onTsPreambleStripped,
  required void Function(int bytes) onBytesRelayed,
  required void Function() onHeadersSent,
  required Future<void> Function(HttpResponse response) safeClose,
  required Future<void> Function(HttpResponse response) abortResponse,
}) async {
  var totalRead = initialRead;
  var head = prefix;
  if (shouldStripPreamble) {
    final stripped = stripSpoofedTsPreamble(head);
    if (stripped.strippedBytes > 0) onTsPreambleStripped(stripped.strippedBytes);
    head = stripped.bytes;
  }
  final needSkip = hasRange && status == HttpStatus.ok;
  var toSkip = needSkip ? (parseRequestedRangeStart(rangeHeader) ?? 0) : 0;
  if (needSkip && toSkip > 0) {
    var skipped = 0;
    if (head.length > toSkip) {
      head = Uint8List.sublistView(head, toSkip);
      toSkip = 0;
    } else {
      skipped += head.length;
      toSkip -= head.length;
      head = Uint8List(0);
      while (toSkip > 0) {
        if (!await iter.moveNext().timeout(_kHlsUpstreamIdleTimeout)) {
          await sendRangeNotSatisfiable(response, skipped, safeClose);
          return true;
        }
        if (isDisconnected() || cancelToken.isCancelled) return false;
        final c = iter.current;
        totalRead += c.length;
        if (c.length > toSkip) {
          head = Uint8List.sublistView(c, toSkip);
          toSkip = 0;
        } else {
          skipped += c.length;
          toSkip -= c.length;
        }
      }
    }
    response.statusCode = HttpStatus.partialContent;
  } else {
    response.statusCode = status;
    final cr = upstream.headers.value(HttpHeaders.contentRangeHeader);
    if (status == HttpStatus.partialContent && cr != null && cr.trim().isNotEmpty) {
      response.headers.set(HttpHeaders.contentRangeHeader, cr.trim());
    }
  }
  response.contentLength = -1;
  response.headers.chunkedTransferEncoding = true;
  onHeadersSent();
  if (method != 'HEAD' && head.isNotEmpty) {
    response.add(head);
    onBytesRelayed(head.length);
  }
  while (await iter.moveNext().timeout(_kHlsUpstreamIdleTimeout)) {
    if (isDisconnected() || cancelToken.isCancelled) return false;
    final chunk = iter.current;
    totalRead += chunk.length;
    if (method != 'HEAD') {
      response.add(chunk);
      onBytesRelayed(chunk.length);
    }
  }
  if (isDisconnected() || cancelToken.isCancelled) return false;
  if (expectedLen != null && totalRead < expectedLen) {
    await abortResponse(response);
    return false;
  }
  await safeClose(response);
  return true;
}
