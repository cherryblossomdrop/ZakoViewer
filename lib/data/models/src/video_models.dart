import 'package:flutter/foundation.dart';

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

/// Sort dimension options shared across Home feed queries and dialogs.
enum HomeSortDimension {
  views('按观看量'),
  publishDate('按发布日'),
  duration('按总时长');

  const HomeSortDimension(this.label);
  final String label;
}

/// Sort direction options shared across Home feed queries and dialogs.
enum HomeSortDirection {
  desc('降序排列'),
  asc('升序排列');

  const HomeSortDirection(this.label);
  final String label;
}

/// Comment attached to a [VideoItem].
@immutable
class CommentItem {
  const CommentItem({
    required this.author,
    required this.date,
    required this.content,
  });

  final String author;
  final String date;
  final String content;
}

/// Named stream endpoint (direct media URL or embed/redirect page) for a [VideoItem].
@immutable
class VideoStreamLine {
  const VideoStreamLine({
    required this.name,
    required this.url,
    this.headers = const {},
    this.isEmbed = false,
  });

  final String name;
  final String url;
  final Map<String, String> headers;
  final bool isEmbed;
}

/// Semantic category for structured metadata entity chips on detail and home screens.
enum VideoMetadataLinkKind {
  actor('actor', '人物'),
  studio('studio', '机构'),
  series('series', '系列'),
  tag('tag', '标签');

  const VideoMetadataLinkKind(this.wireValue, this.displayLabel);

  final String wireValue;
  final String displayLabel;

  static VideoMetadataLinkKind? fromWire(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    for (final kind in values) {
      if (kind.wireValue == normalized) return kind;
    }
    return null;
  }
}

/// Structured clickable entity chip attached to a [VideoItem].
@immutable
class VideoMetadataLink {
  const VideoMetadataLink({
    required this.kind,
    required this.label,
    required this.queryValue,
  });

  final VideoMetadataLinkKind kind;
  final String label;
  final String queryValue;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is VideoMetadataLink &&
          other.kind == kind &&
          other.label == label &&
          other.queryValue == queryValue);

  @override
  int get hashCode => Object.hash(kind, label, queryValue);
}

/// Structured entity aggregation filter sent from detail chips to home feed.
@immutable
class VideoEntityFilter {
  const VideoEntityFilter({
    required this.kind,
    required this.value,
    this.label = '',
  });

  final VideoMetadataLinkKind kind;
  final String value;
  final String label;

  String get effectiveLabel => label.trim().isNotEmpty ? label.trim() : value.trim();

  String get bannerText => '${kind.displayLabel} · $effectiveLabel';

  Map<String, String> toQueryMap() => {
    'kind': kind.wireValue,
    'value': value.trim(),
    if (label.trim().isNotEmpty) 'label': label.trim(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is VideoEntityFilter &&
          other.kind == kind &&
          other.value == value &&
          other.label == label);

  @override
  int get hashCode => Object.hash(kind, value, label);
}

/// Canonical domain video item used across catalog, detail, player, and lists.
@immutable
class VideoItem {
  const VideoItem({
    required this.id,
    required this.title,
    required this.barcode,
    required this.author,
    required this.viewsCount,
    required this.viewsLabel,
    required this.publishDate,
    required this.timestampDaysAgo,
    required this.duration,
    required this.sizeLabel,
    required this.resolution,
    required this.category,
    required this.tags,
    required this.company,
    required this.series,
    required this.isVip,
    required this.posterSeed,
    this.vipUnlockDays,
    this.vipUnlockMessage,
    this.comments = const [],
    this.coverUrl = '',
    this.videoLines = const [],
    this.mp4Lines = const [],
    this.namedLines = const [],
    this.relatedVideos = const [],
    this.trendingVideos = const [],
    this.sourceId = '',
    this.description = '',
    this.galleryUrls = const [],
    this.metadataLinks = const [],
    this.coverHeaders = const {},
    this.isNsfw = false,
    this.likesCount,
    this.likeRatio,
  });

