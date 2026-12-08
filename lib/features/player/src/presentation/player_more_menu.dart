import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_motion.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';

/// Action descriptor rendered inside [PlayerMoreMenuButton]'s anchored flyout.
@immutable
class PlayerMoreMenuItem {
  const PlayerMoreMenuItem({
    required this.id,
    required this.label,
    required this.icon,
    this.subtitle,
  });

  final String id;
  final String label;
  final IconData icon;
  final String? subtitle;
}

/// Token-styled neutral flyout menu button replacing Material [PopupMenuButton]
/// so Fluent Light/Dark never inherits a tinted surface.
class PlayerMoreMenuButton extends StatefulWidget {
  const PlayerMoreMenuButton({
    super.key,
    required this.items,
    required this.onSelected,
    this.onMenuOpened,
    this.onMenuClosed,
  });

  final List<PlayerMoreMenuItem> items;
  final ValueChanged<String> onSelected;
  final VoidCallback? onMenuOpened;
  final VoidCallback? onMenuClosed;

  @override
  State<PlayerMoreMenuButton> createState() => _PlayerMoreMenuButtonState();
}

class _PlayerMoreMenuButtonState extends State<PlayerMoreMenuButton> {
  Future<void> _openMenu() async {
    if (widget.items.isEmpty) return;
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return;
    final topLeft = renderObject.localToGlobal(Offset.zero);
    final anchorRect = topLeft & renderObject.size;

    widget.onMenuOpened?.call();
    String? selectedId;
    try {
      selectedId = await _showFlyout(anchorRect);
    } finally {
      widget.onMenuClosed?.call();
    }
    if (selectedId != null && mounted) {
      widget.onSelected(selectedId);
    }
  }

  Future<String?> _showFlyout(Rect anchorRect) {
    final tokens = AppTokens.of(context);
    final screenSize = MediaQuery.sizeOf(context);
    final safePadding = MediaQuery.paddingOf(context);
    final horizontalMargin = tokens.sm;
    final verticalMin = safePadding.top + tokens.sm;
    final verticalMax = screenSize.height - safePadding.bottom - tokens.sm;

    final maxAllowedWidth = math.max(
      tokens.compactThumbWidth,
      screenSize.width - horizontalMargin * 2,
    );
    final menuWidth = math.min(tokens.contextMenuWidth, maxAllowedWidth);
    final maxMenuHeight = math.max(
      tokens.heroCardHeight,
      (verticalMax - verticalMin) * 0.72,
    );

    final estimatedItemHeight = tokens.minTapTarget + tokens.xs;
    final estimatedHeight = math.min(
      maxMenuHeight,
      widget.items.length * estimatedItemHeight + tokens.xs * 2,
    );

    final rawLeft = anchorRect.right - menuWidth;
    final left = rawLeft
        .clamp(
          horizontalMargin,
          math.max(horizontalMargin, screenSize.width - menuWidth - horizontalMargin),
        )
        .toDouble();

    final fitsBelow = anchorRect.bottom + tokens.xs + estimatedHeight <= verticalMax;
    final rawTop = fitsBelow
        ? anchorRect.bottom + tokens.xs
        : anchorRect.top - tokens.xs - estimatedHeight;
    final top = rawTop
        .clamp(
          verticalMin,
          math.max(verticalMin, verticalMax - estimatedHeight),
        )
        .toDouble();

    return showGeneralDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭更多菜单',
      barrierColor: tokens.transparent,
      transitionDuration: AppMotion.fast,
      pageBuilder: (dialogContext, _, _) => CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.of(dialogContext).pop(),
        },
        child: Focus(
          autofocus: true,
          child: Stack(
            children: [
              Positioned(
                left: left,
                top: top,
                width: menuWidth,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxMenuHeight),
                  child: Material(
                    color: tokens.transparent,
                    child: _PlayerMoreFlyoutSurface(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.symmetric(vertical: tokens.xs),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final item in widget.items)
                              _PlayerMoreMenuRow(
                                item: item,
                                onTap: () => Navigator.of(dialogContext).pop(item.id),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    return ZakoIconButton(
      tooltip: '更多选项',
      icon: icons.moreVert,
      iconSize: tokens.iconMd,
      iconColor: tokens.badgeFgColor,
      onPressed: _openMenu,
    );
  }
}

class _PlayerMoreFlyoutSurface extends StatelessWidget {
  const _PlayerMoreFlyoutSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final radius = BorderRadius.circular(tokens.menuRadius);

    final surface = DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.menuSurfaceColor,
        borderRadius: radius,
        border: Border.all(
          color: tokens.flyoutBorderColor,
          width: tokens.borderWidth,
        ),
      ),
      child: child,
    );

    final clipped = ClipRRect(
      borderRadius: radius,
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
                surface,
              ],
            )
          : surface,
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: tokens.floatingShadows,
      ),
      child: clipped,
    );
  }
}

class _PlayerMoreMenuRow extends StatelessWidget {
  const _PlayerMoreMenuRow({
    required this.item,
    required this.onTap,
  });

  final PlayerMoreMenuItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final itemRadius = BorderRadius.circular(tokens.cardInnerRadius);

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.xs,
        vertical: tokens.xxs,
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: itemRadius,
        hoverColor: tokens.hoverOverlayColor,
        splashColor: colorScheme.primary.withValues(alpha: tokens.inkSplashOpacity),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.sm,
            vertical: tokens.sm,
          ),
          child: Row(
            children: [
              Icon(
                item.icon,
                size: tokens.iconSm,
                color: colorScheme.onSurface,
              ),
              SizedBox(width: tokens.sm),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurface,
                        fontWeight: tokens.emphasisWeight,
                      ),
                    ),
                    if (item.subtitle != null && item.subtitle!.isNotEmpty) ...[
                      SizedBox(height: tokens.xxs),
                      Text(
                        item.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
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
    );
  }
}
