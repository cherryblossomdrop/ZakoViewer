import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/config/app_settings_state.dart';
import '../../../../core/network/network_client_provider.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_tokens.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../application/msn_news_notifier.dart';

/// Reusable 16:9 news cover thumbnail with themed gradient fallback.
class MsnNewsCover extends StatelessWidget {
  const MsnNewsCover({
    super.key,
    required this.article,
    this.showBadges = true,
  });

  final MsnNewsArticle article;
  final bool showBadges;

  List<Color> _paletteFor(ColorScheme scheme, int seed) {
    final palettes = [
      [scheme.primary, scheme.tertiary],
      [scheme.secondary, scheme.primary],
      [scheme.tertiary, scheme.secondary],
      [scheme.primaryContainer, scheme.primary],
      [scheme.secondaryContainer, scheme.tertiary],
    ];
    return palettes[seed.abs() % palettes.length];
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final pair = _paletteFor(theme.colorScheme, article.posterSeed);

    final fallbackBanner = Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                pair[0].withValues(alpha: 0.85),
                pair[1].withValues(alpha: 0.92),
              ],
            ),
          ),
        ),
        Positioned(
          right: -tokens.lg,
          top: -tokens.lg,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: tokens.badgeFgColor.withValues(alpha: 0.14),
            ),
            child: SizedBox(
              width: tokens.compactThumbHeight * 1.15,
              height: tokens.compactThumbHeight * 1.15,
            ),
          ),
        ),
        Center(
          child: Icon(
            icons.news,
            size: tokens.iconLg,
            color: tokens.badgeFgColor.withValues(alpha: 0.85),
          ),
        ),
      ],
    );

    final artwork = isHttpUrl(article.imageUrl)
        ? Image.network(
            article.imageUrl,
            fit: BoxFit.cover,
            loadingBuilder: (_, child, progress) =>
                progress == null ? child : fallbackBanner,
            errorBuilder: (_, _, _) => fallbackBanner,
          )
        : fallbackBanner;

    return Stack(
      fit: StackFit.expand,
      children: [
        artwork,
        if (showBadges) ...[
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: tokens.scrimHeight,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    tokens.badgeBgColor.withValues(alpha: 0),
                    tokens.badgeBgColor,
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            right: tokens.xs,
            bottom: tokens.xs,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.badgeBgColor,
                borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.xs,
                  vertical: tokens.xxs,
                ),
                child: Text(
                  '${article.readTimeMin} 分钟阅读',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: tokens.badgeFgColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Clean article reader page for MSN news articles (`/news/:articleId`).
class MsnNewsDetailPage extends ConsumerStatefulWidget {
  const MsnNewsDetailPage({
    super.key,
    required this.articleId,
  });

  final String articleId;

  @override
  ConsumerState<MsnNewsDetailPage> createState() => _MsnNewsDetailPageState();
}

class _MsnNewsDetailPageState extends ConsumerState<MsnNewsDetailPage> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted && widget.articleId.trim().isNotEmpty) {
        ref.read(settingsProvider.notifier).recordSfwReadHistory(widget.articleId);
      }
    });
  }

  void _toggleBookmark(bool isBookmarked) {
    ref.read(settingsProvider.notifier).toggleSfwBookmark(widget.articleId);
    ZakoToast.show(context, isBookmarked ? '已取消收藏' : '已加入资讯收藏');
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final bottomInset = ZakoShellInsets.bottomOf(context);

    final isBookmarked = ref.watch(
      settingsProvider.select(
        (s) => s.sfwBookmarkedArticleIds.contains(widget.articleId),
      ),
    );
    final cachedArticle = ref.watch(msnArticlesByIdProvider)[widget.articleId];
    final detailAsync = ref.watch(msnArticleDetailProvider(widget.articleId));
    final article = detailAsync.asData?.value ?? cachedArticle;

    return Scaffold(
      backgroundColor: tokens.surfaceColor,
      appBar: ZakoPageTopBar(
        title: '资讯正文',
        actions: [
          if (article != null)
            ZakoIconButton(
              icon: isBookmarked ? icons.favoritesSelected : icons.favorites,
              tooltip: isBookmarked ? '取消收藏' : '加入收藏',
              active: isBookmarked,
              onPressed: () => _toggleBookmark(isBookmarked),
            ),
        ],
      ),
      body: article == null
          ? Center(
              child: detailAsync.isLoading
                  ? SizedBox(
                      width: tokens.dialogMaxWidth * 0.4,
                      child: const ZakoProgressBar(),
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          icons.news,
                          size: tokens.iconEmptyState,
                          color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
                        ),
                        SizedBox(height: tokens.md),
                        Text(
                          '该资讯内容暂不可用',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
            )
          : SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                tokens.lg,
                tokens.md,
                tokens.lg,
                bottomInset + tokens.xl,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: _NewsReaderArticleColumn(
                    article: article,
                    isLoadingBody: detailAsync.isLoading,
                  ),
                ),
              ),
            ),
    );
  }
}

class _NewsReaderArticleColumn extends StatelessWidget {
  const _NewsReaderArticleColumn({
    required this.article,
    required this.isLoadingBody,
  });

  final MsnNewsArticle article;
  final bool isLoadingBody;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final paragraphs = article.paragraphs.isNotEmpty
        ? article.paragraphs
        : <String>[article.summary];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.filterTonalBgColor,
              borderRadius: BorderRadius.circular(tokens.controlRadius),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.sm,
                vertical: tokens.xxs,
              ),
              child: Text(
                article.category,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: tokens.filterTonalFgColor,
                  fontWeight: tokens.emphasisWeight,
                ),
              ),
            ),
          ),
        ),
        SizedBox(height: tokens.sm),
        Text(
          article.title,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: tokens.headingWeight,
            height: 1.35,
          ),
        ),
        SizedBox(height: tokens.sm),
        Text(
          '${article.providerName} · ${article.publishDate} · 约 ${article.readTimeMin} 分钟阅读',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
        if (isHttpUrl(article.imageUrl)) ...[
          SizedBox(height: tokens.lg),
          ClipRRect(
            borderRadius: BorderRadius.circular(tokens.cardRadius),
            child: AspectRatio(
              aspectRatio: tokens.cardThumbAspectRatio,
              child: MsnNewsCover(article: article, showBadges: false),
            ),
          ),
        ],
        if (article.summary.trim().isNotEmpty) ...[
          SizedBox(height: tokens.lg),
          ZakoCard(
            backgroundColor: tokens.heroCardColor,
            padding: EdgeInsets.all(tokens.lg),
            shadows: const [],
            child: Text(
              article.summary,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.6,
              ),
            ),
          ),
        ],
        if (isLoadingBody) ...[
          SizedBox(height: tokens.md),
          const ZakoProgressBar(),
        ],
        SizedBox(height: tokens.lg),
        for (var i = 0; i < paragraphs.length; i++) ...[
          if (i > 0) SizedBox(height: tokens.md),
          Text(
            paragraphs[i],
            style: theme.textTheme.bodyLarge?.copyWith(
              height: 1.75,
            ),
          ),
        ],
      ],
    );
  }
}
