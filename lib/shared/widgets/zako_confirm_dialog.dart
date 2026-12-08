import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_icons.dart';
import '../../core/theme/app_tokens.dart';
import 'zako_button.dart';
import 'zako_glass_surface.dart';

/// Dual-style two-button confirmation dialog (MD3 AlertDialog vs WinUI ContentDialog).
Future<bool> showZakoConfirmDialog({
  required BuildContext context,
  required String title,
  required String message,
  String cancelLabel = '取消操作',
  String confirmLabel = '确认删除',
  bool isDestructive = true,
}) async {
  final tokens = AppTokens.of(context);
  final result = await showDialog<bool>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => _ZakoConfirmDialog(
      title: title,
      message: message,
      cancelLabel: cancelLabel,
      confirmLabel: confirmLabel,
      isDestructive: isDestructive,
    ),
  );
  return result ?? false;
}

class _ZakoConfirmDialog extends StatelessWidget {
  const _ZakoConfirmDialog({
    required this.title,
    required this.message,
    required this.cancelLabel,
    required this.confirmLabel,
    required this.isDestructive,
  });

  final String title;
  final String message;
  final String cancelLabel;
  final String confirmLabel;
  final bool isDestructive;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (!tokens.isFluent) {
      return Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: tokens.dialogMaxWidth),
          child: AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(tokens.dialogRadius),
            ),
            icon: Icon(
              icons.warning,
              size: tokens.iconLg,
              color: isDestructive ? tokens.dangerColor : colorScheme.primary,
            ),
            title: Text(title),
            content: Text(
              message,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            actions: [
              ZakoButton(
                label: cancelLabel,
                variant: ZakoButtonVariant.ghost,
                onPressed: () => Navigator.of(context).pop(false),
              ),
              ZakoButton(
                label: confirmLabel,
                variant: isDestructive
                    ? ZakoButtonVariant.danger
                    : ZakoButtonVariant.filled,
                onPressed: () => Navigator.of(context).pop(true),
              ),
            ],
          ),
        ),
      );
    }

    final radius = BorderRadius.circular(tokens.dialogRadius);
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(color: tokens.dialogSurfaceColor),
          child: Padding(
            padding: EdgeInsets.all(tokens.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(
                      icons.warning,
                      size: tokens.iconMd,
                      color: isDestructive
                          ? tokens.dangerColor
                          : colorScheme.primary,
                    ),
                    SizedBox(width: tokens.sm),
                    Expanded(
                      child: Text(
                        title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: tokens.md),
                Text(
                  message,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: tokens.navSurfaceColor,
            border: Border(
              top: BorderSide(
                color: tokens.borderColor,
                width: tokens.borderWidth,
              ),
            ),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.xl,
              vertical: tokens.lg,
            ),
            child: Row(
              children: [
                Expanded(
                  child: ZakoButton(
                    label: confirmLabel,
                    variant: isDestructive
                        ? ZakoButtonVariant.danger
                        : ZakoButtonVariant.filled,
                    expand: true,
                    onPressed: () => Navigator.of(context).pop(true),
                  ),
                ),
                SizedBox(width: tokens.sm),
                Expanded(
                  child: ZakoButton(
                    label: cancelLabel,
                    variant: ZakoButtonVariant.outlined,
                    expand: true,
                    onPressed: () => Navigator.of(context).pop(false),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );

    return Dialog(
      backgroundColor: tokens.transparent,
      elevation: 0,
      insetPadding: EdgeInsets.all(tokens.lg),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: tokens.dialogMaxWidth),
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
            child: ClipRRect(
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
                        content,
                      ],
                    )
                  : content,
            ),
          ),
        ),
      ),
    );
  }
}
