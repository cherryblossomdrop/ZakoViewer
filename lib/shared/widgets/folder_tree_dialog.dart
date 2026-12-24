import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'zako_adaptive_overlay.dart';
import 'zako_button.dart';
import 'zako_text_field.dart';
import 'zako_toast.dart';

/// Displays hierarchical favorite folders, optionally invokes [onSelected] and shows [successToast].
Future<String?> pickFavoriteFolderId({
  required BuildContext context,
  required List<FavoriteFolder> folders,
  String? initialSelectedFolderId,
  String title = '选择目标收藏夹',
  bool? sfwOnly,
  FutureOr<String?> Function(String name, String? parentId)? onCreateFolder,
  void Function(String folderId)? onSelected,
  String? successToast,
}) async {
  final folderId = await showFolderTreeDialog(
    context: context,
    folders: folders,
    initialSelectedFolderId: initialSelectedFolderId,
    title: title,
    sfwOnly: sfwOnly,
    onCreateFolder: onCreateFolder == null
        ? null
        : (name, parentId) async => onCreateFolder(name, parentId),
  );
  if (folderId == null || !context.mounted) return null;
  onSelected?.call(folderId);
  if (successToast != null && successToast.isNotEmpty) {
    ZakoToast.show(context, successToast);
  }
  return folderId;
}

/// Displays hierarchical favorite folders and returns the chosen `folderId`.
Future<String?> showFolderTreeDialog({
  required BuildContext context,
  required List<FavoriteFolder> folders,
  String? initialSelectedFolderId,
  String title = '选择目标收藏夹',
  bool? sfwOnly,
  Future<String?> Function(String name, String? parentId)? onCreateFolder,
}) {
  final tokens = AppTokens.of(context);
  final bool resolvedSfwOnly =
      sfwOnly ??
      (() {
        try {
          return ProviderScope.containerOf(
            context,
            listen: false,
          ).read(sfwOnlyEnabledProvider);
        } catch (_) {
          return false;
        }
      })();
  final effectiveFolders = resolvedSfwOnly
      ? (() {
          final hiddenIds = collectEffectiveNsfwFolderIds(folders);
          return [
            for (final f in folders)
              if (!hiddenIds.contains(f.id)) f,
          ];
        })()
      : folders;
  final effectiveInitialId = initialSelectedFolderId == null
      ? null
      : resolveVisibleFavoriteFolderId(
          currentFolderId: initialSelectedFolderId,
          folders: folders,
          sfwOnly: resolvedSfwOnly,
        );
  return showDialog<String>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => _FolderTreeDialog(
      folders: effectiveFolders,
      initialSelectedFolderId: effectiveInitialId,
      title: title,
      sfwOnly: resolvedSfwOnly,
      onCreateFolder: onCreateFolder,
    ),
  );
}

class _FolderTreeDialog extends StatefulWidget {
  const _FolderTreeDialog({
    required this.folders,
    required this.initialSelectedFolderId,
    required this.title,
    required this.sfwOnly,
    required this.onCreateFolder,
  });

  final List<FavoriteFolder> folders;
  final String? initialSelectedFolderId;
  final String title;
  final bool sfwOnly;
  final Future<String?> Function(String name, String? parentId)? onCreateFolder;

  @override
  State<_FolderTreeDialog> createState() => _FolderTreeDialogState();
}

class _FolderTreeDialogState extends State<_FolderTreeDialog> {
  late List<FavoriteFolder> _folders;
  late final Set<String> _expandedIds;
  final ScrollController _listController = ScrollController();
  String? _selectedId;

  @override
  void dispose() {
    _listController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _folders = List.of(widget.folders);
    _selectedId = widget.initialSelectedFolderId ?? _folders.firstOrNull?.id;
    _expandedIds = {for (final f in _folders) f.id};
  }

