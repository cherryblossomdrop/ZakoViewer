import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;

import '../../core/cover/cover_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import '../../core/theme/app_icons.dart';
import '../../core/theme/app_tokens.dart';
import 'zako_adaptive_overlay.dart';
import 'zako_button.dart';
import 'zako_card.dart';
import 'zako_controls.dart';
import 'zako_text_field.dart';
import 'zako_toast.dart';

/// Current path banner inside [showZakoFolderBrowserDialog] / [showZakoFileBrowserDialog].
///
/// Tap to switch to an inline editable path field and press Enter (or confirm) to jump.
class BrowserPathBanner extends StatefulWidget {
  const BrowserPathBanner({
    super.key,
    required this.displayPath,
    this.editablePath = '',
    this.onSubmitPath,
  });

  final String displayPath;
  final String editablePath;
  final Future<String?> Function(String inputPath)? onSubmitPath;

  @override
  State<BrowserPathBanner> createState() => _BrowserPathBannerState();
}

class _BrowserPathBannerState extends State<BrowserPathBanner> {
  final TextEditingController _controller = TextEditingController();
  bool _editing = false;
  bool _submitting = false;
  String? _errorText;

  @override
  void didUpdateWidget(covariant BrowserPathBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_editing &&
        !_submitting &&
        (oldWidget.editablePath != widget.editablePath ||
            oldWidget.displayPath != widget.displayPath)) {
      _editing = false;
      _errorText = null;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _enterEditMode() {
    if (widget.onSubmitPath == null) return;
    final seed = widget.editablePath.trim().isNotEmpty
        ? widget.editablePath.trim()
        : '';
    _controller.value = TextEditingValue(
      text: seed,
      selection: TextSelection.collapsed(offset: seed.length),
    );
    setState(() {
      _editing = true;
      _errorText = null;
    });
  }

  void _cancelEdit() {
    if (!mounted) return;
    setState(() {
      _editing = false;
      _errorText = null;
    });
  }

  Future<void> _submit() async {
    final handler = widget.onSubmitPath;
    if (handler == null || _submitting) return;
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    final error = await handler(_controller.text);
    if (!mounted) return;
    setState(() {
      _submitting = false;
      if (error == null) {
        _editing = false;
        _errorText = null;
      } else {
        _errorText = error;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final canEdit = widget.onSubmitPath != null;

    if (_editing) {
      return Focus(
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            _cancelEdit();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ZakoTextField(
                controller: _controller,
                autofocus: true,
                textInputAction: TextInputAction.go,
                hintText: '输入完整目录路径，按回车跳转',
                errorText: _errorText,
                onChanged: (_) {
                  if (_errorText != null) setState(() => _errorText = null);
                },
                onSubmitted: (_) => _submit(),
              ),
            ),
            SizedBox(width: tokens.xs),
            Padding(
              padding: EdgeInsets.only(top: tokens.xxs),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ZakoIconButton(
                    icon: icons.check,
                    tooltip: '跳转目录',
                    tonal: true,
                    iconColor: colorScheme.primary,
                    buttonSize: tokens.compactControlHeight,
                    iconSize: tokens.iconSm,
                    onPressed: _submitting ? null : _submit,
                  ),
                  SizedBox(width: tokens.xxs),
                  ZakoIconButton(
                    icon: icons.close,
                    tooltip: '取消编辑',
                    buttonSize: tokens.compactControlHeight,
                    iconSize: tokens.iconSm,
                    onPressed: _submitting ? null : _cancelEdit,
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return ZakoCard(
      borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
      backgroundColor: tokens.controlFillColor,
      padding: EdgeInsets.symmetric(horizontal: tokens.sm, vertical: tokens.compact),
      onTap: canEdit ? _enterEditMode : null,
      child: Row(
        children: [
          Icon(icons.folderOpen, size: tokens.iconSm, color: colorScheme.primary),
          SizedBox(width: tokens.xs),
          Expanded(
            child: Text(
              widget.displayPath,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ),
          if (canEdit) ...[
            SizedBox(width: tokens.xs),
            Icon(icons.edit, size: tokens.iconSm, color: colorScheme.onSurfaceVariant),
          ],
        ],
      ),
    );
  }
}

/// Horizontal quick-jump strip rendering platform-resolved [StorageQuickPath] chips.
class BrowserQuickPathsBar extends StatelessWidget {
  const BrowserQuickPathsBar({
    super.key,
    required this.quickPaths,
    required this.currentPath,
    required this.onSelectPath,
  });

  final List<StorageQuickPath> quickPaths;
  final String currentPath;
  final ValueChanged<String> onSelectPath;

  @override
  Widget build(BuildContext context) {
    if (quickPaths.isEmpty) return const SizedBox.shrink();
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final normalizedCurrent = _trimTrailingSep(currentPath).toLowerCase();

    return Padding(
      padding: EdgeInsets.only(top: tokens.xs),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var i = 0; i < quickPaths.length; i++) ...[
              if (i > 0) SizedBox(width: tokens.xs),
              ZakoChip(
                label: quickPaths[i].label,
                avatarIcon: _iconForQuickPath(icons, quickPaths[i].kind),
                selected: normalizedCurrent.isNotEmpty &&
                    _trimTrailingSep(quickPaths[i].path).toLowerCase() == normalizedCurrent,
                onTap: () => onSelectPath(quickPaths[i].path),
              ),
            ],
          ],
        ),
      ),
    );
  }

  static String _trimTrailingSep(String raw) {
    final normalized = path.normalize(raw.trim());
    if (normalized.length > 3 && (normalized.endsWith('/') || normalized.endsWith('\\'))) {
      return normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  static IconData _iconForQuickPath(AppIconSet icons, StorageQuickPathKind kind) => switch (kind) {
    StorageQuickPathKind.appDownloads || StorageQuickPathKind.downloads => icons.download,
    StorageQuickPathKind.desktop => icons.home,
    StorageQuickPathKind.documents => icons.fileInfo,
    StorageQuickPathKind.videos => icons.playCircle,
    StorageQuickPathKind.externalRoot => icons.storage,
    StorageQuickPathKind.folder => icons.folder,
  };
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
      padding: EdgeInsets.symmetric(horizontal: tokens.sm, vertical: tokens.compact),
      onTap: onTap,
      child: Row(
        children: [
          Icon(icons.backup, size: tokens.iconMd, color: selected ? colorScheme.primary : colorScheme.onSurfaceVariant),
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
                    fontWeight: selected ? tokens.headingWeight : tokens.emphasisWeight,
                  ),
                ),
                Text(
                  '$sizeText · $dateText',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          if (selected) Icon(icons.check, size: tokens.iconSm, color: colorScheme.primary),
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
