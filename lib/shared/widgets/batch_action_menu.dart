import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'video_action_menu.dart';
import 'zako_confirm_dialog.dart';

/// Locked canonical multi-select batch actions in display order.
enum BatchMenuAction {
  toggleSelectAll('全部选中'),
  addToFavorite('加入收藏'),
  watchLater('稍后再看'),
  offlineDownload('离线下载'),
  batchDelete('批量删除');

  const BatchMenuAction(this.label);

  final String label;

  String labelFor({bool allSelected = false}) {
    if (this == BatchMenuAction.toggleSelectAll && allSelected) {
      return '取消全选';
    }
    return label;
  }

  IconData iconFor(AppIconSet icons, {bool allSelected = false}) {
    return switch (this) {
      BatchMenuAction.toggleSelectAll =>
        allSelected ? icons.deselectAll : icons.selectAll,
      BatchMenuAction.addToFavorite => icons.addToFavorite,
      BatchMenuAction.watchLater => icons.watchLater,
      BatchMenuAction.offlineDownload => icons.download,
      BatchMenuAction.batchDelete => icons.deleteFile,
    };
  }
}

/// Page-specific extra batch action slot rendered before the bottom destructive action.
@immutable
class BatchExtraAction {
  const BatchExtraAction({
    required this.id,
    required this.label,
    required this.icon,
    required this.onSelected,
    this.requiresSelection = true,
  });

  final String id;
  final String label;
  final IconData icon;
  final VoidCallback onSelected;
  final bool requiresSelection;
}

/// Bottom-pinned destructive action descriptor with mandatory confirmation dialog.
@immutable
class BatchDestructiveConfig {
  const BatchDestructiveConfig({
    this.id = 'batch_delete',
    this.label = '批量删除',
    required this.confirmTitle,
    required this.confirmMessage,
    this.cancelLabel = '取消操作',
    this.confirmLabel = '确认删除',
    required this.onConfirmed,
  });

  final String id;
  final String label;
  final String confirmTitle;
  final String confirmMessage;
  final String cancelLabel;
  final String confirmLabel;
  final FutureOr<void> Function() onConfirmed;
}

/// Unified Zygote batch action menu shared across Favorites, History, WatchLater, and Downloads.
///
/// Enforces unidirectional dependencies (receives only counts/configs/callbacks),
/// locked 4-char labels, zero-selection disabled state, subtraction via [excluded],
/// page-specific [extraActions], and mandatory [showZakoConfirmDialog] confirmation.
Future<void> showZakoBatchActionMenu({
  required BuildContext context,
  required Offset globalPosition,
  required int selectedCount,
  String title = '批量操作',
  bool allSelected = false,
  Set<BatchMenuAction> excluded = const {},
  VoidCallback? onToggleSelectAll,
  VoidCallback? onAddToFavorite,
  VoidCallback? onAddToWatchLater,
  VoidCallback? onOfflineDownload,
  List<BatchExtraAction> extraActions = const [],
  BatchDestructiveConfig? destructiveConfig,
}) {
  final icons = AppIcons.of(context);
  final hasSelection = selectedCount > 0;

  final standardActions = <VideoMenuAction>[
    if (!excluded.contains(BatchMenuAction.toggleSelectAll) &&
        onToggleSelectAll != null)
      VideoMenuAction(
        id: BatchMenuAction.toggleSelectAll.name,
        label: BatchMenuAction.toggleSelectAll.labelFor(allSelected: allSelected),
        icon: BatchMenuAction.toggleSelectAll.iconFor(
          icons,
          allSelected: allSelected,
        ),
        enabled: true,
        onSelected: onToggleSelectAll,
      ),
    if (!excluded.contains(BatchMenuAction.addToFavorite))
      VideoMenuAction(
        id: BatchMenuAction.addToFavorite.name,
        label: BatchMenuAction.addToFavorite.label,
        icon: BatchMenuAction.addToFavorite.iconFor(icons),
        enabled: hasSelection && onAddToFavorite != null,
        onSelected: onAddToFavorite ?? () {},
      ),
    if (!excluded.contains(BatchMenuAction.watchLater))
      VideoMenuAction(
        id: BatchMenuAction.watchLater.name,
        label: BatchMenuAction.watchLater.label,
        icon: BatchMenuAction.watchLater.iconFor(icons),
        enabled: hasSelection && onAddToWatchLater != null,
        onSelected: onAddToWatchLater ?? () {},
      ),
    if (!excluded.contains(BatchMenuAction.offlineDownload) &&
        onOfflineDownload != null)
      VideoMenuAction(
        id: BatchMenuAction.offlineDownload.name,
        label: BatchMenuAction.offlineDownload.label,
        icon: BatchMenuAction.offlineDownload.iconFor(icons),
        enabled: hasSelection,
        onSelected: onOfflineDownload,
      ),
    for (final extra in extraActions)
      VideoMenuAction(
        id: extra.id,
        label: extra.label,
        icon: extra.icon,
        enabled: !extra.requiresSelection || hasSelection,
        onSelected: extra.onSelected,
      ),
  ];

  final destructiveAction = (!excluded.contains(BatchMenuAction.batchDelete) &&
          destructiveConfig != null)
      ? VideoMenuAction(
          id: destructiveConfig.id,
          label: destructiveConfig.label,
          icon: BatchMenuAction.batchDelete.iconFor(icons),
          isDestructive: true,
          enabled: hasSelection,
          onSelected: () async {
            final confirmed = await showZakoConfirmDialog(
              context: context,
              title: destructiveConfig.confirmTitle,
              message: destructiveConfig.confirmMessage,
              cancelLabel: destructiveConfig.cancelLabel,
              confirmLabel: destructiveConfig.confirmLabel,
            );
            if (confirmed && context.mounted) {
              await destructiveConfig.onConfirmed();
            }
          },
        )
      : null;

  return showStandardVideoBatchMenu(
    context: context,
    globalPosition: globalPosition,
    title: title,
    excluded: BaseVideoMenuAction.values.toSet(),
    extraActions: standardActions,
    destructiveAction: destructiveAction,
  );
}

/// Shared circular multi-select indicator wrapper for video list items.
class ZakoSelectableListItem extends StatelessWidget {
  const ZakoSelectableListItem({
    super.key,
    required this.isSelectionMode,
    required this.isSelected,
    required this.onToggleSelect,
    required this.child,
  });

  final bool isSelectionMode;
  final bool isSelected;
  final VoidCallback onToggleSelect;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!isSelectionMode) {
      return child;
    }
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    return Row(
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onToggleSelect,
          child: AnimatedContainer(
            duration: AppMotion.fast,
            curve: AppMotion.standard,
            width: tokens.iconLg,
            height: tokens.iconLg,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isSelected ? colorScheme.primary : tokens.controlFillColor,
              border: Border.all(
                color: isSelected
                    ? colorScheme.primary
                    : (tokens.isFluent
                          ? tokens.controlStrongBorderColor
                          : colorScheme.outline),
                width: tokens.borderWidth,
              ),
            ),
            alignment: Alignment.center,
            child: isSelected
                ? Icon(
                    icons.check,
                    size: tokens.iconSm,
                    color: colorScheme.onPrimary,
                  )
                : null,
          ),
        ),
        SizedBox(width: tokens.sm),
        Expanded(child: child),
      ],
    );
  }
}
