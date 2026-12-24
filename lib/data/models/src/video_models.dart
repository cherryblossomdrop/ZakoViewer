import 'package:flutter/foundation.dart';

part 'section_models.dart';

/// Time window filter options shared across Home feed queries and dialogs.
enum HomeTimeRange {
  all('全部', null),
  today('今日', 1),
  sevenDays('本周', 7),
  thirtyDays('本月', 30),
  halfYear('半年内', 182),
  oneYear('一年内', 365);

  const HomeTimeRange(this.label, this.maxDays);
  final String label;
  final int? maxDays;
}

/// Sort dimension options shared across offline Home feed queries and dialogs.
enum HomeSortDimension {
  views('按观看量'),
  publishDate('按发布日'),
  duration('按总时长');

  const HomeSortDimension(this.label);
  final String label;
}

/// Sort direction options shared across offline Home feed queries and dialogs.
enum HomeSortDirection {
  desc('降序排列'),
  asc('升序排列');

  const HomeSortDirection(this.label);
  final String label;
}

/// Aspect ratio preset for media cards rendered in Home & Detail sections.
enum MediaCardAspect {
  landscape('landscape', 16 / 9),
  portrait('portrait', 2 / 3);

  const MediaCardAspect(this.wireValue, this.ratio);

  final String wireValue;
  final double ratio;

  double get aspectRatio => ratio;

  static MediaCardAspect fromWire(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    return normalized == 'portrait'
        ? MediaCardAspect.portrait
        : MediaCardAspect.landscape;
  }
}

/// Generic media access lock state (replaces site-specific VIP hardcoding).
@immutable
class MediaAccessLock {
  const MediaAccessLock({
    this.badge = '',
    this.title = '',
    this.subtitle = '',
  });

  final String badge;
  final String title;
  final String subtitle;

  String get effectiveBadge => badge.trim().isNotEmpty ? badge.trim() : '受限';

  String get effectiveTitle =>
      title.trim().isNotEmpty ? title.trim() : '当前内容受限，暂不可播放';

  MediaAccessLock copyWith({
    String? badge,
    String? title,
    String? subtitle,
  }) {
    return MediaAccessLock(
      badge: badge ?? this.badge,
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MediaAccessLock &&
          other.badge == badge &&
          other.title == title &&
          other.subtitle == subtitle);

  @override
  int get hashCode => Object.hash(badge, title, subtitle);
}

/// Comment returned by on-demand paginated `getComments`.
@immutable
class CommentItem {
  const CommentItem({
    required this.author,
    required this.date,
    required this.content,
    this.likesCount,
    this.replyCount,
    this.replies = const [],
    this.isSpoiler = false,
    this.avatarUrl,
  });

  final String author;
  final String date;
  final String content;
  final int? likesCount;
  final int? replyCount;
  final List<CommentItem> replies;
  final bool isSpoiler;
  final String? avatarUrl;
}

/// Paginated comment slice returned by optional plugin export `getComments`.
@immutable
class VideoCommentsPage {
  const VideoCommentsPage({
    this.items = const [],
    this.totalCount,
    this.nextCursor,
    this.hasMore = false,
  });

  final List<CommentItem> items;
  final int? totalCount;
  final String? nextCursor;
  final bool hasMore;
}

/// Single ordered episode or chapter entry inside a [VideoPlaylist].
@immutable
class VideoPlaylistEntry {
  const VideoPlaylistEntry({
    required this.id,
    required this.title,
    this.label = '',
    this.coverUrl = '',
    this.duration = '',
    this.isCurrent = false,
  });

  final String id;
  final String title;
  final String label;
  final String coverUrl;
  final String duration;
  final bool isCurrent;

  /// Preferred short label for episode chips, falling back to [title].
  String get displayLabel => label.trim().isNotEmpty ? label.trim() : title;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is VideoPlaylistEntry &&
          other.id == id &&
          other.title == title &&
          other.label == label &&
          other.coverUrl == coverUrl &&
          other.duration == duration &&
          other.isCurrent == isCurrent);

