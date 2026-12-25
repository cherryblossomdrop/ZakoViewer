import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'hls_playlist_rewriter.dart';
import 'http_byte_range.dart';
import 'player_security_guard.dart';

/// Mutable per-session state for one registered local proxy session.
class ProxyStreamSession {
  ProxyStreamSession({
    required this.videoId,
    required this.token,
    required this.cdnUrls,
    required this.headers,
    required this.isHls,
  });

  final String videoId;
  final String token;
  final List<String> cdnUrls;
  final Map<String, String> headers;
  final bool isHls;
  final HlsProxySessionState hls = HlsProxySessionState();
  int requests = 0,
      non2xxCount = 0,
      consecutive403Count = 0,
      bytesRelayed = 0,
      tsPreambleStrippedCount = 0;
}

/// Relays one direct (non-HLS) stream request through [session]'s CDN nodes
/// with failover, preserving exact HTTP Range semantics: upstream `206`/`416`
/// pass through, a `200` answer to a Range request is sliced locally (or
/// skipped into when the length is unknown, answering `416` at EOF), and a
/// truncated upstream body aborts the downstream socket instead of closing
/// cleanly under a declared `Content-Length`.
Future<void> proxyStreamWithFailover({
  required Dio Function() client,
  required HttpRequest request,
  required HttpResponse response,
  required ProxyStreamSession session,
  required bool allowLoopbackForTest,
  required bool Function() isDisposed,
  required bool Function() sessionStillRegistered,
  required void Function(CancelToken token) trackToken,
  required void Function(CancelToken token) untrackToken,
  required void Function(ZakoLogLevel level, String message) log,
  required void Function(String message) logRateLimitedWarn,
  required Future<void> Function(HttpResponse response) safeClose,
  required Future<void> Function(HttpResponse response) abortResponse,
}) async {
  final method = request.method.toUpperCase();
  final rangeHeader = request.headers.value(HttpHeaders.rangeHeader)?.trim();
  final hasRange = rangeHeader != null && rangeHeader.isNotEmpty;
  final baseHeaders = <String, String>{
    'User-Agent': kDefaultNetworkUserAgent,
    ...session.headers,
    if (hasRange) HttpHeaders.rangeHeader: rangeHeader,
  };
  var clientDisconnected = false, completed = false, headersSent = false, securityBlocked = false;
  CancelToken? activeToken;
  unawaited(
    response.done.then(
      (_) {
        if (!completed) {
          clientDisconnected = true;
          activeToken?.cancel('Downstream client closed connection');
        }
      },
      onError: (_) {
        clientDisconnected = true;
        activeToken?.cancel('Downstream client socket error');
      },
    ),
  );
  session.requests++;
  for (var i = 0; i < session.cdnUrls.length; i++) {
    if (clientDisconnected || isDisposed() || !sessionStillRegistered()) break;
    final targetUrl = session.cdnUrls[i];
    final targetUri = Uri.tryParse(targetUrl);
    final safeHost = extractLogHost(targetUrl);
    final safePath = targetUri == null
        ? ''
        : redactUrlForLog(targetUri.hasQuery ? '${targetUri.path}?${targetUri.query}' : targetUri.path);
    final cancelToken = activeToken = CancelToken();
    trackToken(cancelToken);
    try {
      final upstream = await PlayerSecurityGuard.openGuardedStream(
        dio: client(),
        method: method,
        url: targetUrl,
        headers: baseHeaders,
        cancelToken: cancelToken,
        allowLoopbackForTest: allowLoopbackForTest,
      );
      final statusCode = upstream.statusCode ?? HttpStatus.badGateway;
      final isNon2xx = statusCode < 200 || statusCode >= 300;
      var shouldLogNon2xxBody = false;
      if (isNon2xx) {
        session.non2xxCount++;
        if (statusCode == HttpStatus.forbidden) {
          session.consecutive403Count++;
        }
        shouldLogNon2xxBody =
            statusCode != HttpStatus.forbidden ||
            session.consecutive403Count == 1 ||
            session.consecutive403Count % 5 == 0;
      } else {
        session.consecutive403Count = 0;
      }
      if (statusCode >= 500 || statusCode < 200) {
        final bodyPreview = shouldLogNon2xxBody
            ? await HttpDiagnosticFormatter.readBodyPreviewFromStream(
                upstream.data?.stream,
                contentType: upstream.headers.value(HttpHeaders.contentTypeHeader),
                declaredByteLength: int.tryParse(
                  upstream.headers.value(HttpHeaders.contentLengthHeader) ?? '',
                ),
              )
            : '';
        logRateLimitedWarn(
          'Upstream non-2xx: ${HttpDiagnosticFormatter.formatUpstreamNon2xx(statusCode: statusCode, responseHeaders: upstream.headers, requestHeaders: baseHeaders, bodyPreview: bodyPreview, extraFields: {'node': i, 'status': statusCode, 'host': safeHost, 'path': safePath, 'videoId': session.videoId})}',
        );
        if (!cancelToken.isCancelled) cancelToken.cancel('Failover on HTTP $statusCode');
        continue;
      }
      final rawLenHeader = upstream.headers.value(HttpHeaders.contentLengthHeader);
      final totalLen = rawLenHeader != null ? int.tryParse(rawLenHeader.trim()) : null;
      HttpByteRangeResult? sliceRange;
      if (hasRange && statusCode == HttpStatus.ok && totalLen != null && totalLen >= 0) {
        final parsed = parseHttpByteRange(rangeHeader, totalLen);
        if (parsed != null && !parsed.isSatisfiable) {
          if (!cancelToken.isCancelled) cancelToken.cancel('Range not satisfiable');
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$totalLen');
          response.contentLength = 0;
          headersSent = true;
          completed = true;
          await safeClose(response);
          return;
        }
        if (parsed != null && (parsed.start > 0 || parsed.end < totalLen - 1)) {
          sliceRange = parsed;
        }
      }
      final unknownLenRangeStart =
          (hasRange && statusCode == HttpStatus.ok && totalLen == null)
          ? (parseRequestedRangeStart(rangeHeader) ?? 0)
          : 0;
      final body = upstream.data;
      if (unknownLenRangeStart > 0 && method != 'HEAD') {
        var skipped = 0;
        var remainder = Uint8List(0);
        if (body != null) {
          final iter = StreamIterator<Uint8List>(body.stream);
          try {
            while (skipped < unknownLenRangeStart) {
              if (!await iter.moveNext().timeout(const Duration(seconds: 30))) {
                if (!cancelToken.isCancelled) cancelToken.cancel('Range EOF');
                response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
                response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$skipped');
                response.contentLength = 0;
                headersSent = true;
                completed = true;
                await safeClose(response);
                return;
              }
              if (clientDisconnected || isDisposed()) {
                cancelToken.cancel('Client disconnected during range skip');
                return;
              }
              final chunk = iter.current;
              final need = unknownLenRangeStart - skipped;
              if (chunk.length > need) {
                remainder = Uint8List.sublistView(chunk, need);
                skipped += need;
              } else {
                skipped += chunk.length;
              }
            }
            applyStreamProxyContentType(upstream, response);
            response.statusCode = HttpStatus.partialContent;
            response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
            response.contentLength = -1;
            response.headers.chunkedTransferEncoding = true;
            headersSent = true;
            if (remainder.isNotEmpty) {
              response.add(remainder);
              session.bytesRelayed += remainder.length;
            }
            while (await iter.moveNext().timeout(const Duration(seconds: 30))) {
              if (clientDisconnected || isDisposed()) {
                cancelToken.cancel('Client disconnected during stream');
                return;
              }
              final chunk = iter.current;
              response.add(chunk);
              session.bytesRelayed += chunk.length;
            }
          } finally {
            await iter.cancel();
          }
        }
        if (clientDisconnected || isDisposed()) return;
        completed = true;
        await safeClose(response);
        return;
      }
      int? expectedBytes;
      if (sliceRange != null) {
        expectedBytes = sliceRange.end - sliceRange.start + 1;
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${sliceRange.start}-${sliceRange.end}/$totalLen',
        );
        response.contentLength = expectedBytes;
        applyStreamProxyContentType(upstream, response);
      } else {
        expectedBytes = copyStreamProxyResponseHeaders(upstream, response, statusCode);
      }
      headersSent = true;
      if (method == 'HEAD' || statusCode == HttpStatus.requestedRangeNotSatisfiable) {
        if (isNon2xx) {
          logRateLimitedWarn(
            'Upstream non-2xx: ${HttpDiagnosticFormatter.formatUpstreamNon2xx(statusCode: statusCode, responseHeaders: upstream.headers, requestHeaders: baseHeaders, extraFields: {'node': i, 'status': statusCode, 'host': safeHost, 'path': safePath, 'videoId': session.videoId, if (statusCode == HttpStatus.forbidden) 'consecutive403': session.consecutive403Count})}',
          );
        }
        if (!cancelToken.isCancelled) cancelToken.cancel('No-body response satisfied');
        completed = true;
        await safeClose(response);
        return;
      }
      var bytesSent = 0;
      var skippedForSlice = 0;
      final skipTarget = sliceRange?.start ?? 0;
      final maxSend = sliceRange == null ? null : (sliceRange.end - sliceRange.start + 1);
      final errorBodyBuf = (isNon2xx && shouldLogNon2xxBody)
          ? BytesBuilder(copy: false)
          : null;
      if (body != null) {
        final iter = StreamIterator<Uint8List>(body.stream);
        try {
          while (await iter.moveNext().timeout(const Duration(seconds: 30))) {
            if (clientDisconnected || isDisposed()) {
              cancelToken.cancel('Client disconnected during stream');
              return;
            }
            var chunk = iter.current;
            if (errorBodyBuf != null &&
                errorBodyBuf.length < HttpDiagnosticFormatter.defaultMaxBodyBytes) {
              final cap =
                  HttpDiagnosticFormatter.defaultMaxBodyBytes - errorBodyBuf.length;
              errorBodyBuf.add(chunk.length <= cap ? chunk : Uint8List.sublistView(chunk, 0, cap));
            }
            if (skippedForSlice < skipTarget) {
              final needSkip = skipTarget - skippedForSlice;
              if (chunk.length <= needSkip) {
                skippedForSlice += chunk.length;
                continue;
              }
              chunk = Uint8List.sublistView(chunk, needSkip);
              skippedForSlice = skipTarget;
            }
            if (maxSend != null) {
              final remaining = maxSend - bytesSent;
              if (remaining <= 0) break;
              if (chunk.length > remaining) chunk = Uint8List.sublistView(chunk, 0, remaining);
            }
            response.add(chunk);
            bytesSent += chunk.length;
            session.bytesRelayed += chunk.length;
            if (maxSend != null && bytesSent >= maxSend) {
              if (!cancelToken.isCancelled) cancelToken.cancel('Range slice satisfied');
              break;
            }
          }
        } on SocketException {
          clientDisconnected = true;
          cancelToken.cancel('Client socket closed');
          return;
        } on HttpException {
          clientDisconnected = true;
          cancelToken.cancel('Client HTTP connection aborted');
          return;
        } finally {
          await iter.cancel();
        }
      }
      if (isNon2xx) {
        final bodyPreview = errorBodyBuf != null
            ? HttpDiagnosticFormatter.formatBodyPreview(
                errorBodyBuf.takeBytes(),
                contentType: upstream.headers.value(HttpHeaders.contentTypeHeader),
                declaredByteLength: totalLen,
              )
            : '';
        logRateLimitedWarn(
          'Upstream non-2xx: ${HttpDiagnosticFormatter.formatUpstreamNon2xx(statusCode: statusCode, responseHeaders: upstream.headers, requestHeaders: baseHeaders, bodyPreview: bodyPreview, extraFields: {'node': i, 'status': statusCode, 'host': safeHost, 'path': safePath, 'videoId': session.videoId, if (statusCode == HttpStatus.forbidden) 'consecutive403': session.consecutive403Count})}',
        );
      }
      if (clientDisconnected || isDisposed()) return;
      if (expectedBytes != null && bytesSent < expectedBytes) {
        log(ZakoLogLevel.warn, 'Upstream truncated stream for ${session.videoId}: sent $bytesSent/$expectedBytes bytes; aborting socket');
        await abortResponse(response);
        return;
      }
      completed = true;
      await safeClose(response);
      return;
    } on JsSecurityViolationException catch (e) {
      securityBlocked = true;
      log(ZakoLogLevel.warn, 'Security blocked upstream node #$i for ${session.videoId}: ${e.message}');
    } on TimeoutException {
      log(ZakoLogLevel.warn, 'Upstream node #$i idle timeout for ${session.videoId}');
      if (headersSent) return abortResponse(response);
    } on DioException catch (e) {
      if (e.error is JsSecurityViolationException) {
        securityBlocked = true;
        log(ZakoLogLevel.warn, 'Security blocked upstream node #$i for ${session.videoId}: ${e.error}');
        continue;
      }
      if (CancelToken.isCancel(e) && clientDisconnected) return;
      log(ZakoLogLevel.warn, 'Upstream node #$i failed for ${session.videoId}: ${e.type.name}');
      if (headersSent) return abortResponse(response);
    } catch (e) {
      log(ZakoLogLevel.warn, 'Unexpected proxy error on node #$i for ${session.videoId}: $e');
      if (headersSent) return abortResponse(response);
    } finally {
      untrackToken(cancelToken);
      if (identical(activeToken, cancelToken)) activeToken = null;
    }
  }
  if (!clientDisconnected) {
    try {
      response.statusCode = securityBlocked ? HttpStatus.forbidden : HttpStatus.badGateway;
    } catch (_) {}
    await safeClose(response);
  }
}
