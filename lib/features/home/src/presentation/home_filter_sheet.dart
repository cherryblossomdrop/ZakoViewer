import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../application/home_feed_filter_helper.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_controls.dart';
import 'home_filter_groups_section.dart';

/// Filter options returned by [showHomeFilterDialog].
@immutable
class HomeFilterResult {
  const HomeFilterResult({
    required this.selectedCategory,
    required this.selectedTag,
    required this.includeVip,
    required this.timeRange,
    this.selectedFilters = const {},
  });

  final String selectedCategory;
  final String selectedTag;
  final bool includeVip;
  final HomeTimeRange timeRange;
  final Map<String, List<String>> selectedFilters;
}

/// Opens the source-aware Home filter overlay (sheet on compact, dialog on wide).
Future<HomeFilterResult?> showHomeFilterDialog({
  required BuildContext context,
  required SourceFilterCatalog catalog,
  required String initialCategory,
  required String initialTag,
  required bool initialIncludeVip,
  required HomeTimeRange initialTimeRange,
  Map<String, List<String>> initialFilters = const {},
}) {
  final tokens = AppTokens.of(context);
  final layout = AppLayoutSpec.fromSize(MediaQuery.sizeOf(context));
  if (layout.isCompact) {
    return showZakoAdaptiveOverlay<HomeFilterResult>(
      context: context,
      builder: (_) => _HomeFilterOverlay(
        catalog: catalog,
        initialCategory: initialCategory,
        initialTag: initialTag,
        initialIncludeVip: initialIncludeVip,
        initialTimeRange: initialTimeRange,
        initialFilters: initialFilters,
        isSheet: true,
      ),
    );
  }
  return showDialog<HomeFilterResult>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (_) => _HomeFilterOverlay(
      catalog: catalog,
      initialCategory: initialCategory,
      initialTag: initialTag,
      initialIncludeVip: initialIncludeVip,
      initialTimeRange: initialTimeRange,
      initialFilters: initialFilters,
      isSheet: false,
    ),
  );
}

class _HomeFilterOverlay extends StatefulWidget {
  const _HomeFilterOverlay({
    required this.catalog,
    required this.initialCategory,
    required this.initialTag,
    required this.initialIncludeVip,
    required this.initialTimeRange,
    required this.initialFilters,
    required this.isSheet,
  });

  final SourceFilterCatalog catalog;
  final String initialCategory;
  final String initialTag;
  final bool initialIncludeVip;
  final HomeTimeRange initialTimeRange;
  final Map<String, List<String>> initialFilters;
  final bool isSheet;

  @override
  State<_HomeFilterOverlay> createState() => _HomeFilterOverlayState();
}

class _HomeFilterOverlayState extends State<_HomeFilterOverlay> {
  late String _category = widget.catalog.containsCategory(widget.initialCategory)
      ? widget.initialCategory
      : widget.catalog.defaultCategory;
  late String _tag = widget.catalog.findTag(widget.initialTag)?.label ?? '';
  late bool _includeVip =
      widget.catalog.supportsVipFilter ? widget.initialIncludeVip : true;
  late HomeTimeRange _timeRange = widget.catalog.supportsTimeRangeFilter
      ? widget.initialTimeRange
      : HomeTimeRange.all;
  late Map<String, List<String>> _selectedFilters = {
    for (final e
        in sanitizeSelectedFilterGroups(widget.initialFilters, widget.catalog)
            .entries)
      e.key: List<String>.of(e.value),
  };

  int get _draftSelectionCount {
    var count = 0;
    if (_tag.isNotEmpty) count++;
    for (final values in _selectedFilters.values) {
      count += values.length;
    }
    if (widget.catalog.supportsTimeRangeFilter &&
        _timeRange != HomeTimeRange.all) {
      count++;
    }
    if (widget.catalog.supportsVipFilter && !_includeVip) count++;
    return count;
  }

  void _resetDraft() {
    setState(() {
      _category = widget.catalog.defaultCategory;
      _tag = '';
      _timeRange = HomeTimeRange.all;
      _includeVip = true;
      _selectedFilters = {};
    });
  }

  void _clearGroup(String groupId) {
    if (!_selectedFilters.containsKey(groupId)) return;
    setState(() => _selectedFilters = Map.of(_selectedFilters)..remove(groupId));
  }

  void _toggleGroupOption(SourceFilterGroup group, String value) {
    setState(() {
      final next = Map<String, List<String>>.of(_selectedFilters);
      final current = List<String>.of(next[group.id] ?? const []);
      if (group.isToggle) {
        final onVal = group.effectiveOnValue;
        if (current.contains(onVal)) {
          next.remove(group.id);
        } else {
          next[group.id] = [onVal];
        }
      } else if (group.multiSelect) {
        if (!current.remove(value)) current.add(value);
        if (current.isEmpty) {
          next.remove(group.id);
        } else {
          next[group.id] = current;
        }
      } else {
        if (current.length == 1 && current.first == value) {
          next.remove(group.id);
        } else {
          next[group.id] = [value];
        }
      }
      _selectedFilters = next;
    });
  }