  @override
  int get hashCode =>
      Object.hash(id, title, label, coverUrl, duration, isCurrent);
}

/// Ordered playlist / episode collection attached via [DetailPlaylistSection].
@immutable
class VideoPlaylist {
  const VideoPlaylist({
    this.title = '',
    this.currentIndex,
    this.items = const [],
  });

  final String title;
  final int? currentIndex;
  final List<VideoPlaylistEntry> items;

  bool get hasMultiple => items.length > 1;

  /// Resolves the active 0-based index for [currentVideoId], or `-1` if absent.
  int resolveCurrentIndex(String currentVideoId) {
    final idx = currentIndex;
    if (idx != null && idx >= 0 && idx < items.length) return idx;
    final flagged = items.indexWhere((e) => e.isCurrent);
    if (flagged >= 0) return flagged;
    final normalized = currentVideoId.trim();
    if (normalized.isNotEmpty) {
      final matched = items.indexWhere((e) => e.id == normalized);
      if (matched >= 0) return matched;
    }
    return -1;
  }

  /// Returns the next entry after [currentVideoId], or `null` at end of list.
  VideoPlaylistEntry? nextEntryFor(String currentVideoId) {
    final idx = resolveCurrentIndex(currentVideoId);
    if (idx < 0 || idx + 1 >= items.length) return null;
    return items[idx + 1];
  }

  /// Returns the previous entry before [currentVideoId], or `null` at start.
  VideoPlaylistEntry? previousEntryFor(String currentVideoId) {
    final idx = resolveCurrentIndex(currentVideoId);
    if (idx <= 0 || idx >= items.length) return null;
    return items[idx - 1];
  }
}

/// Unified stream line model for [VideoItem] (`apiVersion: 2`).
@immutable
class VideoStreamLine {
  const VideoStreamLine({
    this.id = '',
    required this.name,
    required this.url,
    this.headers = const {},
    this.isDirect = false,
  });

  final String id;
  final String name;
  final String url;
  final Map<String, String> headers;
  final bool isDirect;

  String get effectiveId => id.trim().isNotEmpty ? id.trim() : url;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is VideoStreamLine &&
          other.id == id &&
          other.name == name &&
          other.url == url &&
          other.isDirect == isDirect &&
          mapEquals(other.headers, headers));

  @override
  int get hashCode =>
      Object.hash(id, name, url, isDirect, Object.hashAllUnordered(headers.entries));
}

/// Generic entity aggregation filter sent from detail `chips` to home `getFeed`.
@immutable
class VideoEntityFilter {
  const VideoEntityFilter({
    required this.kind,
    required this.value,
    this.label = '',
    this.title = '',
  });

  final String kind;
  final String value;
  final String label;
  final String title;

  String get effectiveLabel =>
      label.trim().isNotEmpty ? label.trim() : value.trim();

  String get effectiveTitle =>
      title.trim().isNotEmpty ? title.trim() : kind.trim();

  String get bannerText => effectiveTitle.isNotEmpty
      ? '$effectiveTitle · $effectiveLabel'
      : effectiveLabel;

  Map<String, String> toQueryMap() => {
    'kind': kind.trim(),
    'value': value.trim(),
    if (label.trim().isNotEmpty) 'label': label.trim(),
    if (title.trim().isNotEmpty) 'title': title.trim(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is VideoEntityFilter &&
          other.kind == kind &&
          other.value == value &&
          other.label == label &&
          other.title == title);

  @override
  int get hashCode => Object.hash(kind, value, label, title);
}

/// Structured query descriptor used by `HomeHorizontalRailSection.moreQuery`
/// and `getFeed`.
@immutable
class FeedQuery {
  const FeedQuery({
    this.category = '',
    this.sort = '',
    this.keyword = '',
    this.filters = const {},
    this.entityFilter,
  });

  final String category;
  final String sort;
  final String keyword;
  final Map<String, Object?> filters;
  final VideoEntityFilter? entityFilter;

