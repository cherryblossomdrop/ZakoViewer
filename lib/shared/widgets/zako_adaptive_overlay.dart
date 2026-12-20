import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_glass_surface.dart';

/// Style-aware dialog shell: Material 3 `AlertDialog` vs WinUI 3 `ContentDialog`.
class ZakoDialogShell extends StatelessWidget {
  const ZakoDialogShell({
    super.key,
    this.icon,
    this.iconColor,
    required this.title,
    this.titleTrailing,
    required this.content,
    required this.actions,
    this.maxWidth,
    this.singleRowActions = false,
  });

  final IconData? icon;
  final Color? iconColor;
  final String title;
  final Widget? titleTrailing;
  final Widget content;
  final List<Widget> actions;
  final double? maxWidth;
  final bool singleRowActions;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final resolvedMaxWidth = maxWidth ?? tokens.dialogMaxWidth;

    final viewportSize = MediaQuery.sizeOf(context);
    final safePadding = MediaQuery.paddingOf(context);
    final isShortViewport = AppLayoutSpec.fromSize(viewportSize).isShortViewport;
    final verticalInset = isShortViewport ? tokens.sm : tokens.lg;
    final availableHeight = math.max(
      0.0,
      viewportSize.height - safePadding.vertical - verticalInset * 2,
    );
    final maxDialogHeight = math.min(
      availableHeight,
      viewportSize.height * (isShortViewport ? 0.92 : 0.85),
    );
    final headerHPadding = tokens.isFluent ? tokens.xl : tokens.lg;
    final headerTopPadding = isShortViewport
        ? tokens.sm
        : (tokens.isFluent ? tokens.xl : tokens.lg);
    final contentHPadding = tokens.isFluent ? tokens.xl : tokens.lg;
    final contentTopPadding = isShortViewport ? tokens.xs : tokens.md;
    final contentBottomPadding = isShortViewport ? tokens.sm : tokens.lg;
    final actionsVPadding = isShortViewport ? tokens.xs : tokens.md;
    final headerTitleStyle = tokens.isFluent
        ? theme.textTheme.titleMedium?.copyWith(fontWeight: tokens.headingWeight)
        : theme.textTheme.titleLarge?.copyWith(fontWeight: tokens.headingWeight);

    final headerRow = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (icon != null) ...[
          Icon(
            icon,
            size: isShortViewport ? tokens.iconMd : tokens.iconLg,
            color: iconColor ?? colorScheme.primary,
          ),
          SizedBox(width: tokens.sm),
        ],
        Expanded(
          child: Text(
            title,
            maxLines: isShortViewport ? 1 : 2,
            overflow: TextOverflow.ellipsis,
            style: headerTitleStyle,
          ),
        ),
        if (titleTrailing != null) ...[
          SizedBox(width: tokens.xs),
          titleTrailing!,
        ],
      ],
    );

    final headerWidget = (!tokens.isFluent &&
            !isShortViewport &&
            titleTrailing == null &&
            icon != null)
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: tokens.iconLg, color: iconColor ?? colorScheme.primary),
              SizedBox(height: tokens.sm),
              Text(title, textAlign: TextAlign.center, style: headerTitleStyle),
            ],
          )
        : headerRow;

    final singleRowWidget = singleRowActions && actions.isNotEmpty
        ? Row(
            children: [
              for (var i = 0; i < actions.length; i++) ...[
                if (i > 0) SizedBox(width: tokens.sm),
                Expanded(child: actions[i]),
              ],
            ],
          )
        : null;

    final footerContent = singleRowWidget ??
        Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.sm,
          runSpacing: tokens.sm,
          children: actions,
        );

    final radius = BorderRadius.circular(tokens.dialogRadius);
    final dialogBody = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            headerHPadding,
            headerTopPadding,
            headerHPadding,
            0,
          ),
          child: headerWidget,
        ),
        Flexible(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              contentHPadding,
              contentTopPadding,
              contentHPadding,
              contentBottomPadding,
            ),
            child: content,
          ),
        ),
        if (actions.isNotEmpty)
          DecoratedBox(
            decoration: tokens.isFluent
                ? BoxDecoration(
                    color: tokens.navSurfaceColor,
                    border: Border(
                      top: BorderSide(
                        color: tokens.borderColor,
                        width: tokens.borderWidth,
                      ),
                    ),
                  )
                : const BoxDecoration(),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: singleRowWidget != null
                    ? tokens.lg
                    : headerHPadding,
                vertical: actionsVPadding,
              ),
              child: footerContent,
            ),
          ),
      ],
    );

    if (!tokens.isFluent) {
      return Dialog(
        backgroundColor: tokens.transparent,
        elevation: 0,
        insetPadding: EdgeInsets.symmetric(
          horizontal: tokens.lg,
          vertical: verticalInset,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: resolvedMaxWidth,
            maxHeight: maxDialogHeight,
          ),
          child: Material(
            color: theme.dialogTheme.backgroundColor ?? tokens.dialogSurfaceColor,
            elevation: theme.dialogTheme.elevation ?? 6,
            shape: RoundedRectangleBorder(borderRadius: radius),
            clipBehavior: Clip.antiAlias,
            child: dialogBody,
          ),
        ),
      );
    }

    final surface = ClipRRect(
      borderRadius: radius,
      child: ColoredBox(
        color: tokens.dialogSurfaceColor,
        child: dialogBody,
      ),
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

    return Dialog(
      backgroundColor: tokens.transparent,
      elevation: 0,
      insetPadding: EdgeInsets.symmetric(
        horizontal: tokens.lg,
        vertical: verticalInset,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: resolvedMaxWidth,
          maxHeight: maxDialogHeight,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            boxShadow: tokens.floatingShadows,
          ),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: radius,
              border: Border.all(
                color: tokens.flyoutBorderColor,
                width: tokens.borderWidth,
              ),
            ),
            child: clipped,
          ),
        ),
      ),
    );
  }
}