  Future<void> _promptCreateFolder() async {
    final controller = TextEditingController();
    final createdName = await showDialog<String>(
      context: context,
      builder: (innerContext) {
        return ZakoDialogShell(
          title: '新建目录',
          content: ZakoTextField(
            controller: controller,
            autofocus: true,
            hintText: '输入收藏夹名称',
            onSubmitted: (value) =>
                Navigator.of(innerContext).pop(value.trim()),
          ),
          actions: [
            ZakoButton(
              label: '取消操作',
              variant: ZakoButtonVariant.ghost,
              onPressed: () => Navigator.of(innerContext).pop(),
            ),
            ZakoButton(
              label: '确认创建',
              variant: ZakoButtonVariant.filled,
              onPressed: () =>
                  Navigator.of(innerContext).pop(controller.text.trim()),
            ),
          ],
        );
      },
    );
    controller.dispose();

    if (createdName == null || createdName.isEmpty || !mounted) return;
    final parentId = _selectedId ?? _folders.firstOrNull?.id;
    final createdId = await widget.onCreateFolder?.call(createdName, parentId);
    if (!mounted) return;

    final resolvedId =
        createdId ?? 'local_${DateTime.now().millisecondsSinceEpoch}';
    setState(() {
      _folders = [
        ..._folders,
        FavoriteFolder(
          id: resolvedId,
          parentId: parentId,
          name: createdName,
          createdAt: '2026-11-26',
        ),
      ];
      if (parentId != null) {
        _expandedIds.add(parentId);
      }
      _expandedIds.add(resolvedId);
      _selectedId = resolvedId;
    });
  }

