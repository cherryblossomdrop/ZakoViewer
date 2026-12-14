import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import '../stream_quality_models.dart';
import '../video_data_source.dart';
import 'jav_guru_data_source.dart';
import 'jav_guru_embed_decoders.dart';
import 'jav_guru_hls_quality_helper.dart';

typedef _CachedEntry = ({
  ResolvedStreamResult result,
  double? durationSeconds,
  DateTime cachedAt,
});

/// Resolves `jav.guru` redirector URLs and third-party embed pages into direct
/// playable `.m3u8` / `.mp4` stream URLs with origin/referer headers.
class JavGuruStreamResolver implements StreamLineResolver {
  JavGuruStreamResolver({required this.dio, this.clearanceReader, this.onLog});

  static const String _tag = 'JavGuruStreamResolver';
  static const int _maxCacheEntries = 64;
  static const Duration _cacheTtl = Duration(minutes: 20);
  static const Duration _connectTimeout = Duration(seconds: 6);
  static const Duration _receiveTimeout = Duration(seconds: 8);

  final Dio dio;
  final SourceClearanceReader? clearanceReader;
  final SourceDiagnosticLogger? onLog;
  final LinkedHashMap<String, _CachedEntry> _cache = LinkedHashMap();
  final LinkedHashMap<String, double> _durationCache = LinkedHashMap();
  final Random _random = Random();

  static final _olidRe = RegExp(r'''var\s+OLID\s*=\s*['"]([^'"]+)['"]''');
  static final _genericParamRe = RegExp(r'[?&]([a-zA-Z])d=([A-Za-z0-9]+)');
  static final _iframeRe = RegExp(r'''<iframe[^>]+src=['"](https?://[^'"]+)['"]''', caseSensitive: false);
  static final _jsRedirRe = RegExp(
    r'''window\.location(?:\.href|\.replace)?\s*(?:=|\()\s*['"](https?://[^'"]+)['"]''',
    caseSensitive: false,
  );
  static final _metaRe = RegExp(r'''meta[^>]+http-equiv=['"]refresh['"][^>]+url=([^'">\s]+)''', caseSensitive: false);
  static final _doodPassRe = RegExp(r'''(/pass_md5/[^'"]+)''', caseSensitive: false);

  /// Returns a cached embed-exposed duration in seconds for [rawLineUrl], if any.
  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => _durationCache[rawLineUrl.trim()];

  ({String ua, String cookie}) _readClearance() {
    final c = clearanceReader?.call();
    final ua = (c != null && c.userAgent.trim().isNotEmpty) ? c.userAgent.trim() : kDefaultNetworkUserAgent;
    return (ua: ua, cookie: c?.cookie.trim() ?? '');
  }

  ResolvedStreamResult? _getCached(String key) {
    final entry = _cache.remove(key);
    if (entry == null || DateTime.now().difference(entry.cachedAt) >= _cacheTtl) return null;
    _cache[key] = entry;
    return entry.result;
  }

