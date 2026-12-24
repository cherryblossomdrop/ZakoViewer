import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';

/// Hard quotas and pure egress sanitizers for `apiVersion: 2` (`v4.0.0-sdk.1`)
/// HomeSection, DetailSection, playlist, and paginated rich comment payloads.
const int kMaxHomeSections = 12;
const int kMaxHomeItemsPerSection = 50;
const int kMaxHomeTotalCards = 200;

const int kMaxDetailSections = 20;
const int kMaxDetailMetrics = 12;
const int kMaxDetailChips = 40;
const int kMaxDetailGalleryItems = 30;
const int kMaxDetailMediaItems = 50;
const int kMaxDetailTextChars = 4000;

const int kMaxPlaylistItems = 100;
const int kMaxPlaylistTitleChars = 128;
const int kMaxPlaylistLabelChars = 64;
const int kMaxPlaylistDurationChars = 32;

const int kMaxCommentsPerPage = 100;
const int kMaxCommentReplies = 20;
const int kMaxCommentLikesCount = 1000000000;
const int kMaxCommentReplyCount = 1000000;
const int kMaxCommentCursorChars = 256;
const int kMaxCommentAuthorChars = 64;
const int kMaxCommentDateChars = 32;
const int kMaxCommentBodyChars = 1000;

typedef ValveUrlSanitizer =
    String? Function(
      Object? raw, {
      required String sourceId,
      required String field,
    });

typedef ValveIdSanitizer =
    String? Function(Object? raw, {required String sourceId});

typedef ValveVideoListSanitizer =
    List<VideoItem> Function(
      Object? raw, {
      required String sourceId,
      required bool sourceIsNsfw,
      required int maxItems,
      required bool allowNested,
    });

/// Parses a non-negative integer bounded by [max], rejecting booleans,
/// non-integer doubles, negative values, and values above [max].
int? sanitizeBoundedNonNegativeInt(Object? raw, {required int max}) {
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
  if (value == null || value < 0 || value > max) return null;
  return value;
}

String _cleanBoundedText(Object? raw, {required int maxLength}) {
  if (raw == null) return '';
  return sanitizeDisplayText(raw.toString().trim(), maxLength: maxLength);
}

String _sanitizeBlockText(Object? raw) {
  if (raw == null) return '';
  var text = raw.toString();
  const preCap = kMaxDetailTextChars * 4;
  if (text.length > preCap) text = text.substring(0, preCap);
  text = JsHostCodec.decodeHtmlEntities(text);
  text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
  if (text.isEmpty) return '';
  return sanitizeDisplayText(text, maxLength: kMaxDetailTextChars).trim();
}

FeedQuery? _sanitizeFeedQuery(Object? raw) {
  if (raw is! Map) return null;
  final map = Map<String, Object?>.from(raw);
  final category = _cleanBoundedText(map['category'], maxLength: 64);
  final sort = _cleanBoundedText(map['sort'], maxLength: 64);
  final keyword = _cleanBoundedText(map['keyword'], maxLength: 128);
  final filters = <String, Object?>{};
  if (map['filters'] is Map) {
    for (final entry in (map['filters']! as Map).entries) {
      if (filters.length >= 16) break;
      final key = _cleanBoundedText(entry.key, maxLength: 64);
      if (key.isEmpty) continue;
      final val = entry.value;
      if (val is String) {
        final cleanVal = _cleanBoundedText(val, maxLength: 128);
        if (cleanVal.isNotEmpty) filters[key] = cleanVal;
      } else if (val is List) {
        final list = <String>[
          for (final item in val.take(30))
            if (_cleanBoundedText(item, maxLength: 128).isNotEmpty)
              _cleanBoundedText(item, maxLength: 128),
        ];
        if (list.isNotEmpty) filters[key] = List<String>.unmodifiable(list);
      }
    }
  }
  VideoEntityFilter? entityFilter;
  if (map['entityFilter'] is Map) {
    final eMap = Map<String, Object?>.from(map['entityFilter']! as Map);
    final kind = _cleanBoundedText(eMap['kind'], maxLength: 64);
    final value = _cleanBoundedText(eMap['value'], maxLength: 128);
    if (kind.isNotEmpty && value.isNotEmpty) {
      entityFilter = VideoEntityFilter(
        kind: kind,
        value: value,
        label: _cleanBoundedText(eMap['label'], maxLength: 64),
        title: _cleanBoundedText(eMap['title'], maxLength: 64),
      );
    }
  }
  final query = FeedQuery(
    category: category,
    sort: sort,
    keyword: keyword,
    filters: Map<String, Object?>.unmodifiable(filters),
    entityFilter: entityFilter,
  );
  return query.isEmpty ? null : query;
}