  List<_VisibleFolderNode> _collectVisibleNodes(String? parentId, int depth) {
    final children = _folders.where((f) => f.parentId == parentId).toList();
    final nodes = <_VisibleFolderNode>[];
    for (final folder in children) {
      final hasChildren = _folders.any((f) => f.parentId == folder.id);
      final isExpanded = _expandedIds.contains(folder.id);
      nodes.add(
        _VisibleFolderNode(
          folder: folder,
          depth: depth,
          hasChildren: hasChildren,
          isExpanded: isExpanded,
        ),
      );
      if (hasChildren && isExpanded) {
        nodes.addAll(_collectVisibleNodes(folder.id, depth + 1));
      }
    }
    return nodes;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final visibleNodes = _collectVisibleNodes(null, 0);

    return ZakoDialogShell(
      title: widget.title,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.onCreateFolder != null) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    '选择归档目录或新建子目录',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                ZakoIconButton(
                  tooltip: '新建目录',
                  icon: icons.createFolder,
                  iconSize: tokens.iconMd,
                  onPressed: _promptCreateFolder,
                ),
              ],
            ),
            SizedBox(height: tokens.xs),
          ],
          Flexible(
            child: visibleNodes.isEmpty
                ? Padding(
                    padding: EdgeInsets.all(tokens.xl),
                    child: const Center(child: Text('暂无收藏夹')),
                  )
                : Scrollbar(
                    controller: _listController,
                    thumbVisibility: true,
                    child: ListView.builder(
                      controller: _listController,
                      primary: false,
                      shrinkWrap: true,
                      scrollCacheExtent: ScrollCacheExtent.pixels(
                        tokens.scrollCacheExtent,
                      ),
                      itemCount: visibleNodes.length,
                      itemBuilder: (context, index) {
                        final node = visibleNodes[index];
                        final folder = node.folder;
                        return _FolderTreeRow(
                          folder: folder,
                          depth: node.depth,
                          hasChildren: node.hasChildren,
                          isExpanded: node.isExpanded,
                          isSelected: _selectedId == folder.id,
                          showNsfwBadge: !widget.sfwOnly && folder.isNsfw,
                          onToggleExpand: () {
                            setState(() {
                              if (node.isExpanded) {
                                _expandedIds.remove(folder.id);
                              } else {
                                _expandedIds.add(folder.id);
                              }
                            });
                          },
                          onSelect: () =>
                              setState(() => _selectedId = folder.id),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
      actions: [
        ZakoButton(
          label: '取消操作',
          variant: ZakoButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        ZakoButton(
          label: '确认选择',
          variant: ZakoButtonVariant.filled,
          onPressed: _selectedId != null
              ? () => Navigator.of(context).pop(_selectedId)
              : null,
        ),
      ],
    );
  }
}

class _VisibleFolderNode {
  const _VisibleFolderNode({
    required this.folder,
    required this.depth,
    required this.hasChildren,
    required this.isExpanded,
  });

  final FavoriteFolder folder;
  final int depth;
  final bool hasChildren;
  final bool isExpanded;
}

class _FolderTreeRow extends StatelessWidget {
  const _FolderTreeRow({
    required this.folder,
    required this.depth,
    required this.hasChildren,
    required this.isExpanded,
    required this.isSelected,
    required this.showNsfwBadge,
    required this.onToggleExpand,
    required this.onSelect,
  });

  final FavoriteFolder folder;
  final int depth;
  final bool hasChildren;
  final bool isExpanded;
  final bool isSelected;
  final bool showNsfwBadge;
  final VoidCallback onToggleExpand;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final radius = BorderRadius.circular(tokens.cardInnerRadius);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Material(
        color: tokens.transparent,
        child: InkWell(
          onTap: onSelect,
          borderRadius: radius,
          hoverColor: tokens.hoverOverlayColor,
          splashColor: colorScheme.primary.withValues(alpha: tokens.inkSplashOpacity),
          child: Ink(
            decoration: BoxDecoration(
              color: isSelected
                  ? (tokens.isFluent
                        ? tokens.navItemSelectedFillColor
                        : colorScheme.secondaryContainer.withValues(alpha: 0.55))
                  : tokens.transparent,
              borderRadius: radius,
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                depth * tokens.lg + tokens.xs,
                tokens.sm,
                tokens.sm,
                tokens.sm,
              ),
              child: Row(
                children: [
                  if (tokens.isFluent)
                    Padding(
                      padding: EdgeInsets.only(right: tokens.xs),
                      child: AnimatedContainer(
                        duration: AppMotion.fast,
                        curve: AppMotion.standard,
                        width: tokens.pillIndicatorThickness,
                        height: isSelected ? tokens.iconSm : 0.0,
                        decoration: BoxDecoration(
                          color: isSelected
                              ? colorScheme.primary
                              : tokens.transparent,
                          borderRadius: BorderRadius.circular(tokens.controlRadius),
                        ),
                      ),
                    ),
                  if (hasChildren)
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onToggleExpand,
                      child: Padding(
                        padding: EdgeInsets.all(tokens.xxs),
                        child: AnimatedRotation(
                          turns: isExpanded ? 0.25 : 0.0,
                          duration: AppMotion.fast,
                          child: Icon(
                            icons.chevronRight,
                            size: tokens.iconSm,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    )
                  else
                    SizedBox(width: tokens.iconMd),
                  SizedBox(width: tokens.xs),
                  Icon(
                    isExpanded && hasChildren ? icons.folderOpen : icons.folder,
                    size: tokens.iconMd,
                    color: isSelected
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                  SizedBox(width: tokens.sm),
                  Expanded(
                    child: Text(
                      folder.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: isSelected
                            ? tokens.headingWeight
                            : tokens.emphasisWeight,
                      ),
                    ),
                  ),
                  if (showNsfwBadge) ...[
                    SizedBox(width: tokens.xs),
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.compact,
                        vertical: tokens.xxs / 2,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.dangerColor.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(tokens.pillRadius),
                        border: Border.all(
                          color: tokens.dangerColor.withValues(alpha: 0.45),
                          width: tokens.borderWidth,
                        ),
                      ),
                      child: Text(
                        'NSFW',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: tokens.dangerColor,
                          fontWeight: tokens.headingWeight,
                        ),
                      ),
                    ),
                  ],
                  if (!tokens.isFluent && isSelected) ...[
                    SizedBox(width: tokens.xs),
                    Icon(
                      icons.check,
                      size: tokens.iconIntermediate,
                      color: colorScheme.primary,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
