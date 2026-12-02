import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_icons.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/app_tokens.dart';

/// Reusable single-select row for dialogs: MD3 rounded tile vs WinUI 3 ListViewItem.
class ZakoDialogOptionTile extends StatelessWidget {
  const ZakoDialogOptionTile({
    super.key,
    required this.title,
    this.subtitle,
    this.leadingIcon,
    this.selected = false,
    this.trailing,
    this.onTap,
  });

  final String title;
  final String? subtitle;
  final IconData? leadingIcon;
  final bool selected;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final radius = BorderRadius.circular(tokens.cardInnerRadius);

    final bgColor = selected
        ? (tokens.isFluent
            ? tokens.navItemSelectedFillColor
            : colorScheme.secondaryContainer.withValues(alpha: 0.55))
        : tokens.transparent;
    final fgColor = selected && !tokens.isFluent
        ? colorScheme.onSecondaryContainer
        : colorScheme.onSurface;

    final Widget? resolvedTrailing = trailing ??
        (!tokens.isFluent && selected
            ? Icon(icons.check, size: tokens.iconMd, color: colorScheme.primary)
            : null);

    return MouseRegion(
      cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
      child: Material(
        color: tokens.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          hoverColor: tokens.hoverOverlayColor,
          splashColor: colorScheme.primary.withValues(alpha: tokens.inkSplashOpacity),
          child: Ink(
            decoration: BoxDecoration(color: bgColor, borderRadius: radius),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.sm,
                vertical: tokens.sm,
              ),
              child: Row(
                children: [
                  if (tokens.isFluent)
                    Padding(
                      padding: EdgeInsets.only(right: tokens.sm),
                      child: AnimatedContainer(
                        duration: AppMotion.fast,
                        curve: AppMotion.standard,
                        width: tokens.pillIndicatorThickness,
                        height: selected ? tokens.iconSm : 0.0,
                        decoration: BoxDecoration(
                          color: selected
                              ? colorScheme.primary
                              : tokens.transparent,
                          borderRadius: BorderRadius.circular(tokens.controlRadius),
                        ),
                      ),
                    ),
                  if (leadingIcon != null) ...[
                    Icon(
                      leadingIcon,
                      size: tokens.iconMd,
                      color: selected
                          ? colorScheme.primary
                          : colorScheme.onSurfaceVariant,
                    ),
                    SizedBox(width: tokens.md),
                  ],
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: fgColor,
                            fontWeight: selected
                                ? tokens.headingWeight
                                : tokens.emphasisWeight,
                          ),
                        ),
                        if (subtitle != null && subtitle!.isNotEmpty) ...[
                          SizedBox(height: tokens.xxs),
                          Text(
                            subtitle!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (resolvedTrailing != null) ...[
                    SizedBox(width: tokens.sm),
                    resolvedTrailing,
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
