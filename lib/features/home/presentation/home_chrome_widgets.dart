import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../shared/widgets/zako_button.dart';
import '../../../shared/widgets/zako_card.dart';
import '../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../shared/widgets/zako_controls.dart';
import '../../../shared/widgets/zako_glass_surface.dart';
import '../application/home_feed_notifier.dart';

/// Expandable search history strip rendered inside the floating top chrome.
class HomeSearchHistoryPanel extends StatelessWidget {
  const HomeSearchHistoryPanel({
    super.key,
    required this.history,
    required this.onSelectQuery,
    required this.onRemoveQuery,
    required this.onClearAll,
    required this.onCollapse,
  });

  final List<String> history;
  final ValueChanged<String> onSelectQuery;
  final ValueChanged<String> onRemoveQuery;
  final VoidCallback onClearAll;
  final VoidCallback onCollapse;

  Future<void> _confirmClearAll(BuildContext context) async {
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: '清空搜索历史',
      message: '确定要清空全部搜索历史记录吗？此操作不可恢复。',
      cancelLabel: '取消操作',
      confirmLabel: '确认清空',
    );
    if (confirmed) {
      onClearAll();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: EdgeInsets.only(top: tokens.sm),
      child: ZakoGlassSurface(
        padding: EdgeInsets.all(tokens.md),
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icons.history, size: tokens.iconSm, color: colorScheme.primary),
                SizedBox(width: tokens.xs),
                Text(
                  '搜索历史',
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: tokens.headingWeight,
                  ),
                ),
                const Spacer(),
                ZakoButton(
                  label: '清空历史',
                  variant: ZakoButtonVariant.danger,
                  compact: true,
                  onPressed: () => _confirmClearAll(context),
                ),
                SizedBox(width: tokens.xs),
                ZakoIconButton(
                  tooltip: '收起历史',
                  onPressed: onCollapse,
                  icon: icons.close,
                  iconSize: tokens.iconSm,
                ),
              ],
            ),
            SizedBox(height: tokens.xs),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: tokens.heroCardHeight + tokens.xl,
              ),
              child: SingleChildScrollView(
                child: Wrap(
                  spacing: tokens.sm,
                  runSpacing: tokens.xs,
                  children: [
                    for (final item in history)
                      ZakoChip(
                        label: item,
                        onTap: () => onSelectQuery(item),
                        deleteTooltip: '删除记录',
                        onDeleted: () => onRemoveQuery(item),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Paginated mode bottom bar (always kept visible even when filter returns empty).
class HomePaginationBar extends StatelessWidget {
  const HomePaginationBar({
    super.key,
    required this.currentPage,
    required this.totalPages,
    required this.onPreviousPage,
    required this.onNextPage,
    required this.onOpenJumpDialog,
  });

  final int currentPage;
  final int totalPages;
  final VoidCallback onPreviousPage;
  final VoidCallback onNextPage;
  final VoidCallback onOpenJumpDialog;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: EdgeInsets.symmetric(vertical: tokens.lg),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: tokens.sm,
        runSpacing: tokens.xs,
        children: [
          ZakoButton(
            label: '上一页',
            icon: icons.arrowBack,
            variant: ZakoButtonVariant.outlined,
            onPressed: currentPage > 1 ? onPreviousPage : null,
          ),
          ZakoCard(
            onTap: onOpenJumpDialog,
            backgroundColor: colorScheme.primaryContainer,
            borderRadius: BorderRadius.circular(tokens.controlRadius),
            padding: EdgeInsets.symmetric(
              horizontal: tokens.md,
              vertical: tokens.sm,
            ),
            child: Text(
              '第 $currentPage / $totalPages 页',
              style: theme.textTheme.labelLarge?.copyWith(
                color: colorScheme.onPrimaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          ZakoButton(
            label: '下一页',
            icon: icons.arrowForward,
            trailingIcon: true,
            variant: ZakoButtonVariant.filled,
            onPressed: currentPage < totalPages ? onNextPage : null,
          ),
        ],
      ),
    );
  }
}

/// Centered status placeholder for disabled source, loading, error, or empty feed.
class HomeFeedStatusPlaceholder extends StatelessWidget {
  const HomeFeedStatusPlaceholder({
    super.key,
    required this.status,
    this.errorMessage,
    this.searchQuery = '',
    this.onRetry,
    this.onVerifyChallenge,
  });

  final HomeFeedStatus status;
  final String? errorMessage;
  final String searchQuery;
  final VoidCallback? onRetry;
  final VoidCallback? onVerifyChallenge;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    switch (status) {
      case HomeFeedStatus.dataSourceDisabled:
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icons.dataSource,
                size: tokens.iconEmptyState,
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
              ),
              SizedBox(height: tokens.md),
              Text(
                '尚未启用视频数据源',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      case HomeFeedStatus.loading:
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: tokens.dialogMaxWidth * 0.4,
                child: const ZakoProgressBar(),
              ),
              SizedBox(height: tokens.md),
              Text(
                '正在加载视频...',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      case HomeFeedStatus.error:
        final needsVerification =
            errorMessage != null && errorMessage!.contains('人机验证');
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icons.warning,
                size: tokens.iconEmptyState,
                color: tokens.dangerColor,
              ),
              SizedBox(height: tokens.md),
              Text(
                errorMessage ?? '加载失败，请稍后重试',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              SizedBox(height: tokens.md),
              Wrap(
                spacing: tokens.sm,
                runSpacing: tokens.sm,
                alignment: WrapAlignment.center,
                children: [
                  if (needsVerification)
                    ZakoButton(
                      label: '手动验证',
                      icon: icons.dataSource,
                      variant: ZakoButtonVariant.tonal,
                      onPressed: onVerifyChallenge ??
                          () => context.push('/settings/datasource'),
                    ),
                  ZakoButton(
                    label: '重新加载',
                    icon: icons.refresh,
                    onPressed: onRetry,
                  ),
                ],
              ),
            ],
          ),
        );
      case HomeFeedStatus.ready:
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icons.search,
                size: tokens.iconEmptyState,
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
              ),
              SizedBox(height: tokens.md),
              Text(
                searchQuery.trim().isNotEmpty ? '未找到相关视频' : '暂无符合筛选条件的视频',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
    }
  }
}
