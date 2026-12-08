import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_icons.dart';
import '../../core/theme/app_tokens.dart';
import 'zako_button.dart';
import 'zako_glass_surface.dart';

/// Standard sub-page top bar adapting between MD3 `AppBar` and WinUI 3 chrome.
class ZakoPageTopBar extends StatelessWidget implements PreferredSizeWidget {
  const ZakoPageTopBar({
    super.key,
    required this.title,
    this.subtitle,
    this.onBack,
    this.showBackButton = true,
    this.actions = const [],
    this.bottom,
    this.showBottomBorder = true,
  });

  final String title;
  final String? subtitle;
  final VoidCallback? onBack;
  final bool showBackButton;
  final List<Widget> actions;
  final PreferredSizeWidget? bottom;
  final bool showBottomBorder;

  @override
  Size get preferredSize => Size.fromHeight(
        kToolbarHeight + (bottom?.preferredSize.height ?? 0),
      );

  void _handleBack(BuildContext context) {
    if (onBack != null) {
      onBack!();
    } else if (context.canPop()) {
      context.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final titleWidget = subtitle == null
        ? Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: tokens.headingWeight,
            ),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: tokens.headingWeight,
                ),
              ),
              Text(
                subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          );

    if (!tokens.isFluent) {
      return AppBar(
        backgroundColor: tokens.surfaceColor,
        surfaceTintColor: tokens.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        automaticallyImplyLeading: false,
        leading: showBackButton
            ? ZakoIconButton(
                tooltip: '返回',
                onPressed: () => _handleBack(context),
                icon: icons.arrowBack,
                iconSize: tokens.iconMd,
              )
            : null,
        title: titleWidget,
        actions: actions,
        bottom: bottom,
      );
    }

    final barBody = SafeArea(
      bottom: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: kToolbarHeight,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: tokens.sm),
              child: Row(
                children: [
                  if (showBackButton) ...[
                    ZakoIconButton(
                      tooltip: '返回',
                      onPressed: () => _handleBack(context),
                      icon: icons.arrowBack,
                      iconSize: tokens.iconMd,
                    ),
                    SizedBox(width: tokens.xs),
                  ] else
                    SizedBox(width: tokens.sm),
                  Expanded(child: titleWidget),
                  if (actions.isNotEmpty) ...actions,
                ],
              ),
            ),
          ),
          ?bottom,
        ],
      ),
    );

    if (!showBackButton && !tokens.usesAcrylicBlur) {
      return barBody;
    }

    return ZakoChromeBarSurface(
      showBottomBorder: showBottomBorder,
      child: barBody,
    );
  }
}
