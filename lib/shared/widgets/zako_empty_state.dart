import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';

/// Unified centered empty/status placeholder with icon, message, optional subtitle, and actions.
class ZakoEmptyState extends StatelessWidget {
  const ZakoEmptyState({
    super.key,
    required this.icon,
    required this.message,
    this.subtitle,
    this.iconColor,
    this.iconSize,
    this.padding,
    this.actions = const [],
  });

  final IconData icon;
  final String message;
  final String? subtitle;
  final Color? iconColor;
  final double? iconSize;
  final EdgeInsetsGeometry? padding;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final content = Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: iconSize ?? tokens.iconEmptyState,
            color: iconColor ?? colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
          ),
          SizedBox(height: tokens.md),
          Text(
            message,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            SizedBox(height: tokens.xs),
            Text(
              subtitle!,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (actions.isNotEmpty) ...[
            SizedBox(height: tokens.md),
            Wrap(
              spacing: tokens.sm,
              runSpacing: tokens.sm,
              alignment: WrapAlignment.center,
              children: actions,
            ),
          ],
        ],
      ),
    );

    if (padding != null) {
      return Padding(padding: padding!, child: content);
    }
    return content;
  }
}
