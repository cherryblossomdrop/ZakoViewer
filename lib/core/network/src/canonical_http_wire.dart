import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'canonical_http_transport.dart';

const int kMaxHttpHeaderBytes = 64 * 1024;

final RegExp _kTokenRe = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");
final RegExp _kCtlRe = RegExp(r'[\r\n\u0000]');
final RegExp _kStatusLineRe = RegExp(r'^HTTP/(\d\.\d)\s+(\d{3})(?:\s+(.*))?$');
final RegExp _kSepSplitRe = RegExp(r'[, \t]+');

const Map<String, String> _kCanonicalHeaderNames = {
  'host': 'Host', 'user-agent': 'User-Agent', 'referer': 'Referer',
  'origin': 'Origin', 'accept': 'Accept', 'accept-language': 'Accept-Language',
  'accept-encoding': 'Accept-Encoding', 'range': 'Range', 'cookie': 'Cookie',
  'authorization': 'Authorization', 'proxy-authorization': 'Proxy-Authorization',
  'proxy-connection': 'Proxy-Connection', 'content-type': 'Content-Type',
  'content-length': 'Content-Length', 'transfer-encoding': 'Transfer-Encoding',
  'connection': 'Connection', 'cache-control': 'Cache-Control', 'pragma': 'Pragma',
  'if-none-match': 'If-None-Match', 'if-modified-since': 'If-Modified-Since',
  'if-range': 'If-Range', 'sec-ch-ua': 'Sec-CH-UA',
  'sec-ch-ua-mobile': 'Sec-CH-UA-Mobile', 'sec-ch-ua-platform': 'Sec-CH-UA-Platform',
  'sec-ch-ua-full-version': 'Sec-CH-UA-Full-Version',
  'sec-ch-ua-full-version-list': 'Sec-CH-UA-Full-Version-List',
  'sec-ch-ua-arch': 'Sec-CH-UA-Arch', 'sec-ch-ua-bitness': 'Sec-CH-UA-Bitness',
  'sec-ch-ua-model': 'Sec-CH-UA-Model',
  'sec-ch-ua-platform-version': 'Sec-CH-UA-Platform-Version',
  'sec-fetch-site': 'Sec-Fetch-Site', 'sec-fetch-mode': 'Sec-Fetch-Mode',
  'sec-fetch-dest': 'Sec-Fetch-Dest', 'sec-fetch-user': 'Sec-Fetch-User',
  'upgrade-insecure-requests': 'Upgrade-Insecure-Requests',
  'dnt': 'DNT', 'te': 'TE', 'x-requested-with': 'X-Requested-With',
};

const Set<String> _kTransportManagedHeaders = {
  'host', 'connection', 'proxy-connection', 'proxy-authorization',
  'content-length', 'transfer-encoding',
};

/// Validates [rawName] against RFC 9110 tokens and maps standard headers to
/// Title-Case while preserving unknown custom header casing.
String canonicalizeHttpHeaderName(String rawName) {
  final trimmed = rawName.trim();
  if (trimmed.isEmpty || _kCtlRe.hasMatch(rawName) || !_kTokenRe.hasMatch(trimmed)) {
    throw FormatException('Invalid HTTP header name: "$rawName"');
  }
  return _kCanonicalHeaderNames[trimmed.toLowerCase()] ?? trimmed;
}

String validateHttpHeaderValue(String rawValue, String headerName) {
  if (_kCtlRe.hasMatch(rawValue)) {
    throw FormatException('CRLF/NUL rejected in header "$headerName"');
  }
  return rawValue;
}

/// Formats the RFC 9110 `Host` header (IPv6 bracketed, omits `:443` / `:80`).
String formatHttpHostHeader(Uri uri) {
  var host = uri.host.trim();
  if (host.contains(':') && !host.startsWith('[')) host = '[$host]';
  final defaultPort = uri.scheme.toLowerCase() == 'https' ? 443 : 80;
  final port = uri.hasPort ? uri.port : defaultPort;
  return port == defaultPort ? host : '$host:$port';
}

String formatHttpRequestTarget(Uri uri, {required bool absoluteForm}) {
  final rawPath = uri.path.isEmpty ? '/' : uri.path;
  final originForm = uri.hasQuery ? '$rawPath?${uri.query}' : rawPath;
  final target = absoluteForm
      ? '${uri.scheme.toLowerCase()}://${formatHttpHostHeader(uri)}$originForm'
      : originForm;
  if (_kCtlRe.hasMatch(target) || target.contains(' ')) {
    throw FormatException('Invalid HTTP request target: "$target"');
  }
  return target;
}

