import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/config/app_settings_state.dart';
import '../../../../core/search/search_query_parser.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_tokens.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_confirm_dialog.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_search_bar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../application/msn_news_notifier.dart';
import 'msn_news_detail_page.dart';

/// Opens the news-card action menu with 4-character aligned actions.
Future<void> showMsnNewsCardMenu({
  required BuildContext context,
  required WidgetRef ref,
  required MsnNewsArticle article,
  Offset? globalPosition,
}) {
  final tokens = AppTokens.of(context);
  final icons = AppIcons.of(context);
  final theme = Theme.of(context);
  final isBookmarked = ref
      .read(settingsProvider)
      .sfwBookmarkedArticleIds
      .contains(article.id);

  return showDialog<void>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) {
      final actions = [
        (
          icon: isBookmarked ? icons.favoritesSelected : icons.favorites,
          label: isBookmarked ? '取消收藏' : '加入收藏',
          onTap: () {
            Navigator.of(dialogContext).pop();
            ref.read(settingsProvider.notifier).toggleSfwBookmark(article.id);
            ZakoToast.show(context, isBookmarked ? '已取消收藏' : '已加入资讯收藏');
          },
        ),
        (
          icon: icons.news,
          label: '阅读全文',
          onTap: () {
            Navigator.of(dialogContext).pop();
            ref.read(settingsProvider.notifier).recordSfwReadHistory(article.id);
            context.push('/news/${article.id}');
          },
        ),
        (
          icon: icons.copy,
          label: '复制标题',
          onTap: () async {
            Navigator.of(dialogContext).pop();
            await Clipboard.setData(ClipboardData(text: article.title));
            if (context.mounted) ZakoToast.show(context, '已复制资讯标题');
          },
        ),
      ];

      return ZakoDialogShell(
        icon: icons.news,
        title: article.title,
        maxWidth: globalPosition != null ? tokens.contextMenuWidth + tokens.xl : null,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < actions.length; i++) ...[
              if (i > 0) SizedBox(height: tokens.xs),
              ZakoCard(
                borderRadius: BorderRadius.circular(tokens.controlRadius),
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.md,
                  vertical: tokens.md,
                ),
                shadows: const [],
                onTap: actions[i].onTap,
                child: Row(
                  children: [
                    Icon(
                      actions[i].icon,
                      size: tokens.iconMd,
                      color: theme.colorScheme.primary,
                    ),
                    SizedBox(width: tokens.md),
                    Expanded(
                      child: Text(
                        actions[i].label,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          fontWeight: tokens.emphasisWeight,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        actions: [
          ZakoButton(
            label: '关闭菜单',
            variant: ZakoButtonVariant.ghost,
            onPressed: () => Navigator.of(dialogContext).pop(),
          ),
        ],
      );
    },
  );
}

/// Shared list row card used by both [MsnBookmarksView] and [MsnReadingHistoryView].
class _MsnArticleListTile extends StatelessWidget {
  const _MsnArticleListTile({
    required this.article,
    required this.onTap,
    required this.onContextMenu,
  });

  final MsnNewsArticle article;
  final VoidCallback onTap;
  final ZakoContextMenuCallback onContextMenu;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ZakoCard(
      onTap: onTap,
      onContextMenu: onContextMenu,
      padding: EdgeInsets.all(tokens.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
            child: SizedBox(
              width: tokens.compactThumbWidth,
              height: tokens.compactThumbHeight,
              child: MsnNewsCover(article: article, showBadges: false),
            ),
          ),
          SizedBox(width: tokens.md),
          Expanded(
            child: SizedBox(
              height: tokens.compactThumbHeight,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    article.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: tokens.emphasisWeight,
                    ),
                  ),
                  Text(
                    '${article.category} · ${article.providerName} · ${article.shortDate}',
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

/// SFW bookmarks view rendered inside [FavoritesPage] while locked.
class MsnBookmarksView extends ConsumerStatefulWidget {
  const MsnBookmarksView({super.key});

  @override
  ConsumerState<MsnBookmarksView> createState() => _MsnBookmarksViewState();
}

class _MsnBookmarksViewState extends ConsumerState<MsnBookmarksView> {
  String _searchQuery = '';

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final bottomInset = ZakoShellInsets.bottomOf(context);

    final bookmarkIds = ref.watch(
      settingsProvider.select((s) => s.sfwBookmarkedArticleIds),
    );
    final articlesById = ref.watch(msnArticlesByIdProvider);
    final parsed = SearchQueryParser.parse(_searchQuery);

    final bookmarkedArticles = <MsnNewsArticle>[
      for (final id in bookmarkIds)
        if (articlesById[id] != null &&
            parsed.matchesFields(articlesById[id]!.searchableFields))
          articlesById[id]!,
    ];
    final isSearching = _searchQuery.trim().isNotEmpty;

    return ZakoScrollUnfocusScope(
      child: Column(
        children: [
          ZakoChromeBarSurface(
            showBottomBorder: true,
            enableBlur: false,
            colorOverride: tokens.transparent,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  tokens.lg,
                  tokens.sm,
                  tokens.lg,
                  tokens.sm,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '资讯收藏',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    SizedBox(height: tokens.sm),
                    ZakoSearchBar(
                      value: _searchQuery,
                      placeholder: '搜索已收藏资讯...',
                      onChanged: (value) => setState(() => _searchQuery = value),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: CustomScrollView(
              scrollCacheExtent: ScrollCacheExtent.pixels(tokens.scrollCacheExtent),
              slivers: [
                if (bookmarkedArticles.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            icons.favorites,
                            size: tokens.iconEmptyState,
                            color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
                          ),
                          SizedBox(height: tokens.md),
                          Text(
                            isSearching ? '未找到匹配的收藏资讯' : '暂无收藏资讯',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      tokens.lg,
                      tokens.md,
                      tokens.lg,
                      bottomInset + tokens.xl,
                    ),
                    sliver: SliverList.separated(
                      itemCount: bookmarkedArticles.length,
                      separatorBuilder: (_, _) => SizedBox(height: tokens.sm),
                      itemBuilder: (context, index) {
                        final article = bookmarkedArticles[index];
                        return _MsnArticleListTile(
                          article: article,
                          onTap: () {
                            ref
                                .read(settingsProvider.notifier)
                                .recordSfwReadHistory(article.id);
                            context.push('/news/${article.id}');
                          },
                          onContextMenu: (pos) => showMsnNewsCardMenu(
                            context: context,
                            ref: ref,
                            article: article,
                            globalPosition: pos,
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// SFW reading history screen rendered inside [WatchHistoryPage] while locked.
class MsnReadingHistoryView extends ConsumerWidget {
  const MsnReadingHistoryView({super.key});

  Future<void> _confirmClearAll(BuildContext context, WidgetRef ref) async {
    final confirmed = await showZakoConfirmDialog(
      context: context,
      title: '清空阅读历史',
      message: '确定要清空全部阅读历史记录吗？此操作不可恢复。',
      cancelLabel: '取消操作',
      confirmLabel: '确认清空',
    );
    if (!confirmed || !context.mounted) return;
    ref.read(settingsProvider.notifier).clearSfwReadHistory();
    ZakoToast.show(context, '已清空阅读历史');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final bottomInset = ZakoShellInsets.bottomOf(context);

    final historyIds = ref.watch(
      settingsProvider.select((s) => s.sfwReadHistoryIds),
    );
    final articlesById = ref.watch(msnArticlesByIdProvider);
    final historyArticles = <MsnNewsArticle>[
      for (final id in historyIds)
        if (articlesById[id] != null) articlesById[id]!,
    ];

    return Scaffold(
      backgroundColor: tokens.surfaceColor,
      appBar: ZakoPageTopBar(
        title: '阅读历史',
        actions: [
          if (historyArticles.isNotEmpty)
            ZakoIconButton(
              tooltip: '清空记录',
              icon: icons.deleteFile,
              iconSize: tokens.iconMd,
              onPressed: () => _confirmClearAll(context, ref),
            ),
        ],
      ),
      body: CustomScrollView(
        scrollCacheExtent: ScrollCacheExtent.pixels(tokens.scrollCacheExtent),
        slivers: [
          if (historyArticles.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      icons.history,
                      size: tokens.iconEmptyState,
                      color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
                    ),
                    SizedBox(height: tokens.md),
                    Text(
                      '暂无阅读历史',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                tokens.lg,
                tokens.md,
                tokens.lg,
                bottomInset + tokens.xl,
              ),
              sliver: SliverList.separated(
                itemCount: historyArticles.length,
                separatorBuilder: (_, _) => SizedBox(height: tokens.sm),
                itemBuilder: (context, index) {
                  final article = historyArticles[index];
                  return _MsnArticleListTile(
                    article: article,
                    onTap: () {
                      ref
                          .read(settingsProvider.notifier)
                          .recordSfwReadHistory(article.id);
                      context.push('/news/${article.id}');
                    },
                    onContextMenu: (pos) => showMsnNewsCardMenu(
                      context: context,
                      ref: ref,
                      article: article,
                      globalPosition: pos,
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
