import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'download_content_validator.dart';

/// Parsed `#EXT-X-KEY` specification for AES-128 HLS segments.
class HlsKeySpec {
  const HlsKeySpec({
    required this.method,
    required this.keyUri,
    required this.explicitIv,
  });

  final String method;
  final String keyUri;
  final Uint8List? explicitIv;
}

/// Parsed single media segment entry from an HLS Media Playlist.
class HlsSegmentSpec {
  const HlsSegmentSpec({
    required this.index,
    required this.sequence,
    required this.url,
    this.keySpec,
  });

  final int index;
  final int sequence;
  final String url;
  final HlsKeySpec? keySpec;
}

/// Parsed HLS Media Playlist plan.
class HlsMediaPlan {
  const HlsMediaPlan({
    required this.initMapUrl,
    required this.segments,
    this.totalDurationSec = 0,
  });

  final String? initMapUrl;
  final List<HlsSegmentSpec> segments;
  final double totalDurationSec;
}

/// Pure M3U8 playlist parser and Isolate AES-128-CBC segment merger.
abstract final class HlsPlaylistParser {
  static const int _kTsSyncByte = 0x47;
  static const int _kTsPacketSize = 188;
  static const int _kMaxSpoofedPreambleScanBytes = 2048;

  static final RegExp _attrRe = RegExp(r'([A-Z0-9-]+)=("([^"]*)"|[^,]*)');
  static final RegExp _extInfRe = RegExp(r'^#EXTINF:\s*([0-9]+(?:\.[0-9]+)?)');
  static final RegExp _qualityDigitsRe = RegExp(r'(\d+)');

  /// Picks the variant matching [targetQuality] (e.g. `1080P`, `720P`),
  /// falling back to the nearest height or highest-bandwidth variant.
  static ParsedHlsVariant? selectVariantForQuality(
    String baseUrl,
    String masterContent, {
    String targetQuality = '',
  }) {
    final parsed = JsHostHls.parseM3u8(masterContent, baseUrl);
    if (parsed.variants.isEmpty) return null;
    final variants = [
      for (final v in parsed.variants)
        if (isHttpUrl(v.url)) v,
    ];
    if (variants.isEmpty) return null;

    final normalized = targetQuality.trim().toUpperCase();
    if (normalized.isEmpty ||
        normalized == 'AUTO' ||
        normalized == '自动' ||
        normalized == 'BEST' ||
        normalized == 'HIGHEST') {
      return variants.first;
    }

    for (final v in variants) {
      if (v.label.trim().toUpperCase() == normalized) {
        return v;
      }
    }

    final digitsMatch = _qualityDigitsRe.firstMatch(normalized);
    final targetHeight = digitsMatch != null
        ? int.tryParse(digitsMatch.group(1)!)
        : null;
    if (targetHeight != null && targetHeight > 0) {
      for (final v in variants) {
        if (v.height == targetHeight) return v;
      }
      ParsedHlsVariant? nearest;
      var bestDiff = 1 << 30;
      for (final v in variants) {
        if (v.height <= 0) continue;
        final diff = (v.height - targetHeight).abs();
        if (diff < bestDiff) {
          bestDiff = diff;
          nearest = v;
        }
      }
      if (nearest != null) return nearest;
    }

    return variants.first;
  }

  /// Picks the highest-bandwidth variant URI from a Master Playlist.
  static String? selectBestVariantUrl(String baseUrl, String masterContent) =>
      selectVariantForQuality(baseUrl, masterContent)?.url;

