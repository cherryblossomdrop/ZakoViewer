import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_button.dart';
import 'zako_card.dart';

/// Quick library metric descriptor for [ZakoProfileMetricsCard].
@immutable
class ZakoProfileMetricItem {
  const ZakoProfileMetricItem({
    required this.value,
    required this.label,
    required this.onTap,
  });

  final String value;
  final String label;
  final VoidCallback onTap;
}

/// Settings item descriptor for [ZakoSettingsGroup] (optional trailing widget).
@immutable
class ZakoSettingsItem {
  const ZakoSettingsItem({
    required this.icon,
    required this.title,
    this.subtitle,
    this.subtitleMaxLines,
    this.trailingText,
    this.trailing,
    this.onTap,
    this.onLongPress,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final int? subtitleMaxLines;
  final String? trailingText;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
}

/// Compact translucent capsule shared by header badge, source count & row pills.
class _ProfileStatusPill extends StatelessWidget {
  const _ProfileStatusPill({
    required this.text,
    required this.horizontalPadding,
    required this.verticalPadding,
    this.textStyle,
  });

  final String text;
  final double horizontalPadding;
  final double verticalPadding;
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.statusPillBgColor,
        borderRadius: BorderRadius.circular(tokens.pillRadius),
        border: Border.all(color: tokens.statusPillBorderColor, width: tokens.borderWidth),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: horizontalPadding, vertical: verticalPadding),
        child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: textStyle),
      ),
    );
  }
}

/// Brand header displaying the circular app icon with a frosted glass ring.
class ZakoProfileBrandHeader extends StatelessWidget {
  const ZakoProfileBrandHeader({
    super.key,
    required this.appName,
    required this.versionBadge,
    required this.subtitle,
    this.iconAssetPath = 'logo.png',
  });

