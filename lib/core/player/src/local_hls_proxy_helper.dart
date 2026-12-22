import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'player_security_guard.dart';

/// Kind of upstream asset mapped under a loopback `/hls/<videoId>/<assetId>` URL.
enum HlsProxyAssetKind { playlist, segment, key, initMap }

/// Immutable upstream asset record referenced by a rewritten HLS playlist.
class HlsProxyAsset {
  const HlsProxyAsset({
    required this.url,
    required this.kind,
    this.encrypted = false,
    this.hasInitMap = false,
  });

  final String url;
  final HlsProxyAssetKind kind;
  final bool encrypted;
  final bool hasInitMap;
}

/// Callback invoked whenever an HLS proxy segment fetch finishes with an HTTP status.
typedef ProxySegmentStatusListener =
    void Function(int statusCode, int consecutive403Count);

const int _kTsSyncByte = 0x47;
const int _kTsPacketSize = 188;
const int kMaxSpoofedTsPreambleScanBytes = 2048;
const int _kMaxBufferedSegmentBytes = 16 * 1024 * 1024;
const Duration _kHlsUpstreamIdleTimeout = Duration(seconds: 15);
const int _kMaxHlsUpstreamAttempts = 2;

final RegExp _kUriAttrRe = RegExp(r'URI="([^"]+)"');
final RegExp _kRangeHeaderRe = RegExp(
  r'^bytes\s*=\s*(\d*)-(\d*)$',
  caseSensitive: false,
);
final RegExp _kContentRangeRe = RegExp(
  r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
  caseSensitive: false,
);
final Set<String> _kAntiHotlinkHeaderKeys = {
  'referer',
  'origin',
  'cookie',
  'authorization',
};

/// Parsed RFC 7233 single byte-range request result.
class HttpByteRangeResult {
  const HttpByteRangeResult({
    required this.isSatisfiable,
    required this.start,
    required this.end,
  });

  final bool isSatisfiable;
  final int start;
  final int end;
}

/// Parses a single `Range: bytes=...` header against [totalLength].
///
/// Returns `null` when [rawHeader] is absent or malformed/multi-range.
HttpByteRangeResult? parseHttpByteRange(String? rawHeader, int totalLength) {
  final trimmed = rawHeader?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  final match = _kRangeHeaderRe.firstMatch(trimmed);
  if (match == null) return null;
  final startRaw = match.group(1)!;
  final endRaw = match.group(2)!;
  if (startRaw.isEmpty && endRaw.isEmpty) return null;
  if (totalLength <= 0) {
    return const HttpByteRangeResult(isSatisfiable: false, start: 0, end: -1);
  }
  if (startRaw.isEmpty) {
    final suffix = int.tryParse(endRaw);
    if (suffix == null || suffix <= 0) {
      return const HttpByteRangeResult(isSatisfiable: false, start: 0, end: -1);
    }
    final start = totalLength > suffix ? totalLength - suffix : 0;
    return HttpByteRangeResult(isSatisfiable: true, start: start, end: totalLength - 1);
  }
  final start = int.tryParse(startRaw);
  if (start == null || start < 0 || start >= totalLength) {
    return const HttpByteRangeResult(isSatisfiable: false, start: 0, end: -1);
  }
  final end = endRaw.isEmpty ? (totalLength - 1) : int.tryParse(endRaw);
  if (end == null || end < start) {
    return const HttpByteRangeResult(isSatisfiable: false, start: 0, end: -1);
  }
  final clampedEnd = end >= totalLength ? (totalLength - 1) : end;
  return HttpByteRangeResult(isSatisfiable: true, start: start, end: clampedEnd);
}

/// Extracts the requested starting offset from a `Range: bytes=<start>-...` header.
int? parseRequestedRangeStart(String? rawHeader) {
  final match = _kRangeHeaderRe.firstMatch(rawHeader?.trim() ?? '');
  if (match == null) return null;
  final startRaw = match.group(1)!;
  return startRaw.isEmpty ? null : int.tryParse(startRaw);
}

int? _expectedUpstreamBodyLength(Response<ResponseBody> upstream, int status) {
  if (status == HttpStatus.partialContent) {
    final cr = upstream.headers.value(HttpHeaders.contentRangeHeader)?.trim();
    final match = cr == null ? null : _kContentRangeRe.firstMatch(cr);
    if (match != null) {
      final s = int.tryParse(match.group(1)!);
      final e = int.tryParse(match.group(2)!);
      if (s != null && e != null && e >= s) return e - s + 1;
    }
  }
  final rawLen = upstream.headers.value(HttpHeaders.contentLengthHeader);
  final parsed = rawLen != null ? int.tryParse(rawLen.trim()) : null;
  return (parsed != null && parsed >= 0) ? parsed : null;
}

