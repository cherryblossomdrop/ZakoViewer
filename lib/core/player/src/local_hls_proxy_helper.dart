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
const int _kTsPreambleBufferCap = kMaxSpoofedTsPreambleScanBytes + (_kTsPacketSize * 2);

final RegExp _kUriAttrRe = RegExp(r'URI="([^"]+)"');
final Set<String> _kAntiHotlinkHeaderKeys = {
  'referer',
  'origin',
  'cookie',
  'authorization',
};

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
/// through [dio] while forwarding custom headers and stripping spoofed TS preambles.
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
  required void Function(int statusCode, String url) onNon2xx,
  required void Function() on2xxSegment,
  required void Function(int strippedBytes) onTsPreambleStripped,
  required void Function(ZakoLogLevel level, String message) onLog,
  required Future<void> Function(HttpResponse response) safeClose,
}) async {
  final isPlaylist = asset.kind == HlsProxyAssetKind.playlist;
  final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
  final outHeaders = <String, String>{
    'User-Agent': kDefaultNetworkUserAgent,
    ...headers,
    if (!isPlaylist && rangeHeader != null && rangeHeader.trim().isNotEmpty)
      HttpHeaders.rangeHeader: rangeHeader.trim(),
  };

  try {
    final result = await PlayerSecurityGuard.openGuardedStreamWithFinalUrl(
      dio: dio,
      method: request.method.toUpperCase(),
      url: asset.url,
      headers: outHeaders,
      cancelToken: cancelToken,
      allowLoopbackForTest: allowLoopbackForTest,
    );
    final upstream = result.response;
    final status = upstream.statusCode ?? HttpStatus.badGateway;
    if (status < 200 || status >= 300) {
      onNon2xx(status, asset.url);
      await upstream.data?.stream.drain<void>().catchError((_) {});
      response.statusCode = status;
      await safeClose(response);
      return;
    }

    if (isPlaylist) {
      final rawBytes = BytesBuilder(copy: false);
      final body = upstream.data;
      if (body != null) {
        await for (final chunk in body.stream) {
          rawBytes.add(chunk);
        }
      }
      final text = utf8.decode(rawBytes.takeBytes(), allowMalformed: true);
      final rewritten = rewriteHlsPlaylistForProxy(
        content: text,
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
      if (request.method.toUpperCase() != 'HEAD') {
        response.add(encoded);
        onBytesRelayed(encoded.length);
      }
      await safeClose(response);
      return;
    }

    on2xxSegment();
    response.statusCode = status;
    final upstreamType = upstream.headers.value(HttpHeaders.contentTypeHeader);
    if (asset.kind == HlsProxyAssetKind.segment) {
      response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp2t');
    } else if (upstreamType != null && upstreamType.trim().isNotEmpty) {
      response.headers.set(HttpHeaders.contentTypeHeader, upstreamType);
    }
    if (request.method.toUpperCase() == 'HEAD') {
      if (!cancelToken.isCancelled) cancelToken.cancel('HEAD satisfied');
      await safeClose(response);
      return;
    }

    final shouldStripPreamble =
        asset.kind == HlsProxyAssetKind.segment &&
        !asset.encrypted &&
        !asset.hasInitMap;
    var preambleDecided = !shouldStripPreamble;
    final headBuf = BytesBuilder(copy: false);
    final body = upstream.data;
    if (body != null) {
      try {
        await for (final chunk in body.stream) {
          if (cancelToken.isCancelled) return;
          if (!preambleDecided) {
            headBuf.add(chunk);
            if (headBuf.length < _kTsPreambleBufferCap) continue;
            preambleDecided = true;
            final stripped = stripSpoofedTsPreamble(headBuf.takeBytes());
            if (stripped.strippedBytes > 0) {
              onTsPreambleStripped(stripped.strippedBytes);
            }
            response.add(stripped.bytes);
            onBytesRelayed(stripped.bytes.length);
            continue;
          }
          response.add(chunk);
          onBytesRelayed(chunk.length);
        }
        if (!preambleDecided && headBuf.length > 0) {
          final stripped = stripSpoofedTsPreamble(headBuf.takeBytes());
          if (stripped.strippedBytes > 0) {
            onTsPreambleStripped(stripped.strippedBytes);
          }
          response.add(stripped.bytes);
          onBytesRelayed(stripped.bytes.length);
        }
      } on SocketException {
        if (!cancelToken.isCancelled) cancelToken.cancel('Client closed');
        return;
      } on HttpException {
        if (!cancelToken.isCancelled) cancelToken.cancel('Client aborted');
        return;
      }
    }
    await safeClose(response);
  } on JsSecurityViolationException catch (e) {
    onLog(ZakoLogLevel.warn, 'HLS proxy blocked unsafe upstream: ${e.message}');
    response.statusCode = HttpStatus.forbidden;
    await safeClose(response);
  } on DioException catch (e) {
    if (CancelToken.isCancel(e)) return;
    onLog(ZakoLogLevel.warn, 'HLS proxy upstream Dio error: ${e.type.name}');
    response.statusCode = HttpStatus.badGateway;
    await safeClose(response);
  } catch (e) {
    onLog(ZakoLogLevel.warn, 'HLS proxy unexpected error: $e');
    response.statusCode = HttpStatus.badGateway;
    await safeClose(response);
  }
}