  /// Parses an HLS Media Playlist into segment URLs, optional fMP4 init map, and AES keys.
  static HlsMediaPlan parseMediaPlaylist({
    required String baseUrl,
    required String content,
  }) {
    final lines = const LineSplitter().convert(content);
    var mediaSequence = 0;
    String? initMapUrl;
    HlsKeySpec? activeKey;
    final segments = <HlsSegmentSpec>[];
    var segIndex = 0;
    var totalDurationSec = 0.0;

    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXTINF:')) {
        final m = _extInfRe.firstMatch(line);
        final sec = m != null ? double.tryParse(m.group(1)!) : null;
        if (sec != null && sec.isFinite && sec > 0) {
          totalDurationSec += sec;
        }
        continue;
      }
      if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        mediaSequence =
            int.tryParse(line.substring('#EXT-X-MEDIA-SEQUENCE:'.length)) ?? 0;
        continue;
      }
      if (line.startsWith('#EXT-X-MAP:')) {
        final attrs = parseAttributes(line.substring('#EXT-X-MAP:'.length));
        final uri = attrs['URI'];
        if (uri != null && uri.isNotEmpty) {
          initMapUrl = resolveUri(baseUrl, uri);
        }
        continue;
      }
      if (line.startsWith('#EXT-X-KEY:')) {
        final attrs = parseAttributes(line.substring('#EXT-X-KEY:'.length));
        final method = (attrs['METHOD'] ?? 'NONE').toUpperCase();
        if (method == 'NONE') {
          activeKey = null;
        } else if (method == 'AES-128') {
          final rawKeyUri = attrs['URI'] ?? '';
          final resolvedKey = resolveUri(baseUrl, rawKeyUri);
          if (resolvedKey == null) {
            throw const InvalidDownloadContentException(
              'HLS 密钥地址无效',
              detail: 'Missing or invalid AES-128 key URI',
            );
          }
          activeKey = HlsKeySpec(
            method: method,
            keyUri: resolvedKey,
            explicitIv: parseHexIv(attrs['IV']),
          );
        } else {
          throw InvalidDownloadContentException(
            '不支持加密视频流',
            detail: 'Unsupported HLS EXT-X-KEY method: $method',
          );
        }
        continue;
      }
      if (line.startsWith('#')) continue;
      final resolvedSeg = resolveUri(baseUrl, line);
      if (resolvedSeg == null) continue;
      segments.add(
        HlsSegmentSpec(
          index: segIndex,
          sequence: mediaSequence + segIndex,
          url: resolvedSeg,
          keySpec: activeKey,
        ),
      );
      segIndex++;
    }
    return HlsMediaPlan(
      initMapUrl: initMapUrl,
      segments: segments,
      totalDurationSec: totalDurationSec,
    );
  }

  static Map<String, String> parseAttributes(String raw) {
    final result = <String, String>{};
    for (final m in _attrRe.allMatches(raw)) {
      final k = m.group(1)!.trim().toUpperCase();
      final v = (m.group(3) ?? m.group(2) ?? '').trim();
      result[k] = v;
    }
    return result;
  }

  static String? resolveUri(String baseUrl, String relative) {
    final trimmed = relative.trim();
    if (trimmed.isEmpty) return null;
    final base = Uri.tryParse(baseUrl);
    final resolved = base != null ? base.resolve(trimmed).toString() : trimmed;
    return isHttpUrl(resolved) ? resolved : null;
  }

  static Uint8List? parseHexIv(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    var hex = raw.trim().toLowerCase();
    if (hex.startsWith('0x')) hex = hex.substring(2);
    if (hex.isEmpty || hex.length > 32) return null;
    hex = hex.padLeft(32, '0');
    final out = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      final byte = int.tryParse(hex.substring(i * 2, i * 2 + 2), radix: 16);
      if (byte == null) return null;
      out[i] = byte;
    }
    return out;
  }

  static Uint8List sequenceIv(int sequence) {
    final out = Uint8List(16);
    var v = sequence;
    for (var i = 15; i >= 8 && v > 0; i--) {
      out[i] = v & 0xFF;
      v >>= 8;
    }
    return out;
  }

  /// Background-isolate entry point decrypting AES-128 segments and merging into [partPath].
  /// Returns spoofed TS `0x47` preamble stripping counts for end-of-session summary logging.
  static Future<({int strippedSegments, int strippedBytes})> mergeAndDecryptInIsolate({
    required String? initPath,
    required List<Map<String, Object?>> segments,
    required String partPath,
  }) {
    return Isolate.run(
      () => mergeAndDecryptSegmentsIsolate(
        initPath: initPath,
        segments: segments,
        partPath: partPath,
      ),
    );
  }

  /// Background-isolate worker decrypting AES-128 segments and merging into [partPath].
  static ({int strippedSegments, int strippedBytes}) mergeAndDecryptSegmentsIsolate({
    required String? initPath,
    required List<Map<String, Object?>> segments,
    required String partPath,
  }) {
    final hasInitMap = initPath != null;
    final outFile = File(partPath);
    final raf = outFile.openSync(mode: FileMode.write);
    var strippedSegments = 0;
    var strippedBytes = 0;
    try {
      if (hasInitMap) {
        final initBytes = File(initPath).readAsBytesSync();
        raf.writeFromSync(initBytes);
      }
      for (final seg in segments) {
        final raw = File(seg['path']! as String).readAsBytesSync();
        final key = seg['key'] as Uint8List?;
        final iv = seg['iv'] as Uint8List?;
        final decrypted = (key != null && iv != null)
            ? _decryptAes128Cbc(raw, key, iv)
            : raw;
        final payload = hasInitMap
            ? decrypted
            : _stripSpoofedTsPreamble(decrypted);
        if (!hasInitMap && payload.length < decrypted.length) {
          strippedSegments++;
          strippedBytes += decrypted.length - payload.length;
        }
        raf.writeFromSync(payload);
      }
      raf.flushSync();
      return (strippedSegments: strippedSegments, strippedBytes: strippedBytes);
    } finally {
      raf.closeSync();
    }
  }

  static Uint8List _stripSpoofedTsPreamble(Uint8List payload) {
    if (payload.isEmpty || payload[0] == _kTsSyncByte) {
      return payload;
    }
    final scanLimit = payload.length < _kMaxSpoofedPreambleScanBytes
        ? payload.length
        : _kMaxSpoofedPreambleScanBytes;
    for (var i = 1; i < scanLimit; i++) {
      if (payload[i] != _kTsSyncByte) continue;
      final next1 = i + _kTsPacketSize;
      if (next1 >= payload.length || payload[next1] != _kTsSyncByte) continue;
      final next2 = i + (_kTsPacketSize * 2);
      if (next2 < payload.length && payload[next2] != _kTsSyncByte) continue;
      return Uint8List.sublistView(payload, i);
    }
    return payload;
  }

  static Uint8List _decryptAes128Cbc(
    Uint8List cipherBytes,
    Uint8List key,
    Uint8List iv,
  ) {
    if (cipherBytes.isEmpty || cipherBytes.length % 16 != 0) {
      return cipherBytes;
    }
    final cipher = PaddedBlockCipherImpl(
      PKCS7Padding(),
      CBCBlockCipher(AESEngine()),
    )..init(
        false,
        PaddedBlockCipherParameters<CipherParameters, CipherParameters>(
          ParametersWithIV<KeyParameter>(KeyParameter(key), iv),
          null,
        ),
      );
    return cipher.process(cipherBytes);
  }
}
