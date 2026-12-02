import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../data/models/library_models.dart';
import '../../../shared/widgets/video_action_menu.dart';
import '../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../shared/widgets/zako_button.dart';
import '../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../shared/widgets/zako_text_field.dart';

/// Prompts for creating or renaming a folder or favorite video item.
Future<String?> showFavoriteTextInputDialog({
  required BuildContext context,
  required String title,
  required String labelText,
  String initialValue = '',
  String hintText = '',
  String confirmLabel = '确认保存',
}) {
  final tokens = AppTokens.of(context);
  return showDialog<String>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => _FavoriteTextInputDialog(
      title: title,
      labelText: labelText,
      initialValue: initialValue,
      hintText: hintText,
      confirmLabel: confirmLabel,
    ),
  );
}

class _FavoriteTextInputDialog extends StatefulWidget {
  const _FavoriteTextInputDialog({
    required this.title,
    required this.labelText,
    required this.initialValue,
    required this.hintText,
    required this.confirmLabel,
  });

  final String title;
  final String labelText;
  final String initialValue;
  final String hintText;
  final String confirmLabel;

  @override
  State<_FavoriteTextInputDialog> createState() =>
      _FavoriteTextInputDialogState();
}

class _FavoriteTextInputDialogState extends State<_FavoriteTextInputDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) return;
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    return ZakoDialogShell(
      title: widget.title,
      content: ZakoTextField(
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        labelText: widget.labelText,
        hintText: widget.hintText.isEmpty ? null : widget.hintText,
      ),
      actions: [
        ZakoButton(
          label: '取消操作',
          variant: ZakoButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        ZakoButton(
          label: widget.confirmLabel,
          variant: ZakoButtonVariant.filled,
          onPressed: _submit,
        ),
      ],
    );
  }
}

/// Opens folder action menu (bottom sheet on long press, context menu on right click).
Future<void> showFavoriteFolderActionMenu({
  required BuildContext context,
  required FavoriteFolder folder,
  Offset? globalPosition,
  required VoidCallback onBatchSelect,
  required VoidCallback onRename,
  required VoidCallback onMove,
  required VoidCallback onDeleteConfirmed,
}) {
  final icons = AppIcons.of(context);
  final extraActions = [
    VideoMenuAction(
      id: 'batch_select',
      label: '批量多选',
      icon: icons.batchSelect,
      onSelected: onBatchSelect,
    ),
    VideoMenuAction(
      id: 'rename_folder',
      label: '重命名项',
      icon: icons.edit,
      onSelected: onRename,
    ),
    VideoMenuAction(
      id: 'move_folder',
      label: '移动目录',
      icon: icons.driveFileMove,
      onSelected: onMove,
    ),
  ];

  final destructive = VideoMenuAction(
    id: 'delete_folder',
    label: '删除目录',
    icon: icons.deleteFile,
    isDestructive: true,
    onSelected: () async {
      final confirmed = await showZakoConfirmDialog(
        context: context,
        title: '删除目录',
        message: '确定要删除收藏夹「${folder.name}」及其全部子内容吗？此操作不可恢复。',
        cancelLabel: '取消操作',
        confirmLabel: '确认删除',
      );
      if (confirmed) {
        onDeleteConfirmed();
      }
    },
  );

  return showAdaptiveVideoActionMenu(
    context: context,
    globalPosition: globalPosition,
    title: folder.name,
    excluded: BaseVideoMenuAction.values.toSet(),
    onBaseAction: (_) {},
    extraActions: extraActions,
    destructiveAction: destructive,
  );
}

/// Opens favorite video action menu using the unified Zygote base + extra/destructive slots.
Future<void> showFavoriteItemActionMenu({
  required BuildContext context,
  required FavoriteVideo item,
  required bool isLocalCached,
  Offset? globalPosition,
  required ValueChanged<BaseVideoMenuAction> onBaseAction,
  required VoidCallback onRename,
  required VoidCallback onMove,
  required VoidCallback onRemoveConfirmed,
}) {
  final icons = AppIcons.of(context);
  final excluded = {
    BaseVideoMenuAction.addToFavorite,
    if (!isLocalCached) BaseVideoMenuAction.fileInfo,
  };

  final extraActions = [
    VideoMenuAction(
      id: 'rename_item',
      label: '重命名项',
      icon: icons.edit,
      onSelected: onRename,
    ),
    VideoMenuAction(
      id: 'move_item',
      label: '移动视频',
      icon: icons.driveFileMove,
      onSelected: onMove,
    ),
  ];

  final destructive = VideoMenuAction(
    id: 'remove_favorite',
    label: '移出收藏',
    icon: icons.deleteFile,
    isDestructive: true,
    onSelected: () async {
      final confirmed = await showZakoConfirmDialog(
        context: context,
        title: '移出收藏',
        message: '确定要将「${item.customTitle}」移出当前收藏夹吗？',
        cancelLabel: '取消操作',
        confirmLabel: '确认移除',
      );
      if (confirmed) {
        onRemoveConfirmed();
      }
    },
  );

  return showAdaptiveVideoActionMenu(
    context: context,
    globalPosition: globalPosition,
    title: item.customTitle,
    excluded: excluded,
    onBaseAction: onBaseAction,
    extraActions: extraActions,
    destructiveAction: destructive,
  );
}
