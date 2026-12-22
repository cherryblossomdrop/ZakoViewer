import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';

import '../source_filter_catalog.dart';
import '../stream_quality_models.dart';
import '../video_data_source.dart';
import 'js_payload_valve_extra.dart';

/// Zero-trust egress payload sanitizer and hard quota valve sitting between
/// sandboxed JS return payloads and all Dart models / players / downloaders.
class JsPayloadValve {
  JsPayloadValve({this.onLog});

  static const int kMaxVideosPerPage = 100;
  static const int kMaxRelatedVideos = 50;
  static const int kMaxComments = 100;
  static const int kMaxStreamLines = 12;
  static const int kMaxQualityOptions = 8;
  static const int kMaxTags = 30;
  static const int kMaxCategories = 24;
  static const int kMaxSortOptions = 12;
  static const int kMaxFilterGroups = 16;
  static const int kMaxFilterOptionsPerGroup = 120;
  static const int kMaxTotalFilterGroupOptions = 500;
  static const int kMaxMetadataLinks = 60;
  static const int kMaxGalleryUrls = 24;
  static const int kMaxLikesCount = 1000000000;

  static const Map<String, String> _kAllowedCoverHeaderNames = {
    'referer': 'Referer',
    'origin': 'Origin',
    'accept': 'Accept',
    'user-agent': 'User-Agent',
  };

  static const int kMaxTitleChars = 300;
  static const int kMaxDescriptionChars = 4000;
  static const int kMaxCommentChars = 1000;
  static const int kMaxTagChars = 64;

  final JsPluginLogCallback? onLog;