/// Sanitizes controlled Home sections (`getHomeSections()`), enforcing:
/// max 12 sections, max 50 items per section, max 200 total cards.
List<HomeSection> sanitizeHomeSectionsPayload(
  Object? raw, {
  required String sourceId,
  required bool sourceIsNsfw,
  required ValveVideoListSanitizer sanitizeVideoList,
}) {
  final List<Object?> rawSections;
  if (raw is List) {
    rawSections = raw;
  } else if (raw is Map && raw['sections'] is List) {
    rawSections = raw['sections']! as List;
  } else {
    return const [];
  }

  final out = <HomeSection>[];
  var remainingCards = kMaxHomeTotalCards;

  for (var i = 0; i < rawSections.length; i++) {
    if (out.length >= kMaxHomeSections || remainingCards <= 0) break;
    final entry = rawSections[i];
    if (entry is! Map) continue;
    final map = Map<String, Object?>.from(entry);
    final type = _cleanBoundedText(map['type'], maxLength: 32).toLowerCase();
    final cap = remainingCards < kMaxHomeItemsPerSection
        ? remainingCards
        : kMaxHomeItemsPerSection;
    final items = sanitizeVideoList(
      map['items'],
      sourceId: sourceId,
      sourceIsNsfw: sourceIsNsfw,
      maxItems: cap,
      allowNested: false,
    );
    if (items.isEmpty) continue;
    remainingCards -= items.length;

    switch (type) {
      case 'carousel':
        out.add(HomeCarouselSection(items: items));
      case 'horizontal_rail':
        final title = _cleanBoundedText(map['title'], maxLength: 64);
        final id = _cleanBoundedText(map['id'], maxLength: 64);
        out.add(
          HomeHorizontalRailSection(
            id: id.isEmpty ? 'rail_$i' : id,
            title: title,
            cardAspect: MediaCardAspect.fromWire(map['cardAspect']?.toString()),
            items: items,
            moreQuery: _sanitizeFeedQuery(map['moreQuery']),
          ),
        );
      case 'grid':
        out.add(
          HomeGridSection(
            title: _cleanBoundedText(map['title'], maxLength: 64),
            cardAspect: MediaCardAspect.fromWire(map['cardAspect']?.toString()),
            items: items,
            hasMore: map['hasMore'] == true,
          ),
        );
      default:
        continue;
    }
  }
  return out.isEmpty ? const [] : List<HomeSection>.unmodifiable(out);
}