/// Encodes an RFC 9112 HTTP/1.1 request head with `Host:` strictly on line #1.
Uint8List encodeHttp11RequestHead({
  required String method,
  required Uri uri,
  required Map<String, List<String>> headers,
  required String defaultUserAgent,
  required bool keepAlive,
  bool absoluteForm = false,
  String? proxyAuthorization,
  int? contentLength,
  bool chunkedBody = false,
}) {
  final upperMethod = method.trim().toUpperCase();
  if (upperMethod.isEmpty || !_kTokenRe.hasMatch(upperMethod)) {
    throw FormatException('Invalid HTTP method: "$method"');
  }
  final target = formatHttpRequestTarget(uri, absoluteForm: absoluteForm);
  final hostHeader = validateHttpHeaderValue(formatHttpHostHeader(uri), 'Host');
  final buf = StringBuffer()
    ..write('$upperMethod $target HTTP/1.1\r\n')
    ..write('Host: $hostHeader\r\n');

  final hasUserAgent = headers.entries.any(
    (e) =>
        e.key.trim().toLowerCase() == 'user-agent' &&
        e.value.any((v) => v.trim().isNotEmpty),
  );
  if (!hasUserAgent && defaultUserAgent.trim().isNotEmpty) {
    final ua = validateHttpHeaderValue(defaultUserAgent.trim(), 'User-Agent');
    buf.write('User-Agent: $ua\r\n');
  }

  for (final entry in headers.entries) {
    final canonical = canonicalizeHttpHeaderName(entry.key);
    final lower = canonical.toLowerCase();
    if (_kTransportManagedHeaders.contains(lower)) continue;
    for (final rawVal in entry.value) {
      final val = validateHttpHeaderValue(rawVal, canonical);
      if (lower == 'user-agent' && val.trim().isEmpty) continue;
      buf.write('$canonical: $val\r\n');
    }
  }

  if (proxyAuthorization != null && proxyAuthorization.isNotEmpty) {
    final auth = validateHttpHeaderValue(proxyAuthorization, 'Proxy-Authorization');
    buf.write('Proxy-Authorization: $auth\r\n');
  }
  buf.write('Connection: ${keepAlive ? 'keep-alive' : 'close'}\r\n');
  if (chunkedBody) {
    buf.write('Transfer-Encoding: chunked\r\n');
  } else if (contentLength != null && contentLength >= 0) {
    buf.write('Content-Length: $contentLength\r\n');
  }
  buf.write('\r\n');
  return Uint8List.fromList(utf8.encode(buf.toString()));
}

/// Encodes an RFC 9110 `CONNECT` tunnel request head with `Host:` on line #1.
Uint8List encodeConnectRequestHead({
  required String targetHost,
  required int targetPort,
  String? proxyAuthorization,
}) {
  final host = targetHost.contains(':') && !targetHost.startsWith('[')
      ? '[$targetHost]'
      : targetHost;
  final authority = validateHttpHeaderValue('$host:$targetPort', 'Host');
  final buf = StringBuffer()
    ..write('CONNECT $authority HTTP/1.1\r\n')
    ..write('Host: $authority\r\n')
    ..write('Proxy-Connection: keep-alive\r\n');
  if (proxyAuthorization != null && proxyAuthorization.isNotEmpty) {
    final auth = validateHttpHeaderValue(proxyAuthorization, 'Proxy-Authorization');
    buf.write('Proxy-Authorization: $auth\r\n');
  }
  buf.write('\r\n');
  return Uint8List.fromList(utf8.encode(buf.toString()));
}

final class ParsedHttpResponseHead {
  const ParsedHttpResponseHead({
    required this.httpVersion,
    required this.statusCode,
    required this.reasonPhrase,
    required this.headers,
    required this.shouldKeepAlive,
    required this.isChunked,
    required this.contentLength,
  });

  final String httpVersion;
  final int statusCode;
  final String reasonPhrase;
  final Map<String, List<String>> headers;
  final bool shouldKeepAlive;
  final bool isChunked;
  final int? contentLength;
}