  final String appName;
  final String versionBadge;
  final String subtitle;
  final String iconAssetPath;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final outerDiameter = (tokens.iconEmptyState + tokens.lg).clamp(60.0, 64.0);
    const ringWidth = 3.0;
    final innerDiameter = outerDiameter - ringWidth * 2;
    final ringColor = Colors.white.withValues(alpha: isDark ? 0.16 : 0.85);
    final glowColor = colorScheme.primary.withValues(alpha: isDark ? 0.18 : 0.15);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: ringColor,
            boxShadow: [
              BoxShadow(
                color: glowColor,
                blurRadius: 16,
                blurStyle: BlurStyle.outer,
                offset: Offset.zero,
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.all(ringWidth),
            child: ClipOval(
              child: Image.asset(
                iconAssetPath,
                width: innerDiameter,
                height: innerDiameter,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.medium,
                errorBuilder: (context, error, stackTrace) => Container(
                  width: innerDiameter,
                  height: innerDiameter,
                  color: tokens.controlFillColor,
                  alignment: Alignment.center,
                  child: Icon(
                    icons.playCircle,
                    size: tokens.iconLg,
                    color: tokens.settingsIconColor,
                  ),
                ),
              ),
            ),
          ),
        ),
        SizedBox(width: tokens.lg),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      appName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: tokens.headingWeight,
                      ),
                    ),
                  ),
                  SizedBox(width: tokens.sm),
                  _ProfileStatusPill(
                    text: versionBadge,
                    horizontalPadding: tokens.sm,
                    verticalPadding: tokens.xxs,
                    textStyle: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              SizedBox(height: tokens.xs),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Neutral full-width 3-column library overview card with hairline dividers.
class ZakoProfileMetricsCard extends StatelessWidget {
  const ZakoProfileMetricsCard({
    super.key,
    required this.title,
    required this.metrics,
  });

  final String title;
  final List<ZakoProfileMetricItem> metrics;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ZakoCard(
      backgroundColor: tokens.glassCardColor,
      borderRadius: BorderRadius.circular(tokens.groupOuterRadius),
      borderWidth: tokens.borderWidth,
      borderColor: tokens.glassCardBorderColor,
      shadows: tokens.glassCardShadows,
      padding: EdgeInsets.symmetric(horizontal: tokens.lg, vertical: tokens.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelLarge?.copyWith(color: colorScheme.onSurfaceVariant, fontWeight: tokens.emphasisWeight),
          ),
          SizedBox(height: tokens.md),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < metrics.length; i++) ...[
                  if (i > 0)
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: tokens.sm),
                      child: VerticalDivider(
                        width: tokens.borderWidth,
                        thickness: tokens.borderWidth,
                        color: tokens.dividerColor,
                      ),
                    ),
                  Expanded(child: _ProfileMetricCell(item: metrics[i])),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ProfileMetricCell extends StatefulWidget {
  const _ProfileMetricCell({required this.item});

  final ZakoProfileMetricItem item;

  @override
  State<_ProfileMetricCell> createState() => _ProfileMetricCellState();
}

class _ProfileMetricCellState extends State<_ProfileMetricCell> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final radius = BorderRadius.circular(tokens.cardInnerRadius);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: AppMotion.fast,
        curve: AppMotion.standard,
        decoration: BoxDecoration(
          color: _hovered ? tokens.hoverOverlayColor : tokens.transparent,
          borderRadius: radius,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: widget.item.onTap,
            borderRadius: radius,
            splashColor: colorScheme.primary.withValues(alpha: tokens.inkSplashOpacity),
            highlightColor: colorScheme.primary.withValues(alpha: tokens.inkSplashOpacity * 0.6),
            hoverColor: tokens.transparent,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: tokens.minTapTarget),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: tokens.xs, vertical: tokens.md),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.item.value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineMedium?.copyWith(
                        fontSize: ((theme.textTheme.headlineMedium?.fontSize ?? 28.0) - 1.0).clamp(26.0, 28.0),
                        height: 1.15,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    SizedBox(height: tokens.compact),
                    Text(
                      widget.item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Active data source summary bar shown only after external plugins unlock.
class ZakoProfileSourceStatusCard extends StatelessWidget {
  const ZakoProfileSourceStatusCard({
    super.key,
    required this.sourceName,
    required this.enabledPluginCount,
    required this.onManageTap,
  });

  final String sourceName;
  final int enabledPluginCount;
  final VoidCallback onManageTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ZakoCard(
      backgroundColor: tokens.glassCardColor,
      borderRadius: BorderRadius.circular(tokens.groupOuterRadius),
      borderWidth: tokens.borderWidth,
      borderColor: tokens.glassCardBorderColor,
      shadows: tokens.glassCardShadows,
      padding: EdgeInsets.symmetric(horizontal: tokens.lg, vertical: tokens.lg),
      onTap: onManageTap,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            icons.dataSource,
            size: tokens.iconMediumLarge,
            color: tokens.settingsIconColor,
          ),
          SizedBox(width: tokens.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '当前数据源 · $sourceName',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: tokens.emphasisWeight,
                  ),
                ),
                SizedBox(height: tokens.xs),
                _ProfileStatusPill(
                  text: '已启用 $enabledPluginCount 个插件',
                  horizontalPadding: tokens.sm,
                  verticalPadding: tokens.xxs,
                  textStyle: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: tokens.sm),
          ZakoButton(
            label: '插件管理',
            icon: icons.arrowForward,
            trailingIcon: true,
            variant: ZakoButtonVariant.outlined,
            compact: true,
            backgroundColor: tokens.statusPillBgColor,
            foregroundColor: colorScheme.onSurface,
            borderColor: tokens.statusPillBorderColor,
            borderRadius: BorderRadius.circular(tokens.pillRadius),
            onPressed: onManageTap,
          ),
        ],
      ),
    );
  }
}

/// Unified translucent glass settings group with left-indented hairlines.
class ZakoSettingsGroup extends StatelessWidget {
  const ZakoSettingsGroup({
    super.key,
    required this.title,
    required this.items,
  });

