import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/data/models/models_api.dart';

/// Category option exposed by a [VideoDataSource] filter catalog (`apiVersion: 2`).
@immutable
class SourceCategoryOption {
  const SourceCategoryOption({
    required this.label,
    this.value = '',
    this.defaultOrder = '',
  });

  final String label;
  final String value;
  final String defaultOrder;

  String get effectiveValue => value.trim().isNotEmpty ? value.trim() : label;

  SourceCategoryOption copyWith({
    String? label,
    String? value,
    String? defaultOrder,
  }) {
    return SourceCategoryOption(
      label: label ?? this.label,
      value: value ?? this.value,
      defaultOrder: defaultOrder ?? this.defaultOrder,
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

/// Sort option exposed by a dynamic [VideoDataSource] filter catalog.
@immutable
class SourceSortOption {
  const SourceSortOption({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;
}

/// Source-scoped catalog of categories, sorts, filter groups, and capabilities.
@immutable
class SourceFilterCatalog {
  const SourceFilterCatalog({
    required this.sourceId,
    required this.categories,
    this.sortOptions = const [],
    this.filterGroups = const [],
    this.supportsTimeRangeFilter = true,
  });

  final String sourceId;
  final List<SourceCategoryOption> categories;
  final List<SourceSortOption> sortOptions;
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

  SourceCategoryOption? findCategory(String labelOrValue) {
    final trimmed = labelOrValue.trim();
    if (trimmed.isEmpty) return null;
    for (final option in categories) {
      if (option.label == trimmed || option.value == trimmed) return option;
    }
    return null;
  }

  bool containsCategory(String labelOrValue) =>
      findCategory(labelOrValue) != null;

  SourceFilterCatalog copyWith({
    List<SourceCategoryOption>? categories,
    List<SourceSortOption>? sortOptions,
    List<SourceFilterGroup>? filterGroups,
    bool? supportsTimeRangeFilter,
  }) {
    return SourceFilterCatalog(
      sourceId: sourceId,
      categories: categories ?? this.categories,
      sortOptions: sortOptions ?? this.sortOptions,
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
  );
}

/// Builds the offline seed filter catalog from [catalogVideos].
SourceFilterCatalog buildOfflineFilterCatalog(List<VideoItem> catalogVideos) {
  const baseCategories = <String>['推荐', '最新', '热门', '精选'];
  return SourceFilterCatalog(
    sourceId: 'offline',
    categories: [
      for (final label in baseCategories) SourceCategoryOption(label: label),
    ],
  );
}

/// Manages runtime-registered per-source filter catalogs.
class SourceFilterCatalogNotifier
    extends Notifier<Map<String, SourceFilterCatalog>> {
  @override
  Map<String, SourceFilterCatalog> build() => const {};

  /// Registers or refreshes a dynamic plugin's filter catalog at runtime.
  void registerPluginCatalog(SourceFilterCatalog catalog) {
    final key = catalog.sourceId.trim();
    if (key.isEmpty) return;
    state = {...state, key: catalog};
  }

  /// Removes a dynamic plugin's filter catalog when disabled or uninstalled.
  void removePluginCatalog(String sourceId) {
    final key = sourceId.trim();
    if (key.isEmpty || !state.containsKey(key)) return;
    final next = Map<String, SourceFilterCatalog>.of(state)..remove(key);
    state = next;
  }
}

final sourceFilterCatalogStoreProvider =
    NotifierProvider<
      SourceFilterCatalogNotifier,
      Map<String, SourceFilterCatalog>
    >(SourceFilterCatalogNotifier.new);