/// Reads the next final HTTP/1.x response head, skipping interim `1xx` frames.
Future<ParsedHttpResponseHead> readHttpResponseHead(
  CanonicalSocketReader reader, {
  Duration? timeout,
}) async {
  while (true) {
    final statusLine = await reader.readLine(maxBytes: 8192, timeout: timeout);
    if (statusLine == null) {
      throw const HttpException('Connection closed before response status line');
    }
    final match = _kStatusLineRe.firstMatch(statusLine.trim());
    if (match == null) {
      throw HttpException('Malformed HTTP status line: "$statusLine"');
    }
    final version = match.group(1)!;
    final statusCode = int.parse(match.group(2)!);
    final reason = (match.group(3) ?? '').trim();

    final headers = <String, List<String>>{};
    var totalHeaderBytes = statusLine.length + 2;
    while (true) {
      final line = await reader.readLine(maxBytes: 16384, timeout: timeout);
      if (line == null) {
        throw const HttpException('Connection closed while reading response headers');
      }
      totalHeaderBytes += line.length + 2;
      if (totalHeaderBytes > kMaxHttpHeaderBytes) {
        throw const HttpException('HTTP response headers exceeded 64 KiB cap');
      }
      if (line.isEmpty) break;
      final colon = line.indexOf(':');
      if (colon <= 0) continue;
      final name = line.substring(0, colon).trim().toLowerCase();
      (headers[name] ??= <String>[]).add(line.substring(colon + 1).trim());
    }

    if (statusCode >= 100 && statusCode < 200 && statusCode != 101) continue;

    final isChunked = (headers['transfer-encoding'] ?? const <String>[]).any(
      (v) => v.toLowerCase().split(_kSepSplitRe).contains('chunked'),
    );
    int? contentLength;
    if (!isChunked) {
      final clValues = headers['content-length'];
      if (clValues != null && clValues.isNotEmpty) {
        final parsed = int.tryParse(clValues.first.trim());
        if (parsed == null || parsed < 0) {
          throw HttpException('Invalid Content-Length: "${clValues.first}"');
        }
        contentLength = parsed;
      }
    }

    final connTokens = (headers['connection'] ?? const <String>[])
        .expand((v) => v.toLowerCase().split(_kSepSplitRe))
        .where((t) => t.isNotEmpty)
        .toSet();
    final hasFraming = isChunked ||
        contentLength != null ||
        statusCode == 204 ||
        statusCode == 304 ||
        statusCode < 200;
    final shouldKeepAlive = hasFraming &&
        !connTokens.contains('close') &&
        (version != '1.0' || connTokens.contains('keep-alive'));

    return ParsedHttpResponseHead(
      httpVersion: version,
      statusCode: statusCode,
      reasonPhrase: reason,
      headers: headers,
      shouldKeepAlive: shouldKeepAlive,
      isChunked: isChunked,
      contentLength: contentLength,
    );
  }
}