/// Sanitizes controlled Detail sections (`getDetail().sections`), enforcing
/// max 20 sections and per-block caps.
List<DetailSection> sanitizeDetailSectionsPayload(
  Object? raw, {
  required String sourceId,
  required bool sourceIsNsfw,
  required String currentVideoId,
  required ValveUrlSanitizer sanitizeUrlOrNull,
  required ValveIdSanitizer safeIdOrNull,
  required ValveVideoListSanitizer sanitizeVideoList,
}) {
  if (raw is! List) return const [];
  final out = <DetailSection>[];
  for (final entry in raw) {
    if (out.length >= kMaxDetailSections) break;
    if (entry is! Map) continue;
    final map = Map<String, Object?>.from(entry);
    final type = _cleanBoundedText(map['type'], maxLength: 32).toLowerCase();
    switch (type) {
      case 'metrics':
        final items = _sanitizeMetricItems(map['items']);
        if (items.isNotEmpty) out.add(DetailMetricsSection(items: items));
      case 'text':
        final content = _sanitizeBlockText(map['content']);
        if (content.isNotEmpty) {
          out.add(
            DetailTextSection(
              title: _cleanBoundedText(map['title'], maxLength: 64),
              content: content,
            ),
          );
        }
      case 'chips':
        final title = _cleanBoundedText(map['title'], maxLength: 64);
        final items = _sanitizeChipItems(map['items']);
        if (items.isNotEmpty) {
          out.add(DetailChipsSection(title: title, items: items));
        }
      case 'playlist':
        final playlist = sanitizeVideoPlaylist(
          map,
          sourceId: sourceId,
          currentVideoId: currentVideoId,
          sanitizeUrlOrNull: sanitizeUrlOrNull,
          safeIdOrNull: safeIdOrNull,
        );
        if (playlist != null) {
          out.add(DetailPlaylistSection(playlist: playlist));
        }
      case 'gallery':
        final items = _sanitizeGalleryItems(
          map['items'],
          sourceId: sourceId,
          sanitizeUrlOrNull: sanitizeUrlOrNull,
        );
        if (items.isNotEmpty) {
          out.add(
            DetailGallerySection(
              title: _cleanBoundedText(map['title'], maxLength: 64),
              items: items,
            ),
          );
        }
      case 'media_rail':
      case 'media_grid':
        final items = sanitizeVideoList(
          map['items'],
          sourceId: sourceId,
          sourceIsNsfw: sourceIsNsfw,
          maxItems: kMaxDetailMediaItems,
          allowNested: false,
        );
        if (items.isNotEmpty) {
          final title = _cleanBoundedText(map['title'], maxLength: 64);
          final aspect = MediaCardAspect.fromWire(map['cardAspect']?.toString());
          if (type == 'media_rail') {
            out.add(
              DetailMediaRailSection(
                title: title,
                cardAspect: aspect,
                items: items,
              ),
            );
          } else {
            out.add(
              DetailMediaGridSection(
                title: title,
                cardAspect: aspect,
                items: items,
              ),
            );
          }
        }
      case 'comments':
        out.add(
          DetailCommentsSection(
            title: _cleanBoundedText(map['title'], maxLength: 64),
            totalCount: sanitizeBoundedNonNegativeInt(
              map['totalCount'],
              max: kMaxCommentLikesCount,
            ),
          ),
        );
      default:
        continue;
    }
  }
  return out.isEmpty ? const [] : List<DetailSection>.unmodifiable(out);
}

List<DetailMetricItem> _sanitizeMetricItems(Object? raw) {
  if (raw is! List) return const [];
  final out = <DetailMetricItem>[];
  for (final entry in raw) {
    if (out.length >= kMaxDetailMetrics) break;
    if (entry is! Map) continue;
    final map = Map<String, Object?>.from(entry);
    final value = _cleanBoundedText(map['value'], maxLength: 64);
    if (value.isEmpty) continue;
    out.add(
      DetailMetricItem(
        icon: _cleanBoundedText(map['icon'], maxLength: 32),
        label: _cleanBoundedText(map['label'], maxLength: 32),
        value: value,
      ),
    );
  }
  return out.isEmpty ? const [] : List<DetailMetricItem>.unmodifiable(out);
}

List<DetailChipItem> _sanitizeChipItems(Object? raw) {
  if (raw is! List) return const [];
  final out = <DetailChipItem>[];
  final seen = <String>{};
  for (final entry in raw) {
    if (out.length >= kMaxDetailChips) break;
    if (entry is! Map) continue;
    final map = Map<String, Object?>.from(entry);
    final label = _cleanBoundedText(map['label'], maxLength: 64);
    final kind = _cleanBoundedText(map['kind'], maxLength: 64);
    final value = _cleanBoundedText(map['value'], maxLength: 128);
    if (label.isEmpty || kind.isEmpty || value.isEmpty) continue;
    if (seen.add('${kind.toLowerCase()}|${value.toLowerCase()}')) {
      out.add(DetailChipItem(label: label, kind: kind, value: value));
    }
  }
  return out.isEmpty ? const [] : List<DetailChipItem>.unmodifiable(out);
}

