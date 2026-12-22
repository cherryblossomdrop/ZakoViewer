import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/data/models/models_api.dart';

/// Category option exposed by a specific [VideoDataSource] filter catalog.
@immutable
class SourceCategoryOption {
  const SourceCategoryOption({
    required this.label,
    this.order = '',
    this.defaultOrder = '',
    this.channelId = '',
    this.tagQuery = '',
  });

  final String label;
  final String order;
  final String defaultOrder;
  final String channelId;
  final String tagQuery;

  SourceCategoryOption copyWith({
    String? label,
    String? order,
    String? defaultOrder,
    String? channelId,
    String? tagQuery,
  }) {
    return SourceCategoryOption(
      label: label ?? this.label,
      order: order ?? this.order,
      defaultOrder: defaultOrder ?? this.defaultOrder,
      channelId: channelId ?? this.channelId,
      tagQuery: tagQuery ?? this.tagQuery,
    );
  }
}

/// Option inside a [SourceFilterGroup].
@immutable
class SourceFilterOption {
  const SourceFilterOption({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;
}

/// Rendering and wire-value control type for a [SourceFilterGroup].
enum SourceFilterControlType {
  chips('chips'),
  toggle('toggle');

  const SourceFilterControlType(this.wireValue);
  final String wireValue;

  static SourceFilterControlType fromWire(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    return normalized == 'toggle'
        ? SourceFilterControlType.toggle
        : SourceFilterControlType.chips;
  }
}

/// Orthogonal single- or multi-select filter dimension declared by a plugin.
@immutable
class SourceFilterGroup {
  const SourceFilterGroup({
    required this.id,
    required this.label,
    this.multiSelect = false,
    this.options = const [],
    this.controlType = SourceFilterControlType.chips,
    this.onValue = '',
    this.offValue = '',
  });

  final String id;
  final String label;
  final bool multiSelect;
  final List<SourceFilterOption> options;
  final SourceFilterControlType controlType;
  final String onValue;
  final String offValue;

  bool get isToggle => controlType == SourceFilterControlType.toggle;

  /// Effective wire value transmitted when a toggle group is switched ON.
  /// Falls back to `options.first.value`, then `'1'` if omitted.
  String get effectiveOnValue {
    final explicit = onValue.trim();
    if (explicit.isNotEmpty) return explicit;
    if (options.isNotEmpty && options.first.value.trim().isNotEmpty) {
      return options.first.value.trim();
    }
    return '1';
  }

  /// Optional wire value transmitted when a toggle group is switched OFF.
  /// Empty string omits `filters[group.id]` when OFF.
  String get effectiveOffValue => offValue.trim();

  SourceFilterOption? findOption(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    for (final option in options) {
      if (option.value == trimmed) return option;
    }
    return null;
  }

  bool containsValue(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return false;
    if (isToggle) return trimmed == effectiveOnValue;
    return findOption(trimmed) != null;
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

/// Sort option exposed by a dynamic [VideoDataSource] filter catalog.
@immutable
class SourceSortOption {
  const SourceSortOption({
    required this.label,
    required this.orderValue,
  });

  final String label;
  final String orderValue;
}

/// Source-scoped catalog of supported categories, tags, sorts, filter groups, and capabilities.
@immutable
class SourceFilterCatalog {
  const SourceFilterCatalog({
    required this.sourceId,
    required this.categories,
    required this.tags,
    required this.supportsVipFilter,
    this.sortOptions = const [],
    this.filterGroups = const [],
    this.supportsTimeRangeFilter = true,
  });

  final String sourceId;
  final List<SourceCategoryOption> categories;
  final List<SourceTagOption> tags;
  final List<SourceSortOption> sortOptions;
  final bool supportsVipFilter;
  final List<SourceFilterGroup> filterGroups;
  final bool supportsTimeRangeFilter;

  String get defaultCategory =>
      categories.isNotEmpty ? categories.first.label : '推荐';

  SourceFilterGroup? findFilterGroup(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return null;
    for (final group in filterGroups) {
      if (group.id == trimmed) return group;
    }
    return null;
  }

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
    List<SourceSortOption>? sortOptions,
    bool? supportsVipFilter,
    List<SourceFilterGroup>? filterGroups,
    bool? supportsTimeRangeFilter,
  }) {
    return SourceFilterCatalog(
      sourceId: sourceId,
      categories: categories ?? this.categories,
      tags: tags ?? this.tags,
      sortOptions: sortOptions ?? this.sortOptions,
      supportsVipFilter: supportsVipFilter ?? this.supportsVipFilter,
      filterGroups: filterGroups ?? this.filterGroups,
      supportsTimeRangeFilter:
          supportsTimeRangeFilter ?? this.supportsTimeRangeFilter,
    );
  }
}

/// Returns the neutral baseline [SourceFilterCatalog] for [sourceId].
SourceFilterCatalog defaultFilterCatalogForSource(String sourceId) {
  final normalized = sourceId.trim();
  return SourceFilterCatalog(
    sourceId: normalized,
    categories: const [SourceCategoryOption(label: '推荐')],
    tags: const [],
    supportsVipFilter: false,
  );
}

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
  Map<String, SourceFilterCatalog> build() => const {};

  /// Registers or refreshes a dynamic plugin's filter catalog at runtime.
  void registerPluginCatalog(SourceFilterCatalog catalog) {
    final key = catalog.sourceId.trim();
    if (key.isEmpty) return;
    state = {
      ...state,
      key: catalog,
    };
  }

  /// Removes a dynamic plugin's filter catalog when disabled or uninstalled.
  void removePluginCatalog(String sourceId) {
    final key = sourceId.trim();
    if (key.isEmpty || !state.containsKey(key)) return;
    final next = Map<String, SourceFilterCatalog>.of(state)..remove(key);
    state = next;
  }

  /// Dispatches remote category enrichment for the matching [sourceId].
  void mergeRemoteCategories(
    String sourceId,
    List<({String chid, String name})> remote, {
    SourceFilterCatalog? baseCatalog,
  }) {
    final normalized = sourceId.trim();
    if (normalized.isEmpty || remote.isEmpty) return;
    final current =
        state[normalized] ??
        baseCatalog ??
        defaultFilterCatalogForSource(normalized);
    final updated = List<SourceCategoryOption>.of(current.categories);
    var changed = false;
    for (final entry in remote) {
      final chid = entry.chid.trim();
      final name = entry.name.trim();
      if (chid.isEmpty || name.isEmpty || updated.length >= 24) continue;
      if (!updated.any((c) => c.label == name || c.channelId == chid)) {
        updated.add(SourceCategoryOption(label: name, channelId: chid));
        changed = true;
      }
    }
    if (changed) {
      state = {
        ...state,
        normalized: current.copyWith(categories: List.unmodifiable(updated)),
      };
    }
  }

  /// Records observed item tags for the matching [sourceId].
  void recordObservedTags(
    String sourceId,
    Iterable<VideoItem> items, {
    SourceFilterCatalog? baseCatalog,
  }) {
    final normalized = sourceId.trim();
    if (normalized.isEmpty) return;
    final current =
        state[normalized] ??
        baseCatalog ??
        defaultFilterCatalogForSource(normalized);
    if (current.tags.length >= 30) return;
    final updated = List<SourceTagOption>.of(current.tags);
    final seenLower = {for (final t in updated) t.label.toLowerCase()};
    var changed = false;
    for (final item in items) {
      if (item.sourceId != normalized) continue;
      for (final raw in item.tags) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty ||
            trimmed.length > 24 ||
            _digitsOnlyRe.hasMatch(trimmed) ||
            _barcodeRe.hasMatch(trimmed)) {
          continue;
        }
        if (seenLower.add(trimmed.toLowerCase())) {
          updated.add(SourceTagOption(label: trimmed, queryValue: trimmed));
          changed = true;
          if (updated.length >= 30) break;
        }
      }
      if (updated.length >= 30) break;
    }
    if (changed) {
      state = {
        ...state,
        normalized: current.copyWith(tags: List.unmodifiable(updated)),
      };
    }
  }
}

final sourceFilterCatalogStoreProvider =
    NotifierProvider<
      SourceFilterCatalogNotifier,
      Map<String, SourceFilterCatalog>
    >(SourceFilterCatalogNotifier.new);
