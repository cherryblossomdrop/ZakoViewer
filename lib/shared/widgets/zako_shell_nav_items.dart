part of 'zako_shell_nav.dart';

class _Md3SideNavItem extends StatefulWidget {
  const _Md3SideNavItem({
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final ZakoShellDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_Md3SideNavItem> createState() => _Md3SideNavItemState();
}

class _Md3SideNavItemState extends State<_Md3SideNavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final pillColor = widget.selected
        ? colorScheme.secondaryContainer
        : (_hovered ? tokens.hoverOverlayColor : tokens.transparent);
    final iconColor = widget.selected
        ? colorScheme.onSecondaryContainer
        : colorScheme.onSurfaceVariant;
    final labelColor = widget.selected
        ? colorScheme.onSurface
        : colorScheme.onSurfaceVariant;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: SizedBox(
          width: tokens.compactRailWidth,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: AppMotion.fast,
                curve: AppMotion.standard,
                width: tokens.navPillWidth,
                height: tokens.navPillHeight,
                decoration: BoxDecoration(
                  color: pillColor,
                  borderRadius: BorderRadius.circular(tokens.navItemRadius),
                ),
                alignment: Alignment.center,
                child: Icon(
                  widget.selected
                      ? widget.destination.selectedIcon
                      : widget.destination.icon,
                  size: tokens.iconLargeAction,
                  color: iconColor,
                ),
              ),
              SizedBox(height: tokens.compact),
              Text(
                widget.destination.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: labelColor,
                  fontWeight: widget.selected
                      ? tokens.headingWeight
                      : tokens.emphasisWeight,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WinUiSideNavItem extends StatefulWidget {
  const _WinUiSideNavItem({
    required this.destination,
    required this.selected,
    required this.extended,
    required this.onTap,
  });

  final ZakoShellDestination destination;
  final bool selected;
  final bool extended;
  final VoidCallback onTap;

  @override
  State<_WinUiSideNavItem> createState() => _WinUiSideNavItemState();
}

class _WinUiSideNavItemState extends State<_WinUiSideNavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final bgColor = widget.selected
        ? tokens.navItemSelectedFillColor
        : (_hovered ? tokens.hoverOverlayColor : tokens.transparent);
    final fgColor = widget.selected
        ? colorScheme.onSurface
        : colorScheme.onSurfaceVariant;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: widget.extended
            ? AnimatedContainer(
                duration: AppMotion.fast,
                curve: AppMotion.standard,
                height: tokens.navExpandedItemHeight,
                decoration: BoxDecoration(
                  color: bgColor,
                  borderRadius: BorderRadius.circular(tokens.navItemRadius),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.start,
                  children: [
                    AnimatedContainer(
                      duration: AppMotion.fast,
                      width: tokens.navAccentThickness,
                      height: widget.selected ? tokens.navAccentLength : 0,
                      margin: EdgeInsets.only(right: tokens.intermediate),
                      decoration: BoxDecoration(
                        color: colorScheme.primary,
                        borderRadius: BorderRadius.circular(
                          tokens.navItemRadius,
                        ),
                      ),
                    ),
                    Icon(
                      widget.selected
                          ? widget.destination.selectedIcon
                          : widget.destination.icon,
                      size: tokens.iconMediumLarge,
                      color: widget.selected ? colorScheme.primary : fgColor,
                    ),
                    SizedBox(width: tokens.intermediate),
                    Expanded(
                      child: Text(
                        widget.destination.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: fgColor,
                          fontWeight: widget.selected
                              ? tokens.headingWeight
                              : tokens.emphasisWeight,
                        ),
                      ),
                    ),
                    SizedBox(width: tokens.sm),
                  ],
                ),
              )
            : Align(
                alignment: Alignment.center,
                child: AnimatedContainer(
                  duration: AppMotion.fast,
                  curve: AppMotion.standard,
                  width: tokens.navMediumTileWidth,
                  height: tokens.navMediumTileHeight,
                  decoration: BoxDecoration(
                    color: bgColor,
                    borderRadius: BorderRadius.circular(tokens.navItemRadius),
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Positioned(
                        left: tokens.xxs,
                        child: AnimatedContainer(
                          duration: AppMotion.fast,
                          width: tokens.navAccentThickness,
                          height: widget.selected ? tokens.navAccentLength : 0,
                          decoration: BoxDecoration(
                            color: colorScheme.primary,
                            borderRadius: BorderRadius.circular(
                              tokens.navItemRadius,
                            ),
                          ),
                        ),
                      ),
                      Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            widget.selected
                                ? widget.destination.selectedIcon
                                : widget.destination.icon,
                            size: tokens.iconLg,
                            color: widget.selected
                                ? colorScheme.primary
                                : fgColor,
                          ),
                          SizedBox(height: tokens.xs),
                          Text(
                            widget.destination.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: fgColor,
                              fontWeight: widget.selected
                                  ? tokens.headingWeight
                                  : tokens.emphasisWeight,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}