List<DetailGalleryItem> _sanitizeGalleryItems(
  Object? raw, {
  required String sourceId,
  required ValveUrlSanitizer sanitizeUrlOrNull,
}) {
  if (raw is! List) return const [];
  final out = <DetailGalleryItem>[];
  final seen = <String>{};
  for (final entry in raw) {
    if (out.length >= kMaxDetailGalleryItems) break;
    String? rawUrl;
    String? rawThumb;
    if (entry is String) {
      rawUrl = entry;
    } else if (entry is Map) {
      final map = Map<String, Object?>.from(entry);
      rawUrl = map['url']?.toString();
      rawThumb = map['thumbUrl']?.toString();
    } else {
      continue;
    }
    final url = sanitizeUrlOrNull(rawUrl, sourceId: sourceId, field: 'gallery');
    if (url == null || !url.toLowerCase().startsWith('https://')) continue;
    if (!seen.add(url)) continue;
    final thumb = sanitizeUrlOrNull(
      rawThumb,
      sourceId: sourceId,
      field: 'galleryThumb',
    );
    final safeThumb =
        (thumb != null && thumb.toLowerCase().startsWith('https://'))
        ? thumb
        : '';
    out.add(DetailGalleryItem(url: url, thumbUrl: safeThumb));
  }
  return out.isEmpty ? const [] : List<DetailGalleryItem>.unmodifiable(out);
}

/// Sanitizes an ordered [VideoPlaylist] payload inside [DetailPlaylistSection].
VideoPlaylist? sanitizeVideoPlaylist(
  Object? raw, {
  required String sourceId,
  required String currentVideoId,
  required ValveUrlSanitizer sanitizeUrlOrNull,
  required ValveIdSanitizer safeIdOrNull,
}) {
  if (raw is! Map) return null;
  final map = Map<String, Object?>.from(raw);
  final rawItems = map['items'];
  if (rawItems is! List) return null;

  final entries = <VideoPlaylistEntry>[];
  final seenIds = <String>{};
  for (final entry in rawItems) {
    if (entries.length >= kMaxPlaylistItems) break;
    if (entry is! Map) continue;
    final eMap = Map<String, Object?>.from(entry);
    final id = safeIdOrNull(eMap['id'], sourceId: sourceId);
    final title = _cleanBoundedText(
      eMap['title'],
      maxLength: kMaxPlaylistTitleChars,
    );
    if (id == null || title.isEmpty || !seenIds.add(id)) continue;

    final label = _cleanBoundedText(
      eMap['label'],
      maxLength: kMaxPlaylistLabelChars,
    );
    final duration = _cleanBoundedText(
      eMap['duration'],
      maxLength: kMaxPlaylistDurationChars,
    );
    final coverUrl = sanitizeUrlOrNull(
      eMap['coverUrl'],
      sourceId: sourceId,
      field: 'playlistCover',
    );
    entries.add(
      VideoPlaylistEntry(
        id: id,
        title: title,
        label: label,
        coverUrl: coverUrl ?? '',
        duration: duration,
        isCurrent: eMap['isCurrent'] == true,
      ),
    );
  }

  if (entries.isEmpty) return null;

  final rawIndex = sanitizeBoundedNonNegativeInt(
    map['currentIndex'],
    max: entries.length - 1,
  );
  int? resolvedIndex = rawIndex;
  if (resolvedIndex == null) {
    final markedIdx = entries.indexWhere((e) => e.isCurrent);
    if (markedIdx >= 0) {
      resolvedIndex = markedIdx;
    } else if (currentVideoId.isNotEmpty) {
      final matchedIdx = entries.indexWhere((e) => e.id == currentVideoId);
      if (matchedIdx >= 0) resolvedIndex = matchedIdx;
    }
  }

  final normalized = <VideoPlaylistEntry>[
    for (var i = 0; i < entries.length; i++)
      VideoPlaylistEntry(
        id: entries[i].id,
        title: entries[i].title,
        label: entries[i].label,
        coverUrl: entries[i].coverUrl,
        duration: entries[i].duration,
        isCurrent: resolvedIndex != null
            ? i == resolvedIndex
            : entries[i].isCurrent,
      ),
  ];

  final title = _cleanBoundedText(
    map['title'],
    maxLength: kMaxPlaylistTitleChars,
  );
  return VideoPlaylist(
    title: title,
    currentIndex: resolvedIndex,
    items: List<VideoPlaylistEntry>.unmodifiable(normalized),
  );
}

