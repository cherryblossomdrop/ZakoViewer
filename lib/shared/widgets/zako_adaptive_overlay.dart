import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_layout.dart';
import '../../core/theme/app_tokens.dart';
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

    if (!tokens.isFluent) {
      return Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: resolvedMaxWidth),
          child: AlertDialog(
            insetPadding: EdgeInsets.all(tokens.lg),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(tokens.dialogRadius)),
            icon: titleTrailing == null && icon != null
                ? Icon(icon, size: tokens.iconLg, color: iconColor ?? colorScheme.primary)
                : null,
            title: titleTrailing == null
                ? Text(
                    title,
                    style: theme.textTheme.titleLarge?.copyWith(fontWeight: tokens.headingWeight),
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      if (icon != null) ...[
                        Icon(icon, size: tokens.iconLg, color: iconColor ?? colorScheme.primary),
                        SizedBox(width: tokens.sm),
                      ],
                      Expanded(
                        child: Text(
                          title,
                          style: theme.textTheme.titleLarge?.copyWith(fontWeight: tokens.headingWeight),
                        ),
                      ),
                      SizedBox(width: tokens.xs),
                      titleTrailing!,
                    ],
                  ),
            content: content,
            actionsPadding: singleRowWidget != null
                ? EdgeInsets.fromLTRB(tokens.lg, 0, tokens.lg, tokens.lg)
                : null,
            actions: singleRowWidget != null ? [singleRowWidget] : actions,
          ),
        ),
      );
    }

    final radius = BorderRadius.circular(tokens.dialogRadius);
    final surface = ClipRRect(
      borderRadius: radius,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: DecoratedBox(
              decoration: BoxDecoration(color: tokens.dialogSurfaceColor),
              child: Padding(
                padding: EdgeInsets.fromLTRB(tokens.xl, tokens.xl, tokens.xl, tokens.lg),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (icon != null) ...[
                          Icon(icon, size: tokens.iconLg, color: iconColor ?? colorScheme.primary),
                          SizedBox(width: tokens.sm),
                        ],
                        Expanded(
                          child: Text(
                            title,
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: tokens.headingWeight),
                          ),
                        ),
                        if (titleTrailing != null) ...[
                          SizedBox(width: tokens.xs),
                          titleTrailing!,
                        ],
                      ],
                    ),
                    SizedBox(height: tokens.md),
                    Flexible(child: content),
                  ],
                ),
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.navSurfaceColor,
              border: Border(top: BorderSide(color: tokens.borderColor, width: tokens.borderWidth)),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: singleRowWidget != null ? tokens.lg : tokens.xl,
                vertical: tokens.md,
              ),
              child: singleRowWidget ??
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: tokens.sm,
                    runSpacing: tokens.sm,
                    children: actions,
                  ),
            ),
          ),
        ],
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
      insetPadding: EdgeInsets.all(tokens.lg),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: resolvedMaxWidth,
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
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

/// Shows a width-bounded dialog constrained by [AppTokens.dialogMaxWidth].
Future<T?> showZakoDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  final tokens = AppTokens.of(context);
  return showDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: tokens.dialogMaxWidth),
        child: builder(dialogContext),
      ),
    ),
  );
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
        return Dialog(
          backgroundColor: tokens.transparent,
          elevation: 0,
          insetPadding: EdgeInsets.all(tokens.lg),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: tokens.sheetMaxWidth,
              maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.85,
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