  void _putCached(String key, ResolvedStreamResult result, {double? durationSeconds}) {
    _cache.remove(key);
    while (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = (
      result: result,
      durationSeconds: durationSeconds ?? _durationCache[key],
      cachedAt: DateTime.now(),
    );
  }

  void _recordDuration(String rawUrl, double? durationSeconds) {
    if (durationSeconds == null || durationSeconds <= 0) return;
    _durationCache.remove(rawUrl);
    while (_durationCache.length >= _maxCacheEntries) {
      _durationCache.remove(_durationCache.keys.first);
    }
    _durationCache[rawUrl] = durationSeconds;
  }

  /// Resolves [line] into a direct playable stream URL, headers, quality list,
  /// and estimated byte size. Returns `null` cleanly on timeout or failure.
  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  }) async {
    final rawUrl = line.url.trim();
    if (!isHttpUrl(rawUrl)) return null;
    if (durationSeconds != null && durationSeconds > 0 && !_durationCache.containsKey(rawUrl)) {
      _recordDuration(rawUrl, durationSeconds.toDouble());
    }
    final clearance = _readClearance();
    final baseHeaders = Map<String, String>.unmodifiable({'User-Agent': clearance.ua, ...line.headers});
    if (forceRefresh) {
      _cache.remove(rawUrl);
    } else {
      final cached = _getCached(rawUrl);
      if (cached != null) return cached;
    }
    if (isDirectMediaUrl(rawUrl)) {
      final enriched = await _enrichAndRecord(
        rawLineUrl: rawUrl,
        url: rawUrl,
        headers: baseHeaders,
        knownDurationSeconds: _durationCache[rawUrl] ?? durationSeconds?.toDouble(),
        cancelToken: cancelToken,
      );
      _putCached(rawUrl, enriched, durationSeconds: _durationCache[rawUrl]);
      return enriched;
    }

    try {
      var targetUrl = rawUrl;
      if (Uri.tryParse(rawUrl)?.host.toLowerCase().contains('jav.guru') == true) {
        final unwrapped = await _unwrapJavGuruRedirector(
          rawUrl, ua: clearance.ua, cookie: clearance.cookie, cancelToken: cancelToken,
        );
        if (unwrapped == null || unwrapped.isEmpty) return null;
        targetUrl = unwrapped;
        if (isDirectMediaUrl(targetUrl)) {
          final headers = Map<String, String>.unmodifiable({...baseHeaders, 'Referer': 'https://jav.guru/'});
          final res = await _enrichAndRecord(
            rawLineUrl: rawUrl,
            url: targetUrl,
            headers: headers,
            knownDurationSeconds: _durationCache[rawUrl] ?? durationSeconds?.toDouble(),
            cancelToken: cancelToken,
          );
          _putCached(rawUrl, res, durationSeconds: _durationCache[rawUrl]);
          return res;
        }
      }
      final extracted = await _extractFromEmbedPage(
        targetUrl,
        rawLineUrl: rawUrl,
        ua: clearance.ua,
        baseHeaders: baseHeaders,
        knownDurationSeconds: _durationCache[rawUrl] ?? durationSeconds?.toDouble(),
        cancelToken: cancelToken,
      );
      if (extracted != null) _putCached(rawUrl, extracted, durationSeconds: _durationCache[rawUrl]);
      return extracted;
    } catch (e) {
      onLog?.call(ZakoLogLevel.warn, _tag, 'Stream resolve failed for ${line.name}: $e');
      return null;
    }
  }

  Future<ResolvedStreamResult> _enrichAndRecord({
    required String rawLineUrl,
    required String url,
    required Map<String, String> headers,
    double? knownDurationSeconds,
    CancelToken? cancelToken,
  }) async {
    final enriched = await JavGuruHlsQualityHelper.enrichResolvedStream(
      dio: dio,
      url: url,
      headers: headers,
      knownDurationSeconds: _durationCache[rawLineUrl] ?? knownDurationSeconds,
      cancelToken: cancelToken,
      onLog: onLog,
    );
    _recordDuration(rawLineUrl, enriched.discoveredDurationSeconds);
    return enriched.result;
  }

  Future<String?> _unwrapJavGuruRedirector(
    String url, {required String ua, required String cookie, CancelToken? cancelToken}) async {
    var currentUrl = url;
    var referer = 'https://jav.guru/';
    for (var hop = 0; hop < 3; hop++) {
      final resp = await dio.get<String>(
        currentUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain, followRedirects: false,
          connectTimeout: _connectTimeout, receiveTimeout: _receiveTimeout,
          validateStatus: (s) => s != null && s < 500,
          headers: {'User-Agent': ua, 'Referer': referer, if (cookie.isNotEmpty) 'Cookie': cookie},
        ),
      );
      final location = resp.headers.value('location')?.trim();
      if (location != null && location.isNotEmpty) {
        final resolved = _resolveRelative(currentUrl, location);
        if (resolved != null) {
          if (!Uri.parse(resolved).host.toLowerCase().contains('jav.guru')) return resolved;
          referer = currentUrl;
          currentUrl = resolved;
          continue;
        }
      }
      final body = resp.data ?? '';
      final uri = Uri.tryParse(currentUrl);
      final basePath = uri != null ? '${uri.scheme}://${uri.authority}${uri.path}' : 'https://jav.guru/search/';

      final olid = _olidRe.firstMatch(body)?.group(1)?.trim();
      if (olid != null && olid.isNotEmpty) {
        final trUrl = '$basePath?tr=${olid.split('').reversed.join()}';
        if (trUrl != currentUrl) { referer = currentUrl; currentUrl = trUrl; continue; }
      }
      final cfgUrl = JavGuruEmbedDecoders.extractCfgRedirectUrl(currentUrl, body);
      if (cfgUrl != null && cfgUrl != currentUrl) { referer = currentUrl; currentUrl = cfgUrl; continue; }

      final nextFromBody = _extractRedirectFromHtml(currentUrl, body);
      if (nextFromBody != null && nextFromBody != currentUrl) {
        if (!Uri.parse(nextFromBody).host.toLowerCase().contains('jav.guru')) return nextFromBody;
        referer = currentUrl;
        currentUrl = nextFromBody;
        continue;
      }
      final paramMatch = _genericParamRe.firstMatch(currentUrl);
      if (paramMatch != null) {
        final rtype = paramMatch.group(1)!, token = paramMatch.group(2)!;
        final hasReversed = RegExp('[?&]${rtype}r=', caseSensitive: false).hasMatch(currentUrl);
        if (!hasReversed && token.isNotEmpty) {
          referer = currentUrl;
          currentUrl = '$basePath?${rtype}r=${token.split('').reversed.join()}';
          continue;
        }
      }
      break;
    }
    return Uri.tryParse(currentUrl)?.host.toLowerCase().contains('jav.guru') == true ? null : currentUrl;
  }

  String? _extractRedirectFromHtml(String baseUrl, String html) {
    for (final m in _iframeRe.allMatches(html)) {
      final candidate = (m.group(1) ?? '').trim();
      final lower = candidate.toLowerCase();
      if (!lower.contains('about:blank') &&
          !lower.contains('jav.guru/ads') &&
          !lower.contains('doubleclick') &&
          !lower.contains('popads') &&
          !lower.contains('/ads/')) {
        return candidate;
      }
    }
    final jsMatch = _jsRedirRe.firstMatch(html)?.group(1)?.trim();
    if (jsMatch != null && isHttpUrl(jsMatch)) return jsMatch;
    final metaRaw = _metaRe.firstMatch(html)?.group(1)?.trim();
    return (metaRaw != null && metaRaw.isNotEmpty) ? _resolveRelative(baseUrl, metaRaw) : null;
  }

  Future<ResolvedStreamResult?> _extractFromEmbedPage(
    String startUrl, {
    required String rawLineUrl,
    required String ua,
    required Map<String, String> baseHeaders,
    double? knownDurationSeconds,
    CancelToken? cancelToken,
  }) async {
    var currentUrl = startUrl;
    var referer = 'https://jav.guru/';
    for (var hop = 0; hop < 3; hop++) {
      final resp = await dio.get<String>(
        currentUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain, followRedirects: true,
          connectTimeout: _connectTimeout, receiveTimeout: _receiveTimeout,
          validateStatus: (s) => s != null && s < 500,
          headers: {...baseHeaders, 'User-Agent': ua, 'Referer': referer},
        ),
      );
      if ((resp.statusCode ?? 0) >= 400) return null;

      final effectiveUri = resp.realUri.hasAuthority ? resp.realUri : Uri.parse(currentUrl);
      final embedOrigin = '${effectiveUri.scheme}://${effectiveUri.authority}';
      final playbackHeaders = Map<String, String>.unmodifiable({
        ...baseHeaders, 'User-Agent': ua, 'Referer': '$embedOrigin/', 'Origin': embedOrigin,
      });

      final rawHtml = resp.data ?? '';
      if (rawHtml.isEmpty) return null;
      final corpora = <String>[rawHtml, ...JavGuruEmbedDecoders.unpackPackerBlocks(rawHtml)];

      for (final corpus in corpora) {
        _recordDuration(rawLineUrl, JavGuruEmbedDecoders.extractEmbedDurationSeconds(corpus));
      }
      for (final corpus in corpora) {
        final voe = JavGuruEmbedDecoders.decodeVoeEmbedStream(corpus);
        if (voe != null) {
          return _enrichAndRecord(
            rawLineUrl: rawLineUrl, url: voe, headers: playbackHeaders,
            knownDurationSeconds: knownDurationSeconds, cancelToken: cancelToken,
          );
        }
        final direct = JavGuruEmbedDecoders.matchDirectOrJsonStream(corpus, embedOrigin);
        if (direct != null) {
          return _enrichAndRecord(
            rawLineUrl: rawLineUrl, url: direct, headers: playbackHeaders,
            knownDurationSeconds: knownDurationSeconds, cancelToken: cancelToken,
          );
        }
        final tape = JavGuruEmbedDecoders.matchStreamtape(corpus, embedOrigin);
        if (tape != null) {
          return _enrichAndRecord(
            rawLineUrl: rawLineUrl, url: tape, headers: playbackHeaders,
            knownDurationSeconds: knownDurationSeconds, cancelToken: cancelToken,
          );
        }
      }

      if (corpora.any((c) => c.contains('/api/stream'))) {
        final vidaraUrl = await _resolveVidaraApiStream(
          embedOrigin: embedOrigin, effectiveUri: effectiveUri, ua: ua, cancelToken: cancelToken,
        );
        if (vidaraUrl != null) {
          return _enrichAndRecord(
            rawLineUrl: rawLineUrl, url: vidaraUrl, headers: playbackHeaders,
            knownDurationSeconds: knownDurationSeconds, cancelToken: cancelToken,
          );
        }
      }
      for (final corpus in corpora) {
        final doodPath = _doodPassRe.firstMatch(corpus)?.group(1);
        if (doodPath != null) {
          final doodUrl = await _resolveDoodStream(
            embedOrigin: embedOrigin, embedUrl: effectiveUri.toString(),
            passPath: doodPath, ua: ua, cancelToken: cancelToken,
          );
          if (doodUrl != null) {
            return _enrichAndRecord(
              rawLineUrl: rawLineUrl, url: doodUrl, headers: playbackHeaders,
              knownDurationSeconds: knownDurationSeconds, cancelToken: cancelToken,
            );
          }
        }
      }

      final nextHop = _extractRedirectFromHtml(effectiveUri.toString(), rawHtml);
      if (nextHop == null || nextHop == currentUrl) break;
      if (isDirectMediaUrl(nextHop) && !JavGuruEmbedDecoders.isIgnoredMediaUrl(nextHop)) {
        return _enrichAndRecord(
          rawLineUrl: rawLineUrl, url: nextHop, headers: playbackHeaders,
          knownDurationSeconds: knownDurationSeconds, cancelToken: cancelToken,
        );
      }
      referer = '$embedOrigin/';
      currentUrl = nextHop;
    }
    return null;
  }

  Future<String?> _resolveVidaraApiStream({
    required String embedOrigin, required Uri effectiveUri, required String ua, CancelToken? cancelToken,
  }) async {
    final filecode = effectiveUri.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? '';
    if (filecode.isEmpty) return null;
    final resp = await dio.post<String>(
      '$embedOrigin/api/stream',
      data: jsonEncode({'filecode': filecode, 'device': 'web', 'codecs': <String>[]}),
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.plain, connectTimeout: _connectTimeout, receiveTimeout: _receiveTimeout,
        validateStatus: (s) => s != null && s < 500,
        headers: {
          'User-Agent': ua, 'Referer': effectiveUri.toString(),
          'Origin': embedOrigin, 'Content-Type': 'application/json',
        },
      ),
    );
    final raw = (resp.data ?? '').trim();
    if (raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        for (final key in const ['streaming_url', 'file', 'hls']) {
          final val = decoded[key];
          if (val is String) {
            final cleaned = val.replaceAll(r'\/', '/').trim();
            if (isHttpUrl(cleaned) && !JavGuruEmbedDecoders.isIgnoredMediaUrl(cleaned)) return cleaned;
          }
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<String?> _resolveDoodStream({
    required String embedOrigin, required String embedUrl,
    required String passPath, required String ua, CancelToken? cancelToken,
  }) async {
    final resp = await dio.get<String>(
      '$embedOrigin$passPath',
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.plain, connectTimeout: _connectTimeout,
        receiveTimeout: _receiveTimeout, headers: {'User-Agent': ua, 'Referer': embedUrl},
      ),
    );
    final prefix = (resp.data ?? '').trim();
    if (!isHttpUrl(prefix)) return null;
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
    final randSuffix = List.generate(10, (_) => chars[_random.nextInt(chars.length)]).join();
    final token = passPath.split('/').where((s) => s.isNotEmpty).lastOrNull ?? '';
    return '$prefix$randSuffix?token=$token&expiry=${DateTime.now().millisecondsSinceEpoch}';
  }

  String? _resolveRelative(String baseUrl, String location) {
    final trimmed = location.trim();
    if (trimmed.isEmpty) return null;
    final base = Uri.tryParse(baseUrl);
    final resolved = base != null ? base.resolve(trimmed).toString() : trimmed;
    return isHttpUrl(resolved) ? resolved : null;
  }
}
