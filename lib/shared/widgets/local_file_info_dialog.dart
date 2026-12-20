import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'zako_adaptive_overlay.dart';
import 'zako_button.dart';
import 'zako_toast.dart';

/// Metadata payload rendered by [showLocalFileInfoDialog].
@immutable
class LocalFileInfoData {
  const LocalFileInfoData({
    required this.title,
    required this.filePath,
    required this.sizeLabel,
    required this.resolution,
    required this.duration,
    required this.statusLabel,
  });

  /// Builds file metadata payload from a [DownloadTask] with optional overrides.
  factory LocalFileInfoData.fromDownloadTask(
    DownloadTask task, {
    String? title,
    String? sizeLabel,
    String? statusLabel,
  }) {
    final resolvedTitle =
        (title != null && title.trim().isNotEmpty) ? title : task.title;
    final resolvedSize = (sizeLabel != null && sizeLabel.trim().isNotEmpty)
        ? sizeLabel
        : task.sizeLabel;
    return LocalFileInfoData(
      title: resolvedTitle,
      filePath: task.savePath,
      sizeLabel: resolvedSize,
      resolution: task.resolution,
      duration: task.duration,
      statusLabel: statusLabel ?? (task.isCompleted ? '已下载' : '下载中'),
    );
  }

  final String title;
  final String filePath;
  final String sizeLabel;
  final String resolution;
  final String duration;
  final String statusLabel;
}

/// Dual-style local file metadata dialog with 4-character aligned action buttons.
Future<void> showLocalFileInfoDialog({
  required BuildContext context,
  required LocalFileInfoData data,
}) {
  final tokens = AppTokens.of(context);
  return showDialog<void>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => _LocalFileInfoDialog(data: data),
  );
}

class _LocalFileInfoDialog extends StatelessWidget {
  const _LocalFileInfoDialog({required this.data});

  final LocalFileInfoData data;

  Future<void> _copyPath(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: data.filePath));
    if (context.mounted) {
      ZakoToast.show(context, '已复制路径');
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          data.title,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: tokens.headingWeight,
          ),
        ),
        SizedBox(height: tokens.sm),
        _MetaRow(label: '文件大小', value: data.sizeLabel),
        _MetaRow(label: '画质规格', value: data.resolution),
        _MetaRow(
          label: '视频时长',
          value: DurationFormatter.format(data.duration).isNotEmpty
              ? DurationFormatter.format(data.duration)
              : '未知',
        ),
        _MetaRow(label: '本地状态', value: data.statusLabel),
        SizedBox(height: tokens.sm),
        Text(
          '存储路径',
          style: theme.textTheme.labelMedium?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
        SizedBox(height: tokens.xs),
        Container(
          width: double.infinity,
          padding: EdgeInsets.all(tokens.sm),
          decoration: BoxDecoration(
            color: tokens.controlFillColor,
            borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
            border: Border.all(
              color: tokens.isFluent
                  ? tokens.borderColor
                  : colorScheme.outlineVariant.withValues(alpha: 0.4),
              width: tokens.borderWidth,
            ),
          ),
          child: SelectableText(
            data.filePath,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );

    return ZakoDialogShell(
      icon: icons.fileInfo,
      title: '本地文件信息',
      content: body,
      actions: [
        ZakoButton(
          label: '复制路径',
          icon: icons.copy,
          variant: tokens.isFluent
              ? ZakoButtonVariant.outlined
              : ZakoButtonVariant.ghost,
          onPressed: () => _copyPath(context),
        ),
        ZakoButton(
          label: '我知道了',
          variant: ZakoButtonVariant.filled,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: EdgeInsets.symmetric(vertical: tokens.xxs),
      child: Row(
        children: [
          Text(
            '$label：',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodySmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
