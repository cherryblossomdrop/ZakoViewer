import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import '../../../../shared/widgets/batch_action_menu.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_video_card.dart';

/// Horizontal scrollable breadcrumb trail for hierarchical favorite folders.
class BreadcrumbBar extends StatelessWidget {
  const BreadcrumbBar({
    super.key,
    required this.breadcrumbs,
    required this.onFolderTap,
  });

  final List<FavoriteFolder> breadcrumbs;
  final ValueChanged<FavoriteFolder> onFolderTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (breadcrumbs.isEmpty) {
      return const SizedBox.shrink();
    }

    return SizedBox(
      height: tokens.filterButtonSize + tokens.sm,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: tokens.lg),
        itemCount: breadcrumbs.length,
        separatorBuilder: (_, _) => Padding(
          padding: EdgeInsets.symmetric(horizontal: tokens.xxs),
          child: Icon(
            icons.chevronRight,
            size: tokens.iconSm,
            color: colorScheme.onSurfaceVariant,
          ),
        ),
        itemBuilder: (context, index) {
          final folder = breadcrumbs[index];
          final isCurrent = index == breadcrumbs.length - 1;
          final label = folder.parentId == null ? '根目录' : folder.name;

          return Center(
            child: ZakoCard(
              selected: isCurrent,
              borderRadius: BorderRadius.circular(tokens.controlRadius),
              backgroundColor: isCurrent
                  ? (tokens.isFluent
                        ? tokens.selectorSelectedFillColor
                        : colorScheme.primaryContainer)
                  : tokens.controlFillColor,
              borderColor: isCurrent
                  ? (tokens.isFluent
                        ? tokens.selectorSelectedBorderColor
                        : colorScheme.primary)
                  : tokens.borderColor,
              borderWidth: tokens.borderWidth,
              padding: EdgeInsets.symmetric(
                horizontal: tokens.md,
                vertical: tokens.xs,
              ),
              onTap: isCurrent ? null : () => onFolderTap(folder),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (folder.parentId == null) ...[
                    Icon(
                      icons.folderOpen,
                      size: tokens.iconXs,
                      color: (isCurrent && !tokens.isFluent)
                          ? colorScheme.onPrimaryContainer
                          : colorScheme.primary,
                    ),
                    SizedBox(width: tokens.xs),
                  ],
                  Text(
                    label,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: isCurrent
                          ? (tokens.isFluent
                                ? tokens.selectorSelectedFgColor
                                : colorScheme.onPrimaryContainer)
                          : colorScheme.onSurface,
                      fontWeight:
                          isCurrent ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Interactive folder row backed by [ZakoCard] (no right action buttons).
class FavoriteFolderTile extends StatelessWidget {
  const FavoriteFolderTile({
    super.key,
    required this.folder,
    required this.childCount,
    required this.isSelectionMode,
    required this.isSelected,
    required this.onTap,
    this.showNsfwBadge = false,
    this.onContextMenu,
  });

  final FavoriteFolder folder;
  final int childCount;
  final bool isSelectionMode;
  final bool isSelected;
  final VoidCallback onTap;
  final bool showNsfwBadge;
  final ZakoContextMenuCallback? onContextMenu;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tokens.lg),
      child: ZakoCard(
        selected: isSelected,
        backgroundColor: isSelected
            ? tokens.selectedCardFillColor
            : tokens.cardColor,
        borderWidth: (tokens.cardBorderWidth > 0 || isSelected)
            ? tokens.borderWidth
            : 0.0,
        padding: EdgeInsets.symmetric(
          horizontal: tokens.md,
          vertical: tokens.intermediate,
        ),
        onTap: onTap,
        onContextMenu: onContextMenu,
        child: Row(
          children: [
            if (isSelectionMode) ...[
              ZakoCheckbox(
                value: isSelected,
                onChanged: (_) => onTap(),
              ),
              SizedBox(width: tokens.xs),
            ],
            Icon(
              icons.folder,
              size: tokens.iconLg,
              color: isSelected ? colorScheme.primary : colorScheme.secondary,
            ),
            SizedBox(width: tokens.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    folder.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: tokens.emphasisWeight,
                    ),
                  ),
                  SizedBox(height: tokens.xxs),
                  Text(
                    '$childCount 个项目',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (showNsfwBadge) ...[
              SizedBox(width: tokens.sm),
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.sm,
                  vertical: tokens.xxs,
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
          ],
        ),
      ),
    );
  }
}

/// Selectable favorite video list wrapper around [ZakoVideoCard].
class FavoriteVideoTile extends StatelessWidget {
  const FavoriteVideoTile({
    super.key,
    required this.cardData,
    required this.isSelectionMode,
    required this.isSelected,
    required this.onTap,
    this.onContextMenu,
    this.folderOriginLabel,
  });

  final ZakoVideoCardData cardData;
  final bool isSelectionMode;
  final bool isSelected;
  final VoidCallback onTap;
  final ZakoContextMenuCallback? onContextMenu;
  final String? folderOriginLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tokens.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ZakoSelectableListItem(
            isSelectionMode: isSelectionMode,
            isSelected: isSelected,
            onToggleSelect: onTap,
            child: ZakoVideoCard(
              data: cardData,
              variant: ZakoVideoCardVariant.list,
              onTap: onTap,
              onContextMenu: onContextMenu,
            ),
          ),
          if (folderOriginLabel != null)
            Padding(
              padding: EdgeInsets.only(
                left: isSelectionMode ? tokens.xl + tokens.lg : tokens.sm,
                top: tokens.xxs,
              ),
              child: Text(
                '所属目录: $folderOriginLabel',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.primary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
