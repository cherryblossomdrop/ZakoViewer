import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/config/app_settings_state.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_layout.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../data/source/msn/msn_news_models.dart';
import '../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../shared/widgets/zako_button.dart';
import '../../../shared/widgets/zako_card.dart';
import '../../../shared/widgets/zako_controls.dart';
import '../../home/presentation/home_chrome_widgets.dart';
import '../../home/presentation/home_dialogs_and_sheets.dart';
import '../application/msn_news_notifier.dart';
import 'msn_bookmarks_and_history.dart';
import 'msn_news_detail_page.dart';

const int _kNewsPageSize = 6;

Future<T?> _showNewsChoiceDialog<T>({
  required BuildContext context,
  required String title,
  required String sectionLabel,
  required List<({T value, String label})> options,
  required T initialValue,
  required T resetValue,
  required String cancelLabel,
  required String confirmLabel,
}) {
  final tokens = AppTokens.of(context);
  final theme = Theme.of(context);
  var selected = initialValue;

  return showDialog<T>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => StatefulBuilder(
      builder: (_, setState) => ZakoDialogShell(
        title: title,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              sectionLabel,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: tokens.headingWeight,
              ),
            ),
            SizedBox(height: tokens.sm),
            Wrap(
              spacing: tokens.sm,
              runSpacing: tokens.xs,
              children: [
                for (final option in options)
                  ZakoChip(
                    label: option.label,
                    selected: selected == option.value,
                    onTap: () => setState(() => selected = option.value),
                  ),
              ],
            ),
          ],
        ),
        actions: [
          ZakoButton(
            label: cancelLabel,
            variant: ZakoButtonVariant.ghost,
            onPressed: cancelLabel == '重置筛选'
                ? () => setState(() => selected = resetValue)
                : () => Navigator.of(dialogContext).pop(),
          ),
          ZakoButton(
            label: confirmLabel,
            variant: ZakoButtonVariant.filled,
            onPressed: () => Navigator.of(dialogContext).pop(selected),
          ),
        ],
      ),
    ),
  );
}

/// Opens a neutral time-range filter dialog for the MSN news feed.
Future<MsnTimeRange?> showMsnFilterDialog({
  required BuildContext context,
  required MsnTimeRange initialTimeRange,
}) {
  return _showNewsChoiceDialog<MsnTimeRange>(
    context: context,
    title: '资讯筛选',
    sectionLabel: '发布时间',
    options: [
      for (final r in MsnTimeRange.values) (value: r, label: r.label),
    ],
    initialValue: initialTimeRange,
    resetValue: MsnTimeRange.all,
    cancelLabel: '重置筛选',
    confirmLabel: '完成筛选',
  );
}

/// Opens a neutral publish-time sort dialog for the MSN news feed.
Future<bool?> showMsnSortDialog({
  required BuildContext context,
  required bool initialNewestFirst,
}) {
  return _showNewsChoiceDialog<bool>(
    context: context,
    title: '排序方式',
    sectionLabel: '发布顺序',
    options: const [
      (value: true, label: '最新发布'),
      (value: false, label: '较早发布'),
    ],
    initialValue: initialNewestFirst,
    resetValue: true,
    cancelLabel: '取消操作',
    confirmLabel: '确认排序',
  );
}

/// Grid card displaying an MSN news headline, cover, publisher, and publish date.
class MsnNewsCard extends StatelessWidget {
  const MsnNewsCard({
    super.key,
    required this.article,
    required this.onTap,
    this.onContextMenu,
  });