Future<void> _sendRangeNotSatisfiable(
  HttpResponse response,
  int totalLength,
  Future<void> Function(HttpResponse response) safeClose,
) async {
  response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
  response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$totalLength');
  response.contentLength = 0;
  await safeClose(response);
}

Future<void> _writeExactAssetResponse({
  required HttpResponse response,
  required Uint8List bytes,
  required String method,
  required String? rangeHeader,
  required void Function(int bytes) onBytesRelayed,
  required Future<void> Function(HttpResponse response) safeClose,
}) async {
  final total = bytes.length;
  final parsed = parseHttpByteRange(rangeHeader, total);
  if (parsed != null && !parsed.isSatisfiable) {
    await _sendRangeNotSatisfiable(response, total, safeClose);
    return;
  }
  response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
  if (parsed != null) {
    final sliceLen = parsed.end - parsed.start + 1;
    response.statusCode = HttpStatus.partialContent;
    response.headers.set(
      HttpHeaders.contentRangeHeader,
      'bytes ${parsed.start}-${parsed.end}/$total',
    );
    response.contentLength = sliceLen;
    if (method != 'HEAD') {
      response.add(Uint8List.sublistView(bytes, parsed.start, parsed.end + 1));
      onBytesRelayed(sliceLen);
    }
  } else {
    response.statusCode = HttpStatus.ok;
    response.contentLength = total;
    if (method != 'HEAD') {
      response.add(bytes);
      onBytesRelayed(total);
    }
  }
  await safeClose(response);
}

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

/// Returns `true` when [url] or [contentType] identifies an HLS playlist.
bool isHlsStreamUrl(String url, {String? contentType}) {
  final lowerUrl = url.toLowerCase();
  final lowerCt = (contentType ?? '').toLowerCase();
  return lowerUrl.contains('.m3u8') || lowerCt.contains('mpegurl');
}

/// Returns `true` when [headers] carry anti-hotlink or custom headers that
/// `libmpv` frequently drops on HLS sub-playlist or segment requests.
bool hasAntiHotlinkHeaders(Map<String, String> headers) {
  for (final entry in headers.entries) {
    final key = entry.key.trim().toLowerCase();
    final value = entry.value.trim();
    if (key.isEmpty || value.isEmpty) continue;
    if (_kAntiHotlinkHeaderKeys.contains(key)) return true;
    if (key == 'user-agent') {
      if (value != kDefaultNetworkUserAgent) return true;
      continue;
    }
    return true;
  }
  return false;
}

/// Returns `true` when an online HLS stream should route through `LocalStreamProxy`.
bool shouldEnableHlsProxy({
  required String url,
  required Map<String, String> headers,
}) => isHlsStreamUrl(url) && hasAntiHotlinkHeaders(headers);

/// Strips a spoofed non-MPEG-TS preamble (e.g. PNG/JPEG decoy bytes) before the
/// first valid `0x47` sync byte sequence spaced by 188-byte packet boundaries.
({Uint8List bytes, int strippedBytes}) stripSpoofedTsPreamble(
  Uint8List payload,
) {
  if (payload.isEmpty || payload[0] == _kTsSyncByte) {
    return (bytes: payload, strippedBytes: 0);
  }
  final scanLimit = payload.length < kMaxSpoofedTsPreambleScanBytes
      ? payload.length
      : kMaxSpoofedTsPreambleScanBytes;
  for (var i = 1; i < scanLimit; i++) {
    if (payload[i] != _kTsSyncByte) continue;
    final next1 = i + _kTsPacketSize;
    if (next1 >= payload.length || payload[next1] != _kTsSyncByte) continue;
    final next2 = i + (_kTsPacketSize * 2);
    if (next2 < payload.length && payload[next2] != _kTsSyncByte) continue;
    return (bytes: Uint8List.sublistView(payload, i), strippedBytes: i);
  }
  return (bytes: payload, strippedBytes: 0);
}

