import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_layout.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../data/repositories/catalog_repository.dart';
import '../../../shared/widgets/zako_button.dart';
import '../../../shared/widgets/zako_page_topbar.dart';
import '../application/video_detail_notifier.dart';
import 'detail_info_and_related.dart';
import 'detail_inline_player.dart';
import 'detail_related_and_comments.dart';

/// Responsive video detail screen:
/// - `< 840dp`: pinned 16:9 inline player + single-column scroll
/// - `>= 840dp`: 60% left column (player + info/actions) / 40% right column (comments + related)
class VideoDetailPage extends ConsumerWidget {
  const VideoDetailPage({
    super.key,
    required this.videoId,
  });

  final String videoId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final video = ref.watch(videosByIdProvider)[videoId];
    final (isLoadingDetail, detailError) = ref.watch(
      videoDetailSessionProvider(videoId).select(
        (s) => (s.isLoadingDetail, s.detailError),
      ),
    );

    if (video == null) {
      return Scaffold(
        backgroundColor: tokens.surfaceColor,
        appBar: const ZakoPageTopBar(title: '视频详情'),
        body: Center(
          child: isLoadingDetail
              ? const CircularProgressIndicator()
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      detailError ?? '未找到对应视频 ($videoId)',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (detailError != null) ...[
                      SizedBox(height: tokens.md),
                      ZakoButton(
                        label: '重新加载',
                        onPressed: () => ref
                            .read(videoDetailSessionProvider(videoId).notifier)
                            .refreshRemoteDetail(),
                      ),
                    ],
                  ],
                ),
        ),
      );
    }

    final relatedVideos = ref.watch(relatedVideosProvider(video.id));
    final trendingVideos = ref.watch(trendingVideosProvider(video.id));

    return Scaffold(
      backgroundColor: tokens.surfaceColor,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final layout = AppLayoutSpec.fromSize(constraints.biggest);

            if (!layout.isSplitDetail) {
              if (layout.isShortViewport) {
                final maxPlayerHeight = math.min(
                  constraints.maxWidth / tokens.cardThumbAspectRatio,
                  constraints.maxHeight * 0.55,
                );
                return CustomScrollView(
                  scrollCacheExtent: ScrollCacheExtent.pixels(
                    tokens.scrollCacheExtent,
                  ),
                  slivers: [
                    SliverToBoxAdapter(
                      child: SizedBox(
                        height: maxPlayerHeight,
                        child: ColoredBox(
                          color: tokens.badgeBgColor.withValues(alpha: 1.0),
                          child: Center(
                            child: DetailInlinePlayerSection(video: video),
                          ),
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: DetailInfoAndActionsSection(video: video),
                    ),
                    SliverToBoxAdapter(
                      child: DetailCommentsSection(
                        videoId: video.id,
                        comments: video.comments,
                      ),
                    ),
                    DetailRelatedSliverSection(
                      relatedVideos: relatedVideos,
                      isLoading: isLoadingDetail,
                    ),
                    if (trendingVideos.isNotEmpty)
                      DetailTrendingSliverSection(
                        trendingVideos: trendingVideos,
                      ),
                    SliverPadding(padding: EdgeInsets.only(bottom: tokens.xl)),
                  ],
                );
              }
              return Column(
                children: [
                  DetailInlinePlayerSection(video: video),
                  Expanded(
                    child: CustomScrollView(
                      scrollCacheExtent: ScrollCacheExtent.pixels(
                        tokens.scrollCacheExtent,
                      ),
                      slivers: [
                        SliverToBoxAdapter(
                          child: DetailInfoAndActionsSection(video: video),
                        ),
                        SliverToBoxAdapter(
                          child: DetailCommentsSection(
                            videoId: video.id,
                            comments: video.comments,
                          ),
                        ),
                        DetailRelatedSliverSection(
                          relatedVideos: relatedVideos,
                          isLoading: isLoadingDetail,
                        ),
                        if (trendingVideos.isNotEmpty)
                          DetailTrendingSliverSection(
                            trendingVideos: trendingVideos,
                          ),
                        SliverPadding(
                          padding: EdgeInsets.only(bottom: tokens.xl),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            }

            final leftPlayerHeight = (constraints.maxWidth * 0.6) / (16.0 / 9.0);
            final pinLeftPlayer = constraints.maxHeight >= leftPlayerHeight + 140;
            final leftInfoScroll = CustomScrollView(
              scrollCacheExtent: ScrollCacheExtent.pixels(
                tokens.scrollCacheExtent,
              ),
              slivers: [
                if (!pinLeftPlayer)
                  SliverToBoxAdapter(
                    child: DetailInlinePlayerSection(video: video),
                  ),
                SliverToBoxAdapter(
                  child: DetailInfoAndActionsSection(video: video),
                ),
                SliverPadding(
                  padding: EdgeInsets.only(bottom: tokens.xl),
                ),
              ],
            );

            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 6,
                  child: pinLeftPlayer
                      ? Column(
                          children: [
                            DetailInlinePlayerSection(video: video),
                            Expanded(child: leftInfoScroll),
                          ],
                        )
                      : leftInfoScroll,
                ),
                VerticalDivider(
                  width: tokens.borderWidth,
                  thickness: tokens.borderWidth,
                  color: tokens.borderColor,
                ),
                Expanded(
                  flex: 4,
                  child: CustomScrollView(
                    scrollCacheExtent: ScrollCacheExtent.pixels(
                      tokens.scrollCacheExtent,
                    ),
                    slivers: [
                      SliverPadding(
                        padding: EdgeInsets.only(top: tokens.lg),
                        sliver: SliverToBoxAdapter(
                          child: DetailCommentsSection(
                            videoId: video.id,
                            comments: video.comments,
                          ),
                        ),
                      ),
                      DetailRelatedSliverSection(
                        relatedVideos: relatedVideos,
                        isLoading: isLoadingDetail,
                      ),
                      if (trendingVideos.isNotEmpty)
                        DetailTrendingSliverSection(
                          trendingVideos: trendingVideos,
                        ),
                      SliverPadding(
                        padding: EdgeInsets.only(bottom: tokens.xl),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
