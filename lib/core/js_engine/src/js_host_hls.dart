import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'js_host_codec.dart';

/// Immutable variant entry parsed from an HLS Master Playlist (`#EXT-X-STREAM-INF`).
@immutable
class ParsedHlsVariant {
  const ParsedHlsVariant({
    required this.url,
    required this.bandwidth,
    required this.width,
    required this.height,
    required this.label,
    required this.codecs,
  });

  final String url;
  final int bandwidth;
  final int width;
  final int height;
  final String label;
  final String codecs;

  Map<String, Object?> toJson() => {
    'url': url,
    'bandwidth': bandwidth,
    'width': width,
    'height': height,
    'label': label,
    'codecs': codecs,
  };
}

/// Immutable structured result returned by [JsHostHls.parseM3u8].
@immutable
class ParsedHlsPlaylist {
  const ParsedHlsPlaylist({
    required this.isMaster,
    required this.variants,
    required this.segmentCount,
    required this.totalDurationSec,
    required this.isEncrypted,
    required this.hasInitMap,
    required this.firstSegmentUrl,
    required this.estimatedBytes,
  });

  final bool isMaster;
  final List<ParsedHlsVariant> variants;
  final int segmentCount;
  final double totalDurationSec;
  final bool isEncrypted;
  final bool hasInitMap;
  final String? firstSegmentUrl;
  final int? estimatedBytes;

  Map<String, Object?> toJson() => {
    'isMaster': isMaster,
    'variants': [for (final v in variants) v.toJson()],
    'segmentCount': segmentCount,
    'totalDurationSec': totalDurationSec,
    'isEncrypted': isEncrypted,
    'hasInitMap': hasInitMap,
    'firstSegmentUrl': firstSegmentUrl,
    'estimatedBytes': estimatedBytes,
  };
}

/// Pure-Dart zero-network HLS Master / Media Playlist parser exposed via
/// `host.hls.parseM3u8` and reused by host-side playlist handling.
abstract final class JsHostHls {
  static final RegExp _attrRe = RegExp(r'([A-Z0-9-]+)=("([^"]*)"|[^,]*)');
  static final RegExp _extInfRe = RegExp(r'^#EXTINF:\s*([0-9]+(?:\.[0-9]+)?)');
  static final RegExp _resolutionRe = RegExp(r'^(\d+)\s*[xX]\s*(\d+)$');

  /// Parses an HLS Master or Media playlist [content] resolving relative URIs
  /// safely against [baseUrl].
  static ParsedHlsPlaylist parseM3u8(
    String content,
    String baseUrl, {
    double? durationSecHint,
  }) {
    final lines = const LineSplitter().convert(content);
    var sawStreamInf = false;
    var expectVariantUri = false;
    Map<String, String> pendingAttrs = const {};

    final variants = <ParsedHlsVariant>[];
    var segmentCount = 0;
    var totalDurationSec = 0.0;
    var isEncrypted = false;
    var hasInitMap = false;
    String? firstSegmentUrl;

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      if (line.startsWith('#EXT-X-STREAM-INF:')) {
        sawStreamInf = true;
        expectVariantUri = true;
        pendingAttrs = _parseAttrs(
          line.substring('#EXT-X-STREAM-INF:'.length),
        );
        continue;
      }
      if (line.startsWith('#EXTINF:')) {
        final match = _extInfRe.firstMatch(line);
        final sec = match != null ? double.tryParse(match.group(1)!) : null;
        if (sec != null && sec.isFinite && sec > 0) {
          totalDurationSec += sec;
        }
        continue;
      }
      if (line.startsWith('#EXT-X-KEY:')) {
        final attrs = _parseAttrs(line.substring('#EXT-X-KEY:'.length));
        final method = (attrs['METHOD'] ?? 'NONE').trim().toUpperCase();
        if (method.isNotEmpty && method != 'NONE') {
          isEncrypted = true;
        }
        continue;
      }
      if (line.startsWith('#EXT-X-MAP:')) {
        final attrs = _parseAttrs(line.substring('#EXT-X-MAP:'.length));
        final uri = (attrs['URI'] ?? '').trim();
        if (uri.isNotEmpty) {
          hasInitMap = true;
        }
        continue;
      }
      if (line.startsWith('#')) {
        continue;
      }

      if (expectVariantUri) {
        expectVariantUri = false;
        final resolvedUrl = JsHostCodec.resolveUrl(baseUrl, line);
        if (resolvedUrl.isNotEmpty) {
          variants.add(_buildVariant(resolvedUrl, pendingAttrs));
        }
        pendingAttrs = const {};
        continue;
      }

      final resolvedSeg = JsHostCodec.resolveUrl(baseUrl, line);
      if (resolvedSeg.isEmpty) continue;
      firstSegmentUrl ??= resolvedSeg;
      segmentCount++;
    }

    variants.sort((a, b) {
      final byBw = b.bandwidth.compareTo(a.bandwidth);
      if (byBw != 0) return byBw;
      final byHeight = b.height.compareTo(a.height);
      if (byHeight != 0) return byHeight;
      return b.width.compareTo(a.width);
    });

    final isMaster = variants.isNotEmpty || sawStreamInf;
    final topBandwidth = variants.isNotEmpty ? variants.first.bandwidth : 0;
    final effectiveDuration = totalDurationSec > 0
        ? totalDurationSec
        : (durationSecHint != null &&
                  durationSecHint.isFinite &&
                  durationSecHint > 0
              ? durationSecHint
              : 0.0);
    final int? estimatedBytes = (topBandwidth > 0 && effectiveDuration > 0)
        ? ((topBandwidth * effectiveDuration) / 8.0).round()
        : null;

    return ParsedHlsPlaylist(
      isMaster: isMaster,
      variants: List<ParsedHlsVariant>.unmodifiable(variants),
      segmentCount: isMaster ? 0 : segmentCount,
      totalDurationSec: totalDurationSec,
      isEncrypted: isEncrypted,
      hasInitMap: hasInitMap,
      firstSegmentUrl: isMaster ? null : firstSegmentUrl,
      estimatedBytes: estimatedBytes,
    );
  }

  static ParsedHlsVariant _buildVariant(
    String resolvedUrl,
    Map<String, String> attrs,
  ) {
    final bandwidth =
        int.tryParse(attrs['BANDWIDTH'] ?? '') ??
        int.tryParse(attrs['AVERAGE-BANDWIDTH'] ?? '') ??
        0;
    final resRaw = (attrs['RESOLUTION'] ?? '').trim();
    var width = 0;
    var height = 0;
    final resMatch = _resolutionRe.firstMatch(resRaw);
    if (resMatch != null) {
      width = int.tryParse(resMatch.group(1)!) ?? 0;
      height = int.tryParse(resMatch.group(2)!) ?? 0;
    }
    final name = (attrs['NAME'] ?? '').trim();
    final label = height > 0 ? '${height}P' : name;
    final codecs = (attrs['CODECS'] ?? '').trim();
    return ParsedHlsVariant(
      url: resolvedUrl,
      bandwidth: bandwidth > 0 ? bandwidth : 0,
      width: width > 0 ? width : 0,
      height: height > 0 ? height : 0,
      label: label,
      codecs: codecs,
    );
  }

  static Map<String, String> _parseAttrs(String raw) {
    final out = <String, String>{};
    for (final match in _attrRe.allMatches(raw)) {
      final key = match.group(1)!.trim().toUpperCase();
      final value = (match.group(3) ?? match.group(2) ?? '').trim();
      out[key] = value;
    }
    return out;
  }
}
