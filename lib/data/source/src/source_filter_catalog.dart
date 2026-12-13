import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'video_data_source.dart';

/// Category option exposed by a specific [VideoDataSource] filter catalog.
@immutable
class SourceCategoryOption {
  const SourceCategoryOption({
    required this.label,
    this.order = '',
    this.channelId = '',
    this.tagQuery = '',
  });

  final String label;
  final String order;
  final String channelId;
  final String tagQuery;

  SourceCategoryOption copyWith({
    String? label,
    String? order,
    String? channelId,
    String? tagQuery,
  }) {
    return SourceCategoryOption(
      label: label ?? this.label,
      order: order ?? this.order,
      channelId: channelId ?? this.channelId,
      tagQuery: tagQuery ?? this.tagQuery,
    );
  }
}

/// Tag option exposed by a specific [VideoDataSource] filter catalog.
@immutable
class SourceTagOption {
  const SourceTagOption({
    required this.label,
    required this.queryValue,
  });

  final String label;
  final String queryValue;
}

/// Source-scoped catalog of supported categories, tags, and VIP capability.
@immutable
class SourceFilterCatalog {
  const SourceFilterCatalog({
    required this.sourceId,
    required this.categories,
    required this.tags,
    required this.supportsVipFilter,
  });

  final String sourceId;
  final List<SourceCategoryOption> categories;
  final List<SourceTagOption> tags;
  final bool supportsVipFilter;

  String get defaultCategory =>
      categories.isNotEmpty ? categories.first.label : '推荐';

  SourceCategoryOption? findCategory(String label) {
    final trimmed = label.trim();
    if (trimmed.isEmpty) return null;
    for (final option in categories) {
      if (option.label == trimmed) return option;
    }
    return null;
  }

  SourceTagOption? findTag(String label) {
    final trimmed = label.trim();
    if (trimmed.isEmpty) return null;
    for (final option in tags) {
      if (option.label == trimmed) return option;
    }
    final lower = trimmed.toLowerCase();
    for (final option in tags) {
      if (option.label.toLowerCase() == lower ||
          option.queryValue.toLowerCase() == lower) {
        return option;
      }
    }
    return null;
  }

  bool containsCategory(String label) => findCategory(label) != null;

  bool containsTag(String label) =>
      label.trim().isEmpty || findTag(label) != null;

  SourceFilterCatalog copyWith({
    List<SourceCategoryOption>? categories,
    List<SourceTagOption>? tags,
    bool? supportsVipFilter,
  }) {
    return SourceFilterCatalog(
      sourceId: sourceId,
      categories: categories ?? this.categories,
      tags: tags ?? this.tags,
      supportsVipFilter: supportsVipFilter ?? this.supportsVipFilter,
    );
  }
}

/// Baseline CosAV filter catalog matching original CosAV channels and tags.
const SourceFilterCatalog kDefaultCosAvFilterCatalog = SourceFilterCatalog(
  sourceId: 'cosav',
  supportsVipFilter: true,
  categories: [
    SourceCategoryOption(label: '推荐'),
    SourceCategoryOption(label: '热门', order: 'mv'),
    SourceCategoryOption(label: '最新', order: 'mr'),
    SourceCategoryOption(label: '独家', tagQuery: '独家'),
    SourceCategoryOption(label: '动漫', tagQuery: '动漫'),
    SourceCategoryOption(label: '国产', tagQuery: '国产'),
    SourceCategoryOption(label: '同人', tagQuery: '同人'),
    SourceCategoryOption(label: '剧情', tagQuery: '剧情'),
  ],
  tags: [
    SourceTagOption(label: '独家', queryValue: '独家'),
    SourceTagOption(label: 'Cosplay', queryValue: 'Cosplay'),
    SourceTagOption(label: '白丝', queryValue: '白丝'),
    SourceTagOption(label: '黑丝', queryValue: '黑丝'),
    SourceTagOption(label: '制服', queryValue: '制服'),
    SourceTagOption(label: '护士', queryValue: '护士'),
    SourceTagOption(label: '旗袍', queryValue: '旗袍'),
    SourceTagOption(label: '学生', queryValue: '学生'),
    SourceTagOption(label: '萝莉', queryValue: '萝莉'),
    SourceTagOption(label: '剧情', queryValue: '剧情'),
    SourceTagOption(label: '探花', queryValue: '探花'),
    SourceTagOption(label: '极品', queryValue: '极品'),
    SourceTagOption(label: '无套', queryValue: '无套'),
  ],
);