  void _submitDraft() {
    Navigator.of(context).pop(
      HomeFilterResult(
        selectedCategory: _category,
        selectedTag: _tag,
        includeVip: widget.catalog.supportsVipFilter ? _includeVip : true,
        timeRange: widget.catalog.supportsTimeRangeFilter
            ? _timeRange
            : HomeTimeRange.all,
        selectedFilters: sanitizeSelectedFilterGroups(
          _selectedFilters,
          widget.catalog,
        ),
      ),
    );
  }

  Widget _buildSectionTitle(BuildContext context, String label) {
    final tokens = AppTokens.of(context);
    return Text(
      label,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        fontWeight: tokens.headingWeight,
      ),
    );
  }

  Widget _buildFilterSections(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final catalog = widget.catalog;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionTitle(context, '分类'),
        SizedBox(height: tokens.sm),
        Wrap(
          spacing: tokens.sm,
          runSpacing: tokens.xs,
          children: [
            for (final option in catalog.categories)
              ZakoChip(
                label: option.label,
                selected: _category == option.label,
                onTap: () => setState(() => _category = option.label),
              ),
          ],
        ),
        if (catalog.tags.isNotEmpty) ...[
          SizedBox(height: tokens.md),
          _buildSectionTitle(context, '标签'),
          SizedBox(height: tokens.sm),
          Wrap(
            spacing: tokens.sm,
            runSpacing: tokens.xs,
            children: [
              ZakoChip(
                label: '全部',
                selected: _tag.isEmpty,
                onTap: () => setState(() => _tag = ''),
              ),
              for (final tag in catalog.tags)
                ZakoChip(
                  label: tag.label,
                  selected: _tag == tag.label,
                  onTap: () => setState(
                    () => _tag = _tag == tag.label ? '' : tag.label,
                  ),
                ),
            ],
          ),
        ],
        if (catalog.filterGroups.isNotEmpty)
          HomeFilterGroupsSection(
            groups: catalog.filterGroups,
            selectedFilters: _selectedFilters,
            onClearGroup: _clearGroup,
            onToggleOption: _toggleGroupOption,
          ),
        if (catalog.supportsTimeRangeFilter) ...[
          SizedBox(height: tokens.md),
          _buildSectionTitle(context, '时间范围'),
          SizedBox(height: tokens.sm),
          Wrap(
            spacing: tokens.sm,
            runSpacing: tokens.xs,
            children: [
              for (final range in HomeTimeRange.values)
                ZakoChip(
                  label: range.label,
                  selected: _timeRange == range,
                  onTap: () => setState(() => _timeRange = range),
                ),
            ],
          ),
        ],
        if (catalog.supportsVipFilter) ...[
          SizedBox(height: tokens.md),
          _buildSectionTitle(context, '包含'),
          SizedBox(height: tokens.sm),
          ZakoChip(
            label: 'VIP抢先看视频',
            avatarIcon: _includeVip ? icons.check : null,
            selected: _includeVip,
            onTap: () => setState(() => _includeVip = !_includeVip),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);

    final draftCount = _draftSelectionCount;
    final countBadge = draftCount > 0
        ? DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.selectedCardFillColor,
              borderRadius: BorderRadius.circular(tokens.pillRadius),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.sm,
                vertical: tokens.xxs,
              ),
              child: Text(
                '已选 $draftCount',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: tokens.emphasisWeight,
                ),
              ),
            ),
          )
        : null;

    if (!widget.isSheet) {
      return ZakoDialogShell(
        title: '视频综合筛选',
        titleTrailing: countBadge,
        maxWidth: tokens.sheetMaxWidth,
        content: SingleChildScrollView(child: _buildFilterSections(context)),
        actions: [
          ZakoButton(
            label: '重置筛选',
            variant: ZakoButtonVariant.ghost,
            onPressed: _resetDraft,
          ),
          ZakoButton(
            label: '完成筛选',
            variant: ZakoButtonVariant.filled,
            onPressed: _submitDraft,
          ),
        ],
      );
    }

    final maxHeight = MediaQuery.sizeOf(context).height * 0.82;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.lg,
            tokens.md,
            tokens.lg,
            tokens.lg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: tokens.navPillWidth,
                  height: tokens.xxs,
                  decoration: BoxDecoration(
                    color: tokens.borderColor,
                    borderRadius: BorderRadius.circular(tokens.pillRadius),
                  ),
                ),
              ),
              SizedBox(height: tokens.md),
              Row(
                children: [
                  Text(
                    '视频综合筛选',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: tokens.headingWeight,
                    ),
                  ),
                  if (countBadge != null) ...[
                    SizedBox(width: tokens.xs),
                    countBadge,
                  ],
                  const Spacer(),
                  ZakoButton(
                    label: '重置筛选',
                    variant: ZakoButtonVariant.ghost,
                    onPressed: _resetDraft,
                  ),
                ],
              ),
              SizedBox(height: tokens.sm),
              Flexible(
                child: SingleChildScrollView(
                  child: _buildFilterSections(context),
                ),
              ),
              SizedBox(height: tokens.md),
              ZakoButton(
                label: '完成筛选',
                variant: ZakoButtonVariant.filled,
                expand: true,
                onPressed: _submitDraft,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
