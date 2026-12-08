part of 'video_action_menu.dart';

class _WinUiFlyoutContainer extends StatelessWidget {
  const _WinUiFlyoutContainer({
    required this.borderRadius,
    required this.child,
  });

  final BorderRadius borderRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final box = DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.menuSurfaceColor,
        borderRadius: borderRadius,
        border: tokens.chromeBorderWidth > 0
            ? Border.all(
                color: tokens.flyoutBorderColor,
                width: tokens.chromeBorderWidth,
              )
            : null,
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: tokens.sm),
        child: child,
      ),
    );

    final clipped = ClipRRect(
      borderRadius: borderRadius,
      child: tokens.blurSigma > 0.15
          ? Stack(
              fit: StackFit.passthrough,
              children: [
                Positioned.fill(
                  child: BackdropFilter(
                    filter: ImageFilter.blur(
                      sigmaX: tokens.blurSigma,
                      sigmaY: tokens.blurSigma,
                    ),
                    child: const SizedBox.expand(),
                  ),
                ),
                const Positioned.fill(child: ZakoAcrylicGlassSheen()),
                box,
              ],
            )
          : box,
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: tokens.floatingShadows,
      ),
      child: clipped,
    );
  }
}

/// Private raw action list renderer; kept library-private per Zygote rules.
class _VideoActionMenuList extends StatelessWidget {
  const _VideoActionMenuList({
    required this.title,
    this.subtitle,
    required this.actions,
    required this.onDismiss,
    this.compact = false,
  });

  final String title;
  final String? subtitle;
  final List<VideoMenuAction> actions;
  final VoidCallback onDismiss;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.lg,
            vertical: compact ? tokens.xs : tokens.sm,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: (compact
                        ? theme.textTheme.labelLarge
                        : theme.textTheme.titleSmall)
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              if (subtitle != null) ...[
                SizedBox(height: tokens.xs),
                Text(
                  subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        Divider(
          height: tokens.borderWidth,
          thickness: tokens.borderWidth,
          color: tokens.dividerColor,
        ),
        for (var i = 0; i < actions.length; i++) ...[
          if (actions[i].isDestructive && i > 0)
            Divider(
              height: tokens.borderWidth,
              thickness: tokens.borderWidth,
              color: tokens.dividerColor,
            ),
          _MenuActionTile(
            action: actions[i],
            compact: compact,
            onTap: () {
              onDismiss();
              actions[i].onSelected();
            },
          ),
        ],
      ],
    );
  }
}

class _MenuActionTile extends StatelessWidget {
  const _MenuActionTile({
    required this.action,
    required this.compact,
    required this.onTap,
  });

  final VideoMenuAction action;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final foregroundColor =
        action.isDestructive ? tokens.dangerColor : colorScheme.onSurface;
    final horizontalInset = tokens.isFluent ? tokens.xs : tokens.sm;
    final itemRadius = BorderRadius.circular(tokens.cardInnerRadius);
    final enabled = action.enabled;

    Widget row = Padding(
      padding: EdgeInsets.symmetric(horizontal: horizontalInset),
      child: ClipRRect(
        borderRadius: itemRadius,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: enabled ? onTap : null,
            borderRadius: itemRadius,
            splashColor:
                foregroundColor.withValues(alpha: tokens.inkSplashOpacity),
            hoverColor: enabled
                ? (action.isDestructive
                    ? tokens.dangerColor.withValues(alpha: 0.10)
                    : tokens.hoverOverlayColor)
                : tokens.transparent,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.md,
                vertical: compact ? tokens.sm : tokens.md,
              ),
              child: Row(
                children: [
                  Icon(
                    action.icon,
                    size: compact ? tokens.iconSm : tokens.iconMd,
                    color: foregroundColor,
                  ),
                  SizedBox(width: tokens.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          action.label,
                          style: (compact
                                  ? theme.textTheme.bodyMedium
                                  : theme.textTheme.bodyLarge)
                              ?.copyWith(
                            color: foregroundColor,
                            fontWeight: action.isDestructive
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
                        ),
                        if (action.supportingText != null) ...[
                          SizedBox(height: tokens.xs),
                          Text(
                            action.supportingText!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (!enabled) {
      row = Opacity(opacity: 0.42, child: row);
    }
    return row;
  }
}
