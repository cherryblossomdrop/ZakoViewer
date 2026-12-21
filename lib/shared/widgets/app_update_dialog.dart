import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_adaptive_overlay.dart';
import 'zako_button.dart';

/// User selection returned from [showAppUpdateDialog].
enum AppUpdateDialogAction { ignore, later, download }

/// Adaptive, short-viewport-safe update dialog backed by [ZakoDialogShell].
Future<AppUpdateDialogAction?> showAppUpdateDialog({
  required BuildContext context,
  required AppUpdateInfo info,
}) {
  final tokens = AppTokens.of(context);
  final icons = AppIcons.of(context);
  final theme = Theme.of(context);
  final colorScheme = theme.colorScheme;
  final notes = info.releaseNotes.trim().isNotEmpty
      ? info.releaseNotes.trim()
      : '本次更新包含功能改进与体验优化。';

  return showDialog<AppUpdateDialogAction>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => ZakoDialogShell(
      icon: icons.download,
      title: '发现新版本 v${info.version}',
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '更新说明',
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: tokens.headingWeight,
                color: colorScheme.primary,
              ),
            ),
            SizedBox(height: tokens.xs),
            Text(
              notes,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      actions: [
        ZakoButton(
          label: '忽略此版本',
          variant: ZakoButtonVariant.ghost,
          onPressed: () =>
              Navigator.of(dialogContext).pop(AppUpdateDialogAction.ignore),
        ),
        ZakoButton(
          label: '稍后再说',
          variant: ZakoButtonVariant.tonal,
          onPressed: () =>
              Navigator.of(dialogContext).pop(AppUpdateDialogAction.later),
        ),
        ZakoButton(
          label: '前往下载',
          variant: ZakoButtonVariant.filled,
          onPressed: () =>
              Navigator.of(dialogContext).pop(AppUpdateDialogAction.download),
        ),
      ],
    ),
  );
}
