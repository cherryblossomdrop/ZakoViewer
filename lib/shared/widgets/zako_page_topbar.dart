import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_icons.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/app_tokens.dart';
import 'zako_button.dart';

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

    return _FluentIntegratedTopBar(
      showBottomBorder: showBottomBorder,
      child: barBody,
    );
  }
}

class _FluentIntegratedTopBar extends StatefulWidget {
  const _FluentIntegratedTopBar({
    required this.showBottomBorder,
    required this.child,
  });

  final bool showBottomBorder;
  final Widget child;

  @override
  State<_FluentIntegratedTopBar> createState() =>
      _FluentIntegratedTopBarState();
}

class _FluentIntegratedTopBarState extends State<_FluentIntegratedTopBar> {
  ScrollNotificationObserverState? _scrollNotificationObserver;
  bool _scrolledUnder = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scrollNotificationObserver?.removeListener(_handleScrollNotification);
    _scrollNotificationObserver = ScrollNotificationObserver.maybeOf(context);
    _scrollNotificationObserver?.addListener(_handleScrollNotification);
  }

  @override
  void dispose() {
    _scrollNotificationObserver?.removeListener(_handleScrollNotification);
    _scrollNotificationObserver = null;
    super.dispose();
  }

  void _handleScrollNotification(ScrollNotification notification) {
    if ((notification is ScrollUpdateNotification ||
            notification is ScrollEndNotification ||
            notification is ScrollMetricsNotification) &&
        notification.depth == 0 &&
        notification.metrics.axis == Axis.vertical) {
      final nextScrolledUnder = notification.metrics.extentBefore > 0.5;
      if (nextScrolledUnder != _scrolledUnder && mounted) {
        setState(() => _scrolledUnder = nextScrolledUnder);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final showDivider =
        _scrolledUnder && widget.showBottomBorder && tokens.chromeBorderWidth > 0;
    return AnimatedContainer(
      duration: AppMotion.fast,
      curve: AppMotion.standard,
      color: _scrolledUnder ? tokens.topBarScrolledColor : tokens.transparent,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: showDivider
              ? Border(
                  bottom: BorderSide(
                    color: tokens.borderColor,
                    width: tokens.chromeBorderWidth,
                  ),
                )
              : null,
        ),
        child: widget.child,
      ),
    );
  }
}
