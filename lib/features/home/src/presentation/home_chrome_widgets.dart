import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_empty_state.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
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

/// Centered status placeholder for disabled source, loading, error, or empty feed.
class HomeFeedStatusPlaceholder extends StatelessWidget {
  const HomeFeedStatusPlaceholder({
    super.key,
    required this.status,
    this.errorMessage,
    this.loadingMessage,
    this.searchQuery = '',
    this.canContinueProbeForward = false,
    this.probeLastPage = 0,
    this.probeWasVipOnly = false,
    this.onRetry,
    this.onVerifyChallenge,
    this.onContinueProbeForward,
  });

  final HomeFeedStatus status;
  final String? errorMessage;
  final String? loadingMessage;
  final String searchQuery;
  final bool canContinueProbeForward;
  final int probeLastPage;
  final bool probeWasVipOnly;
  final VoidCallback? onRetry;
  final VoidCallback? onVerifyChallenge;
  final VoidCallback? onContinueProbeForward;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    switch (status) {
      case HomeFeedStatus.dataSourceDisabled:
        return ZakoEmptyState(
          icon: icons.dataSource,
          message: '尚未启用视频数据源',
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
                loadingMessage ?? '正在加载视频...',
                textAlign: TextAlign.center,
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
        return ZakoEmptyState(
          icon: icons.warning,
          iconColor: tokens.dangerColor,
          message: errorMessage ?? '加载失败，请稍后重试',
          actions: [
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
        );
      case HomeFeedStatus.ready:
        final emptyMessage = canContinueProbeForward
            ? (probeWasVipOnly
                ? '前 $probeLastPage 页均为 VIP 抢先看内容，暂未找到可看视频'
                : '已探测至第 $probeLastPage 页，暂未找到符合条件的视频')
            : (searchQuery.trim().isNotEmpty ? '未找到相关视频' : '暂无符合筛选条件的视频');
        return ZakoEmptyState(
          icon: icons.search,
          message: emptyMessage,
          actions: [
            if (canContinueProbeForward && onContinueProbeForward != null)
              ZakoButton(
                label: '继续向后查找',
                icon: icons.arrowForward,
                trailingIcon: true,
                variant: ZakoButtonVariant.tonal,
                onPressed: onContinueProbeForward,
              ),
          ],
        );
    }
  }
}

/// Active structured entity aggregation banner displayed beneath the Home filter bar.
class HomeEntityFilterBanner extends StatelessWidget {
  const HomeEntityFilterBanner({
    super.key,
    required this.filter,
    required this.onClear,
  });

  final VideoEntityFilter filter;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: EdgeInsets.only(top: tokens.xs),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.selectedCardFillColor,
          borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
          border: Border.all(
            color: colorScheme.primary.withValues(alpha: 0.28),
            width: tokens.borderWidth,
          ),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.sm,
            vertical: tokens.xs,
          ),
          child: Row(
            children: [
              Icon(
                icons.filter,
                size: tokens.iconXs,
                color: colorScheme.primary,
              ),
              SizedBox(width: tokens.xs),
              Expanded(
                child: Text(
                  filter.bannerText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: tokens.emphasisWeight,
                  ),
                ),
              ),
              ZakoButton(
                label: '退出聚合',
                variant: ZakoButtonVariant.ghost,
                compact: true,
                icon: icons.close,
                onPressed: onClear,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Waterfall bottom loading footer showing active skip/backfill progress.
class HomeWaterfallLoadMoreFooter extends StatelessWidget {
  const HomeWaterfallLoadMoreFooter({
    super.key,
    required this.message,
  });

  final String message;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: tokens.md),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: tokens.dialogMaxWidth * 0.35,
            child: const ZakoProgressBar(),
          ),
          SizedBox(height: tokens.sm),
          Text(
            message,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
