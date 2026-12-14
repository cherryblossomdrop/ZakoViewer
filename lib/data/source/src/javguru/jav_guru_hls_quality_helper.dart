import 'dart:convert';

import 'package:dio/dio.dart';

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import '../stream_quality_models.dart';
import 'jav_guru_data_source.dart';

/// Parsed variant entry from an HLS Master Playlist.
class JavGuruHlsVariant {
  const JavGuruHlsVariant({
    required this.url,
    required this.label,
    this.height,
    this.bandwidth,
  });

  final String url;
  final String label;
  final int? height;
  final int? bandwidth;
}

/// Pure M3U8 master/media parser and byte-size estimator internal to JavGuru.
abstract final class JavGuruHlsQualityHelper {
  static const String _tag = 'JavGuruHlsQuality';
  static final RegExp _attrRe = RegExp(r'([A-Z0-9-]+)=("([^"]*)"|[^,]*)');
  static final RegExp _extInfRe = RegExp(r'^#EXTINF:([0-9]+(?:\.[0-9]+)?)');
  static final RegExp _resRe = RegExp(r'^(\d+)x(\d+)$', caseSensitive: false);

  static bool isHlsUrl(String url) =>
      url.trim().toLowerCase().contains('.m3u8');

  static bool isMasterPlaylist(String body) =>
      body.contains('#EXT-X-STREAM-INF:');

  static String? resolveUri(String baseUrl, String relative) {
    final trimmed = relative.trim();
    if (trimmed.isEmpty) return null;
    try {
      final base = Uri.tryParse(baseUrl);
      final resolved = base != null ? base.resolve(trimmed).toString() : trimmed;
      return isHttpUrl(resolved) ? resolved : null;
    } on FormatException {
      return null;
    }
  }

  static Map<String, String> _parseAttributes(String raw) {
    final result = <String, String>{};
    for (final m in _attrRe.allMatches(raw)) {
      final k = m.group(1)!.trim().toUpperCase();
      final v = (m.group(3) ?? m.group(2) ?? '').trim();
      result[k] = v;
    }
    return result;
  }

  static int? _parseResolutionHeight(String? resolution) {
    if (resolution == null) return null;
    final m = _resRe.firstMatch(resolution.trim());
    if (m == null) return null;
    final w = int.tryParse(m.group(1)!) ?? 0;
    final h = int.tryParse(m.group(2)!) ?? 0;
    if (w <= 0 || h <= 0) return null;
    // Use short edge so portrait streams still map to standard height labels.
    return w < h ? w : h;
  }

  static String _formatQualityLabel({
    required int? height,
    required int? bandwidth,
    required int index,
  }) {
    if (height != null && height > 0) return '${height}P';
    if (bandwidth != null && bandwidth > 0) {
      final kbps = (bandwidth / 1000).round();
      return kbps >= 1000
          ? '${(kbps / 1000).toStringAsFixed(1)}M'
          : '${kbps}K';
    }
    return '画质 ${index + 1}';
  }