  final String title;
  final List<ZakoSettingsItem> items;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final dividerIndent = tokens.lg + tokens.iconMediumLarge + tokens.lg;
    final dividerColor = tokens.dividerColor
        .withValues(alpha: (tokens.dividerColor.a * 0.72).clamp(0.0, 1.0));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(left: tokens.xs, bottom: tokens.sm),
          child: Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: tokens.headingWeight, color: tokens.sectionTitleColor),
          ),
        ),
        ZakoCard(
          backgroundColor: tokens.glassCardColor,
          borderRadius: BorderRadius.circular(tokens.groupOuterRadius),
          borderColor: tokens.glassCardBorderColor,
          borderWidth: tokens.borderWidth,
          shadows: tokens.glassCardShadows,
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: tokens.borderWidth,
                    thickness: tokens.borderWidth,
                    indent: dividerIndent,
                    endIndent: tokens.lg,
                    color: dividerColor,
                  ),
                _SettingsGroupRow(item: items[i]),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _SettingsGroupRow extends StatefulWidget {
  const _SettingsGroupRow({required this.item});

  final ZakoSettingsItem item;

  @override
  State<_SettingsGroupRow> createState() => _SettingsGroupRowState();
}

class _SettingsGroupRowState extends State<_SettingsGroupRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isInteractive = item.onTap != null || item.onLongPress != null;
    final hasSubtitle = item.subtitle != null && item.subtitle!.isNotEmpty;
    final verticalPadding = hasSubtitle ? tokens.md : tokens.lg;
    final minRowHeight =
        hasSubtitle ? tokens.minTapTarget : (tokens.isFluent ? 56.0 : 58.0);

    final rowContent = Container(
      constraints: BoxConstraints(minHeight: minRowHeight),
      alignment: Alignment.centerLeft,
      padding: EdgeInsets.symmetric(horizontal: tokens.lg, vertical: verticalPadding),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxTrailingWidth = constraints.maxWidth.isFinite
              ? (constraints.maxWidth * 0.40).clamp(48.0, 200.0)
              : 160.0;
          return Row(
            children: [
              Icon(
                item.icon,
                size: tokens.iconMediumLarge,
                color: tokens.settingsIconColor,
              ),
              SizedBox(width: tokens.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      item.title,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: tokens.emphasisWeight,
                      ),
                    ),
                    if (hasSubtitle) ...[
                      SizedBox(height: tokens.xxs),
                      Text(
                        item.subtitle!,
                        maxLines: item.subtitleMaxLines,
                        overflow: item.subtitleMaxLines != null
                            ? TextOverflow.ellipsis
                            : null,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (item.trailingText != null && item.trailingText!.isNotEmpty) ...[
                SizedBox(width: tokens.sm),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxTrailingWidth),
                  child: _ProfileStatusPill(
                    text: item.trailingText!,
                    horizontalPadding: tokens.intermediate,
                    verticalPadding: (tokens.xxs + tokens.xs) / 2,
                    textStyle: theme.textTheme.labelMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
              if (item.trailing != null) ...[
                SizedBox(width: tokens.sm),
                item.trailing!,
              ] else if (item.onTap != null) ...[
                SizedBox(width: tokens.sm),
                Icon(
                  icons.chevronRight,
                  size: tokens.iconChevron,
                  color: colorScheme.onSurfaceVariant.withValues(alpha: 0.82),
                ),
              ],
            ],
          );
        },
      ),
    );

    return MouseRegion(
      cursor: isInteractive ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: isInteractive ? (_) => setState(() => _hovered = true) : null,
      onExit: isInteractive ? (_) => setState(() => _hovered = false) : null,
      child: AnimatedContainer(
        duration: AppMotion.fast,
        curve: AppMotion.standard,
        color: (_hovered && isInteractive) ? tokens.hoverOverlayColor : tokens.transparent,
        child: isInteractive
            ? Material(
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: item.onTap,
                  onLongPress: item.onLongPress,
                  onSecondaryTapDown:
                      item.onLongPress != null ? (_) => item.onLongPress!() : null,
                  splashColor: colorScheme.primary.withValues(alpha: tokens.inkSplashOpacity),
                  highlightColor: colorScheme.primary.withValues(alpha: tokens.inkSplashOpacity * 0.6),
                  hoverColor: tokens.transparent,
                  child: rowContent,
                ),
              )
            : rowContent,
      ),
    );
  }
}