/// Sanitizes a list of rich [CommentItem] entries, strictly capping nesting at
/// 1 level (replies cannot contain nested replies) and enforcing `https://`
/// avatars.
List<CommentItem> sanitizeRichComments(
  Object? raw, {
  required String sourceId,
  required ValveUrlSanitizer sanitizeUrlOrNull,
  int maxItems = kMaxCommentsPerPage,
  bool allowReplies = true,
}) {
  if (raw is! List) return const [];
  final out = <CommentItem>[];
  for (final entry in raw) {
    if (out.length >= maxItems) break;
    if (entry is! Map) continue;
    final map = Map<String, Object?>.from(entry);
    final content = _cleanBoundedText(
      map['content'],
      maxLength: kMaxCommentBodyChars,
    );
    if (content.isEmpty) continue;

    final rawAvatar = sanitizeUrlOrNull(
      map['avatarUrl'],
      sourceId: sourceId,
      field: 'commentAvatar',
    );
    final avatarUrl =
        (rawAvatar != null && rawAvatar.toLowerCase().startsWith('https://'))
        ? rawAvatar
        : null;

    final replies = allowReplies
        ? sanitizeRichComments(
            map['replies'],
            sourceId: sourceId,
            sanitizeUrlOrNull: sanitizeUrlOrNull,
            maxItems: kMaxCommentReplies,
            allowReplies: false,
          )
        : const <CommentItem>[];

    out.add(
      CommentItem(
        author: _cleanBoundedText(
          map['author'],
          maxLength: kMaxCommentAuthorChars,
        ),
        date: _cleanBoundedText(map['date'], maxLength: kMaxCommentDateChars),
        content: content,
        likesCount: sanitizeBoundedNonNegativeInt(
          map['likesCount'],
          max: kMaxCommentLikesCount,
        ),
        replyCount: sanitizeBoundedNonNegativeInt(
          map['replyCount'],
          max: kMaxCommentReplyCount,
        ),
        replies: replies,
        isSpoiler: map['isSpoiler'] == true,
        avatarUrl: avatarUrl,
      ),
    );
  }
  return out.isEmpty ? const [] : List<CommentItem>.unmodifiable(out);
}

/// Sanitizes a paginated comments payload returned by `getComments`.
VideoCommentsPage sanitizeVideoCommentsPage(
  Object? raw, {
  required String sourceId,
  required ValveUrlSanitizer sanitizeUrlOrNull,
}) {
  if (raw is List) {
    final items = sanitizeRichComments(
      raw,
      sourceId: sourceId,
      sanitizeUrlOrNull: sanitizeUrlOrNull,
    );
    return VideoCommentsPage(
      items: items,
      totalCount: items.length,
      hasMore: false,
    );
  }
  if (raw is! Map) return const VideoCommentsPage();

  final map = Map<String, Object?>.from(raw);
  final items = sanitizeRichComments(
    map['items'],
    sourceId: sourceId,
    sanitizeUrlOrNull: sanitizeUrlOrNull,
  );
  final totalCount = sanitizeBoundedNonNegativeInt(
    map['totalCount'],
    max: kMaxCommentLikesCount,
  );
  final cleanCursor = _cleanBoundedText(
    map['nextCursor'],
    maxLength: kMaxCommentCursorChars,
  );
  final nextCursor = cleanCursor.isEmpty ? null : cleanCursor;
  final hasMore = map['hasMore'] is bool
      ? map['hasMore']! as bool
      : nextCursor != null;

  return VideoCommentsPage(
    items: items,
    totalCount: totalCount,
    nextCursor: nextCursor,
    hasMore: hasMore,
  );
}
