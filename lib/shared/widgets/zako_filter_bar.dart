import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_icons.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/app_tokens.dart';
import 'zako_button.dart';

/// Style-lookup horizontal filter bar with persistent widget tree structure.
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
    this.quickTags = const [],
    this.selectedTag = '',
    this.onToggleTag,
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
  final List<String> quickTags;
  final String selectedTag;
  final ValueChanged<String>? onToggleTag;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final categorySet = categories.toSet();
    final visibleTags = [
      for (final tag in quickTags)
        if (!categorySet.contains(tag) || tag == selectedTag) tag,
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          ZakoIconButton(
            icon: icons.filter,
            tooltip: '筛选',
            active: hasActiveFilter,
            tonal: !hasActiveFilter,
            onPressed: onToggleFilter,
          ),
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
          SizedBox(width: tokens.md),
          for (final category in categories) ...[
            _CategoryToggleChip(
              label: category,
              selected: category == selectedCategory,
              onTap: () => onSelectCategory(category),
            ),
            SizedBox(width: tokens.sm),
          ],
          if (visibleTags.isNotEmpty && onToggleTag != null) ...[
            Container(
              width: tokens.borderWidth,
              height: tokens.iconMd,
              color: tokens.borderColor,
            ),
            SizedBox(width: tokens.sm),
            for (final tag in visibleTags) ...[
              _CategoryToggleChip(
                label: tag,
                selected: tag == selectedTag,
                onTap: () => onToggleTag!(tag),
              ),
              SizedBox(width: tokens.sm),
            ],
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
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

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

    final baseBg =
        widget.selected ? colorScheme.primary : tokens.filterTonalBgColor;
    final bgColor = _hovered
        ? Color.alphaBlend(tokens.hoverOverlayColor, baseBg)
        : baseBg;
    final fgColor =
        widget.selected ? colorScheme.onPrimary : tokens.filterTonalFgColor;
    final radius = BorderRadius.circular(tokens.controlRadius);

    return MouseRegion(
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
                  color: widget.selected
                      ? colorScheme.primary
                      : tokens.borderColor,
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
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.md,
                  vertical: tokens.compact,
                ),
                child: Text(
                  widget.label,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: fgColor,
                    fontWeight: tokens.emphasisWeight,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