  final String id;
  final String title;
  final String barcode;
  final String author;
  final int viewsCount;
  final String viewsLabel;
  final String publishDate;
  final int timestampDaysAgo;
  final String duration;
  final String sizeLabel;
  final String resolution;
  final String category;
  final List<String> tags;
  final String company;
  final String series;
  final bool isVip;
  final int posterSeed;
  final int? vipUnlockDays;
  final String? vipUnlockMessage;
  final List<CommentItem> comments;
  final String coverUrl;
  final List<String> videoLines;
  final List<String> mp4Lines;
  final List<VideoStreamLine> namedLines;
  final List<VideoItem> relatedVideos;
  final List<VideoItem> trendingVideos;
  final String sourceId;
  final String description;
  final List<String> galleryUrls;
  final List<VideoMetadataLink> metadataLinks;
  final Map<String, String> coverHeaders;
  final bool isNsfw;
  final int? likesCount;
  final double? likeRatio;

  VideoItem copyWith({
    String? id,
    String? title,
    String? barcode,
    String? author,
    int? viewsCount,
    String? viewsLabel,
    String? publishDate,
    int? timestampDaysAgo,
    String? duration,
    String? sizeLabel,
    String? resolution,
    String? category,
    List<String>? tags,
    String? company,
    String? series,
    bool? isVip,
    int? posterSeed,
    int? vipUnlockDays,
    String? vipUnlockMessage,
    List<CommentItem>? comments,
    String? coverUrl,
    List<String>? videoLines,
    List<String>? mp4Lines,
    List<VideoStreamLine>? namedLines,
    List<VideoItem>? relatedVideos,
    List<VideoItem>? trendingVideos,
    String? sourceId,
    String? description,
    List<String>? galleryUrls,
    List<VideoMetadataLink>? metadataLinks,
    Map<String, String>? coverHeaders,
    bool? isNsfw,
    int? likesCount,
    double? likeRatio,
  }) {
    return VideoItem(
      id: id ?? this.id,
      title: title ?? this.title,
      barcode: barcode ?? this.barcode,
      author: author ?? this.author,
      viewsCount: viewsCount ?? this.viewsCount,
      viewsLabel: viewsLabel ?? this.viewsLabel,
      publishDate: publishDate ?? this.publishDate,
      timestampDaysAgo: timestampDaysAgo ?? this.timestampDaysAgo,
      duration: duration ?? this.duration,
      sizeLabel: sizeLabel ?? this.sizeLabel,
      resolution: resolution ?? this.resolution,
      category: category ?? this.category,
      tags: tags ?? this.tags,
      company: company ?? this.company,
      series: series ?? this.series,
      isVip: isVip ?? this.isVip,
      posterSeed: posterSeed ?? this.posterSeed,
      vipUnlockDays: vipUnlockDays ?? this.vipUnlockDays,
      vipUnlockMessage: vipUnlockMessage ?? this.vipUnlockMessage,
      comments: comments ?? this.comments,
      coverUrl: coverUrl ?? this.coverUrl,
      videoLines: videoLines ?? this.videoLines,
      mp4Lines: mp4Lines ?? this.mp4Lines,
      namedLines: namedLines ?? this.namedLines,
      relatedVideos: relatedVideos ?? this.relatedVideos,
      trendingVideos: trendingVideos ?? this.trendingVideos,
      sourceId: sourceId ?? this.sourceId,
      description: description ?? this.description,
      galleryUrls: galleryUrls ?? this.galleryUrls,
      metadataLinks: metadataLinks ?? this.metadataLinks,
      coverHeaders: coverHeaders ?? this.coverHeaders,
      isNsfw: isNsfw ?? this.isNsfw,
      likesCount: likesCount ?? this.likesCount,
      likeRatio: likeRatio ?? this.likeRatio,
    );
  }

  /// Ordered searchable text fields inspected by search query matching.
  List<String> get searchableFields => [
    id,
    title,
    author,
    barcode,
    company,
    series,
    category,
    ...tags,
  ];
}
