import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_glass_surface.dart';

part 'video_action_menu_list.dart';

/// Locked Zygote base menu actions shared across long-press sheets and context menus.
enum BaseVideoMenuAction {
  batchSelect('批量多选'),
  addToFavorite('加入收藏'),
  watchLater('稍后再看'),
  videoDetail('视频详情'),
  fileInfo(
    '文件信息',
    supportingText: '查看路径、大小与本地状态',
  );

  const BaseVideoMenuAction(
    this.label, {
    this.supportingText,
  });

  final String label;
  final String? supportingText;

  IconData iconFor(AppIconSet icons) {
    return switch (this) {
      BaseVideoMenuAction.batchSelect => icons.batchSelect,
      BaseVideoMenuAction.addToFavorite => icons.addToFavorite,
      BaseVideoMenuAction.watchLater => icons.watchLater,
      BaseVideoMenuAction.videoDetail => icons.videoDetail,
      BaseVideoMenuAction.fileInfo => icons.fileInfo,
    };
  }
}

/// Locked Zygote base folder menu actions shared across folder long-press sheets
/// and desktop context menus.
enum BaseFolderMenuAction {
  batchSelect('批量多选'),
  rename('重命名项'),
  move('移动目录'),
  toggleNsfw('标记为NSFW');

  const BaseFolderMenuAction(this.label);

  final String label;

  String labelFor({bool isNsfw = false}) {
    if (this == BaseFolderMenuAction.toggleNsfw) {
      return isNsfw ? '取消NSFW' : '标记为NSFW';
    }
    return label;
  }

  IconData iconFor(AppIconSet icons) {
    return switch (this) {
      BaseFolderMenuAction.batchSelect => icons.batchSelect,
      BaseFolderMenuAction.rename => icons.edit,
      BaseFolderMenuAction.move => icons.driveFileMove,
      BaseFolderMenuAction.toggleNsfw => icons.visibilityOff,
    };
  }
}

/// Immutable menu entry rendered by the private Zygote menu list.
@immutable
class VideoMenuAction {
  const VideoMenuAction({
    required this.id,
    required this.label,
    required this.icon,
    required this.onSelected,
    this.supportingText,
    this.isDestructive = false,
    this.enabled = true,
  });

  final String id;
  final String label;
  final IconData icon;
  final String? supportingText;
  final bool isDestructive;
  final bool enabled;
  final VoidCallback onSelected;
}

/// Three-stage Zygote action builder:
/// 1. Locked base actions minus [excluded]
/// 2. Page-specific [extraActions]
/// 3. Bottom-pinned [destructiveAction]
List<VideoMenuAction> _buildVideoMenuActions({
  required AppIconSet icons,
  required Set<BaseVideoMenuAction> excluded,
  required ValueChanged<BaseVideoMenuAction> onBaseAction,
  required List<VideoMenuAction> extraActions,
  VideoMenuAction? destructiveAction,
}) {
  final actions = <VideoMenuAction>[
    for (final base in BaseVideoMenuAction.values)
      if (!excluded.contains(base))
        VideoMenuAction(
          id: base.name,
          label: base.label,
          icon: base.iconFor(icons),
          supportingText: base.supportingText,
          onSelected: () => onBaseAction(base),
        ),
    ...extraActions,
  ];

  if (destructiveAction != null) {
    actions.add(
      VideoMenuAction(
        id: destructiveAction.id,
        label: destructiveAction.label,
        icon: destructiveAction.icon,
        supportingText: destructiveAction.supportingText,
        isDestructive: true,
        enabled: destructiveAction.enabled,
        onSelected: destructiveAction.onSelected,
      ),
    );
  }

  return actions;
}

/// Three-stage Zygote folder action builder:
/// 1. Locked base folder actions minus [excluded]
/// 2. Page-specific [extraActions]
/// 3. Bottom-pinned [destructiveAction]
List<VideoMenuAction> _buildFolderMenuActions({
  required AppIconSet icons,
  required bool isNsfw,
  required Set<BaseFolderMenuAction> excluded,
  required ValueChanged<BaseFolderMenuAction> onBaseAction,
  required List<VideoMenuAction> extraActions,
  VideoMenuAction? destructiveAction,
}) {
  final actions = <VideoMenuAction>[
    for (final base in BaseFolderMenuAction.values)
      if (!excluded.contains(base))
        VideoMenuAction(
          id: base.name,
          label: base.labelFor(isNsfw: isNsfw),
          icon: base.iconFor(icons),
          onSelected: () => onBaseAction(base),
        ),
    ...extraActions,
  ];

  if (destructiveAction != null) {
    actions.add(
      VideoMenuAction(
        id: destructiveAction.id,
        label: destructiveAction.label,
        icon: destructiveAction.icon,
        supportingText: destructiveAction.supportingText,
        isDestructive: true,
        enabled: destructiveAction.enabled,
        onSelected: destructiveAction.onSelected,
      ),
    );
  }

  return actions;
}

