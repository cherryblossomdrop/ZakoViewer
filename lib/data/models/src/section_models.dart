part of 'video_models.dart';

/// Controlled semantic section model for Home (`getHomeSections()`, `apiVersion: 2`).
sealed class HomeSection {
  const HomeSection();

  List<VideoItem> get items;
}

/// Top featured banner / carousel section on Home.
@immutable
class HomeCarouselSection extends HomeSection {
  const HomeCarouselSection({required this.items});

  @override
  final List<VideoItem> items;
}

/// Horizontal scrolling media rail with optional "More" jump to `getFeed`.
@immutable
class HomeHorizontalRailSection extends HomeSection {
  const HomeHorizontalRailSection({
    required this.id,
    required this.title,
    this.cardAspect = MediaCardAspect.landscape,
    required this.items,
    this.moreQuery,
  });

  final String id;
  final String title;
  final MediaCardAspect cardAspect;
  @override
  final List<VideoItem> items;
  final FeedQuery? moreQuery;
}

/// Multi-column media grid section; when placed last with [hasMore], triggers
/// paginated `getFeed` loading on scroll.
@immutable
class HomeGridSection extends HomeSection {
  const HomeGridSection({
    this.title = '',
    this.cardAspect = MediaCardAspect.landscape,
    required this.items,
    this.hasMore = false,
  });

  final String title;
  final MediaCardAspect cardAspect;
  @override
  final List<VideoItem> items;
  final bool hasMore;

  HomeGridSection copyWith({
    String? title,
    MediaCardAspect? cardAspect,
    List<VideoItem>? items,
    bool? hasMore,
  }) => HomeGridSection(
    title: title ?? this.title,
    cardAspect: cardAspect ?? this.cardAspect,
    items: items ?? this.items,
    hasMore: hasMore ?? this.hasMore,
  );
}

/// Controlled semantic section model for Detail (`getDetail()`, `apiVersion: 2`).
sealed class DetailSection {
  const DetailSection();
}

/// Single key-value metric pill inside [DetailMetricsSection].
@immutable
class DetailMetricItem {
  const DetailMetricItem({
    this.icon = '',
    this.label = '',
    required this.value,
  });

  final String icon;
  final String label;
  final String value;

  /// Person-entity aggregation for legacy metrics that carry a person name
  /// as [value] (plugins should prefer a `chips` section, whose title/kind
  /// declare the semantics). A generic author label is not trusted as a
  /// role name, so it yields a neutral title (name only); an explicit
  /// performer/creator label from the plugin is preserved as the title.
  VideoEntityFilter? get entityFilter {
    final name = value.trim();
    if (name.isEmpty) return null;
    final role = label.trim();
    final kind = switch (role.toLowerCase()) {
      '作者' || 'author' => 'author',
      '人物' || '主创' || 'actor' || 'performer' =>
        'performer',
      '创作者' || 'creator' => 'creator',
      _ => '',
    };
    if (kind.isEmpty) return null;
    return VideoEntityFilter(
      kind: kind,
      value: name,
      label: name,
      title: kind == 'author' ? '' : role,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is DetailMetricItem &&
          other.icon == icon &&
          other.label == label &&
          other.value == value);

  @override
  int get hashCode => Object.hash(icon, label, value);
}

/// Metrics bar (views, likes, ratio, code, etc.) without host business coupling.
@immutable
class DetailMetricsSection extends DetailSection {
  const DetailMetricsSection({required this.items});

  final List<DetailMetricItem> items;
}

/// Collapsible 3-line text block (description, notes, etc.).
@immutable
class DetailTextSection extends DetailSection {
  const DetailTextSection({
    required this.title,
    required this.content,
  });

  final String title;
  final String content;
}

/// Single clickable chip inside [DetailChipsSection].
@immutable
class DetailChipItem {
  const DetailChipItem({
    required this.label,
    required this.kind,
    required this.value,
  });

  final String label;
  final String kind;
  final String value;

  /// Aggregation filter for this chip. The plugin-declared [kind] wins over
  /// the section title for person semantics, so a performer/creator kind
  /// is never presented under a generic author heading.
  VideoEntityFilter entityFilter({String sectionTitle = ''}) {
    final title = sectionTitle.trim();
    final resolvedTitle = switch (kind.trim().toLowerCase()) {
      'performer' || 'actor' || 'cast' =>
        title.isEmpty ? '人物' : title,
      'creator' || 'uploader' => title.isEmpty ? '创作者' : title,
      _ => title,
    };
    return VideoEntityFilter(
      kind: kind.trim(),
      value: value.trim(),
      label: label.trim(),
      title: resolvedTitle,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is DetailChipItem &&
          other.label == label &&
          other.kind == kind &&
          other.value == value);

  @override
  int get hashCode => Object.hash(label, kind, value);
}

/// Plugin-named chip group (e.g. 人物 / 机构 / 标签) routing to entity aggregation.
@immutable
class DetailChipsSection extends DetailSection {
  const DetailChipsSection({
    required this.title,
    required this.items,
  });

  final String title;
  final List<DetailChipItem> items;
}

/// Ordered playlist / episodes section powering player prev/next, auto-next,
/// and batch download.
@immutable
class DetailPlaylistSection extends DetailSection {
  const DetailPlaylistSection({required this.playlist});

  final VideoPlaylist playlist;

  String get title => playlist.title;
  int? get currentIndex => playlist.currentIndex;
  List<VideoPlaylistEntry> get items => playlist.items;
}

/// Single preview image item inside [DetailGallerySection].
@immutable
class DetailGalleryItem {
  const DetailGalleryItem({
    required this.url,
    this.thumbUrl = '',
  });

  final String url;
  final String thumbUrl;

  String get effectiveThumbUrl => thumbUrl.trim().isNotEmpty ? thumbUrl : url;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is DetailGalleryItem &&
          other.url == url &&
          other.thumbUrl == thumbUrl);

  @override
  int get hashCode => Object.hash(url, thumbUrl);
}

/// Preview gallery strip with fullscreen zoom viewer.
@immutable
class DetailGallerySection extends DetailSection {
  const DetailGallerySection({
    this.title = '',
    required this.items,
  });

  final String title;
  final List<DetailGalleryItem> items;
}

/// Horizontal scrolling related media rail inside Detail.
@immutable
class DetailMediaRailSection extends DetailSection {
  const DetailMediaRailSection({
    required this.title,
    this.cardAspect = MediaCardAspect.landscape,
    required this.items,
  });

  final String title;
  final MediaCardAspect cardAspect;
  final List<VideoItem> items;
}

/// Multi-column related media grid inside Detail.
@immutable
class DetailMediaGridSection extends DetailSection {
  const DetailMediaGridSection({
    required this.title,
    this.cardAspect = MediaCardAspect.landscape,
    required this.items,
  });

  final String title;
  final MediaCardAspect cardAspect;
  final List<VideoItem> items;
}

/// Strictly lazy-loaded comments anchor inside Detail (0 requests while collapsed).
@immutable
class DetailCommentsSection extends DetailSection {
  const DetailCommentsSection({
    this.title = '',
    this.totalCount,
  });

  final String title;
  final int? totalCount;
}
