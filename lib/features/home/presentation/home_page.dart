import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/config/app_settings_state.dart';
import '../../../core/platform/platform_providers.dart';
import '../../../core/theme/app_layout.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/webview/web_challenge_dialog.dart';
import '../../../data/models/video_models.dart';
import '../../../data/repositories/library_notifiers.dart';
import '../../../data/source/msn/msn_news_models.dart';
import '../../../shared/widgets/zako_filter_bar.dart';
import '../../../shared/widgets/zako_glass_surface.dart';
import '../../../shared/widgets/zako_search_bar.dart';
import '../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../shared/widgets/zako_style_selector_group.dart';
import '../../../shared/widgets/zako_toast.dart';
import '../../../shared/widgets/zako_video_card.dart';
import '../../news/application/msn_news_notifier.dart';
import '../../news/presentation/msn_news_home_body.dart';
import '../application/home_feed_notifier.dart';
import 'home_action_helper.dart';
import 'home_chrome_widgets.dart';
import 'home_dialogs_and_sheets.dart';

const List<String> _kHomeCategories = ['推荐', '最新', '热门', '精选'];
const int _kPageSize = 6;

/// Full Home feed screen backed by [homeFeedProvider] state machine.
class HomePage extends ConsumerStatefulWidget {
  const HomePage({
    super.key,
    this.initialQuery = '',
  });

  final String initialQuery;

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _headerKey = GlobalKey();
  double _headerHeight = 114.0;