  bool get isEmpty =>
      category.trim().isEmpty &&
      sort.trim().isEmpty &&
      keyword.trim().isEmpty &&
      filters.isEmpty &&
      entityFilter == null;
}

/// Slim strongly-typed domain media item (`apiVersion: 2`).
@immutable
class VideoItem {
  const VideoItem({
    required this.id,
    this.canonicalId,
    this.aliasIds = const [],
    this.sourceId = '',
    required this.title,
    this.coverUrl = '',
    this.coverHeaders = const {},
    this.duration = '',
    this.publishDate = '',
    this.isNsfw = false,
    this.posterSeed = 0,
    this.subtitle = '',
    this.badges = const [],
    this.accessLock,
    this.lines = const [],
    this.sections = const [],
  });

  final String id;
  final String? canonicalId;
  final List<String> aliasIds;
  final String sourceId;
  final String title;
  final String coverUrl;
  final Map<String, String> coverHeaders;
  final String duration;
  final String publishDate;
  final bool isNsfw;
  final int posterSeed;
  final String subtitle;
  final List<String> badges;
  final MediaAccessLock? accessLock;
  final List<VideoStreamLine> lines;
  final List<DetailSection> sections;

  bool get isAccessLocked => accessLock != null;

  /// Effective canonical identifier when declared, else [id].
  String get effectiveCanonicalId {
    final c = canonicalId?.trim() ?? '';
    return c.isNotEmpty ? c : id;
  }

  /// First [DetailPlaylistSection] inside [sections], if any.
  VideoPlaylist? get playlist {
    for (final section in sections) {
      if (section is DetailPlaylistSection) return section.playlist;
    }
    return null;
  }

  /// First [DetailCommentsSection] inside [sections], if any.
  DetailCommentsSection? get commentsSection {
    for (final section in sections) {
      if (section is DetailCommentsSection) return section;
    }
    return null;
  }

  /// Media items extracted from [DetailMediaRailSection] / [DetailMediaGridSection]
  /// for playback neighbor fallback.
  List<VideoItem> get relatedMediaItems {
    final out = <VideoItem>[];
    final seen = <String>{id};
    for (final section in sections) {
      final items = switch (section) {
        DetailMediaRailSection(:final items) => items,
        DetailMediaGridSection(:final items) => items,
        _ => const <VideoItem>[],
      };
      for (final item in items) {
        if (seen.add(item.id)) out.add(item);
      }
    }
    return out;
  }

  /// Ordered searchable text fields inspected by local search query matching.
  List<String> get searchableFields => [
    id,
    if (canonicalId != null && canonicalId!.isNotEmpty) canonicalId!,
    title,
    subtitle,
    ...badges,
  ];

  VideoItem copyWith({
    String? id,
    String? canonicalId,
    bool clearCanonicalId = false,
    List<String>? aliasIds,
    String? sourceId,
    String? title,
    String? coverUrl,
    Map<String, String>? coverHeaders,
    String? duration,
    String? publishDate,
    bool? isNsfw,
    int? posterSeed,
    String? subtitle,
    List<String>? badges,
    MediaAccessLock? accessLock,
    bool clearAccessLock = false,
    List<VideoStreamLine>? lines,
    List<DetailSection>? sections,
  }) {
    return VideoItem(
      id: id ?? this.id,
      canonicalId: clearCanonicalId ? null : (canonicalId ?? this.canonicalId),
      aliasIds: aliasIds ?? this.aliasIds,
      sourceId: sourceId ?? this.sourceId,
      title: title ?? this.title,
      coverUrl: coverUrl ?? this.coverUrl,
      coverHeaders: coverHeaders ?? this.coverHeaders,
      duration: duration ?? this.duration,
      publishDate: publishDate ?? this.publishDate,
      isNsfw: isNsfw ?? this.isNsfw,
      posterSeed: posterSeed ?? this.posterSeed,
      subtitle: subtitle ?? this.subtitle,
      badges: badges ?? this.badges,
      accessLock: clearAccessLock ? null : (accessLock ?? this.accessLock),
      lines: lines ?? this.lines,
      sections: sections ?? this.sections,
    );
  }
}
