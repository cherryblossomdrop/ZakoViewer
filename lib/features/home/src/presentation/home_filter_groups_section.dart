import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_controls.dart';

/// Renders plugin-declared orthogonal single/multi-select filter groups inside
/// the Home filter overlay.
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
          _FilterGroupBlock(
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

class _FilterGroupBlock extends StatelessWidget {
  const _FilterGroupBlock({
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
              DecoratedBox(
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