  String? sanitizeUrlOrNull(
    Object? raw, {
    required String sourceId,
    required String field,
  }) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    try {
      return sanitizeExternalMediaUrl(trimmed).toString();
    } on JsSecurityViolationException catch (e) {
      _warn(sourceId, '拦截不安全 $field URL: ${e.message}');
      return null;
    }
  }

  Map<String, String> sanitizeHeadersMap(
    Object? raw, {
    required String sourceId,
  }) {
    if (raw is! Map) return const {};
    final cleaned = <String, String>{};
    for (final entry in raw.entries) {
      if (cleaned.length >= 24) break;
      final k = entry.key.toString().trim();
      final v = entry.value?.toString() ?? '';
      try {
        final single = sanitizeHttpHeaders({k: v});
        cleaned.addAll(single);
      } on JsSecurityViolationException catch (e) {
        _warn(sourceId, '剔除非法请求头 "$k": ${e.message}');
      }
    }
    return Map<String, String>.unmodifiable(cleaned);
  }

  /// Validates declarative cover headers against the strict safe allowlist
  /// (`Referer`, `Origin`, `Accept`, `User-Agent`), stripping `Cookie`,
  /// `Authorization`, `Host`, and any non-allowlisted or CRLF header.
  Map<String, String> sanitizeCoverHeadersMap(
    Object? raw, {
    required String sourceId,
  }) {
    if (raw is! Map) return const {};
    final base = sanitizeHeadersMap(raw, sourceId: sourceId);
    final allowed = <String, String>{};
    for (final entry in base.entries) {
      final canonical = _kAllowedCoverHeaderNames[entry.key.toLowerCase()];
      if (canonical == null) {
        _warn(sourceId, '剔除非白名单封面请求头 "${entry.key}"');
        continue;
      }
      final value = entry.value.trim();
      if (value.isNotEmpty) allowed[canonical] = value;
    }
    return allowed.isEmpty ? const {} : Map<String, String>.unmodifiable(allowed);
  }

  /// Sanitizes optional plugin capability declarations returned by `getCapabilities()`.
  VideoSourceCapabilities sanitizeCapabilities(
    Object? raw, {
    required String sourceId,
  }) {
    if (raw is! Map) return const VideoSourceCapabilities();
    final map = Map<String, Object?>.from(raw);
    return VideoSourceCapabilities(
      defaultCoverHeaders: sanitizeCoverHeadersMap(
        map['defaultCoverHeaders'],
        sourceId: sourceId,
      ),
    );
  }

  String _cleanText(Object? raw, {int maxLength = kMaxTitleChars}) {
    if (raw == null) return '';
    return sanitizeDisplayText(raw.toString().trim(), maxLength: maxLength);
  }

  String? _safeIdOrNull(Object? raw, {required String sourceId}) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    try {
      return sanitizeSafeIdentifier(trimmed, maxLength: 64);
    } on JsSecurityViolationException catch (e) {
      _warn(sourceId, '剔除非法标识符 "$trimmed": ${e.message}');
      return null;
    }
  }

  List<VideoItem> sanitizeVideoList(
    Object? raw, {
    required String sourceId,
    bool sourceIsNsfw = true,
    int maxItems = kMaxVideosPerPage,
    bool allowNested = true,
  }) {
    final List<Object?> rawList;
    if (raw is List) {
      rawList = raw;
    } else if (raw is Map && raw['items'] is List) {
      rawList = raw['items']! as List;
    } else {
      return const [];
    }

    final out = <VideoItem>[];
    for (final entry in rawList) {
      if (out.length >= maxItems) break;
      final item = sanitizeVideoItem(
        entry,
        sourceId: sourceId,
        sourceIsNsfw: sourceIsNsfw,
        allowNested: allowNested,
      );
      if (item != null) out.add(item);
    }
    return List<VideoItem>.unmodifiable(out);
  }

  VideoPageResult sanitizeVideoPage(
    Object? raw, {
    required String sourceId,
    bool sourceIsNsfw = true,
    required int fallbackPage,
    int fallbackPageSize = 20,
  }) {
    if (raw is List) {
      final items = sanitizeVideoList(
        raw,
        sourceId: sourceId,
        sourceIsNsfw: sourceIsNsfw,
      );
      return VideoPageResult(
        items: items,
        totalCount: items.length,
        page: fallbackPage,
        pageSize: fallbackPageSize,
      );
    }
    if (raw is! Map) {
      return VideoPageResult(
        items: const [],
        totalCount: 0,
        page: fallbackPage,
        pageSize: fallbackPageSize,
      );
    }
    final map = Map<String, Object?>.from(raw);
    final items = sanitizeVideoList(
      map['items'],
      sourceId: sourceId,
      sourceIsNsfw: sourceIsNsfw,
    );
    final rawTotal = _asInt(map['totalCount'], fallback: items.length);
    final page = _asInt(map['page'], fallback: fallbackPage);
    final pageSize = _asInt(map['pageSize'], fallback: fallbackPageSize);
    return VideoPageResult(
      items: items,
      totalCount: rawTotal < items.length ? items.length : rawTotal,
      page: page < 1 ? fallbackPage : page,
      pageSize: pageSize.clamp(1, kMaxVideosPerPage),
    );
  }

  VideoItem? sanitizeVideoItem(
    Object? raw, {
    required String sourceId,
    bool sourceIsNsfw = true,
    bool allowNested = true,
  }) {
    if (raw is! Map) return null;
    final map = Map<String, Object?>.from(raw);
    final id = _safeIdOrNull(map['id'], sourceId: sourceId);
    final title = _cleanText(map['title'], maxLength: kMaxTitleChars);
    if (id == null || title.isEmpty) return null;

    final coverUrl =
        sanitizeUrlOrNull(map['coverUrl'], sourceId: sourceId, field: 'cover') ??
        '';
    final tags = _sanitizeTags(map['tags']);
    final videoLines = _sanitizeRawLineUrls(map['videoLines'], sourceId: sourceId);
    final mp4Lines = _sanitizeRawLineUrls(map['mp4Lines'], sourceId: sourceId);
    final namedLines = _sanitizeNamedLines(map['namedLines'], sourceId: sourceId);
    final comments = sanitizeRichComments(
      map['comments'],
      sourceId: sourceId,
      sanitizeUrlOrNull: sanitizeUrlOrNull,
    );
    final commentsCount = sanitizeBoundedNonNegativeInt(
      map['commentsCount'],
      max: kMaxLikesCount,
    );
    final playlist = allowNested
        ? sanitizeVideoPlaylist(
            map['playlist'],
            sourceId: sourceId,
            currentVideoId: id,
            sanitizeUrlOrNull: sanitizeUrlOrNull,
            safeIdOrNull: _safeIdOrNull,
          )
        : null;
    final related = allowNested
        ? sanitizeVideoList(
            map['relatedVideos'],
            sourceId: sourceId,
            sourceIsNsfw: sourceIsNsfw,
            maxItems: kMaxRelatedVideos,
            allowNested: false,
          )
        : const <VideoItem>[];
    final trending = allowNested
        ? sanitizeVideoList(
            map['trendingVideos'],
            sourceId: sourceId,
            sourceIsNsfw: sourceIsNsfw,
            maxItems: kMaxRelatedVideos,
            allowNested: false,
          )
        : const <VideoItem>[];

    final vipMsgRaw = map['vipUnlockMessage'];
    final vipMsg = vipMsgRaw == null
        ? null
        : _cleanText(vipMsgRaw, maxLength: kMaxDescriptionChars);
    final description = _sanitizeDescription(map['description']);
    final galleryUrls = _sanitizeGalleryUrls(
      map['galleryUrls'],
      sourceId: sourceId,
    );
    final metadataLinks = _sanitizeMetadataLinks(map['metadataLinks']);
    final coverHeaders = sanitizeCoverHeadersMap(
      map['coverHeaders'],
      sourceId: sourceId,
    );
    final itemIsNsfw = sourceIsNsfw ? true : (map['isNsfw'] == true);
    final likesCount = _sanitizeLikesCount(map['likesCount']);
    final likeRatio = _sanitizeLikeRatio(map['likeRatio']);

    return VideoItem(
      id: id,
      title: title,
      barcode: _cleanText(map['barcode'], maxLength: 64),
      author: _cleanText(map['author'], maxLength: 128),
      viewsCount: _asInt(map['viewsCount']),
      viewsLabel: _cleanText(map['viewsLabel'], maxLength: 64),
      publishDate: _cleanText(map['publishDate'], maxLength: 32),
      timestampDaysAgo: _asInt(map['timestampDaysAgo']),
      duration: _cleanText(map['duration'], maxLength: 32),
      sizeLabel: _cleanText(map['sizeLabel'], maxLength: 64),
      resolution: _cleanText(map['resolution'], maxLength: 32),
      category: _cleanText(map['category'], maxLength: 64),
      tags: tags,
      company: _cleanText(map['company'], maxLength: 128),
      series: _cleanText(map['series'], maxLength: 128),
      isVip: map['isVip'] == true,
      posterSeed: _asInt(map['posterSeed'], fallback: id.hashCode.abs()),
      vipUnlockDays: map['vipUnlockDays'] is num
          ? (map['vipUnlockDays']! as num).toInt()
          : null,
      vipUnlockMessage: (vipMsg != null && vipMsg.isNotEmpty) ? vipMsg : null,
      comments: comments,
      coverUrl: coverUrl,
      videoLines: videoLines,
      mp4Lines: mp4Lines,
      namedLines: namedLines,
      relatedVideos: related,
      trendingVideos: trending,
      sourceId: sourceId,
      description: description,
      galleryUrls: galleryUrls,
      metadataLinks: metadataLinks,
      coverHeaders: coverHeaders,
      isNsfw: itemIsNsfw,
      likesCount: likesCount,
      likeRatio: likeRatio,
      playlist: playlist,
      commentsCount: commentsCount,
    );
  }

  ResolvedStreamResult? sanitizeResolvedStream(
    Object? raw, {
    required String sourceId,
  }) {
    if (raw is! Map) return null;
    final map = Map<String, Object?>.from(raw);
    final url = sanitizeUrlOrNull(map['url'], sourceId: sourceId, field: 'stream');
    if (url == null) return null;

    final headers = sanitizeHeadersMap(map['headers'], sourceId: sourceId);
    final qualities = <StreamQualityOption>[];
    final rawQualities = map['qualities'];
    if (rawQualities is List) {
      for (final entry in rawQualities) {
        if (qualities.length >= kMaxQualityOptions) break;
        if (entry is! Map) continue;
        final qMap = Map<String, Object?>.from(entry);
        final qUrl = sanitizeUrlOrNull(
          qMap['url'],
          sourceId: sourceId,
          field: 'quality',
        );
        if (qUrl == null) continue;
        final qId =
            _safeIdOrNull(qMap['id'], sourceId: sourceId) ??
            'q_${qualities.length}';
        final qLabel = _cleanText(qMap['label'], maxLength: 64);
        qualities.add(
          StreamQualityOption(
            id: qId,
            label: qLabel.isEmpty ? qId : qLabel,
            url: qUrl,
            height: qMap['height'] is num ? (qMap['height']! as num).toInt() : null,
            bandwidth: qMap['bandwidth'] is num
                ? (qMap['bandwidth']! as num).toInt()
                : null,
            estimatedBytes: qMap['estimatedBytes'] is num
                ? (qMap['estimatedBytes']! as num).toInt()
                : null,
            isAuto: qMap['isAuto'] == true,
          ),
        );
      }
    }

    final capRaw = map['capabilities'] is Map
        ? Map<String, Object?>.from(map['capabilities']! as Map)
        : const <String, Object?>{};
    final capabilities = StreamLineCapabilities(
      supportsQualitySelection:
          capRaw['supportsQualitySelection'] == true || qualities.length > 1,
      isHls: capRaw['isHls'] == true || url.toLowerCase().contains('.m3u8'),
      supportsSizeEstimate: capRaw['supportsSizeEstimate'] == true,
    );

    return ResolvedStreamResult(
      url: url,
      headers: headers,
      qualities: List<StreamQualityOption>.unmodifiable(qualities),
      capabilities: capabilities,
      estimatedBytes: map['estimatedBytes'] is num
          ? (map['estimatedBytes']! as num).toInt()
          : null,
    );
  }

  SourceFilterCatalog sanitizeFilterCatalog(
    Object? raw, {
    required String sourceId,
  }) {
    if (raw is! Map) {
      return SourceFilterCatalog(
        sourceId: sourceId,
        categories: const [SourceCategoryOption(label: '推荐')],
        tags: const [],
        supportsVipFilter: false,
      );
    }
    final map = Map<String, Object?>.from(raw);
    final categories = <SourceCategoryOption>[];
    if (map['categories'] is List) {
      for (final entry in map['categories']! as List) {
        if (categories.length >= kMaxCategories) break;
        if (entry is String) {
          final label = _cleanText(entry, maxLength: 64);
          if (label.isNotEmpty) {
            categories.add(SourceCategoryOption(label: label));
          }
        } else if (entry is Map) {
          final cMap = Map<String, Object?>.from(entry);
          final label = _cleanText(cMap['label'], maxLength: 64);
          if (label.isEmpty) continue;
          categories.add(
            SourceCategoryOption(
              label: label,
              order: _cleanText(cMap['order'], maxLength: 64),
              defaultOrder: _cleanText(cMap['defaultOrder'], maxLength: 64),
              channelId: _cleanText(cMap['channelId'], maxLength: 64),
              tagQuery: _cleanText(cMap['tagQuery'], maxLength: 64),
            ),
          );
        }
      }
    }
    if (categories.isEmpty) {
      categories.add(const SourceCategoryOption(label: '推荐'));
    }

    final tags = <SourceTagOption>[];
    if (map['tags'] is List) {
      for (final entry in map['tags']! as List) {
        if (tags.length >= kMaxTags) break;
        if (entry is String) {
          final t = _cleanText(entry, maxLength: kMaxTagChars);
          if (t.isNotEmpty) tags.add(SourceTagOption(label: t, queryValue: t));
        } else if (entry is Map) {
          final tMap = Map<String, Object?>.from(entry);
          final label = _cleanText(tMap['label'], maxLength: kMaxTagChars);
          final qv = _cleanText(
            tMap['queryValue'] ?? label,
            maxLength: kMaxTagChars,
          );
          if (label.isNotEmpty && qv.isNotEmpty) {
            tags.add(SourceTagOption(label: label, queryValue: qv));
          }
        }
      }
    }

    final sorts = <SourceSortOption>[];
    if (map['sortOptions'] is List) {
      for (final entry in map['sortOptions']! as List) {
        if (sorts.length >= kMaxSortOptions) break;
        if (entry is Map) {
          final sMap = Map<String, Object?>.from(entry);
          final label = _cleanText(sMap['label'], maxLength: 64);
          final value = _cleanText(sMap['orderValue'], maxLength: 64);
          if (label.isNotEmpty) {
            sorts.add(SourceSortOption(label: label, orderValue: value));
          }
        }
      }
    }

    final filterGroups = _sanitizeFilterGroups(map['filterGroups']);
    final supportsTimeRangeFilter = map.containsKey('supportsTimeRangeFilter')
        ? map['supportsTimeRangeFilter'] != false
        : true;

    return SourceFilterCatalog(
      sourceId: sourceId,
      categories: List<SourceCategoryOption>.unmodifiable(categories),
      tags: List<SourceTagOption>.unmodifiable(tags),
      sortOptions: List<SourceSortOption>.unmodifiable(sorts),
      supportsVipFilter: map['supportsVipFilter'] == true,
      filterGroups: filterGroups,
      supportsTimeRangeFilter: supportsTimeRangeFilter,
    );
  }

  String _sanitizeDescription(Object? raw) {
    if (raw == null) return '';
    var text = raw.toString();
    const preCap = kMaxDescriptionChars * 4;
    if (text.length > preCap) text = text.substring(0, preCap);
    text = JsHostCodec.decodeHtmlEntities(text);
    text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
    if (text.isEmpty) return '';
    return sanitizeDisplayText(text, maxLength: kMaxDescriptionChars).trim();
  }

  List<String> _sanitizeGalleryUrls(Object? raw, {required String sourceId}) {
    if (raw is! List) return const [];
    final out = <String>[];
    final seen = <String>{};
    for (final entry in raw) {
      if (out.length >= kMaxGalleryUrls) break;
      final url = sanitizeUrlOrNull(entry, sourceId: sourceId, field: 'gallery');
      if (url == null) continue;
      if (!url.toLowerCase().startsWith('https://')) {
        _warn(sourceId, '拦截非 HTTPS 预览图 URL');
        continue;
      }
      if (seen.add(url)) out.add(url);
    }
    return out.isEmpty ? const [] : List<String>.unmodifiable(out);
  }

  List<VideoMetadataLink> _sanitizeMetadataLinks(Object? raw) {
    if (raw is! List) return const [];
    final out = <VideoMetadataLink>[];
    final seen = <String>{};
    for (final entry in raw) {
      if (out.length >= kMaxMetadataLinks) break;
      if (entry is! Map) continue;
      final map = Map<String, Object?>.from(entry);
      final kind = VideoMetadataLinkKind.fromWire(map['kind']?.toString());
      if (kind == null) continue;
      final label = _cleanText(map['label'], maxLength: kMaxTagChars);
      final queryValue = _cleanText(map['queryValue'], maxLength: 128);
      if (label.isEmpty || queryValue.isEmpty) continue;
      if (seen.add('${kind.wireValue}|${queryValue.toLowerCase()}')) {
        out.add(
          VideoMetadataLink(kind: kind, label: label, queryValue: queryValue),
        );
      }
    }
    return out.isEmpty ? const [] : List<VideoMetadataLink>.unmodifiable(out);
  }

  List<SourceFilterGroup> _sanitizeFilterGroups(Object? raw) {
    if (raw is! List) return const [];
    final out = <SourceFilterGroup>[];
    final seenGroupIds = <String>{};
    var totalOptions = 0;
    for (final entry in raw) {
      if (out.length >= kMaxFilterGroups) break;
      if (entry is! Map) continue;
      final gMap = Map<String, Object?>.from(entry);
      final id = _cleanText(gMap['id'], maxLength: 64);
      final label = _cleanText(gMap['label'], maxLength: 64);
      if (id.isEmpty || label.isEmpty || !seenGroupIds.add(id)) continue;
      final controlType = SourceFilterControlType.fromWire(
        gMap['controlType']?.toString(),
      );
      final options = <SourceFilterOption>[];
      final seenValues = <String>{};
      if (gMap['options'] is List) {
        for (final opt in gMap['options']! as List) {
          if (options.length >= kMaxFilterOptionsPerGroup ||
              totalOptions >= kMaxTotalFilterGroupOptions) {
            break;
          }
          if (opt is! Map) continue;
          final oMap = Map<String, Object?>.from(opt);
          final oLabel = _cleanText(oMap['label'], maxLength: 64);
          final oValue = _cleanText(oMap['value'], maxLength: 128);
          if (oLabel.isEmpty || oValue.isEmpty || !seenValues.add(oValue)) {
            continue;
          }
          options.add(SourceFilterOption(label: oLabel, value: oValue));
          totalOptions++;
        }
      }
      if (controlType == SourceFilterControlType.toggle) {
        final rawOn = _cleanText(gMap['onValue'], maxLength: 64);
        final fallbackOpt = options.isNotEmpty
            ? _cleanText(options.first.value, maxLength: 64)
            : '';
        final effectiveOn = rawOn.isNotEmpty
            ? rawOn
            : (fallbackOpt.isNotEmpty ? fallbackOpt : '1');
        final offValue = _cleanText(gMap['offValue'], maxLength: 64);
        out.add(
          SourceFilterGroup(
            id: id,
            label: label,
            multiSelect: false,
            options: List<SourceFilterOption>.unmodifiable(options),
            controlType: SourceFilterControlType.toggle,
            onValue: effectiveOn,
            offValue: offValue,
          ),
        );
        continue;
      }
      if (options.isEmpty) continue;
      out.add(
        SourceFilterGroup(
          id: id,
          label: label,
          multiSelect: gMap['multiSelect'] == true,
          options: List<SourceFilterOption>.unmodifiable(options),
          controlType: SourceFilterControlType.chips,
        ),
      );
    }
    return out.isEmpty ? const [] : List<SourceFilterGroup>.unmodifiable(out);
  }

  int? _sanitizeLikesCount(Object? raw) {
    if (raw == null || raw is bool) return null;
    int? value;
    if (raw is int) {
      value = raw;
    } else if (raw is double) {
      if (!raw.isFinite || raw != raw.truncateToDouble()) return null;
      value = raw.toInt();
    } else if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return null;
      value = int.tryParse(trimmed);
    }
    if (value == null || value < 0 || value > kMaxLikesCount) return null;
    return value;
  }

  double? _sanitizeLikeRatio(Object? raw) {
    if (raw == null || raw is bool) return null;
    double? value;
    if (raw is num) {
      value = raw.toDouble();
    } else if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return null;
      value = double.tryParse(trimmed);
    }
    if (value == null || !value.isFinite || value < 0.0 || value > 1.0) {
      return null;
    }
    return value;
  }

  List<String> _sanitizeTags(Object? raw) {
    if (raw is! List) return const [];
    final out = <String>[];
    final seen = <String>{};
    for (final t in raw) {
      if (out.length >= kMaxTags) break;
      final cleaned = _cleanText(t, maxLength: kMaxTagChars);
      if (cleaned.isNotEmpty && seen.add(cleaned.toLowerCase())) {
        out.add(cleaned);
      }
    }
    return List<String>.unmodifiable(out);
  }

  List<String> _sanitizeRawLineUrls(Object? raw, {required String sourceId}) {
    if (raw is! List) return const [];
    final out = <String>[];
    for (final entry in raw) {
      if (out.length >= kMaxStreamLines) break;
      final url = sanitizeUrlOrNull(entry, sourceId: sourceId, field: 'lineUrl');
      if (url != null) out.add(url);
    }
    return List<String>.unmodifiable(out);
  }

  List<VideoStreamLine> _sanitizeNamedLines(
    Object? raw, {
    required String sourceId,
  }) {
    if (raw is! List) return const [];
    final out = <VideoStreamLine>[];
    for (final entry in raw) {
      if (out.length >= kMaxStreamLines) break;
      if (entry is! Map) continue;
      final map = Map<String, Object?>.from(entry);
      final url = sanitizeUrlOrNull(
        map['url'],
        sourceId: sourceId,
        field: 'namedLine',
      );
      if (url == null) continue;
      final name = _cleanText(map['name'], maxLength: 64);
      final headers = sanitizeHeadersMap(map['headers'], sourceId: sourceId);
      out.add(
        VideoStreamLine(
          name: name.isEmpty ? '线路 ${out.length + 1}' : name,
          url: url,
          headers: headers,
          isEmbed: map['isEmbed'] == true,
        ),
      );
    }
    return List<VideoStreamLine>.unmodifiable(out);
  }

  /// Sanitizes a paginated comments payload returned by `getVideoComments`.
  VideoCommentsPage sanitizeCommentsPage(
    Object? raw, {
    required String sourceId,
  }) {
    return sanitizeVideoCommentsPage(
      raw,
      sourceId: sourceId,
      sanitizeUrlOrNull: sanitizeUrlOrNull,
    );
  }

  int _asInt(Object? raw, {int fallback = 0}) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim()) ?? fallback;
    return fallback;
  }

  void _warn(String sourceId, String message) {
    onLog?.call(
      ZakoLogLevel.warn,
      '[JsValve:$sourceId]',
      sanitizeLogText(message),
    );
  }
}