/// Audits [content] against SSRF via [JsNetworkGuard] and rewrites every sub-URI
/// to an opaque loopback proxy URI returned by [registerAsset].
String rewriteHlsPlaylistForProxy({
  required String content,
  required Uri baseUri,
  required bool allowLoopbackForTest,
  required String Function(HlsProxyAsset asset) registerAsset,
}) {
  JsNetworkGuard.validatePlaylistForDownstream(
    content,
    baseUri,
    allowLoopbackForTest: allowLoopbackForTest,
  );
  final lines = const LineSplitter().convert(content);
  final out = StringBuffer();
  var encrypted = false;
  var hasInitMap = false;
  var expectVariantUri = false;

  String rewriteUri(String rawUri, HlsProxyAssetKind kind) {
    final resolved = baseUri.resolve(rawUri.trim());
    final safeUri = JsNetworkGuard.validateDownstreamUrl(
      resolved.toString(),
      allowLoopbackForTest: allowLoopbackForTest,
    );
    return registerAsset(
      HlsProxyAsset(
        url: safeUri.toString(),
        kind: kind,
        encrypted: encrypted,
        hasInitMap: hasInitMap,
      ),
    );
  }

  for (var i = 0; i < lines.length; i++) {
    final raw = lines[i];
    final trimmed = raw.trim();
    if (i > 0) out.writeln();
    if (trimmed.isEmpty) {
      out.write(raw);
      continue;
    }
    if (trimmed.startsWith('#EXT-X-KEY:')) {
      encrypted = !trimmed.toUpperCase().contains('METHOD=NONE');
      out.write(
        trimmed.replaceAllMapped(
          _kUriAttrRe,
          (m) => 'URI="${rewriteUri(m.group(1)!, HlsProxyAssetKind.key)}"',
        ),
      );
      continue;
    }
    if (trimmed.startsWith('#EXT-X-MAP:')) {
      hasInitMap = true;
      out.write(
        trimmed.replaceAllMapped(
          _kUriAttrRe,
          (m) => 'URI="${rewriteUri(m.group(1)!, HlsProxyAssetKind.initMap)}"',
        ),
      );
      continue;
    }
    if (trimmed.startsWith('#EXT-X-MEDIA:')) {
      out.write(
        trimmed.replaceAllMapped(
          _kUriAttrRe,
          (m) => 'URI="${rewriteUri(m.group(1)!, HlsProxyAssetKind.playlist)}"',
        ),
      );
      continue;
    }
    if (trimmed.startsWith('#EXT-X-STREAM-INF:')) {
      expectVariantUri = true;
      out.write(raw);
      continue;
    }
    if (trimmed.startsWith('#')) {
      out.write(raw);
      continue;
    }
    final kind = expectVariantUri || isHlsStreamUrl(trimmed)
        ? HlsProxyAssetKind.playlist
        : HlsProxyAssetKind.segment;
    expectVariantUri = false;
    out.write(rewriteUri(trimmed, kind));
  }
  return out.toString();
}

/// Per-session mutable registry for rewritten HLS proxy assets and stats.
class HlsProxySessionState {
  final Map<String, HlsProxyAsset> assets = {};
  final Map<String, String> assetIdsByKey = {};
  int status403Count = 0;
  int consecutiveSegment403Count = 0;
  int tsPreambleStrippedBytes = 0;

  void resetForMaster(String masterUrl) {
    assets['master.m3u8'] = HlsProxyAsset(
      url: masterUrl,
      kind: HlsProxyAssetKind.playlist,
    );
  }

  String registerAsset({
    required String videoId,
    required String token,
    required int port,
    required HlsProxyAsset asset,
  }) {
    final key =
        '${asset.kind.name}|${asset.encrypted}|${asset.hasInitMap}|${asset.url}';
    final existing = assetIdsByKey[key];
    final assetId =
        existing ?? 'a${assets.length}${hlsAssetExtension(asset.kind)}';
    if (existing == null) {
      assetIdsByKey[key] = assetId;
      assets[assetId] = asset;
    }
    return Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: port,
      path: '/hls/${Uri.encodeComponent(videoId)}/$assetId',
      queryParameters: {'token': token},
    ).toString();
  }
}

/// Extension suffix for opaque loopback HLS proxy assets so `libmpv` detects format cleanly.
String hlsAssetExtension(HlsProxyAssetKind kind) => switch (kind) {
  HlsProxyAssetKind.playlist => '.m3u8',
  HlsProxyAssetKind.segment => '.ts',
  HlsProxyAssetKind.key => '.key',
  HlsProxyAssetKind.initMap => '.mp4',
};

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
      final expectedLen = _expectedUpstreamBodyLength(upstream, status);
      if (isPlaylist) {
        final buf = await _readCappedUpstream(upstream.data, expectedLen, null, cancelToken);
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
          await _sendRangeNotSatisfiable(response, expectedLen, safeClose);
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
      await _writeExactAssetResponse(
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

Future<BytesBuilder> _readCappedUpstream(
  ResponseBody? body,
  int? expectedLen,
  int? maxBytes,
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
        if (maxBytes != null && total > maxBytes) break;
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
          await _sendRangeNotSatisfiable(response, skipped, safeClose);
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
