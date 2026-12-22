import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_text_field.dart';

/// Option count above which a `chips` filter group defaults to collapsed with
/// an in-group local keyword search input.
const int kCollapsibleFilterGroupThreshold = 16;

/// Renders plugin-declared orthogonal single/multi-select and boolean toggle
/// filter groups inside the Home filter overlay.
class HomeFilterGroupsSection extends StatelessWidget {
  const HomeFilterGroupsSection({
    super.key,
    required this.groups,
    required this.selectedFilters,
    required this.onClearGroup,
    required this.onToggleOption,
  });

  final List<SourceFilterGroup> groups;
  final Map<String, List<String>> selectedFilters;
  final ValueChanged<String> onClearGroup;
  final void Function(SourceFilterGroup group, String value) onToggleOption;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final group in groups) ...[
          SizedBox(height: tokens.md),
          if (group.isToggle)
            _ToggleFilterGroupRow(
              group: group,
              isOn: (selectedFilters[group.id] ?? const []).contains(
                group.effectiveOnValue,
              ),
              tokens: tokens,
              theme: theme,
              colorScheme: colorScheme,
              onToggle: () => onToggleOption(group, group.effectiveOnValue),
            )
          else if (group.options.length > kCollapsibleFilterGroupThreshold)
            _CollapsibleChipsFilterGroup(
              key: ValueKey<String>('filter_group_${group.id}'),
              group: group,
              selectedValues: selectedFilters[group.id] ?? const [],
              onClear: () => onClearGroup(group.id),
              onToggle: (value) => onToggleOption(group, value),
            )
          else
            _ShortChipsFilterGroup(
              group: group,
              selectedValues: selectedFilters[group.id] ?? const [],
              tokens: tokens,
              icons: icons,
              theme: theme,
              colorScheme: colorScheme,
              onClear: () => onClearGroup(group.id),
              onToggle: (value) => onToggleOption(group, value),
            ),
        ],
      ],
    );
  }
}

class _ToggleFilterGroupRow extends StatelessWidget {
  const _ToggleFilterGroupRow({
    required this.group,
    required this.isOn,
    required this.tokens,
    required this.theme,
    required this.colorScheme,
    required this.onToggle,
  });

  final SourceFilterGroup group;
  final bool isOn;
  final AppTokens tokens;
  final ThemeData theme;
  final ColorScheme colorScheme;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final firstOptLabel = group.options.isNotEmpty
        ? group.options.first.label.trim()
        : '';
    final subtitle =
        (firstOptLabel.isNotEmpty && firstOptLabel != group.label)
        ? firstOptLabel
        : (isOn ? '已开启' : '未开启');

    return ZakoCard(
      selected: isOn,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.md,
        vertical: tokens.sm,
      ),
      onTap: onToggle,
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  group.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: tokens.headingWeight,
                  ),
                ),
                SizedBox(height: tokens.xxs),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: isOn
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: tokens.sm),
          ZakoSwitch(
            value: isOn,
            onChanged: (_) => onToggle(),
          ),
        ],
      ),
    );
  }
}

class _SelectedCountPill extends StatelessWidget {
  const _SelectedCountPill({
    required this.count,
    required this.tokens,
    required this.theme,
    required this.colorScheme,
  });

  final int count;
  final AppTokens tokens;
  final ThemeData theme;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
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
          '已选 $count',
          style: theme.textTheme.labelSmall?.copyWith(
            color: colorScheme.primary,
            fontWeight: tokens.emphasisWeight,
          ),
        ),
      ),
    );
  }
}

class _ShortChipsFilterGroup extends StatelessWidget {
  const _ShortChipsFilterGroup({
    required this.group,
    required this.selectedValues,
    required this.tokens,
    required this.icons,
    required this.theme,
    required this.colorScheme,
    required this.onClear,
    required this.onToggle,
  });

  final SourceFilterGroup group;
  final List<String> selectedValues;
  final AppTokens tokens;
  final AppIconSet icons;
  final ThemeData theme;
  final ColorScheme colorScheme;
  final VoidCallback onClear;
  final ValueChanged<String> onToggle;

  @override
  Widget build(BuildContext context) {
    final count = selectedValues.length;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Flexible(
              child: Text(
                group.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: tokens.headingWeight,
                ),
              ),
            ),
            if (group.multiSelect) ...[
              SizedBox(width: tokens.xs),
              Text(
                '多选',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (count > 0) ...[
              SizedBox(width: tokens.xs),
              _SelectedCountPill(
                count: count,
                tokens: tokens,
                theme: theme,
                colorScheme: colorScheme,
              ),
              const Spacer(),
              ZakoButton(
                label: '清除',
                variant: ZakoButtonVariant.ghost,
                compact: true,
                onPressed: onClear,
              ),
            ],
          ],
        ),
        SizedBox(height: tokens.sm),
        Wrap(
          spacing: tokens.sm,
          runSpacing: tokens.xs,
          children: [
            ZakoChip(
              label: '全部',
              selected: count == 0,
              onTap: onClear,
            ),
            for (final option in group.options)
              ZakoChip(
                label: option.label,
                avatarIcon: group.multiSelect &&
                        selectedValues.contains(option.value)
                    ? icons.check
                    : null,
                selected: selectedValues.contains(option.value),
                onTap: () => onToggle(option.value),
              ),
          ],
        ),
      ],
    );
  }
}

