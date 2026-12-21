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

/// Settings item descriptor for [ZakoSettingsGroup].
@immutable
class ZakoSettingsItem {
  const ZakoSettingsItem({
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailingText,
    this.onTap,
    this.onLongPress,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String? trailingText;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
}

/// Brand header displaying the real app icon asset with lightweight metadata.
class ZakoProfileBrandHeader extends StatelessWidget {
  const ZakoProfileBrandHeader({
    super.key,
    required this.appName,
    required this.versionSubtitle,
    required this.librarySubtitle,
    this.iconAssetPath = 'logo.png',
  });

  final String appName;
  final String versionSubtitle;
  final String librarySubtitle;
  final String iconAssetPath;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final iconSize = (tokens.iconEmptyState + tokens.sm).clamp(52.0, 56.0);
    final outerRadius = BorderRadius.circular(tokens.cardRadius);
    final innerRadius = BorderRadius.circular(
      (tokens.cardRadius - tokens.borderWidth).clamp(0.0, tokens.cardRadius),
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: outerRadius,
            border: Border.all(
              color: tokens.dividerColor,
              width: tokens.borderWidth,
            ),
            boxShadow: [
              BoxShadow(
                color: colorScheme.shadow.withValues(alpha: 0.08),
                blurRadius: tokens.sm,
                blurStyle: BlurStyle.outer,
              ),
            ],
          ),
          child: Padding(
            padding: EdgeInsets.all(tokens.borderWidth),
            child: ClipRRect(
              borderRadius: innerRadius,
              child: Image.asset(
                iconAssetPath,
                width: iconSize,
                height: iconSize,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.medium,
                errorBuilder: (context, error, stackTrace) => Container(
                  width: iconSize,
                  height: iconSize,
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
              Text(
                appName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: tokens.headingWeight,
                ),
              ),
              SizedBox(height: tokens.xxs),
              Text(
                versionSubtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              SizedBox(height: tokens.xxs),
              Text(
                librarySubtitle,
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
      backgroundColor: tokens.cardColor,
      borderRadius: BorderRadius.circular(tokens.groupOuterRadius),
      borderWidth: tokens.borderWidth,
      borderColor: tokens.dividerColor,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.lg,
        vertical: tokens.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelLarge?.copyWith(
              color: colorScheme.onSurfaceVariant,
              fontWeight: tokens.emphasisWeight,
            ),
          ),
          SizedBox(height: tokens.sm),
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
            splashColor: colorScheme.primary.withValues(
              alpha: tokens.inkSplashOpacity,
            ),
            highlightColor: colorScheme.primary.withValues(
              alpha: tokens.inkSplashOpacity * 0.6,
            ),
            hoverColor: tokens.transparent,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: tokens.minTapTarget),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.xs,
                  vertical: tokens.sm,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.item.value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: tokens.headingWeight,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    SizedBox(height: tokens.xs),
                    Text(
                      widget.item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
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
      backgroundColor: tokens.cardColor,
      borderRadius: BorderRadius.circular(tokens.groupOuterRadius),
      borderWidth: tokens.borderWidth,
      borderColor: tokens.dividerColor,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.lg,
        vertical: tokens.md,
      ),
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
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: tokens.sm,
                    vertical: tokens.xxs,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.controlFillColor,
                    borderRadius: BorderRadius.circular(tokens.pillRadius),
                    border: Border.all(
                      color: tokens.dividerColor,
                      width: tokens.borderWidth,
                    ),
                  ),
                  child: Text(
                    '已启用 $enabledPluginCount 个插件',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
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
            borderRadius: BorderRadius.circular(tokens.pillRadius),
            onPressed: onManageTap,
          ),
        ],
      ),
    );
  }
}

/// Settings group backed by [ZakoCard] and `AppTokens` lookup table $f(x)$.
class ZakoSettingsGroup extends StatelessWidget {
  const ZakoSettingsGroup({
    super.key,
    required this.title,
    required this.items,
  });

  final String title;
  final List<ZakoSettingsItem> items;

  BorderRadius _radiusFor(AppTokens tokens, int index, int count) {
    if (tokens.groupOuterRadius == tokens.groupInnerRadius || count == 1) {
      return BorderRadius.circular(tokens.groupOuterRadius);
    }
    final outer = Radius.circular(tokens.groupOuterRadius);
    final inner = Radius.circular(tokens.groupInnerRadius);
    if (index == 0) {
      return BorderRadius.only(
        topLeft: outer,
        topRight: outer,
        bottomLeft: inner,
        bottomRight: inner,
      );
    }
    if (index == count - 1) {
      return BorderRadius.only(
        topLeft: inner,
        topRight: inner,
        bottomLeft: outer,
        bottomRight: outer,
      );
    }
    return BorderRadius.all(inner);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(
            left: tokens.xs,
            bottom: tokens.sm,
          ),
          child: Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: tokens.headingWeight,
              color: tokens.sectionTitleColor,
            ),
          ),
        ),
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) SizedBox(height: tokens.groupItemGap),
          _SettingsRowCard(
            item: items[i],
            borderRadius: _radiusFor(tokens, i, items.length),
          ),
        ],
      ],
    );
  }
}

class _SettingsRowCard extends StatelessWidget {
  const _SettingsRowCard({
    required this.item,
    required this.borderRadius,
  });

  final ZakoSettingsItem item;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ZakoCard(
      borderRadius: borderRadius,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.lg,
        vertical: tokens.md,
      ),
      onTap: item.onTap,
      onContextMenu:
          item.onLongPress != null ? (_) => item.onLongPress!() : null,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxTrailingWidth = constraints.maxWidth.isFinite
              ? (constraints.maxWidth * 0.42).clamp(48.0, 240.0)
              : 180.0;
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
                    if (item.subtitle != null &&
                        item.subtitle!.isNotEmpty) ...[
                      SizedBox(height: tokens.xxs),
                      Text(
                        item.subtitle!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (item.trailingText != null &&
                  item.trailingText!.isNotEmpty) ...[
                SizedBox(width: tokens.sm),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxTrailingWidth),
                  child: Text(
                    item.trailingText!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
              if (item.onTap != null) ...[
                SizedBox(width: tokens.sm),
                Icon(
                  icons.chevronRight,
                  size: tokens.iconChevron,
                  color: colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