  /// Extracts unique quality variants sorted from highest resolution/bitrate down.
  static List<JavGuruHlsVariant> parseMasterVariants(
    String masterUrl,
    String masterBody,
  ) {
    final lines = const LineSplitter().convert(masterBody);
    final rawVariants = <JavGuruHlsVariant>[];
    Map<String, String>? pendingAttrs;
    var index = 0;

    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-STREAM-INF:')) {
        pendingAttrs = _parseAttributes(
          line.substring('#EXT-X-STREAM-INF:'.length),
        );
        continue;
      }
      if (line.startsWith('#')) continue;
      if (pendingAttrs != null) {
        final attrs = pendingAttrs;
        pendingAttrs = null;
        final resolved = resolveUri(masterUrl, line);
        if (resolved == null) continue;
        final height = _parseResolutionHeight(attrs['RESOLUTION']);
        final avgBw = int.tryParse(attrs['AVERAGE-BANDWIDTH'] ?? '');
        final bw = int.tryParse(attrs['BANDWIDTH'] ?? '');
        final effectiveBw = (avgBw != null && avgBw > 0) ? avgBw : bw;
        rawVariants.add(
          JavGuruHlsVariant(
            url: resolved,
            label: _formatQualityLabel(
              height: height,
              bandwidth: effectiveBw,
              index: index,
            ),
            height: height,
            bandwidth: effectiveBw,
          ),
        );
        index++;
      }
    }

    final deduped = <String, JavGuruHlsVariant>{};
    for (final v in rawVariants) {
      final key = v.height != null ? 'h_${v.height}' : 'u_${v.url}';
      final prev = deduped[key];
      if (prev == null || (v.bandwidth ?? 0) > (prev.bandwidth ?? 0)) {
        deduped[key] = v;
      }
    }
    final list = deduped.values.toList()
      ..sort((a, b) {
        final cmpH = (b.height ?? 0).compareTo(a.height ?? 0);
        if (cmpH != 0) return cmpH;
        return (b.bandwidth ?? 0).compareTo(a.bandwidth ?? 0);
      });
    return list;
  }

  /// Sums `#EXTINF` durations in a Media Playlist. Returns `null` when empty.
  static double? sumMediaPlaylistDurationSeconds(String mediaBody) {
    var total = 0.0;
    var found = false;
    for (final raw in const LineSplitter().convert(mediaBody)) {
      final line = raw.trim();
      if (!line.startsWith('#EXTINF:')) continue;
      final m = _extInfRe.firstMatch(line);
      if (m == null) continue;
      final sec = double.tryParse(m.group(1)!);
      if (sec != null && sec > 0) {
        total += sec;
        found = true;
      }
    }
    return found && total > 0 ? total : null;
  }

  /// Extracts resolved segment URIs from a Media Playlist.
  static List<String> parseMediaSegmentUrls(String mediaUrl, String mediaBody) {
    final segments = <String>[];
    for (final raw in const LineSplitter().convert(mediaBody)) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final resolved = resolveUri(mediaUrl, line);
      if (resolved != null) segments.add(resolved);
    }
    return segments;
  }

  static int? estimateBytesFromBitrate({
    required int? bandwidth,
    required double? durationSeconds,
  }) {
    if (bandwidth == null ||
        bandwidth <= 0 ||
        durationSeconds == null ||
        durationSeconds <= 0) {
      return null;
    }
    return ((bandwidth / 8.0) * durationSeconds).round();
  }

  static Future<String?> _fetchText(
    Dio dio,
    String url, {
    required Map<String, String> headers,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await dio.get<String>(
        url,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 6),
          followRedirects: true,
          headers: headers,
          validateStatus: (s) => s != null && s < 500,
        ),
      );
      final code = resp.statusCode ?? 0;
      if (code < 200 || code >= 300) return null;
      return resp.data;
    } on DioException catch (_) {
      return null;
    } catch (_) {
      return null;
    }
  }

  static Future<int?> _estimateSingleMediaPlaylistBytes({
    required Dio dio,
    required String mediaUrl,
    required String mediaBody,
    required Map<String, String> headers,
    int? bandwidth,
    double? knownDurationSeconds,
    CancelToken? cancelToken,
  }) async {
    final segments = parseMediaSegmentUrls(mediaUrl, mediaBody);
    if (segments.isNotEmpty) {
      final sampleBytes = await estimateDirectHttpStreamBytes(
        url: segments.first,
        dio: dio,
        headers: headers,
        cancelToken: cancelToken,
      );
      if (sampleBytes != null && sampleBytes > 0) {
        return sampleBytes * segments.length;
      }
    }
    final duration =
        knownDurationSeconds ?? sumMediaPlaylistDurationSeconds(mediaBody);
    return estimateBytesFromBitrate(
      bandwidth: bandwidth,
      durationSeconds: duration,
    );
  }

  /// Probes [url] (`.m3u8` Master/Media or direct MP4) to populate multi-quality
  /// options, capability flags, and estimated byte size.
  static Future<({ResolvedStreamResult result, double? discoveredDurationSeconds})>
      enrichResolvedStream({
    required Dio dio,
    required String url,
    required Map<String, String> headers,
    double? knownDurationSeconds,
    CancelToken? cancelToken,
    SourceDiagnosticLogger? onLog,
  }) async {
    if (!isHlsUrl(url)) {
      final estimated = await estimateDirectHttpStreamBytes(
        url: url,
        dio: dio,
        headers: headers,
        durationSeconds: knownDurationSeconds?.round(),
        cancelToken: cancelToken,
      );
      return (
        result: ResolvedStreamResult(
          url: url,
          headers: headers,
          capabilities: StreamLineCapabilities(
            supportsQualitySelection: false,
            isHls: false,
            supportsSizeEstimate: estimated != null,
          ),
          estimatedBytes: estimated,
        ),
        discoveredDurationSeconds: null,
      );
    }

    final playlistBody = await _fetchText(
      dio,
      url,
      headers: headers,
      cancelToken: cancelToken,
    );
    if (playlistBody == null || !playlistBody.contains('#EXTM3U')) {
      return (
        result: ResolvedStreamResult(
          url: url,
          headers: headers,
          capabilities: const StreamLineCapabilities(
            supportsQualitySelection: false,
            isHls: true,
            supportsSizeEstimate: false,
          ),
        ),
        discoveredDurationSeconds: null,
      );
    }

    if (isMasterPlaylist(playlistBody)) {
      final variants = parseMasterVariants(url, playlistBody);
      if (variants.length > 1) {
        var effectiveDuration =
            (knownDurationSeconds != null && knownDurationSeconds > 0)
            ? knownDurationSeconds
            : null;
        if (effectiveDuration == null) {
          final sampleMedia = await _fetchText(
            dio,
            variants.first.url,
            headers: headers,
            cancelToken: cancelToken,
          );
          if (sampleMedia != null) {
            effectiveDuration = sumMediaPlaylistDurationSeconds(sampleMedia);
          }
        }
        final usedIds = <String>{};
        final concreteOptions = <StreamQualityOption>[];
        for (var i = 0; i < variants.length; i++) {
          final v = variants[i];
          var id = v.label.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');
          if (!usedIds.add(id)) id = '${id}_$i';
          concreteOptions.add(
            StreamQualityOption(
              id: id,
              label: v.label,
              url: v.url,
              height: v.height,
              bandwidth: v.bandwidth,
              estimatedBytes: estimateBytesFromBitrate(
                bandwidth: v.bandwidth,
                durationSeconds: effectiveDuration,
              ),
            ),
          );
        }
        final qualities = List<StreamQualityOption>.unmodifiable([
          StreamQualityOption(
            id: 'auto',
            label: '自动',
            url: url,
            isAuto: true,
            estimatedBytes: concreteOptions.first.estimatedBytes,
          ),
          ...concreteOptions,
        ]);
        onLog?.call(
          ZakoLogLevel.debug,
          _tag,
          'Master playlist variants=${concreteOptions.length}, duration=$effectiveDuration',
        );
        return (
          result: ResolvedStreamResult(
            url: url,
            headers: headers,
            qualities: qualities,
            capabilities: const StreamLineCapabilities(
              supportsQualitySelection: true,
              isHls: true,
              supportsSizeEstimate: true,
            ),
            estimatedBytes: concreteOptions.first.estimatedBytes,
          ),
          discoveredDurationSeconds: effectiveDuration,
        );
      }

      if (variants.length == 1) {
        final single = variants.first;
        var effectiveDuration =
            (knownDurationSeconds != null && knownDurationSeconds > 0)
            ? knownDurationSeconds
            : null;
        int? estimated = estimateBytesFromBitrate(
          bandwidth: single.bandwidth,
          durationSeconds: effectiveDuration,
        );
        if (estimated == null) {
          final mediaBody = await _fetchText(
            dio,
            single.url,
            headers: headers,
            cancelToken: cancelToken,
          );
          if (mediaBody != null) {
            effectiveDuration ??= sumMediaPlaylistDurationSeconds(mediaBody);
            estimated = await _estimateSingleMediaPlaylistBytes(
              dio: dio,
              mediaUrl: single.url,
              mediaBody: mediaBody,
              headers: headers,
              bandwidth: single.bandwidth,
              knownDurationSeconds: effectiveDuration,
              cancelToken: cancelToken,
            );
          }
        }
        return (
          result: ResolvedStreamResult(
            url: url,
            headers: headers,
            capabilities: StreamLineCapabilities(
              supportsQualitySelection: false,
              isHls: true,
              supportsSizeEstimate: estimated != null,
            ),
            estimatedBytes: estimated,
          ),
          discoveredDurationSeconds: effectiveDuration,
        );
      }
    }

    final discoveredDur = sumMediaPlaylistDurationSeconds(playlistBody);
    final effectiveDuration =
        (knownDurationSeconds != null && knownDurationSeconds > 0)
        ? knownDurationSeconds
        : discoveredDur;
    final estimated = await _estimateSingleMediaPlaylistBytes(
      dio: dio,
      mediaUrl: url,
      mediaBody: playlistBody,
      headers: headers,
      knownDurationSeconds: effectiveDuration,
      cancelToken: cancelToken,
    );
    return (
      result: ResolvedStreamResult(
        url: url,
        headers: headers,
        capabilities: StreamLineCapabilities(
          supportsQualitySelection: false,
          isHls: true,
          supportsSizeEstimate: estimated != null,
        ),
        estimatedBytes: estimated,
      ),
      discoveredDurationSeconds: discoveredDur,
    );
  }

  /// Estimates byte size for an HLS playlist URL (or delegates direct URLs).
  static Future<int?> estimateHlsUrlBytes({
    required Dio dio,
    required String url,
    required Map<String, String> headers,
    int? durationSeconds,
    int? bandwidth,
    CancelToken? cancelToken,
  }) async {
    if (!isHlsUrl(url)) {
      return estimateDirectHttpStreamBytes(
        url: url,
        dio: dio,
        headers: headers,
        durationSeconds: durationSeconds,
        bandwidth: bandwidth,
        cancelToken: cancelToken,
      );
    }
    final enriched = await enrichResolvedStream(
      dio: dio,
      url: url,
      headers: headers,
      knownDurationSeconds: durationSeconds?.toDouble(),
      cancelToken: cancelToken,
    );
    return enriched.result.estimatedBytes ??
        estimateBytesFromBitrate(
          bandwidth: bandwidth,
          durationSeconds: durationSeconds?.toDouble(),
        );
  }
}
