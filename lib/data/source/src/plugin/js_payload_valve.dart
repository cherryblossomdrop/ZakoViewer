import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';

import '../source_filter_catalog.dart';
import '../stream_quality_models.dart';
import '../video_data_source.dart';
import 'js_payload_valve_extra.dart';

/// Zero-trust egress payload sanitizer and hard quota valve sitting between
/// sandboxed JS (`apiVersion: 2`) return payloads and Dart models / players / downloaders.
class JsPayloadValve {
  JsPayloadValve({this.onLog});

  static const int kMaxVideosPerPage = 100;
  static const int kMaxStreamLines = 12;
  static const int kMaxQualityOptions = 8;
  static const int kMaxBadges = 4;
  static const int kMaxAliasIds = 16;
  static const int kMaxCategories = 24;
  static const int kMaxSortOptions = 12;
  static const int kMaxFilterGroups = 16;
  static const int kMaxFilterOptionsPerGroup = 120;
  static const int kMaxTotalFilterGroupOptions = 500;

  static const Map<String, String> _kAllowedCoverHeaderNames = {
    'referer': 'Referer',
    'origin': 'Origin',
    'accept': 'Accept',
    'user-agent': 'User-Agent',
  };

  static const int kMaxTitleChars = 300;
  static const int kMaxDescriptionChars = 2000;
  static const int kMaxSubtitleChars = 128;
  static const int kMaxBadgeChars = 32;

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

  /// Sanitizes controlled Home sections returned by `getHomeSections()`.
  List<HomeSection> sanitizeHomeSections(
    Object? raw, {
    required String sourceId,
    bool sourceIsNsfw = true,
  }) {
    return sanitizeHomeSectionsPayload(
      raw,
      sourceId: sourceId,
      sourceIsNsfw: sourceIsNsfw,
      sanitizeVideoList:
          (
            listRaw, {
            required String sourceId,
            required bool sourceIsNsfw,
            required int maxItems,
            required bool allowNested,
          }) => sanitizeVideoList(
            listRaw,
            sourceId: sourceId,
            sourceIsNsfw: sourceIsNsfw,
            maxItems: maxItems,
            allowNested: allowNested,
          ),
    );
  }

  List<VideoItem> sanitizeVideoList(
    Object? raw, {
    required String sourceId,
    bool sourceIsNsfw = true,
    int maxItems = kMaxVideosPerPage,
    bool allowNested = false,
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
    final hasMore = map['hasMore'] is bool ? map['hasMore']! as bool : null;
    return VideoPageResult(
      items: items,
      totalCount: rawTotal < items.length ? items.length : rawTotal,
      page: page < 1 ? fallbackPage : page,
      pageSize: pageSize.clamp(1, kMaxVideosPerPage),
      hasMore: hasMore,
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

    final canonicalId = _safeIdOrNull(map['canonicalId'], sourceId: sourceId);
    final aliasIds = _sanitizeAliasIds(map['aliasIds'], sourceId: sourceId, primaryId: id);
    final coverUrl =
        sanitizeUrlOrNull(map['coverUrl'], sourceId: sourceId, field: 'cover') ??
        '';
    final coverHeaders = sanitizeCoverHeadersMap(
      map['coverHeaders'],
      sourceId: sourceId,
    );
    final itemIsNsfw = sourceIsNsfw ? true : (map['isNsfw'] == true);
    final badges = _sanitizeBadges(map['badges']);
    final accessLock = _sanitizeAccessLock(map['accessLock']);
    final lines = allowNested
        ? _sanitizeLines(map['lines'], sourceId: sourceId)
        : const <VideoStreamLine>[];
    final sections = allowNested
        ? sanitizeDetailSectionsPayload(
            map['sections'],
            sourceId: sourceId,
            sourceIsNsfw: sourceIsNsfw,
            currentVideoId: id,
            sanitizeUrlOrNull: sanitizeUrlOrNull,
            safeIdOrNull: _safeIdOrNull,
            sanitizeVideoList:
                (
                  listRaw, {
                  required String sourceId,
                  required bool sourceIsNsfw,
                  required int maxItems,
                  required bool allowNested,
                }) => sanitizeVideoList(
                  listRaw,
                  sourceId: sourceId,
                  sourceIsNsfw: sourceIsNsfw,
                  maxItems: maxItems,
                  allowNested: allowNested,
                ),
          )
        : const <DetailSection>[];

    return VideoItem(
      id: id,
      canonicalId: canonicalId,
      aliasIds: aliasIds,
      sourceId: sourceId,
      title: title,
      coverUrl: coverUrl,
      coverHeaders: coverHeaders,
      duration: _cleanText(map['duration'], maxLength: 32),
      publishDate: _cleanText(map['publishDate'], maxLength: 32),
      isNsfw: itemIsNsfw,
      posterSeed: _asInt(map['posterSeed'], fallback: id.hashCode.abs()),
      subtitle: _cleanText(map['subtitle'], maxLength: kMaxSubtitleChars),
      badges: badges,
      accessLock: accessLock,
      lines: lines,
      sections: sections,
    );
  }

  ResolvedStreamResult? sanitizeResolvedStream(
    Object? raw, {
    required String sourceId,
  }) {
    if (raw is! Map) return null;
    final map = Map<String, Object?>.from(raw);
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
        final qHeaders = sanitizeHeadersMap(
          qMap['headers'],
          sourceId: sourceId,
        );
        qualities.add(
          StreamQualityOption(
            id: qId,
            label: qLabel.isEmpty ? qId : qLabel,
            url: qUrl,
            headers: qHeaders,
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

    final url =
        sanitizeUrlOrNull(map['url'], sourceId: sourceId, field: 'stream') ??
        (qualities.isNotEmpty ? qualities.first.url : null);
    if (url == null) return null;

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
      return defaultFilterCatalogForSource(sourceId);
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
              value: _cleanText(
                cMap['value'] ?? cMap['id'] ?? cMap['channelId'],
                maxLength: 64,
              ),
              defaultOrder: _cleanText(cMap['defaultOrder'], maxLength: 64),
            ),
          );
        }
      }
    }
    if (categories.isEmpty) {
      categories.add(const SourceCategoryOption(label: '推荐'));
    }