/// Shows a bottom sheet on compact screens (< 600dp) or a centered width-bounded
/// dialog on wider screens, enforcing [AppTokens.sheetMaxWidth].
Future<T?> showZakoAdaptiveOverlay<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = true,
  bool useSafeArea = true,
  Color? backgroundColor,
}) {
  final tokens = AppTokens.of(context);
  final layout = AppLayoutSpec.fromSize(MediaQuery.sizeOf(context));
  final resolvedBg = backgroundColor ?? tokens.dialogSurfaceColor;
  if (!layout.isCompact) {
    final radius = BorderRadius.circular(tokens.dialogRadius);
    return showDialog<T>(
      context: context,
      barrierColor: tokens.overlayScrimColor,
      builder: (dialogContext) {
        final box = DecoratedBox(
          decoration: BoxDecoration(
            color: resolvedBg,
            borderRadius: radius,
            border: tokens.cardBorderWidth > 0
                ? Border.all(
                    color: tokens.flyoutBorderColor,
                    width: tokens.cardBorderWidth,
                  )
                : null,
          ),
          child: builder(dialogContext),
        );
        final clipped = ClipRRect(
          borderRadius: radius,
          child: (tokens.isFluent && tokens.blurSigma > 0.15)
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
        final dialogSize = MediaQuery.sizeOf(dialogContext);
        final dialogSafePadding = MediaQuery.paddingOf(dialogContext);
        final isShort = AppLayoutSpec.fromSize(dialogSize).isShortViewport;
        final vInset = isShort ? tokens.sm : tokens.lg;
        final maxOverlayHeight = math.min(
          math.max(0.0, dialogSize.height - dialogSafePadding.vertical - vInset * 2),
          dialogSize.height * (isShort ? 0.92 : 0.85),
        );
        return Dialog(
          backgroundColor: tokens.transparent,
          elevation: 0,
          insetPadding: EdgeInsets.symmetric(
            horizontal: tokens.lg,
            vertical: vInset,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: tokens.sheetMaxWidth,
              maxHeight: maxOverlayHeight,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: radius,
                boxShadow: tokens.floatingShadows,
              ),
              child: clipped,
            ),
          ),
        );
      },
    );
  }

  final sheetRadius = BorderRadius.vertical(
    top: Radius.circular(tokens.sheetRadius),
  );
  if (!tokens.isFluent) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: isScrollControlled,
      useSafeArea: useSafeArea,
      constraints: BoxConstraints(maxWidth: tokens.sheetMaxWidth),
      backgroundColor: resolvedBg,
      barrierColor: tokens.overlayScrimColor,
      shape: RoundedRectangleBorder(borderRadius: sheetRadius),
      builder: builder,
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    useSafeArea: useSafeArea,
    constraints: BoxConstraints(maxWidth: tokens.sheetMaxWidth),
    backgroundColor: tokens.transparent,
    barrierColor: tokens.overlayScrimColor,
    builder: (sheetContext) {
      final box = DecoratedBox(
        decoration: BoxDecoration(
          color: resolvedBg,
          borderRadius: sheetRadius,
          border: Border.all(
            color: tokens.flyoutBorderColor,
            width: tokens.borderWidth,
          ),
        ),
        child: builder(sheetContext),
      );
      return DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: sheetRadius,
          boxShadow: tokens.floatingShadows,
        ),
        child: ClipRRect(
          borderRadius: sheetRadius,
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
        ),
      );
    },
  );
}
