import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

final RegExp _kRangeHeaderRe = RegExp(
  r'^bytes\s*=\s*(\d*)-(\d*)$',
  caseSensitive: false,
);
final RegExp _kContentRangeRe = RegExp(
  r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
  caseSensitive: false,
);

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

/// Expected upstream body length from `Content-Range` (206) or
/// `Content-Length`, or `null` when the length is unknown/chunked.
int? expectedUpstreamBodyLength(Response<ResponseBody> upstream, int status) {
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

/// Sends `416 Range Not Satisfiable` with `Content-Range: bytes */<total>`
/// and an exact zero `Content-Length`.
Future<void> sendRangeNotSatisfiable(
  HttpResponse response,
  int totalLength,
  Future<void> Function(HttpResponse response) safeClose,
) async {
  response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
  response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$totalLength');
  response.contentLength = 0;
  await safeClose(response);
}

/// Writes a fully buffered asset with exact `Content-Length`, honoring a
/// single-range request with `206` + `Content-Range`, or `416` when the
/// range cannot be satisfied. `HEAD` sends headers only.
Future<void> writeExactAssetResponse({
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
    await sendRangeNotSatisfiable(response, total, safeClose);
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

/// Applies the downstream content type for a direct stream relay, falling
/// back to `video/mp4` when the upstream type is not a video type.
void applyStreamProxyContentType(
  Response<ResponseBody> upstream,
  HttpResponse response,
) {
  final upstreamType = upstream.headers.value(HttpHeaders.contentTypeHeader);
  if (upstreamType != null && upstreamType.toLowerCase().contains('video/')) {
    response.headers.set(HttpHeaders.contentTypeHeader, upstreamType);
  } else {
    response.headers.contentType = ContentType('video', 'mp4');
  }
}

/// Copies upstream status/range/length headers onto [response] for a direct
/// stream relay and returns the exact expected body length, or `null` when
/// the upstream length is unknown (chunked downstream).
int? copyStreamProxyResponseHeaders(
  Response<ResponseBody> upstream,
  HttpResponse response,
  int statusCode,
) {
  response.statusCode = statusCode;
  final headers = upstream.headers;
  response.headers.set(HttpHeaders.acceptRangesHeader, headers.value(HttpHeaders.acceptRangesHeader) ?? 'bytes');
  if (statusCode == HttpStatus.requestedRangeNotSatisfiable) {
    final cr = headers.value(HttpHeaders.contentRangeHeader);
    if (cr != null && cr.isNotEmpty) response.headers.set(HttpHeaders.contentRangeHeader, cr);
    response.contentLength = 0;
    return 0;
  }
  int? rangeExpectedBytes;
  final contentRange = headers.value(HttpHeaders.contentRangeHeader);
  if (contentRange != null && contentRange.isNotEmpty) {
    response.headers.set(HttpHeaders.contentRangeHeader, contentRange);
    final match = _kContentRangeRe.firstMatch(contentRange.trim());
    if (match != null) {
      final s = int.tryParse(match.group(1)!), e = int.tryParse(match.group(2)!);
      if (s != null && e != null && e >= s) rangeExpectedBytes = e - s + 1;
    }
  }
  final rawLen = headers.value(HttpHeaders.contentLengthHeader);
  final effectiveLen = (statusCode == HttpStatus.partialContent && rangeExpectedBytes != null)
      ? rangeExpectedBytes
      : (rawLen != null ? int.tryParse(rawLen) : null);
  if (effectiveLen != null && effectiveLen >= 0) {
    response.contentLength = effectiveLen;
  } else {
    response.contentLength = -1;
    response.headers.chunkedTransferEncoding = true;
  }
  applyStreamProxyContentType(upstream, response);
  return effectiveLen;
}