/// Displays the unified Zygote folder action menu anchored near [globalPosition]
/// when non-null (desktop right-click), or as a modal action sheet when null
/// (mobile long-press).
Future<void> showAdaptiveFolderActionMenu({
  required BuildContext context,
  Offset? globalPosition,
  required String title,
  String? subtitle,
  bool isNsfw = false,
  Set<BaseFolderMenuAction> excluded = const {},
  required ValueChanged<BaseFolderMenuAction> onBaseAction,
  List<VideoMenuAction> extraActions = const [],
  VideoMenuAction? destructiveAction,
}) {
  final tokens = AppTokens.of(context);
  final icons = AppIcons.of(context);
  final actions = _buildFolderMenuActions(
    icons: icons,
    isNsfw: isNsfw,
    excluded: excluded,
    onBaseAction: onBaseAction,
    extraActions: extraActions,
    destructiveAction: destructiveAction,
  );
  if (globalPosition != null) {
    return _showAnchoredVideoMenu(
      context: context,
      globalPosition: globalPosition,
      title: title,
      actions: actions,
      alignRightToAnchor: false,
      tokens: tokens,
    );
  }
  return _showActionsModalSheet(
    context: context,
    title: title,
    subtitle: subtitle,
    actions: actions,
  );
}

/// Displays the unified Zygote video action menu anchored near [globalPosition]
/// when non-null (desktop right-click), or as a modal action sheet when null
/// (mobile long-press).
Future<void> showAdaptiveVideoActionMenu({
  required BuildContext context,
  Offset? globalPosition,
  required String title,
  String? subtitle,
  Set<BaseVideoMenuAction> excluded = const {},
  required ValueChanged<BaseVideoMenuAction> onBaseAction,
  List<VideoMenuAction> extraActions = const [],
  VideoMenuAction? destructiveAction,
}) {
  if (globalPosition != null) {
    return _showStandardVideoContextMenu(
      context: context,
      globalPosition: globalPosition,
      title: title,
      excluded: excluded,
      onBaseAction: onBaseAction,
      extraActions: extraActions,
      destructiveAction: destructiveAction,
    );
  }
  return _showStandardVideoActionSheet(
    context: context,
    title: title,
    subtitle: subtitle,
    excluded: excluded,
    onBaseAction: onBaseAction,
    extraActions: extraActions,
    destructiveAction: destructiveAction,
  );
}

/// Displays the unified Zygote video action menu as MD3 bottom sheet or WinUI flyout.
Future<void> _showStandardVideoActionSheet({
  required BuildContext context,
  required String title,
  String? subtitle,
  Set<BaseVideoMenuAction> excluded = const {},
  required ValueChanged<BaseVideoMenuAction> onBaseAction,
  List<VideoMenuAction> extraActions = const [],
  VideoMenuAction? destructiveAction,
}) {
  final icons = AppIcons.of(context);
  final actions = _buildVideoMenuActions(
    icons: icons,
    excluded: excluded,
    onBaseAction: onBaseAction,
    extraActions: extraActions,
    destructiveAction: destructiveAction,
  );
  return _showActionsModalSheet(
    context: context,
    title: title,
    subtitle: subtitle,
    actions: actions,
  );
}

Future<void> _showActionsModalSheet({
  required BuildContext context,
  required String title,
  String? subtitle,
  required List<VideoMenuAction> actions,
}) {
  final tokens = AppTokens.of(context);
  final layout = AppLayoutSpec.fromSize(MediaQuery.sizeOf(context));

  if (!layout.isCompact) {
    return showDialog<void>(
      context: context,
      barrierColor: tokens.overlayScrimColor,
      builder: (dialogContext) {
        final maxHeight = MediaQuery.sizeOf(dialogContext).height * 0.85;
        final listChild = SingleChildScrollView(
          child: _VideoActionMenuList(
            title: title,
            subtitle: subtitle,
            actions: actions,
            onDismiss: () => Navigator.of(dialogContext).pop(),
          ),
        );
        if (!tokens.isFluent) {
          return Dialog(
            backgroundColor:
                Theme.of(dialogContext).colorScheme.surfaceContainerLow,
            insetPadding: EdgeInsets.all(tokens.lg),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(tokens.dialogRadius),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: tokens.sheetMaxWidth,
                maxHeight: maxHeight,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: tokens.sm),
                child: listChild,
              ),
            ),
          );
        }
        return Dialog(
          backgroundColor: tokens.transparent,
          insetPadding: EdgeInsets.all(tokens.lg),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: tokens.sheetMaxWidth,
              maxHeight: maxHeight,
            ),
            child: _WinUiFlyoutContainer(
              borderRadius: BorderRadius.circular(tokens.dialogRadius),
              child: listChild,
            ),
          ),
        );
      },
    );
  }

  if (!tokens.isFluent) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      constraints: BoxConstraints(maxWidth: tokens.sheetMaxWidth),
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      barrierColor: tokens.overlayScrimColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(tokens.sheetRadius),
        ),
      ),
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(bottom: tokens.md),
        child: _VideoActionMenuList(
          title: title,
          subtitle: subtitle,
          actions: actions,
          onDismiss: () => Navigator.of(sheetContext).pop(),
        ),
      ),
    );
  }

  return showModalBottomSheet<void>(
    context: context,
    constraints: BoxConstraints(maxWidth: tokens.sheetMaxWidth),
    backgroundColor: tokens.transparent,
    barrierColor: tokens.overlayScrimColor,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: Padding(
        padding: EdgeInsets.all(tokens.md),
        child: _WinUiFlyoutContainer(
          borderRadius: BorderRadius.circular(tokens.sheetRadius),
          child: _VideoActionMenuList(
            title: title,
            subtitle: subtitle,
            actions: actions,
            onDismiss: () => Navigator.of(sheetContext).pop(),
          ),
        ),
      ),
    ),
  );
}