/// Baseline JavGuru filter catalog mapped strictly to real `jav.guru` routes.
const SourceFilterCatalog kDefaultJavGuruFilterCatalog = SourceFilterCatalog(
  sourceId: 'javguru',
  supportsVipFilter: false,
  categories: [
    SourceCategoryOption(label: '推荐'),
    SourceCategoryOption(label: '热门', order: 'mv'),
    SourceCategoryOption(label: '英文字幕', channelId: 'english-subtitled'),
    SourceCategoryOption(label: '无码', channelId: 'jav-uncensored'),
    SourceCategoryOption(label: '素人', channelId: 'amateur'),
    SourceCategoryOption(label: 'FC2', channelId: 'fc2'),
  ],
  tags: [
    SourceTagOption(label: 'HD', queryValue: 'hd'),
    SourceTagOption(label: '4K', queryValue: '4k'),
    SourceTagOption(label: 'Cosplay', queryValue: 'cosplay'),
    SourceTagOption(label: 'VR', queryValue: 'vr'),
    SourceTagOption(label: 'Drama', queryValue: 'drama'),
    SourceTagOption(label: 'OL', queryValue: 'ol'),
    SourceTagOption(label: 'Nurse', queryValue: 'nurse'),
    SourceTagOption(label: 'Schoolgirl', queryValue: 'schoolgirl'),
    SourceTagOption(label: 'Stockings', queryValue: 'stockings'),
    SourceTagOption(label: 'Big Tits', queryValue: 'big-tits'),
    SourceTagOption(label: 'Married', queryValue: 'married-woman'),
    SourceTagOption(label: 'Creampie', queryValue: 'creampie'),
  ],
);

/// Builds the dynamic offline seed filter catalog from [catalogVideos].
SourceFilterCatalog buildOfflineFilterCatalog(List<VideoItem> catalogVideos) {
  const baseCategories = <String>['推荐', '最新', '热门', '精选'];
  final seenCategories = <String>{...baseCategories};
  final categories = <SourceCategoryOption>[
    for (final label in baseCategories) SourceCategoryOption(label: label),
  ];
  final seenTags = <String>{};
  final tags = <SourceTagOption>[];

  for (final item in catalogVideos) {
    final category = item.category.trim();
    if (category.isNotEmpty && seenCategories.add(category)) {
      categories.add(SourceCategoryOption(label: category));
    }
    for (final rawTag in item.tags) {
      final tag = rawTag.trim();
      if (tag.isNotEmpty && seenTags.add(tag.toLowerCase())) {
        tags.add(SourceTagOption(label: tag, queryValue: tag));
        if (tags.length >= 24) break;
      }
    }
  }

  return SourceFilterCatalog(
    sourceId: 'offline',
    categories: List.unmodifiable(categories),
    tags: List.unmodifiable(tags),
    supportsVipFilter: true,
  );
}

/// Manages runtime-enriched per-source categories and tags.
class SourceFilterCatalogNotifier extends Notifier<Map<String, SourceFilterCatalog>> {
  static final RegExp _digitsOnlyRe = RegExp(r'^\d+$');
  static final RegExp _barcodeRe = RegExp(r'^[A-Za-z]{2,6}-\d+$');

  @override
  Map<String, SourceFilterCatalog> build() => const {
    'cosav': kDefaultCosAvFilterCatalog,
    'javguru': kDefaultJavGuruFilterCatalog,
  };

  /// Merges remote `/video/categories` channels into the CosAV catalog.
  void mergeCosAvCategories(List<({String chid, String name})> remote) {
    if (remote.isEmpty) return;
    final current = state['cosav'] ?? kDefaultCosAvFilterCatalog;
    final updated = List<SourceCategoryOption>.of(current.categories);
    var changed = false;

    for (final entry in remote) {
      final chid = entry.chid.trim();
      final name = entry.name.trim();
      if (chid.isEmpty ||
          name.isEmpty ||
          chid.toLowerCase() == 'cos' ||
          name == 'COS图' ||
          chid == 'exclusive' ||
          chid == 'new' ||
          chid == 'hot') {
        continue;
      }
      final idx = updated.indexWhere((c) => c.label == name);
      if (idx >= 0) {
        if (updated[idx].channelId != chid) {
          updated[idx] = updated[idx].copyWith(channelId: chid);
          changed = true;
        }
      } else if (updated.length < 14 &&
          !updated.any((c) => c.channelId == chid)) {
        updated.add(SourceCategoryOption(label: name, channelId: chid));
        changed = true;
      }
    }

    if (changed) {
      state = {
        ...state,
        'cosav': current.copyWith(categories: List.unmodifiable(updated)),
      };
    }
  }

