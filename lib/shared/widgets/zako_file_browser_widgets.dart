import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import '../../core/cover/cover_cache_manager.dart';
import '../../core/theme/app_icons.dart';
import '../../core/theme/app_tokens.dart';
import 'zako_adaptive_overlay.dart';
import 'zako_button.dart';
import 'zako_card.dart';
import 'zako_text_field.dart';
import 'zako_toast.dart';

/// Current path banner inside [showZakoFolderBrowserDialog] / [showZakoFileBrowserDialog].
class BrowserPathBanner extends StatelessWidget {
  const BrowserPathBanner({
    super.key,
    required this.displayPath,
  });

  final String displayPath;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ZakoCard(
      borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
      backgroundColor: tokens.controlFillColor,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.sm,
        vertical: tokens.compact,
      ),
      child: Row(
        children: [
          Icon(
            icons.folderOpen,
            size: tokens.iconSm,
            color: colorScheme.primary,
          ),
          SizedBox(width: tokens.xs),
          Expanded(
            child: Text(
              displayPath,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Warning banner prompting the user to grant storage access when missing.
class BrowserPermissionBanner extends StatelessWidget {
  const BrowserPermissionBanner({
    super.key,
    required this.onRequestPermission,
  });

  final VoidCallback onRequestPermission;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);

    return Padding(
      padding: EdgeInsets.only(top: tokens.xs),
      child: ZakoCard(
        borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
        backgroundColor: tokens.dangerColor.withValues(alpha: 0.12),
        borderColor: tokens.dangerColor.withValues(alpha: 0.45),
        borderWidth: tokens.borderWidth,
        padding: EdgeInsets.symmetric(
          horizontal: tokens.sm,
          vertical: tokens.compact,
        ),
        onTap: onRequestPermission,
        child: Row(
          children: [
            Icon(
              icons.warning,
              size: tokens.iconSm,
              color: tokens.dangerColor,
            ),
            SizedBox(width: tokens.xs),
            Expanded(
              child: Text(
                '未获得所有文件访问权限，点击前往授权',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.dangerColor,
                  fontWeight: tokens.emphasisWeight,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Row navigating to parent directory or drive root list.
class BrowserParentRow extends StatelessWidget {
  const BrowserParentRow({
    super.key,
    required this.onTap,
  });

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ZakoCard(
      borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
      backgroundColor: tokens.transparent,
      borderWidth: 0.0,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.sm,
        vertical: tokens.compact,
      ),
      onTap: onTap,
      child: Row(
        children: [
          Icon(
            icons.arrowUpward,
            size: tokens.iconMd,
            color: colorScheme.primary,
          ),
          SizedBox(width: tokens.sm),
          Text(
            '.. (返回上一级)',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colorScheme.primary,
              fontWeight: tokens.emphasisWeight,
            ),
          ),
        ],
      ),
    );
  }
}

/// Directory item row (also used for Windows drive roots).
class BrowserFolderRow extends StatelessWidget {
  const BrowserFolderRow({
    super.key,
    required this.name,
    this.subtitle,
    required this.onTap,
  });

  final String name;
  final String? subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ZakoCard(
      borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
      backgroundColor: tokens.transparent,
      borderWidth: 0.0,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.sm,
        vertical: tokens.compact,
      ),
      onTap: onTap,
      child: Row(
        children: [
          Icon(
            icons.folder,
            size: tokens.iconMd,
            color: colorScheme.primary,
          ),
          SizedBox(width: tokens.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: tokens.emphasisWeight,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty)
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          Icon(
            icons.chevronRight,
            size: tokens.iconChevron,
            color: colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}

/// Immutable pre-statted file entry rendered inside [BrowserFileRow].
@immutable
class BrowserFileEntry {
  const BrowserFileEntry({
    required this.file,
    required this.sizeBytes,
    required this.modified,
  });

  final File file;
  final int sizeBytes;
  final DateTime modified;
}

/// Selectable file entry row rendered in file picker mode.
class BrowserFileRow extends StatelessWidget {
  const BrowserFileRow({
    super.key,
    required this.entry,
    required this.selected,
    required this.onTap,
  });

  final BrowserFileEntry entry;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final sizeText = StorageByteFormatter.formatBytes(entry.sizeBytes);
    final modified = entry.modified;
    String p2(int v) => v.toString().padLeft(2, '0');
    final dateText =
        '${modified.year}-${p2(modified.month)}-${p2(modified.day)} ${p2(modified.hour)}:${p2(modified.minute)}';

    return ZakoCard(
      selected: selected,
      borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
      backgroundColor: selected ? tokens.heroCardColor : tokens.transparent,
      borderColor: selected ? tokens.selectedBorderColor : tokens.transparent,
      borderWidth: selected ? tokens.borderWidth : 0.0,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.sm,
        vertical: tokens.compact,
      ),
      onTap: onTap,
      child: Row(
        children: [
          Icon(
            icons.backup,
            size: tokens.iconMd,
            color: selected ? colorScheme.primary : colorScheme.onSurfaceVariant,
          ),
          SizedBox(width: tokens.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  path.basename(entry.file.path),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight:
                        selected ? tokens.headingWeight : tokens.emphasisWeight,
                  ),
                ),
                Text(
                  '$sizeText · $dateText',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (selected)
            Icon(
              icons.check,
              size: tokens.iconSm,
              color: colorScheme.primary,
            ),
        ],
      ),
    );
  }
}

/// Prompts for a new folder name and creates it under [parentDir].
Future<Directory?> promptCreateSubFolder({
  required BuildContext context,
  required Directory parentDir,
}) async {
  final createdName = await showDialog<String>(
    context: context,
    barrierColor: AppTokens.of(context).overlayScrimColor,
    builder: (_) => const _CreateSubFolderDialog(),
  );
  if (createdName == null || createdName.isEmpty) return null;
  final target = Directory(path.join(parentDir.path, createdName));
  try {
    if (await target.exists()) {
      if (context.mounted) ZakoToast.show(context, '文件夹已存在');
      return target;
    }
    await target.create(recursive: true);
    if (context.mounted) ZakoToast.show(context, '新建成功');
    return target;
  } on FileSystemException {
    if (context.mounted) ZakoToast.show(context, '创建失败，请检查存储权限');
    return null;
  }
}

class _CreateSubFolderDialog extends StatefulWidget {
  const _CreateSubFolderDialog();

  @override
  State<_CreateSubFolderDialog> createState() => _CreateSubFolderDialogState();
}

class _CreateSubFolderDialogState extends State<_CreateSubFolderDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _errorText = '文件夹名称不能为空');
      return;
    }
    if (RegExp(r'[\\/:*?"<>|]').hasMatch(trimmed)) {
      setState(() => _errorText = '包含非法字符');
      return;
    }
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    return ZakoDialogShell(
      icon: AppIcons.of(context).createFolder,
      title: '新建文件夹',
      content: ZakoTextField(
        controller: _controller,
        autofocus: true,
        labelText: '文件夹名称',
        hintText: '例如: ZakoDownloads',
        errorText: _errorText,
        onChanged: (_) {
          if (_errorText != null) setState(() => _errorText = null);
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        ZakoButton(
          label: '取消操作',
          variant: ZakoButtonVariant.ghost,
          compact: true,
          onPressed: () => Navigator.of(context).pop(),
        ),
        ZakoButton(
          label: '确认创建',
          variant: ZakoButtonVariant.filled,
          compact: true,
          onPressed: _submit,
        ),
      ],
    );
  }
}
