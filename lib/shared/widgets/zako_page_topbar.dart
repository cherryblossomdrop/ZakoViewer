import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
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
    this.scrolledUnderListenable,
  });

  /// Scroll offset threshold before tinting the top bar to avoid top jitter.
  static const double kScrollUnderThreshold = 8.0;

  final String title;
  final String? subtitle;
  final VoidCallback? onBack;
  final bool showBackButton;
  final List<Widget> actions;
  final PreferredSizeWidget? bottom;
  final bool showBottomBorder;
  final ValueListenable<bool>? scrolledUnderListenable;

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
                      iconSize: tokens.iconMediumLarge,
                      iconColor: colorScheme.onSurface,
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

    return _IntegratedTopBar(
      showBottomBorder: showBottomBorder,
      scrolledUnderListenable: scrolledUnderListenable,
      child: barBody,
    );
  }
}

class _IntegratedTopBar extends StatefulWidget {
  const _IntegratedTopBar({
    required this.showBottomBorder,
    required this.scrolledUnderListenable,
    required this.child,
  });

  final bool showBottomBorder;
  final ValueListenable<bool>? scrolledUnderListenable;
  final Widget child;

  @override
  State<_IntegratedTopBar> createState() => _IntegratedTopBarState();
}

class _IntegratedTopBarState extends State<_IntegratedTopBar> {
  ScrollNotificationObserverState? _scrollNotificationObserver;
  final ValueNotifier<bool> _scrolledUnderNotifier = ValueNotifier<bool>(false);

  void _syncScrollObserver() {
    _scrollNotificationObserver?.removeListener(_handleScrollNotification);
    if (widget.scrolledUnderListenable != null) {
      _scrollNotificationObserver = null;
      return;
    }
    _scrollNotificationObserver = ScrollNotificationObserver.maybeOf(context);
    _scrollNotificationObserver?.addListener(_handleScrollNotification);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncScrollObserver();
  }

  @override
  void didUpdateWidget(covariant _IntegratedTopBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrolledUnderListenable != widget.scrolledUnderListenable) {
      _syncScrollObserver();
    }
  }

  @override
  void dispose() {
    _scrollNotificationObserver?.removeListener(_handleScrollNotification);
    _scrollNotificationObserver = null;
    _scrolledUnderNotifier.dispose();
    super.dispose();
  }

  void _handleScrollNotification(ScrollNotification notification) {
    if ((notification is ScrollUpdateNotification ||
            notification is ScrollEndNotification ||
            notification is ScrollMetricsNotification) &&
        notification.depth == 0 &&
        notification.metrics.axis == Axis.vertical) {
      final nextScrolledUnder =
          notification.metrics.extentBefore > ZakoPageTopBar.kScrollUnderThreshold;
      if (nextScrolledUnder != _scrolledUnderNotifier.value) {
        _scrolledUnderNotifier.value = nextScrolledUnder;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final borderWidth =
        tokens.chromeBorderWidth > 0 ? tokens.chromeBorderWidth : tokens.borderWidth;
    final borderColor =
        tokens.chromeBorderWidth > 0 ? tokens.borderColor : tokens.dividerColor;
    final listenable = widget.scrolledUnderListenable ?? _scrolledUnderNotifier;

    return ValueListenableBuilder<bool>(
      valueListenable: listenable,
      child: widget.child,
      builder: (context, scrolledUnder, child) {
        final showDivider = scrolledUnder && widget.showBottomBorder;
        final backgroundColor =
            scrolledUnder && tokens.visualStyle != AppVisualStyle.material3
                ? tokens.topBarScrolledColor
                : tokens.transparent;
        return AnimatedContainer(
          duration: AppMotion.topBar,
          curve: AppMotion.emphasized,
          decoration: BoxDecoration(
            color: backgroundColor,
          ),
          foregroundDecoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: showDivider
                    ? borderColor
                    : borderColor.withValues(alpha: 0.0),
                width: borderWidth,
              ),
            ),
          ),
          child: child,
        );
      },
    );
  }
}