  /// Appends clean observed tags from loaded CosAV [items] into the CosAV catalog.
  void recordObservedCosAvTags(Iterable<VideoItem> items) {
    final current = state['cosav'] ?? kDefaultCosAvFilterCatalog;
    if (current.tags.length >= 24) return;

    final updated = List<SourceTagOption>.of(current.tags);
    final seenLower = {for (final t in updated) t.label.toLowerCase()};
    var changed = false;

    for (final item in items) {
      if (item.sourceId != 'cosav') continue;
      for (final raw in item.tags) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty ||
            trimmed.length > 10 ||
            _digitsOnlyRe.hasMatch(trimmed) ||
            _barcodeRe.hasMatch(trimmed)) {
          continue;
        }
        if (seenLower.add(trimmed.toLowerCase())) {
          updated.add(SourceTagOption(label: trimmed, queryValue: trimmed));
          changed = true;
          if (updated.length >= 24) break;
        }
      }
      if (updated.length >= 24) break;
    }

    if (changed) {
      state = {
        ...state,
        'cosav': current.copyWith(tags: List.unmodifiable(updated)),
      };
    }
  }

  /// Merges `/category/<slug>/` and `/tag/<slug>/` links harvested from JavGuru HTML.
  void mergeJavGuruTaxonomies({
    required List<({String label, String slug})> categories,
    required List<({String label, String slug})> tags,
  }) {
    if (categories.isEmpty && tags.isEmpty) return;
    final current = state['javguru'] ?? kDefaultJavGuruFilterCatalog;
    final nextCategories = List<SourceCategoryOption>.of(current.categories);
    final nextTags = List<SourceTagOption>.of(current.tags);
    final seenCatSlugs = {
      for (final c in nextCategories)
        if (c.channelId.isNotEmpty) c.channelId.toLowerCase(),
    };
    final seenCatLabels = {
      for (final c in nextCategories) c.label.toLowerCase(),
    };
    final seenTagSlugs = {
      for (final t in nextTags) t.queryValue.toLowerCase(),
    };
    final seenTagLabels = {
      for (final t in nextTags) t.label.toLowerCase(),
    };

    var changed = false;
    for (final entry in categories) {
      final slug = entry.slug.trim().toLowerCase();
      final label = entry.label.trim();
      if (slug.isEmpty || label.isEmpty || nextCategories.length >= 12) continue;
      if (seenCatSlugs.contains(slug) ||
          seenCatLabels.contains(label.toLowerCase())) {
        continue;
      }
      seenCatSlugs.add(slug);
      seenCatLabels.add(label.toLowerCase());
      nextCategories.add(SourceCategoryOption(label: label, channelId: slug));
      changed = true;
    }

    for (final entry in tags) {
      final slug = entry.slug.trim().toLowerCase();
      final label = entry.label.trim();
      if (slug.isEmpty || label.isEmpty || nextTags.length >= 24) continue;
      if (seenTagSlugs.contains(slug) ||
          seenTagLabels.contains(label.toLowerCase())) {
        continue;
      }
      seenTagSlugs.add(slug);
      seenTagLabels.add(label.toLowerCase());
      nextTags.add(SourceTagOption(label: label, queryValue: slug));
      changed = true;
    }

    if (changed) {
      state = {
        ...state,
        'javguru': current.copyWith(
          categories: List.unmodifiable(nextCategories),
          tags: List.unmodifiable(nextTags),
        ),
      };
    }
  }
}

final sourceFilterCatalogStoreProvider =
    NotifierProvider<
      SourceFilterCatalogNotifier,
      Map<String, SourceFilterCatalog>
    >(SourceFilterCatalogNotifier.new);

/// Active [SourceFilterCatalog] resolved dynamically for the current data source.
final activeSourceFilterCatalogProvider = Provider<SourceFilterCatalog>((ref) {
  final isLiveMode = ref.watch(liveNetworkModeProvider);
  if (!isLiveMode) {
    final catalog = ref.watch(catalogVideosProvider);
    return buildOfflineFilterCatalog(catalog);
  }

  final activeSource = ref.watch(activeDataSourceProvider);
  final configuredSourceId = ref.watch(
    settingsProvider.select((s) => s.activeSourceId),
  );
  final store = ref.watch(sourceFilterCatalogStoreProvider);
  final sourceId = activeSource?.id ??
      (configuredSourceId == 'javguru' ? 'javguru' : 'cosav');
  return store[sourceId] ??
      (sourceId == 'javguru'
          ? kDefaultJavGuruFilterCatalog
          : kDefaultCosAvFilterCatalog);
});
