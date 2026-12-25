import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_empty_state.dart';
import '../../../../shared/widgets/zako_pagination_bar.dart';
import '../../../../shared/widgets/zako_video_card.dart';
import '../application/home_feed_notifier.dart';
import 'home_action_helper.dart';
import 'home_chrome_widgets.dart';
import 'home_section_renderer.dart';

const int _kPageSize = 6;

/// Status and ready feed body for the Home page: controlled sections,
/// waterfall or paginated video grid, and pagination footer. Header
/// chrome, scroll ownership, and navigation stay in `HomePage`.
class HomeFeedBody extends ConsumerWidget {
  const HomeFeedBody({
    super.key,
    required this.feedState,
    required this.bottomInset,
    required this.headerHeight,
    required this.scrollController,
    required this.onOpenVideoDetail,
    required this.onJumpToPage,
    required this.onOpenJumpDialog,
  });

  final HomeFeedState feedState;
  final double bottomInset;
  final double headerHeight;
  final ScrollController scrollController;
  final void Function(VideoItem item, List<VideoItem> queueVideos)
      onOpenVideoDetail;
  final void Function(int target, int totalPages, {int direction})
      onJumpToPage;
  final void Function(int currentPage, int totalPages) onOpenJumpDialog;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    if (feedState.status == HomeFeedStatus.ready) {
      return _buildReadyFeed(context, ref);
    }
    return Padding(
      padding: EdgeInsets.only(
        top: headerHeight + tokens.md,
        left: tokens.lg,
        right: tokens.lg,
        bottom: bottomInset + tokens.lg,
      ),
      child: HomeFeedStatusPlaceholder(
        status: feedState.status,
        errorMessage: feedState.errorMessage,
        loadingMessage: feedState.loadingHint,
        onRetry: () => ref.read(homeFeedProvider.notifier).retry(),
        onVerifyChallenge: () =>
            HomeFeedHelpers.handleVerifyChallenge(context, ref, feedState),
      ),
    );
  }

  Widget _buildEmptyHint(BuildContext context, WidgetRef ref) {
    return HomeFeedStatusPlaceholder(
      status: HomeFeedStatus.ready,
      searchQuery: feedState.searchQuery,
      canContinueProbeForward: feedState.canContinueProbeForward,
      probeLastPage: feedState.probeLastPage,
      onContinueProbeForward: () =>
          ref.read(homeFeedProvider.notifier).continueForwardProbe(),
    );
  }

  Widget _buildReadyFeed(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final completedDownloads = ref.watch(completedDownloadsProvider);
    final dataSourceRegistry = ref.watch(dataSourceRegistryProvider);
    final isLiveMode = ref.watch(liveNetworkModeProvider);
    final filteredVideos = isLiveMode
        ? feedState.remoteItems
        : ref.watch(homeFilteredVideosProvider(feedState.query));

    final remotePageSize = math.max(1, feedState.remotePageSize);
    final totalPages = isLiveMode
        ? math.max(1, (feedState.remoteTotalCount / remotePageSize).ceil())
        : math.max(1, (filteredVideos.length / _kPageSize).ceil());
    final safePage = feedState.currentPage.clamp(1, totalPages);
    final displayVideos = (!isLiveMode && feedState.isPaginatedMode)
        ? filteredVideos
            .skip((safePage - 1) * _kPageSize)
            .take(_kPageSize)
            .toList()
        : filteredVideos;

    return LayoutBuilder(
      builder: (_, constraints) {
        if (isLiveMode && feedState.isShowingHomeSections) {
          final sectionSlivers = buildHomeSectionSlivers(
            context: context,
            sections: feedState.homeSections,
            constraints: constraints,
            topOffset: headerHeight,
            completedDownloads: completedDownloads,
            dataSourceRegistry: dataSourceRegistry,
            onTapVideo: onOpenVideoDetail,
            onVideoContextMenu: (item, completedTask, queueVideos, pos) =>
                HomeFeedHelpers.openVideoMenu(
                  context: context,
                  ref: ref,
                  item: item,
                  completedTask: completedTask,
                  onOpenDetail: () => onOpenVideoDetail(item, queueVideos),
                  globalPosition: pos,
                ),
            onOpenMore: (query) {
              String? sectionTitle;
              for (final section in feedState.homeSections) {
                if (section is HomeHorizontalRailSection &&
                    identical(section.moreQuery, query)) {
                  sectionTitle = section.title;
                  break;
                }
              }
              // Reset the section scroll offset before swapping to the
              // sub-view feed so PageStorage cannot restore the scrolled
              // section position when the sub-view later exits.
              if (scrollController.hasClients) scrollController.jumpTo(0);
              ref
                  .read(homeFeedProvider.notifier)
                  .applyFeedQuery(query, sectionTitle: sectionTitle);
            },
          );
          return CustomScrollView(
            key: const PageStorageKey<String>('home_sections_feed'),
            controller: scrollController,
            scrollCacheExtent: ScrollCacheExtent.pixels(
              tokens.scrollCacheExtent,
            ),
            slivers: [
              ...sectionSlivers,
              if (feedState.isLoadingMore)
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: tokens.md),
                  sliver: SliverToBoxAdapter(
                    child: HomeWaterfallLoadMoreFooter(
                      message: feedState.loadingMoreHint ?? '正在加载更多内容...',
                    ),
                  ),
                ),
              SliverPadding(
                padding: EdgeInsets.only(bottom: bottomInset + tokens.lg),
              ),
            ],
          );
        }
        final layout = AppLayoutSpec.fromSize(constraints.biggest);
        final crossAxisCount = layout.gridColumns(minItemWidth: tokens.gridMinItemWidth);
        final horizontalPadding = tokens.md * 2;
        final spacingTotal = tokens.intermediate * (crossAxisCount - 1);
        final cardWidth = math.max(
          1.0,
          (constraints.maxWidth - horizontalPadding - spacingTotal) / crossAxisCount,
        );
        final mainAxisExtent =
            (cardWidth / tokens.cardThumbAspectRatio) + tokens.gridCardFooterExtent;
        final feedPadding = EdgeInsets.only(
          top: headerHeight + tokens.md,
          left: tokens.md,
          right: tokens.md,
          bottom: bottomInset + tokens.lg,
        );

        if (!feedState.isPaginatedMode && displayVideos.isEmpty) {
          return ListView(
            controller: scrollController,
            scrollCacheExtent: ScrollCacheExtent.pixels(tokens.scrollCacheExtent),
            padding: feedPadding,
            children: [
              SizedBox(height: tokens.xl * 2),
              _buildEmptyHint(context, ref),
            ],
          );
        }

        return CustomScrollView(
          key: PageStorageKey<String>(
            feedState.isPaginatedMode ? 'home_paginated_feed' : 'home_waterfall_feed',
          ),
          controller: scrollController,
          scrollCacheExtent: ScrollCacheExtent.pixels(tokens.scrollCacheExtent),
          slivers: [
            SliverPadding(
              padding: feedPadding.copyWith(bottom: tokens.md),
              sliver: displayVideos.isEmpty
                  ? SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: tokens.xl * 2),
                        child: _buildEmptyHint(context, ref),
                      ),
                    )
                  : SliverGrid(
                      delegate: SliverChildBuilderDelegate(
                        (_, index) {
                          final item = displayVideos[index];
                          final completedTask = completedDownloads[item.id];
                          return ZakoVideoCard(
                            data: HomeFeedHelpers.toVideoCardData(
                              item,
                              completedTask != null,
                              completedTask: completedTask,
                              sourceName: dataSourceRegistry
                                  .displayNameForVideo(
                                    sourceId: item.sourceId,
                                    videoId: item.id,
                                  ),
                            ),
                            variant: ZakoVideoCardVariant.grid,
                            onTap: () => onOpenVideoDetail(item, displayVideos),
                            onContextMenu: (pos) => HomeFeedHelpers.openVideoMenu(
                              context: context,
                              ref: ref,
                              item: item,
                              completedTask: completedTask,
                              onOpenDetail: () => onOpenVideoDetail(item, displayVideos),
                              globalPosition: pos,
                            ),
                          );
                        },
                        childCount: displayVideos.length,
                      ),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxisCount,
                        crossAxisSpacing: tokens.intermediate,
                        mainAxisSpacing: tokens.intermediate,
                        mainAxisExtent: mainAxisExtent,
                      ),
                    ),
            ),
            if (feedState.isPaginatedMode)
              SliverPadding(
                padding: EdgeInsets.only(
                  left: tokens.md,
                  right: tokens.md,
                  bottom: bottomInset + tokens.lg,
                ),
                sliver: SliverToBoxAdapter(
                  child: ZakoPaginationBar(
                    currentPage: safePage,
                    totalPages: totalPages,
                    onPreviousPage: () =>
                        onJumpToPage(safePage - 1, totalPages, direction: -1),
                    onNextPage: () =>
                        onJumpToPage(safePage + 1, totalPages, direction: 1),
                    onOpenJumpDialog: () => onOpenJumpDialog(safePage, totalPages),
                  ),
                ),
              )
            else ...[
              if (feedState.isLoadingMore)
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: tokens.md),
                  sliver: SliverToBoxAdapter(
                    child: HomeWaterfallLoadMoreFooter(
                      message: feedState.loadingMoreHint ?? '正在加载更多视频...',
                    ),
                  ),
                ),
              SliverPadding(padding: EdgeInsets.only(bottom: bottomInset + tokens.lg)),
            ],
          ],
        );
      },
    );
  }
}

/// Empty state shown when no content source plugin is enabled.
class HomeNoActiveSourceBody extends StatelessWidget {
  const HomeNoActiveSourceBody({
    super.key,
    required this.headerHeight,
    required this.bottomInset,
  });

  final double headerHeight;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    return Padding(
      padding: EdgeInsets.only(
        top: headerHeight + tokens.md,
        left: tokens.lg,
        right: tokens.lg,
        bottom: bottomInset + tokens.lg,
      ),
      child: Center(
        child: ZakoEmptyState(
          icon: icons.dataSource,
          message: '当前未启用数据源插件',
          subtitle: '可在插件与数据源管理中启用、安装或恢复默认插件',
          actions: [
            ZakoButton(
              label: '插件管理',
              icon: icons.dataSource,
              variant: ZakoButtonVariant.filled,
              onPressed: () => context.push('/settings/datasource'),
            ),
          ],
        ),
      ),
    );
  }
}