  final MsnNewsArticle article;
  final VoidCallback onTap;
  final ZakoContextMenuCallback? onContextMenu;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ZakoCard(
      onTap: onTap,
      onContextMenu: onContextMenu,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: tokens.cardThumbAspectRatio,
            child: ClipRRect(
              borderRadius: BorderRadius.vertical(
                top: Radius.circular(
                  math.max(0.0, tokens.cardRadius - tokens.cardBorderWidth),
                ),
              ),
              child: MsnNewsCover(article: article),
            ),
          ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.all(tokens.intermediate),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Text(
                      article.title,
                      maxLines: tokens.gridTitleMaxLines,
                      overflow: TextOverflow.ellipsis,
                      strutStyle: const StrutStyle(
                        forceStrutHeight: true,
                        height: 1.42,
                      ),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: tokens.emphasisWeight,
                      ),
                    ),
                  ),
                  SizedBox(height: tokens.xs),
                  Text(
                    '${article.providerName} · ${article.shortDate}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// SFW MSN News Reader home feed rendered inside [HomePage] while locked.
class MsnNewsHomeBody extends ConsumerWidget {
  const MsnNewsHomeBody({
    super.key,
    required this.scrollController,
    required this.topOffset,
    required this.bottomInset,
  });

  final ScrollController scrollController;
  final double topOffset;
  final double bottomInset;

  Future<void> _openJumpDialog(
    BuildContext context,
    WidgetRef ref,
    int currentPage,
    int totalPages,
  ) async {
    final target = await showHomeJumpPageDialog(
      context: context,
      currentPage: currentPage,
      totalPages: totalPages,
    );
    if (target != null && context.mounted) {
      ref.read(msnNewsProvider.notifier).goToPage(target, totalPages: totalPages);
      if (scrollController.hasClients) scrollController.jumpTo(0);
    }
  }

  void _openArticle(BuildContext context, WidgetRef ref, MsnNewsArticle article) {
    ref.read(settingsProvider.notifier).recordSfwReadHistory(article.id);
    context.push('/news/${article.id}');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final msnState = ref.watch(msnNewsProvider);
    final filteredArticles = ref.watch(msnFilteredArticlesProvider);

    if (msnState.isLoading && filteredArticles.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(
          top: topOffset + tokens.md,
          left: tokens.lg,
          right: tokens.lg,
          bottom: bottomInset + tokens.lg,
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: tokens.dialogMaxWidth * 0.4,
                child: const ZakoProgressBar(),
              ),
              SizedBox(height: tokens.md),
              Text(
                '正在加载资讯...',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final totalPages = math.max(1, (filteredArticles.length / _kNewsPageSize).ceil());
    final safePage = msnState.currentPage.clamp(1, totalPages);
    final displayArticles = msnState.isPaginatedMode
        ? filteredArticles
            .skip((safePage - 1) * _kNewsPageSize)
            .take(_kNewsPageSize)
            .toList()
        : filteredArticles;

    return LayoutBuilder(
      builder: (_, constraints) {
        final layout = AppLayoutSpec.fromSize(constraints.biggest);
        final crossAxisCount = layout.gridColumns(minItemWidth: tokens.gridMinItemWidth);
        final cardWidth = math.max(
          1.0,
          (constraints.maxWidth - tokens.md * 2 - tokens.intermediate * (crossAxisCount - 1)) /
              crossAxisCount,
        );
        final mainAxisExtent =
            (cardWidth / tokens.cardThumbAspectRatio) + tokens.gridCardFooterExtent;
        final feedPadding = EdgeInsets.only(
          top: topOffset + tokens.md,
          left: tokens.md,
          right: tokens.md,
          bottom: bottomInset + tokens.lg,
        );

        return CustomScrollView(
          key: PageStorageKey<String>(
            msnState.isPaginatedMode ? 'msn_paginated_feed' : 'msn_waterfall_feed',
          ),
          controller: scrollController,
          scrollCacheExtent: ScrollCacheExtent.pixels(tokens.scrollCacheExtent),
          slivers: [
            SliverPadding(
              padding: feedPadding.copyWith(bottom: tokens.md),
              sliver: displayArticles.isEmpty
                  ? SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: tokens.xl * 2),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                msnState.searchQuery.trim().isNotEmpty
                                    ? icons.search
                                    : icons.news,
                                size: tokens.iconEmptyState,
                                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
                              ),
                              SizedBox(height: tokens.md),
                              Text(
                                msnState.searchQuery.trim().isNotEmpty
                                    ? '未找到相关资讯'
                                    : '当前分类暂无资讯',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  : SliverGrid(
                      delegate: SliverChildBuilderDelegate(
                        (_, index) {
                          final article = displayArticles[index];
                          return MsnNewsCard(
                            article: article,
                            onTap: () => _openArticle(context, ref, article),
                            onContextMenu: (pos) => showMsnNewsCardMenu(
                              context: context,
                              ref: ref,
                              article: article,
                              globalPosition: pos,
                            ),
                          );
                        },
                        childCount: displayArticles.length,
                      ),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxisCount,
                        crossAxisSpacing: tokens.intermediate,
                        mainAxisSpacing: tokens.intermediate,
                        mainAxisExtent: mainAxisExtent,
                      ),
                    ),
            ),
            if (msnState.isPaginatedMode)
              SliverPadding(
                padding: EdgeInsets.only(
                  left: tokens.md,
                  right: tokens.md,
                  bottom: bottomInset + tokens.lg,
                ),
                sliver: SliverToBoxAdapter(
                  child: HomePaginationBar(
                    currentPage: safePage,
                    totalPages: totalPages,
                    onPreviousPage: () {
                      ref
                          .read(msnNewsProvider.notifier)
                          .goToPage(safePage - 1, totalPages: totalPages);
                      if (scrollController.hasClients) scrollController.jumpTo(0);
                    },
                    onNextPage: () {
                      ref
                          .read(msnNewsProvider.notifier)
                          .goToPage(safePage + 1, totalPages: totalPages);
                      if (scrollController.hasClients) scrollController.jumpTo(0);
                    },
                    onOpenJumpDialog: () =>
                        _openJumpDialog(context, ref, safePage, totalPages),
                  ),
                ),
              )
            else
              SliverPadding(padding: EdgeInsets.only(bottom: bottomInset + tokens.lg)),
          ],
        );
      },
    );
  }
}
