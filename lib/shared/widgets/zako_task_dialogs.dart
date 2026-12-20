import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_adaptive_overlay.dart';
import 'zako_button.dart';
import 'zako_card.dart';
import 'zako_controls.dart';
import 'zako_toast.dart';

/// Non-dismissible blocking progress dialog for long-running file/archive tasks.
class ZakoBlockingProgressDialog extends StatelessWidget {
  const ZakoBlockingProgressDialog({
    super.key,
    required this.icon,
    required this.title,
    required this.stageText,
    required this.trailingLabel,
    this.progressValue,
    this.detailText,
    required this.footerHint,
  });

  final IconData icon;
  final String title;
  final String stageText;
  final String trailingLabel;
  final double? progressValue;
  final String? detailText;
  final String footerHint;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final detail = detailText?.trim() ?? '';

    return PopScope(
      canPop: false,
      child: ZakoDialogShell(
        icon: icon,
        title: title,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    stageText,
                    style: theme.textTheme.bodyMedium?.copyWith(fontWeight: tokens.emphasisWeight),
                  ),
                ),
                SizedBox(width: tokens.sm),
                Text(
                  trailingLabel,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: tokens.headingWeight,
                  ),
                ),
              ],
            ),
            SizedBox(height: tokens.md),
            ZakoProgressBar(value: progressValue),
            if (detail.isNotEmpty) ...[
              SizedBox(height: tokens.sm),
              Text(
                detail,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall
                    ?.copyWith(fontFamily: 'monospace', color: colorScheme.onSurfaceVariant),
              ),
            ],
            SizedBox(height: tokens.md),
            Text(
              footerHint,
              style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ],
        ),
        actions: const [],
      ),
    );
  }
}

/// Shows an exported file path dialog with top-right close, path copy, and share/open actions.
Future<void> showZakoFileExportResultDialog({
  required BuildContext context,
  required IconData icon,
  required String title,
  required String displayPath,
  required String shareTarget,
  required PlatformCapabilitiesBridge bridge,
  required String mimeType,
  required String shareSheetLabel,
  required String shareTitle,
  required String shareFailureToast,
  String copyToast = '已复制路径',
  Widget? headerWidget,
  String? footerHint,
}) {
  final tokens = AppTokens.of(context);
  final icons = AppIcons.of(context);
  final theme = Theme.of(context);
  final colorScheme = theme.colorScheme;
  final shareLabel = bridge.supportsSystemShareSheet ? shareSheetLabel : '打开目录';

  Future<void> copyPath(BuildContext dialogContext) async {
    await Clipboard.setData(ClipboardData(text: displayPath));
    if (dialogContext.mounted) ZakoToast.show(dialogContext, copyToast);
  }

  return showDialog<void>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => ZakoDialogShell(
      icon: icon,
      title: title,
      titleTrailing: ZakoIconButton(
        icon: icons.close,
        tooltip: '关闭弹窗',
        iconSize: tokens.iconMd,
        iconColor: colorScheme.onSurfaceVariant,
        buttonSize: tokens.filterButtonSize,
        onPressed: () => Navigator.of(dialogContext).pop(),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (headerWidget != null) ...[
            headerWidget,
            SizedBox(height: tokens.sm),
          ],
          ZakoCard(
            borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
            backgroundColor: tokens.controlFillColor,
            padding: EdgeInsets.all(tokens.sm),
            onTap: () => copyPath(dialogContext),
            child: Row(
              children: [
                Expanded(
                  child: SelectableText(
                    displayPath,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(fontFamily: 'monospace', color: colorScheme.primary),
                  ),
                ),
                SizedBox(width: tokens.xs),
                Icon(icons.copy, size: tokens.iconSm, color: colorScheme.primary),
              ],
            ),
          ),
          if (footerHint != null && footerHint.isNotEmpty) ...[
            SizedBox(height: tokens.xs),
            Text(
              footerHint,
              style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
      actions: [
        ZakoButton(
          label: '复制路径',
          variant: ZakoButtonVariant.tonal,
          compact: true,
          expand: true,
          onPressed: () => copyPath(dialogContext),
        ),
        ZakoButton(
          label: shareLabel,
          variant: ZakoButtonVariant.filled,
          compact: true,
          expand: true,
          onPressed: () async {
            Navigator.of(dialogContext).pop();
            final ok = await bridge.shareExportedFile(
              shareTarget: shareTarget,
              mimeType: mimeType,
              title: shareTitle,
            );
            if (!ok && context.mounted) ZakoToast.show(context, shareFailureToast);
          },
        ),
      ],
      singleRowActions: true,
    ),
  );
}
