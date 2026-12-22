import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_button.dart';

/// Style-lookup horizontal filter bar with persistent widget tree structure.
///
/// Keeps the strip clean: three action buttons (filter, sort, layout), an
/// optional single active-tag chip with clear action, and primary categories.
class ZakoFilterBar extends StatelessWidget {
  const ZakoFilterBar({
    super.key,
    required this.hasActiveFilter,
    required this.onToggleFilter,
    required this.isSortActive,
    required this.onToggleSort,
    required this.isPaginatedLayout,
    required this.onToggleLayout,
    required this.categories,
    required this.selectedCategory,
    required this.onSelectCategory,
    this.activeTag = '',
    this.onClearActiveTag,
    this.activeFilterCount = 0,
  });

  final bool hasActiveFilter;
  final VoidCallback onToggleFilter;
  final bool isSortActive;
  final VoidCallback onToggleSort;
  final bool isPaginatedLayout;
  final VoidCallback onToggleLayout;
  final List<String> categories;
  final String selectedCategory;
  final ValueChanged<String> onSelectCategory;
  final String activeTag;
  final VoidCallback? onClearActiveTag;
  final int activeFilterCount;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final trimmedTag = activeTag.trim();
    final filterButton = ZakoIconButton(
      icon: icons.filter,
      tooltip: activeFilterCount > 0 ? '筛选（已选 $activeFilterCount 项）' : '筛选',
      active: hasActiveFilter,
      tonal: !hasActiveFilter,
      onPressed: onToggleFilter,
    );

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          if (activeFilterCount > 0)
            Stack(
              clipBehavior: Clip.none,
              children: [
                filterButton,
                Positioned(
                  right: 0,
                  top: 0,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colorScheme.primary,
                        borderRadius: BorderRadius.circular(tokens.pillRadius),
                        border: Border.all(
                          color: tokens.surfaceColor,
                          width: tokens.borderWidth,
                        ),
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.xs,
                          vertical: tokens.xxs * 0.5,
                        ),
                        child: Text(
                          activeFilterCount > 99 ? '99+' : '$activeFilterCount',
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: colorScheme.onPrimary,
                            fontWeight: tokens.headingWeight,
                            height: 1.0,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            )
          else
            filterButton,
          SizedBox(width: tokens.sm),
          ZakoIconButton(
            icon: icons.sort,
            tooltip: '排序',
            active: isSortActive,
            tonal: !isSortActive,
            onPressed: onToggleSort,
          ),
          SizedBox(width: tokens.sm),
          ZakoIconButton(
            icon: isPaginatedLayout ? icons.gridView : icons.listView,
            tooltip: isPaginatedLayout ? '瀑布流' : '按页排布',
            active: false,
            tonal: true,
            onPressed: onToggleLayout,
          ),
          if (trimmedTag.isNotEmpty) ...[
            SizedBox(width: tokens.sm),
            Container(
              width: tokens.borderWidth,
              height: tokens.iconMd,
              color: tokens.borderColor,
            ),
            SizedBox(width: tokens.sm),
            _CategoryToggleChip(
              label: trimmedTag,
              selected: true,
              trailingIcon: icons.close,
              tooltip: '清除标签筛选',
              onTap: onClearActiveTag ?? () {},
            ),
          ],
          SizedBox(width: tokens.md),
          for (final category in categories) ...[
            _CategoryToggleChip(
              label: category,
              selected: category == selectedCategory,
              onTap: () => onSelectCategory(category),
            ),
            SizedBox(width: tokens.sm),
          ],
        ],
      ),
    );
  }
}

class _CategoryToggleChip extends StatefulWidget {
  const _CategoryToggleChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.trailingIcon,
    this.tooltip,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? trailingIcon;
  final String? tooltip;

  @override
  State<_CategoryToggleChip> createState() => _CategoryToggleChipState();
}

class _CategoryToggleChipState extends State<_CategoryToggleChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final isFluent = tokens.isFluent;
    final baseBg = isFluent
        ? (widget.selected
              ? tokens.selectorSelectedFillColor
              : tokens.transparent)
        : (widget.selected ? colorScheme.primary : tokens.filterTonalBgColor);
    final bgColor = _hovered
        ? Color.alphaBlend(tokens.hoverOverlayColor, baseBg)
        : baseBg;
    final fgColor = isFluent
        ? (widget.selected
              ? tokens.selectorSelectedFgColor
              : colorScheme.onSurfaceVariant)
        : (widget.selected ? colorScheme.onPrimary : tokens.filterTonalFgColor);
    final borderColor = isFluent
        ? (widget.selected
              ? tokens.selectorSelectedBorderColor
              : tokens.transparent)
        : tokens.borderColor;
    final radius = BorderRadius.circular(tokens.controlRadius);
    final contentRow = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          widget.label,
          style: theme.textTheme.labelLarge?.copyWith(
            color: fgColor,
            fontWeight: isFluent && widget.selected
                ? tokens.headingWeight
                : tokens.emphasisWeight,
          ),
        ),
        if (widget.trailingIcon != null) ...[
          SizedBox(width: tokens.xxs),
          Icon(
            widget.trailingIcon,
            size: tokens.iconXs,
            color: fgColor,
          ),
        ],
      ],
    );

    final chip = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: AppMotion.fast,
        curve: AppMotion.standard,
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: radius,
          border: tokens.controlBorderWidth > 0
              ? Border.all(
                  color: borderColor,
                  width: tokens.controlBorderWidth,
                )
              : null,
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: widget.onTap,
              borderRadius: radius,
              splashColor:
                  fgColor.withValues(alpha: tokens.inkSplashOpacity),
              highlightColor:
                  fgColor.withValues(alpha: tokens.inkSplashOpacity * 0.6),
              hoverColor: colorScheme.surface.withValues(alpha: 0),
              child: isFluent
                  ? Stack(
                      alignment: Alignment.center,
                      children: [
                        Padding(
                          padding: EdgeInsets.fromLTRB(
                            tokens.md,
                            tokens.compact,
                            tokens.md,
                            tokens.sm,
                          ),
                          child: contentRow,
                        ),
                        Positioned(
                          bottom: 1.5,
                          child: AnimatedContainer(
                            duration: AppMotion.fast,
                            curve: AppMotion.standard,
                            width: widget.selected
                                ? tokens.pillIndicatorLength
                                : 0.0,
                            height: tokens.pillIndicatorThickness,
                            decoration: BoxDecoration(
                              color: widget.selected
                                  ? colorScheme.primary
                                  : tokens.transparent,
                              borderRadius:
                                  BorderRadius.circular(tokens.pillRadius),
                            ),
                          ),
                        ),
                      ],
                    )
                  : Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.md,
                        vertical: tokens.compact,
                      ),
                      child: contentRow,
                    ),
            ),
          ),
        ),
      ),
    );

    if (widget.tooltip != null) {
      return Tooltip(message: widget.tooltip, child: chip);
    }
    return chip;
  }
}