const Set<BaseVideoMenuAction> _kBatchDefaultExcluded = {
  BaseVideoMenuAction.batchSelect,
  BaseVideoMenuAction.videoDetail,
  BaseVideoMenuAction.fileInfo,
};

/// Displays the unified Zygote video action menu anchored near [globalPosition].
Future<void> _showStandardVideoContextMenu({
  required BuildContext context,
  required Offset globalPosition,
  required String title,
  Set<BaseVideoMenuAction> excluded = const {},
  required ValueChanged<BaseVideoMenuAction> onBaseAction,
  List<VideoMenuAction> extraActions = const [],
  VideoMenuAction? destructiveAction,
}) {
  final tokens = AppTokens.of(context);
  final icons = AppIcons.of(context);
  final actions = _buildVideoMenuActions(
    icons: icons,
    excluded: excluded,
    onBaseAction: onBaseAction,
    extraActions: extraActions,
    destructiveAction: destructiveAction,
  );
  return _showAnchoredVideoMenu(
    context: context,
    globalPosition: globalPosition,
    title: title,
    actions: actions,
    alignRightToAnchor: false,
    tokens: tokens,
  );
}

/// Displays the unified Zygote batch action menu anchored near top-right `⋮`.
Future<void> showStandardVideoBatchMenu({
  required BuildContext context,
  required Offset globalPosition,
  String title = '批量操作',
  Set<BaseVideoMenuAction> excluded = const {},
  ValueChanged<BaseVideoMenuAction>? onBaseAction,
  VoidCallback? onAddToFavorite,
  VoidCallback? onAddToWatchLater,
  List<VideoMenuAction> extraActions = const [],
  VideoMenuAction? destructiveAction,
}) {
  final tokens = AppTokens.of(context);
  final icons = AppIcons.of(context);
  final actions = _buildVideoMenuActions(
    icons: icons,
    excluded: {..._kBatchDefaultExcluded, ...excluded},
    onBaseAction: (action) {
      if (action == BaseVideoMenuAction.addToFavorite) {
        onAddToFavorite?.call();
      } else if (action == BaseVideoMenuAction.watchLater) {
        onAddToWatchLater?.call();
      }
      onBaseAction?.call(action);
    },
    extraActions: extraActions,
    destructiveAction: destructiveAction,
  );
  return _showAnchoredVideoMenu(
    context: context,
    globalPosition: globalPosition,
    title: title,
    actions: actions,
    alignRightToAnchor: true,
    tokens: tokens,
  );
}

Future<void> _showAnchoredVideoMenu({
  required BuildContext context,
  required Offset globalPosition,
  required String title,
  required List<VideoMenuAction> actions,
  required bool alignRightToAnchor,
  required AppTokens tokens,
}) {
  final screenSize = MediaQuery.sizeOf(context);
  final menuWidth = tokens.contextMenuWidth;
  final estimatedHeight =
      actions.length * (tokens.xl + tokens.lg) + tokens.xl * 2;
  final rawLeft =
      alignRightToAnchor ? (globalPosition.dx - menuWidth) : globalPosition.dx;
  final left = math.min(
    math.max(tokens.sm, rawLeft),
    math.max(tokens.sm, screenSize.width - menuWidth - tokens.sm),
  );
  final top = math.min(
    math.max(tokens.sm, globalPosition.dy),
    math.max(tokens.sm, screenSize.height - estimatedHeight - tokens.sm),
  );

  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭菜单',
    barrierColor: tokens.transparent,
    transitionDuration: AppMotion.fast,
    pageBuilder: (dialogContext, _, _) => CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(dialogContext).pop(),
      },
      child: Focus(
        autofocus: true,
        child: Stack(
          children: [
            Positioned(
              left: left,
              top: top,
              width: menuWidth,
              child: Material(
                color: tokens.transparent,
                child: _WinUiFlyoutContainer(
                  borderRadius: BorderRadius.circular(tokens.menuRadius),
                  child: _VideoActionMenuList(
                    title: title,
                    actions: actions,
                    compact: true,
                    onDismiss: () => Navigator.of(dialogContext).pop(),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