  @override
  void initState() {
    super.initState();
    _syncInitialQuery();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureHeader());
  }

  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialQuery != oldWidget.initialQuery &&
        widget.initialQuery.isNotEmpty) {
      _syncInitialQuery();
    }
  }

  void _syncInitialQuery() {
    if (widget.initialQuery.isEmpty) return;
    Future.microtask(() {
      if (!mounted) return;
      ref.read(homeFeedProvider.notifier).applyExternalQuery(widget.initialQuery);
      if (!ref.read(isAppUnlockedProvider)) {
        ref.read(msnNewsProvider.notifier).setSearchQuery(widget.initialQuery);
      }
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _measureHeader() {
    final box = _headerKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      final measured = box.size.height;
      if ((measured - _headerHeight).abs() > 1.0 && mounted) {
        setState(() => _headerHeight = measured);
      }
    }
  }

  void _handleSearchSubmit(String rawQuery) {
    final outcome = ref.read(homeFeedProvider.notifier).submitSearch(rawQuery);
    switch (outcome.action) {
      case HomeSearchAction.unlockedDataSource:
        ZakoToast.show(context, '已解锁隐藏数据源');
      case HomeSearchAction.navigateToVideo:
        if (outcome.targetVideoId != null) {
          context.push('/video/${outcome.targetVideoId}');
        }
      case HomeSearchAction.invalidShareCipher:
        ZakoToast.show(context, '无效分享暗号');
      case HomeSearchAction.appliedSearch:
        break;
    }
  }

  String _shortDate(String publishDate) {
    final parts = publishDate.split('-');
    if (parts.length == 3) {
      return '${parts[1]}-${parts[2]}';
    }
    return publishDate;
  }

  ZakoVideoCardData _toCardData(VideoItem item, bool isLocalCached) {
    return ZakoVideoCardData(
      id: item.id,
      title: item.title,
      author: item.author,
      viewsLabel: item.viewsLabel,
      dateLabel: _shortDate(item.publishDate),
      duration: item.duration,
      sizeLabel: item.sizeLabel,
      category: item.category,
      isLocalCached: isLocalCached,
      isVipEarlyAccess: item.isVip,
      posterSeed: item.posterSeed,
      coverUrl: item.coverUrl,
    );
  }

  void _openVideoDetail(VideoItem item) {
    ref.read(watchHistoryStoreProvider.notifier).recordWatch(item);
    context.push('/video/${item.id}');
  }

  Future<void> _openFilterDialog(HomeFeedState feedState) async {
    final result = await showHomeFilterDialog(
      context: context,
      initialIncludeVip: feedState.includeVip,
      initialTimeRange: feedState.timeRange,
    );
    if (result != null && mounted) {
      ref.read(homeFeedProvider.notifier).applyFilter(includeVip: result.includeVip, timeRange: result.timeRange);
    }
  }

  Future<void> _openSortDialog(HomeFeedState feedState) async {
    final result = await showHomeSortDialog(
      context: context,
      initialDimension: feedState.sortDimension,
      initialDirection: feedState.sortDirection,
    );
    if (result != null && mounted) {
      ref.read(homeFeedProvider.notifier).applySort(dimension: result.dimension, direction: result.direction);
    }
  }

  Future<void> _openMsnFilterDialog(MsnNewsState msnState) async {
    final range = await showMsnFilterDialog(context: context, initialTimeRange: msnState.timeRange);
    if (range != null && mounted) {
      ref.read(msnNewsProvider.notifier).applyFilter(timeRange: range);
    }
  }

  Future<void> _openMsnSortDialog(MsnNewsState msnState) async {
    final newest = await showMsnSortDialog(context: context, initialNewestFirst: msnState.sortNewestFirst);
    if (newest != null && mounted) {
      ref.read(msnNewsProvider.notifier).applySort(sortNewestFirst: newest);
    }
  }

  void _jumpToPage(int target, int totalPages) {
    ref.read(homeFeedProvider.notifier).goToPage(target, totalPages: totalPages);
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  Future<void> _openJumpDialog(int currentPage, int totalPages) async {
    final target = await showHomeJumpPageDialog(context: context, currentPage: currentPage, totalPages: totalPages);
    if (target != null && mounted) _jumpToPage(target, totalPages);
  }

  Future<void> _handleVerifyChallenge(HomeFeedState feedState) async {
    final result = await showWebChallengeDialog(
      context: context,
      ref: ref,
      sourceId: feedState.challengeSourceId ?? 'javguru',
      initialUrl: feedState.challengeUrl ?? 'https://jav.guru/',
    );
    if (result != null && result.hasClearance && mounted) {
      ref.read(homeFeedProvider.notifier).retry();
    }
  }

  Widget _buildStatusBody(BuildContext context, HomeFeedState feedState, double bottomInset) {
    final tokens = AppTokens.of(context);
    if (feedState.status == HomeFeedStatus.ready) {
      return _buildReadyFeed(context, feedState, bottomInset);
    }
    return Padding(
      padding: EdgeInsets.only(
        top: _headerHeight + tokens.md,
        left: tokens.lg,
        right: tokens.lg,
        bottom: bottomInset + tokens.lg,
      ),
      child: HomeFeedStatusPlaceholder(
        status: feedState.status,
        errorMessage: feedState.errorMessage,
        onRetry: () => ref.read(homeFeedProvider.notifier).retry(),
        onVerifyChallenge: () => _handleVerifyChallenge(feedState),
      ),
    );
  }

  Widget _buildEmptyHint(BuildContext context, String searchQuery) {
    return HomeFeedStatusPlaceholder(
      status: HomeFeedStatus.ready,
      searchQuery: searchQuery,
    );
  }

  Widget _buildReadyFeed(
    BuildContext context,
    HomeFeedState feedState,
    double bottomInset,
  ) {
    final tokens = AppTokens.of(context);
    final completedDownloads = ref.watch(completedDownloadsProvider);
    final isLiveMode = ref.watch(liveNetworkModeProvider);
    final filteredVideos = isLiveMode
        ? feedState.remoteItems
        : ref.watch(homeFilteredVideosProvider(feedState.query));

    final totalPages = isLiveMode
        ? math.max(1, (feedState.remoteTotalCount / 20).ceil())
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
          top: _headerHeight + tokens.md,
          left: tokens.md,
          right: tokens.md,
          bottom: bottomInset + tokens.lg,
        );

        if (!feedState.isPaginatedMode && displayVideos.isEmpty) {
          return ListView(
            controller: _scrollController,
            scrollCacheExtent: ScrollCacheExtent.pixels(tokens.scrollCacheExtent),
            padding: feedPadding,
            children: [
              SizedBox(height: tokens.xl * 2),
              _buildEmptyHint(context, feedState.searchQuery),
            ],
          );
        }

        return CustomScrollView(
          key: PageStorageKey<String>(
            feedState.isPaginatedMode ? 'home_paginated_feed' : 'home_waterfall_feed',
          ),
          controller: _scrollController,
          scrollCacheExtent: ScrollCacheExtent.pixels(tokens.scrollCacheExtent),
          slivers: [
            SliverPadding(
              padding: feedPadding.copyWith(bottom: tokens.md),
              sliver: displayVideos.isEmpty
                  ? SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: tokens.xl * 2),
                        child: _buildEmptyHint(context, feedState.searchQuery),
                      ),
                    )
                  : SliverGrid(
                      delegate: SliverChildBuilderDelegate(
                        (_, index) {
                          final item = displayVideos[index];
                          final completedTask = completedDownloads[item.id];
                          return ZakoVideoCard(
                            data: _toCardData(item, completedTask != null),
                            variant: ZakoVideoCardVariant.grid,
                            onTap: () => _openVideoDetail(item),
                            onContextMenu: (pos) => HomeFeedHelpers.openVideoMenu(
                              context: context,
                              ref: ref,
                              item: item,
                              completedTask: completedTask,
                              onOpenDetail: () => _openVideoDetail(item),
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
                  child: HomePaginationBar(
                    currentPage: safePage,
                    totalPages: totalPages,
                    onPreviousPage: () => _jumpToPage(safePage - 1, totalPages),
                    onNextPage: () => _jumpToPage(safePage + 1, totalPages),
                    onOpenJumpDialog: () => _openJumpDialog(safePage, totalPages),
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

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final isUnlocked = ref.watch(isAppUnlockedProvider);
    final feedState = ref.watch(homeFeedProvider);
    final msnState = isUnlocked ? null : ref.watch(msnNewsProvider);
    final feedNotifier = ref.read(homeFeedProvider.notifier);
    final msnNotifier = isUnlocked ? null : ref.read(msnNewsProvider.notifier);
    final usesCustomTitleBar = ref.watch(
      windowBridgeProvider.select((b) => b.usesCustomTitleBar),
    );
    final hasSearchHistory = ref.watch(
      searchHistoryProvider.select((h) => h.isNotEmpty),
    );
    final bottomInset = ZakoShellInsets.bottomOf(context);
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureHeader());

    return ZakoScrollUnfocusScope(
      child: NotificationListener<UserScrollNotification>(
        onNotification: (_) {
          if (ref.read(homeFeedProvider).showHistoryPanel) {
            feedNotifier.setShowHistoryPanel(false);
          }
          return false;
        },
        child: Stack(
          children: [
            Positioned.fill(
              child: isUnlocked
                  ? _buildStatusBody(context, feedState, bottomInset)
                  : MsnNewsHomeBody(
                      scrollController: _scrollController,
                      topOffset: _headerHeight,
                      bottomInset: bottomInset,
                    ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ZakoChromeBarSurface(
                key: _headerKey,
                showBottomBorder: true,
                colorOverride: tokens.layer1SurfaceColor,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      tokens.lg,
                      usesCustomTitleBar ? tokens.md : tokens.sm,
                      tokens.lg,
                      tokens.sm,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Focus(
                                onFocusChange: (hasFocus) {
                                  if (hasFocus && hasSearchHistory) {
                                    feedNotifier.setShowHistoryPanel(true);
                                  }
                                },
                                child: ZakoSearchBar(
                                  value: isUnlocked ? feedState.searchQuery : msnState!.searchQuery,
                                  placeholder: '',
                                  onChanged: (q) {
                                    feedNotifier.setSearchQuery(q);
                                    if (!isUnlocked) msnNotifier!.setSearchQuery(q);
                                  },
                                  onSubmitted: _handleSearchSubmit,
                                ),
                              ),
                            ),
                            if (!usesCustomTitleBar) ...[
                              SizedBox(width: tokens.sm),
                              const ZakoThemeModeToggleButton(tonal: true),
                            ],
                          ],
                        ),
                        if (feedState.showHistoryPanel && hasSearchHistory)
                          HomeSearchHistoryPanel(
                            history: ref.watch(searchHistoryProvider),
                            onSelectQuery: (q) {
                              FocusManager.instance.primaryFocus?.unfocus();
                              _handleSearchSubmit(q);
                            },
                            onRemoveQuery: (q) =>
                                ref.read(searchHistoryProvider.notifier).remove(q),
                            onClearAll: () {
                              ref.read(searchHistoryProvider.notifier).clear();
                              feedNotifier.setShowHistoryPanel(false);
                            },
                            onCollapse: () {
                              FocusManager.instance.primaryFocus?.unfocus();
                              feedNotifier.setShowHistoryPanel(false);
                            },
                          ),
                        SizedBox(height: tokens.sm),
                        ZakoFilterBar(
                          hasActiveFilter: isUnlocked
                              ? feedState.hasNonDefaultFilter
                              : msnState!.hasNonDefaultFilter,
                          onToggleFilter: () => isUnlocked
                              ? _openFilterDialog(feedState)
                              : _openMsnFilterDialog(msnState!),
                          isSortActive: isUnlocked
                              ? feedState.hasNonDefaultSort
                              : msnState!.hasNonDefaultSort,
                          onToggleSort: () => isUnlocked
                              ? _openSortDialog(feedState)
                              : _openMsnSortDialog(msnState!),
                          isPaginatedLayout: isUnlocked
                              ? feedState.isPaginatedMode
                              : msnState!.isPaginatedMode,
                          onToggleLayout: isUnlocked
                              ? feedNotifier.toggleLayoutMode
                              : msnNotifier!.toggleLayoutMode,
                          categories: isUnlocked ? _kHomeCategories : kMsnCategories,
                          selectedCategory: isUnlocked
                              ? feedState.selectedCategory
                              : msnState!.selectedCategory,
                          onSelectCategory: isUnlocked
                              ? feedNotifier.selectCategory
                              : msnNotifier!.selectCategory,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