class _CollapsibleChipsFilterGroup extends StatefulWidget {
  const _CollapsibleChipsFilterGroup({
    super.key,
    required this.group,
    required this.selectedValues,
    required this.onClear,
    required this.onToggle,
  });

  final SourceFilterGroup group;
  final List<String> selectedValues;
  final VoidCallback onClear;
  final ValueChanged<String> onToggle;

  @override
  State<_CollapsibleChipsFilterGroup> createState() =>
      _CollapsibleChipsFilterGroupState();
}

class _CollapsibleChipsFilterGroupState
    extends State<_CollapsibleChipsFilterGroup> {
  final TextEditingController _searchController = TextEditingController();
  bool _expanded = false;
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _clearSearch() {
    if (_query.isEmpty && _searchController.text.isEmpty) return;
    _searchController.clear();
    setState(() => _query = '');
  }

  List<SourceFilterOption> _filterOptions(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return widget.group.options;
    return [
      for (final option in widget.group.options)
        if (option.label.toLowerCase().contains(q) ||
            option.value.toLowerCase().contains(q))
          option,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final group = widget.group;
    final selectedValues = widget.selectedValues;
    final count = selectedValues.length;
    final trimmedQuery = _query.trim();
    final visibleOptions = _expanded ? _filterOptions(trimmedQuery) : const <SourceFilterOption>[];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ZakoCard(
          selected: count > 0,
          padding: EdgeInsets.symmetric(
            horizontal: tokens.md,
            vertical: tokens.sm,
          ),
          onTap: () => setState(() => _expanded = !_expanded),
          child: Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        group.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: tokens.headingWeight,
                        ),
                      ),
                    ),
                    SizedBox(width: tokens.xs),
                    Text(
                      group.multiSelect
                          ? '多选 · ${group.options.length} 项'
                          : '${group.options.length} 项',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (count > 0) ...[
                      SizedBox(width: tokens.xs),
                      _SelectedCountPill(
                        count: count,
                        tokens: tokens,
                        theme: theme,
                        colorScheme: colorScheme,
                      ),
                    ],
                  ],
                ),
              ),
              if (count > 0)
                ZakoButton(
                  label: '清除',
                  variant: ZakoButtonVariant.ghost,
                  compact: true,
                  onPressed: widget.onClear,
                ),
              Icon(
                _expanded ? icons.chevronDown : icons.chevronRight,
                size: tokens.iconMd,
                color: colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
        if (_expanded) ...[
          SizedBox(height: tokens.sm),
          Row(
            children: [
              Expanded(
                child: ZakoTextField(
                  controller: _searchController,
                  hintText: '筛选${group.label}关键词',
                  textInputAction: TextInputAction.search,
                  onChanged: (value) {
                    if (value != _query) {
                      setState(() => _query = value);
                    }
                  },
                ),
              ),
              if (trimmedQuery.isNotEmpty) ...[
                SizedBox(width: tokens.xs),
                ZakoIconButton(
                  icon: icons.close,
                  tooltip: '清空关键词',
                  onPressed: _clearSearch,
                ),
              ],
            ],
          ),
          SizedBox(height: tokens.sm),
          if (visibleOptions.isEmpty) ...[
            Text(
              '未找到匹配「$trimmedQuery」的选项',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            if (count > 0) ...[
              SizedBox(height: tokens.xs),
              Wrap(
                spacing: tokens.sm,
                runSpacing: tokens.xs,
                children: [
                  for (final val in selectedValues)
                    if (group.findOption(val) case final selectedOpt?)
                      ZakoChip(
                        label: selectedOpt.label,
                        avatarIcon: icons.check,
                        selected: true,
                        onTap: () => widget.onToggle(selectedOpt.value),
                      ),
                ],
              ),
            ],
          ] else
            Wrap(
              spacing: tokens.sm,
              runSpacing: tokens.xs,
              children: [
                if (trimmedQuery.isEmpty)
                  ZakoChip(
                    label: '全部',
                    selected: count == 0,
                    onTap: widget.onClear,
                  ),
                for (final option in visibleOptions)
                  ZakoChip(
                    label: option.label,
                    avatarIcon: group.multiSelect &&
                            selectedValues.contains(option.value)
                        ? icons.check
                        : null,
                    selected: selectedValues.contains(option.value),
                    onTap: () => widget.onToggle(option.value),
                  ),
              ],
            ),
        ],
      ],
    );
  }
}