    final sorts = <SourceSortOption>[];
    if (map['sortOptions'] is List) {
      for (final entry in map['sortOptions']! as List) {
        if (sorts.length >= kMaxSortOptions) break;
        if (entry is Map) {
          final sMap = Map<String, Object?>.from(entry);
          final label = _cleanText(sMap['label'], maxLength: 64);
          final value = _cleanText(
            sMap['value'] ?? sMap['orderValue'],
            maxLength: 64,
          );
          if (label.isNotEmpty) {
            sorts.add(SourceSortOption(label: label, value: value));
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
      sortOptions: List<SourceSortOption>.unmodifiable(sorts),
      filterGroups: filterGroups,
      supportsTimeRangeFilter: supportsTimeRangeFilter,
    );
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

  List<String> _sanitizeAliasIds(
    Object? raw, {
    required String sourceId,
    required String primaryId,
  }) {
    if (raw is! List) return const [];
    final out = <String>[];
    final seen = <String>{primaryId};
    for (final entry in raw) {
      if (out.length >= kMaxAliasIds) break;
      final safe = _safeIdOrNull(entry, sourceId: sourceId);
      if (safe != null && seen.add(safe)) out.add(safe);
    }
    return out.isEmpty ? const [] : List<String>.unmodifiable(out);
  }

  List<String> _sanitizeBadges(Object? raw) {
    if (raw is! List) return const [];
    final out = <String>[];
    final seen = <String>{};
    for (final entry in raw) {
      if (out.length >= kMaxBadges) break;
      final cleaned = _cleanText(entry, maxLength: kMaxBadgeChars);
      if (cleaned.isNotEmpty && seen.add(cleaned.toLowerCase())) {
        out.add(cleaned);
      }
    }
    return out.isEmpty ? const [] : List<String>.unmodifiable(out);
  }

  MediaAccessLock? _sanitizeAccessLock(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, Object?>.from(raw);
    final badge = _cleanText(map['badge'], maxLength: 32);
    final title = _cleanText(map['title'], maxLength: 128);
    final subtitle = _cleanText(map['subtitle'], maxLength: 256);
    if (badge.isEmpty && title.isEmpty && subtitle.isEmpty) {
      return const MediaAccessLock();
    }
    return MediaAccessLock(badge: badge, title: title, subtitle: subtitle);
  }

  List<VideoStreamLine> _sanitizeLines(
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
        field: 'line',
      );
      if (url == null) continue;
      final id =
          _safeIdOrNull(map['id'], sourceId: sourceId) ??
          'line_${out.length + 1}';
      final name = _cleanText(map['name'], maxLength: 64);
      final headers = sanitizeHeadersMap(map['headers'], sourceId: sourceId);
      out.add(
        VideoStreamLine(
          id: id,
          name: name.isEmpty ? '线路 ${out.length + 1}' : name,
          url: url,
          headers: headers,
          isDirect: map['isDirect'] == true,
        ),
      );
    }
    return out.isEmpty ? const [] : List<VideoStreamLine>.unmodifiable(out);
  }

  /// Sanitizes a paginated comments payload returned by `getComments`.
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
