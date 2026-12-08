import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_icons.dart';
import '../../core/theme/app_tokens.dart';
import 'zako_card.dart';

/// Quick hero action descriptor for [ZakoProfileHeroRow].
@immutable
class ZakoProfileHeroAction {
  const ZakoProfileHeroAction({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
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

/// Hero quick-access row backed by [ZakoCard].
class ZakoProfileHeroRow extends StatelessWidget {
  const ZakoProfileHeroRow({
    super.key,
    required this.actions,
  });

  final List<ZakoProfileHeroAction> actions;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);

    return Row(
      children: [
        for (var i = 0; i < actions.length; i++) ...[
          if (i > 0) SizedBox(width: tokens.md),
          Expanded(child: _HeroActionCard(action: actions[i])),
        ],
      ],
    );
  }
}

class _HeroActionCard extends StatelessWidget {
  const _HeroActionCard({required this.action});

  final ZakoProfileHeroAction action;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: tokens.heroCardHeight),
      child: ZakoCard(
        backgroundColor: tokens.heroCardColor,
        borderRadius: BorderRadius.circular(tokens.heroCardRadius),
        padding: EdgeInsets.all(tokens.lg),
        onTap: action.onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Icon(
                  action.icon,
                  size: tokens.iconLargeAction,
                  color: colorScheme.primary,
                ),
                Icon(
                  icons.arrowForward,
                  size: tokens.iconIntermediate,
                  color: colorScheme.primary,
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  action.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: tokens.headingWeight,
                  ),
                ),
                SizedBox(height: tokens.xxs),
                Text(
                  action.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
        ),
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
