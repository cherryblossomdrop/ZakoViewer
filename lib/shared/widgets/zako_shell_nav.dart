import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_glass_surface.dart';
import 'zako_shell_scaffold.dart';

part 'zako_shell_nav_items.dart';

/// Adaptive bottom navigation bar (MD3 `NavigationBar` vs WinUI 3 bottom tabs).
class ZakoAdaptiveBottomNav extends ConsumerWidget {
  const ZakoAdaptiveBottomNav({
    super.key,
    required this.destinations,
    required this.currentIndex,
    required this.onSelectIndex,
  });

  final List<ZakoShellDestination> destinations;
  final int currentIndex;
  final ValueChanged<int> onSelectIndex;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final style = ref.watch(visualStyleProvider);
    final isFluentStyle = style != AppVisualStyle.material3;
    final safeBottom = MediaQuery.paddingOf(context).bottom;

    final Widget child = isFluentStyle
        ? KeyedSubtree(
            key: const ValueKey<bool>(true),
            child: ZakoChromeBarSurface(
              showTopBorder: true,
              child: SizedBox(
                height: tokens.navBarHeight + safeBottom,
                child: Padding(
                  padding: EdgeInsets.only(
                    left: tokens.sm,
                    right: tokens.sm,
                    top: tokens.xs,
                    bottom: safeBottom + tokens.xs,
                  ),
                  child: Row(
                    children: [
                      for (var i = 0; i < destinations.length; i++)
                        Expanded(
                          child: _WinUiBottomNavItem(
                            destination: destinations[i],
                            selected: i == currentIndex,
                            onTap: () => onSelectIndex(i),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          )
        : KeyedSubtree(
            key: const ValueKey<bool>(false),
            child: ZakoChromeBarSurface(
              showTopBorder: true,
              enableBlur: false,
              colorOverride: tokens.navSurfaceColor,
              borderColorOverride: tokens.dividerColor,
              borderWidthOverride: tokens.borderWidth,
              child: NavigationBar(
                backgroundColor: tokens.transparent,
                selectedIndex: currentIndex,
                onDestinationSelected: onSelectIndex,
                destinations: [
                  for (final item in destinations)
                    NavigationDestination(
                      icon: Icon(item.icon),
                      selectedIcon: Icon(item.selectedIcon),
                      label: item.label,
                    ),
                ],
              ),
            ),
          );

    return AnimatedSwitcher(
      duration: AppMotion.themeSwitch,
      switchInCurve: AppMotion.emphasized,
      switchOutCurve: Curves.easeInCubic,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: Alignment.bottomCenter,
        children: [
          ...previousChildren,
          ?currentChild,
        ],
      ),
      child: child,
    );
  }
}

class _WinUiBottomNavItem extends StatefulWidget {
  const _WinUiBottomNavItem({
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final ZakoShellDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_WinUiBottomNavItem> createState() => _WinUiBottomNavItemState();
}

class _WinUiBottomNavItemState extends State<_WinUiBottomNavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final bgColor = widget.selected
        ? tokens.navItemSelectedFillColor
        : (_hovered
              ? tokens.hoverOverlayColor
              : colorScheme.surface.withValues(alpha: 0));
    final fgColor = widget.selected
        ? colorScheme.primary
        : colorScheme.onSurfaceVariant;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: AppMotion.fast,
          curve: AppMotion.standard,
          margin: EdgeInsets.symmetric(horizontal: tokens.xs),
          padding: EdgeInsets.symmetric(vertical: tokens.xxs),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(tokens.navItemRadius),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                widget.selected
                    ? widget.destination.selectedIcon
                    : widget.destination.icon,
                size: tokens.iconMd,
                color: fgColor,
              ),
              SizedBox(height: tokens.xxs),
              Text(
                widget.destination.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: fgColor,
                  fontWeight:
                      widget.selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
              SizedBox(height: tokens.xxs),
              AnimatedContainer(
                duration: AppMotion.fast,
                width: widget.selected ? tokens.pillIndicatorLength : 0,
                height: tokens.pillIndicatorThickness,
                decoration: BoxDecoration(
                  color: colorScheme.primary,
                  borderRadius: BorderRadius.circular(tokens.navItemRadius),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Adaptive side navigation rail (spacious custom MD3 rail vs WinUI 3 pane).
class ZakoAdaptiveSideNav extends ConsumerWidget {
  const ZakoAdaptiveSideNav({
    super.key,
    required this.destinations,
    required this.currentIndex,
    required this.extended,
    required this.onSelectIndex,
  });

  final List<ZakoShellDestination> destinations;
  final int currentIndex;
  final bool extended;
  final ValueChanged<int> onSelectIndex;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final style = ref.watch(visualStyleProvider);
    final usesCustomTitleBar = ref.watch(windowBridgeProvider).usesCustomTitleBar;
    final isFluentStyle = style != AppVisualStyle.material3;

    final winUiWidth =
        extended ? tokens.expandedRailWidth : tokens.compactRailWidth;

    final Widget winUiPaneContent = SizedBox(
      width: winUiWidth,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isTightHeight = constraints.maxHeight < 480.0;
          final itemGap = isTightHeight
              ? tokens.sm
              : (extended ? tokens.lg : tokens.xl);
          final items = <Widget>[
            for (var i = 0; i < destinations.length; i++) ...[
              _WinUiSideNavItem(
                destination: destinations[i],
                selected: i == currentIndex,
                extended: extended,
                onTap: () => onSelectIndex(i),
              ),
              if (i < destinations.length - 1) SizedBox(height: itemGap),
            ],
          ];
          if (constraints.maxHeight < 360.0) {
            return Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.intermediate,
                  vertical: tokens.sm,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: items,
                ),
              ),
            );
          }
          return Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.intermediate,
              vertical: tokens.md,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Spacer(flex: 10),
                ...items,
                const Spacer(flex: 12),
              ],
            ),
          );
        },
      ),
    );

    final bool useFrostedPane =
        !tokens.supportsNativeWindowEffects && tokens.blurSigma > 0.15;

    final Widget md3RailContent = SizedBox(
      width: tokens.compactRailWidth,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isTightHeight = constraints.maxHeight < 480.0;
          final itemGap = isTightHeight ? tokens.sm : tokens.xl;
          final items = <Widget>[
            for (var i = 0; i < destinations.length; i++) ...[
              _Md3SideNavItem(
                destination: destinations[i],
                selected: i == currentIndex,
                onTap: () => onSelectIndex(i),
              ),
              if (i < destinations.length - 1) SizedBox(height: itemGap),
            ],
          ];
          if (constraints.maxHeight < 360.0) {
            return Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(vertical: tokens.sm),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: items,
                ),
              ),
            );
          }
          return Padding(
            padding: EdgeInsets.symmetric(vertical: tokens.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const Spacer(flex: 10),
                ...items,
                const Spacer(flex: 12),
              ],
            ),
          );
        },
      ),
    );

    final Widget safeWinUiPane = SafeArea(
      top: !usesCustomTitleBar,
      bottom: !usesCustomTitleBar,
      left: !usesCustomTitleBar,
      right: false,
      child: winUiPaneContent,
    );

    final Widget safeMd3Rail = SafeArea(
      top: !usesCustomTitleBar,
      bottom: !usesCustomTitleBar,
      left: !usesCustomTitleBar,
      right: false,
      child: md3RailContent,
    );

    final Widget child = isFluentStyle
        ? KeyedSubtree(
            key: const ValueKey<bool>(true),
            child: useFrostedPane
                ? ZakoChromeBarSurface(
                    showRightBorder: true,
                    child: safeWinUiPane,
                  )
                : DecoratedBox(
                    decoration: BoxDecoration(
                      color: tokens.transparent,
                    ),
                    child: safeWinUiPane,
                  ),
          )
        : KeyedSubtree(
            key: const ValueKey<bool>(false),
            child: ZakoChromeBarSurface(
              showRightBorder: true,
              enableBlur: false,
              colorOverride: tokens.navSurfaceColor,
              borderColorOverride: tokens.dividerColor,
              borderWidthOverride: tokens.borderWidth,
              child: safeMd3Rail,
            ),
          );

    return AnimatedSwitcher(
      duration: AppMotion.themeSwitch,
      switchInCurve: AppMotion.emphasized,
      switchOutCurve: Curves.easeInCubic,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: Alignment.centerLeft,
        children: [
          ...previousChildren,
          ?currentChild,
        ],
      ),
      child: child,
    );
  }
}