/// Builds a streaming decoded response body with backpressure, optional
/// gzip/deflate decompression, and Keep-Alive release callback.
({Stream<Uint8List> stream, Map<String, List<String>> effectiveHeaders})
createResponseBodyStream({
  required CanonicalSocketReader reader,
  required ParsedHttpResponseHead head,
  required String method,
  required bool autoDecompress,
  required Duration? receiveTimeout,
  required void Function(bool reusable) onComplete,
}) {
  final effectiveHeaders = <String, List<String>>{
    for (final e in head.headers.entries) e.key: List<String>.of(e.value),
  };
  final noBody = method.toUpperCase() == 'HEAD' ||
      head.statusCode == 204 ||
      head.statusCode == 304 ||
      (head.statusCode >= 100 && head.statusCode < 200) ||
      (!head.isChunked && head.contentLength == 0);
  if (noBody) {
    onComplete(head.shouldKeepAlive);
    return (stream: const Stream<Uint8List>.empty(), effectiveHeaders: effectiveHeaders);
  }

  Stream<Uint8List> rawStream;
  if (head.isChunked) {
    rawStream = _driveBodyPump(
      onComplete: onComplete,
      pump: (controller, isCancelled, waitIfPaused) async {
        while (!isCancelled()) {
          final sizeLine = await reader.readLine(maxBytes: 4096, timeout: receiveTimeout);
          if (sizeLine == null) {
            throw const HttpException('Connection closed while reading chunk size');
          }
          final semi = sizeLine.indexOf(';');
          final hex = (semi == -1 ? sizeLine : sizeLine.substring(0, semi)).trim();
          final chunkSize = int.tryParse(hex, radix: 16);
          if (chunkSize == null || chunkSize < 0) {
            throw HttpException('Malformed chunk size: "$sizeLine"');
          }
          if (chunkSize == 0) {
            while (!isCancelled()) {
              final trailer = await reader.readLine(maxBytes: 8192, timeout: receiveTimeout);
              if (trailer == null) {
                throw const HttpException('Connection closed during chunk trailer');
              }
              if (trailer.isEmpty) break;
            }
            return !isCancelled() && head.shouldKeepAlive;
          }
          var remaining = chunkSize;
          while (remaining > 0 && !isCancelled()) {
            await waitIfPaused();
            if (isCancelled()) return false;
            final piece = await reader.readSome(maxBytes: remaining, timeout: receiveTimeout);
            if (piece == null) {
              throw const HttpException('Connection closed while receiving chunk');
            }
            remaining -= piece.length;
            if (!controller.isClosed) controller.add(piece);
          }
          final crlf = await reader.readLine(maxBytes: 4, timeout: receiveTimeout);
          if (crlf == null || crlf.isNotEmpty) {
            throw const HttpException('Malformed chunk terminator');
          }
        }
        return false;
      },
    );
  } else if (head.contentLength != null) {
    final total = head.contentLength!;
    rawStream = _driveBodyPump(
      onComplete: onComplete,
      pump: (controller, isCancelled, waitIfPaused) async {
        var remaining = total;
        while (remaining > 0 && !isCancelled()) {
          await waitIfPaused();
          if (isCancelled()) return false;
          final chunk = await reader.readSome(maxBytes: remaining, timeout: receiveTimeout);
          if (chunk == null) {
            throw const HttpException('Connection closed while receiving data');
          }
          remaining -= chunk.length;
          if (!controller.isClosed) controller.add(chunk);
        }
        return !isCancelled() && remaining == 0 && head.shouldKeepAlive;
      },
    );
  } else {
    rawStream = _driveBodyPump(
      onComplete: onComplete,
      pump: (controller, isCancelled, waitIfPaused) async {
        while (!isCancelled()) {
          await waitIfPaused();
          if (isCancelled()) return false;
          final chunk = await reader.readSome(timeout: receiveTimeout);
          if (chunk == null) break;
          if (!controller.isClosed) controller.add(chunk);
        }
        return false;
      },
    );
  }

  if (autoDecompress) {
    final encoding = (effectiveHeaders['content-encoding'] ?? const <String>[])
        .join(',')
        .trim()
        .toLowerCase();
    final codec = (encoding == 'gzip' || encoding == 'x-gzip')
        ? gzip
        : (encoding == 'deflate' ? zlib : null);
    if (codec != null) {
      effectiveHeaders
        ..remove('content-encoding')
        ..remove('content-length');
      rawStream = codec.decoder
          .bind(rawStream)
          .map((c) => c is Uint8List ? c : Uint8List.fromList(c));
    }
  }
  return (stream: rawStream, effectiveHeaders: effectiveHeaders);
}

Stream<Uint8List> _driveBodyPump({
  required void Function(bool reusable) onComplete,
  required Future<bool> Function(
    StreamController<Uint8List> controller,
    bool Function() isCancelled,
    Future<void> Function() waitIfPaused,
  ) pump,
}) {
  var cancelled = false;
  var completed = false;
  Completer<void>? resumeWaiter;
  late final StreamController<Uint8List> controller;

  void finish(bool reusable) {
    if (completed) return;
    completed = true;
    onComplete(reusable);
  }

  void wake() {
    final w = resumeWaiter;
    if (w != null && !w.isCompleted) {
      resumeWaiter = null;
      w.complete();
    }
  }

  controller = StreamController<Uint8List>(
    onListen: () async {
      var reusable = false;
      try {
        reusable = await pump(
          controller,
          () => cancelled,
          () async {
            while (controller.isPaused && !cancelled) {
              await (resumeWaiter ??= Completer<void>()).future;
            }
          },
        );
      } catch (e, st) {
        reusable = false;
        if (!cancelled && !controller.isClosed) controller.addError(e, st);
      } finally {
        finish(reusable);
        if (!controller.isClosed) await controller.close();
      }
    },
    onResume: wake,
    onCancel: () {
      cancelled = true;
      wake();
      finish(false);
    },
  );
  return controller.stream;
}
