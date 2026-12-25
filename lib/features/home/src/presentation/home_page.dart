import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/platform/platform_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_empty_state.dart';
import '../../../../shared/widgets/zako_filter_bar.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_pagination_bar.dart';
import '../../../../shared/widgets/zako_search_bar.dart';
import '../../../../shared/widgets/zako_shell_scaffold.dart';
import '../../../../shared/widgets/zako_style_selector_group.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../../../../shared/widgets/zako_video_card.dart';
import 'package:zako_viewer/features/news/news_api.dart';
import '../application/home_feed_notifier.dart';
import 'home_action_helper.dart';
import 'home_chrome_widgets.dart';
import 'home_section_renderer.dart';

const int _kPageSize = 6;

/// Full Home feed screen backed by [homeFeedProvider] state machine.
class HomePage extends ConsumerStatefulWidget {
  const HomePage({
    super.key,
    this.initialQuery = '',
    this.initialEntityKind = '',
    this.initialEntityValue = '',
    this.initialEntityLabel = '',
    this.initialEntityTitle = '',
  });

  final String initialQuery;
  final String initialEntityKind;
  final String initialEntityValue;
  final String initialEntityLabel;
  final String initialEntityTitle;

  VideoEntityFilter? get _resolvedEntityFilter {
    final kind = initialEntityKind.trim();
    final value = initialEntityValue.trim();
    if (kind.isEmpty || value.isEmpty) return null;
    return VideoEntityFilter(
      kind: kind,
      value: value,
      label: initialEntityLabel.trim(),
      title: initialEntityTitle.trim(),
    );
  }

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _headerKey = GlobalKey();
  double _headerHeight = 114.0;
  bool _headerScrolled = false;

  @override
  void initState() {
    super.initState();
    _syncInitialParams();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureHeader());
  }

  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget._resolvedEntityFilter != oldWidget._resolvedEntityFilter &&
        widget._resolvedEntityFilter != null) {
      _syncInitialParams();
    } else if (widget.initialQuery != oldWidget.initialQuery &&
        widget.initialQuery.isNotEmpty) {
      _syncInitialParams();
    }
  }

  void _syncInitialParams() {
    final entityFilter = widget._resolvedEntityFilter;
    if (entityFilter != null) {
      Future.microtask(() {
        if (!mounted) return;
        ref.read(homeFeedProvider.notifier).applyEntityFilter(entityFilter);
      });
      return;
    }
    if (widget.initialQuery.isEmpty) return;
    Future.microtask(() {
      if (!mounted) return;
      ref.read(homeFeedProvider.notifier).applyExternalQuery(widget.initialQuery);
      if (ref.read(activeContentSourceKindProvider) ==
          ActiveContentSourceKind.article) {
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
      case HomeSearchAction.navigateToVideo:
        if (outcome.targetVideoId != null) {
          ref.read(playbackQueueProvider.notifier).clear();
          context.push('/video/${outcome.targetVideoId}');
        }
      case HomeSearchAction.invalidShareCipher:
        ZakoToast.show(context, '无效分享暗号');
      case HomeSearchAction.appliedSearch:
        break;
    }
  }

  void _openVideoDetail(VideoItem item, List<VideoItem> queueVideos) {
    final completed = ref.read(completedDownloadsProvider);
    ref.read(playbackQueueProvider.notifier).setVideoIds(
      'home',
      queueVideos.map((v) => v.id),
      completedDownloads: completed,
    );
    ref.read(watchHistoryStoreProvider.notifier).recordWatch(item);
    context.push('/video/${item.id}');
  }

  void _exitHomeSection() {
    // Jump before restoring the sections snapshot so the scroll
    // notification cannot trigger load-more against the restored
    // trailing-grid `hasMore` state. The post-frame jump in `build`
    // then defeats any PageStorage-restored section offset.
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    ref.read(homeFeedProvider.notifier).exitHomeSection();
  }

  void _jumpToPage(int target, int totalPages, {int direction = 1}) {
    ref
        .read(homeFeedProvider.notifier)
        .goToPage(target, totalPages: totalPages, direction: direction);
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  Future<void> _openJumpDialog(int currentPage, int totalPages) async {
    final target = await showZakoJumpPageDialog(
      context: context,
      currentPage: currentPage,
      totalPages: totalPages,
    );
    if (target != null && mounted) {
      _jumpToPage(
        target,
        totalPages,
        direction: target < currentPage ? -1 : 1,
      );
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
        loadingMessage: feedState.loadingHint,
        onRetry: () => ref.read(homeFeedProvider.notifier).retry(),
        onVerifyChallenge: () =>
            HomeFeedHelpers.handleVerifyChallenge(context, ref, feedState),
      ),
    );
  }

  Widget _buildEmptyHint(BuildContext context, HomeFeedState feedState) {
    return HomeFeedStatusPlaceholder(
      status: HomeFeedStatus.ready,
      searchQuery: feedState.searchQuery,
      canContinueProbeForward: feedState.canContinueProbeForward,
      probeLastPage: feedState.probeLastPage,
      onContinueProbeForward: () =>
          ref.read(homeFeedProvider.notifier).continueForwardProbe(),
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
            topOffset: _headerHeight,
            completedDownloads: completedDownloads,
            onTapVideo: _openVideoDetail,
            onVideoContextMenu: (item, completedTask, queueVideos, pos) =>
                HomeFeedHelpers.openVideoMenu(
                  context: context,
                  ref: ref,
                  item: item,
                  completedTask: completedTask,
                  onOpenDetail: () => _openVideoDetail(item, queueVideos),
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
              if (_scrollController.hasClients) _scrollController.jumpTo(0);
              ref
                  .read(homeFeedProvider.notifier)
                  .applyFeedQuery(query, sectionTitle: sectionTitle);
            },
          );
          return CustomScrollView(
            key: const PageStorageKey<String>('home_sections_feed'),
            controller: _scrollController,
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
              _buildEmptyHint(context, feedState),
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
                        child: _buildEmptyHint(context, feedState),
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
                            ),
                            variant: ZakoVideoCardVariant.grid,
                            onTap: () => _openVideoDetail(item, displayVideos),
                            onContextMenu: (pos) => HomeFeedHelpers.openVideoMenu(
                              context: context,
                              ref: ref,
                              item: item,
                              completedTask: completedTask,
                              onOpenDetail: () => _openVideoDetail(item, displayVideos),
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
                        _jumpToPage(safePage - 1, totalPages, direction: -1),
                    onNextPage: () =>
                        _jumpToPage(safePage + 1, totalPages, direction: 1),
                    onOpenJumpDialog: () => _openJumpDialog(safePage, totalPages),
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

  Widget _buildNoActiveSourceBody(BuildContext context, double bottomInset) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    return Padding(
      padding: EdgeInsets.only(
        top: _headerHeight + tokens.md,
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

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    ref.listen<int>(homeFeedProvider.select((s) => s.skipNoticeSeq), (prev, next) {
      if (prev != next) {
        final notice = ref.read(homeFeedProvider).skipNoticeMessage;
        if (notice != null && notice.isNotEmpty && mounted) {
          ZakoToast.show(context, notice);
        }
      }
    });
    // Every sub-view exit path (返回 / system back / Esc / default
    // category) clears the active section title. Once the restored
    // sections have rebuilt, re-measure the shrunken chrome header and
    // jump to the top so a PageStorage-restored offset or the taller
    // sub-view header cannot leave the trailing sections below the fold.
    ref.listen<String?>(
      homeFeedProvider.select((s) => s.activeSectionTitle),
      (prev, next) {
        if (prev == null || next != null) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _measureHeader();
          if (_scrollController.hasClients) _scrollController.jumpTo(0);
        });
      },
    );
    final contentKind = ref.watch(activeContentSourceKindProvider);
    final isVideoMode = contentKind == ActiveContentSourceKind.video;
    final isArticleMode = contentKind == ActiveContentSourceKind.article;
    final feedState = ref.watch(homeFeedProvider);
    final filterCatalog = isVideoMode
        ? ref.watch(activeSourceFilterCatalogProvider)
        : null;
    final msnState = isArticleMode ? ref.watch(msnNewsProvider) : null;
    final feedNotifier = ref.read(homeFeedProvider.notifier);
    final msnNotifier = isArticleMode ? ref.read(msnNewsProvider.notifier) : null;
    final usesCustomTitleBar = ref.watch(
      windowBridgeProvider.select((b) => b.usesCustomTitleBar),
    );
    final hasSearchHistory = ref.watch(
      searchHistoryProvider.select((h) => h.isNotEmpty),
    );
    final bottomInset = ZakoShellInsets.bottomOf(context);
    final showScrolledBar = _headerScrolled || feedState.showHistoryPanel;
    final hasActiveHomeSubView =
        isVideoMode && feedState.hasActiveHomeSubView;
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureHeader());

    final page = ZakoScrollUnfocusScope(
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if ((notification is ScrollUpdateNotification ||
                  notification is ScrollEndNotification ||
                  notification is ScrollMetricsNotification) &&
              notification.depth == 0 &&
              notification.metrics.axis == Axis.vertical) {
            final nextScrolled = notification.metrics.extentBefore > 0.5;
            if (nextScrolled != _headerScrolled && mounted) {
              setState(() => _headerScrolled = nextScrolled);
            }
          }
          if (notification is UserScrollNotification &&
              notification.direction != ScrollDirection.idle &&
              notification.context?.findAncestorWidgetOfExactType<EditableText>() ==
                  null &&
              ref.read(homeFeedProvider).showHistoryPanel) {
            feedNotifier.setShowHistoryPanel(false);
          }
          if (isVideoMode &&
              (!feedState.isPaginatedMode || feedState.isShowingHomeSections) &&
              notification.metrics.maxScrollExtent > 0 &&
              notification.metrics.pixels >=
                  notification.metrics.maxScrollExtent - 320) {
            unawaited(feedNotifier.loadMore());
          }
          return false;
        },
        child: Stack(
          children: [
            Positioned.fill(
              child: switch (contentKind) {
                ActiveContentSourceKind.video =>
                  _buildStatusBody(context, feedState, bottomInset),
                ActiveContentSourceKind.article => MsnNewsHomeBody(
                  scrollController: _scrollController,
                  topOffset: _headerHeight,
                  bottomInset: bottomInset,
                ),
                ActiveContentSourceKind.none =>
                  _buildNoActiveSourceBody(context, bottomInset),
              },
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ZakoChromeBarSurface(
                key: _headerKey,
                showBottomBorder: !tokens.isFluent || showScrolledBar,
                enableBlur: false,
                colorOverride: tokens.isFluent
                    ? (showScrolledBar
                        ? tokens.chromeBarColor
                        : tokens.transparent)
                    : tokens.surfaceColor,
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
                                  value: isArticleMode
                                      ? msnState!.searchQuery
                                      : feedState.searchQuery,
                                  placeholder: '',
                                  onChanged: (q) {
                                    feedNotifier.setSearchQuery(q);
                                    if (isArticleMode) msnNotifier!.setSearchQuery(q);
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
                        if (contentKind != ActiveContentSourceKind.none) ...[
                          SizedBox(height: tokens.sm),
                          ZakoFilterBar(
                            hasActiveFilter: isVideoMode
                                ? feedState.hasActiveFilter(
                                    supportsTimeRangeFilter:
                                        filterCatalog!.supportsTimeRangeFilter,
                                  )
                                : msnState!.hasNonDefaultFilter,
                            activeFilterCount: isVideoMode
                                ? feedState.activeFilterCountFor(filterCatalog!)
                                : 0,
                            onToggleFilter: () => isVideoMode
                                ? HomeFeedHelpers.openFilterDialog(
                                    context,
                                    ref,
                                    feedState,
                                    filterCatalog!,
                                  )
                                : HomeFeedHelpers.openMsnFilterDialog(
                                    context,
                                    ref,
                                    msnState!,
                                  ),
                            isSortActive: isVideoMode
                                ? feedState.hasNonDefaultSort
                                : msnState!.hasNonDefaultSort,
                            onToggleSort: () => isVideoMode
                                ? HomeFeedHelpers.openSortDialog(
                                    context,
                                    ref,
                                    feedState,
                                  )
                                : HomeFeedHelpers.openMsnSortDialog(
                                    context,
                                    ref,
                                    msnState!,
                                  ),
                            isPaginatedLayout: isVideoMode
                                ? feedState.isPaginatedMode
                                : msnState!.isPaginatedMode,
                            onToggleLayout: isVideoMode
                                ? feedNotifier.toggleLayoutMode
                                : msnNotifier!.toggleLayoutMode,
                            categories: isVideoMode
                                ? [
                                    for (final c in filterCatalog!.categories)
                                      c.label,
                                  ]
                                : msnState!.availableCategories,
                            selectedCategory: isVideoMode
                                ? feedState.selectedCategory
                                : msnState!.selectedCategory,
                            onSelectCategory: isVideoMode
                                ? feedNotifier.selectCategory
                                : msnNotifier!.selectCategory,
                          ),
                          if (isVideoMode && feedState.entityFilter != null)
                            HomeEntityFilterBanner(
                              filter: feedState.entityFilter!,
                              onClear: () {
                                feedNotifier.clearEntityFilter();
                                GoRouter.maybeOf(context)?.go('/home');
                              },
                            ),
                          if (isVideoMode &&
                              feedState.activeSectionTitle != null) ...[
                            SizedBox(height: tokens.xs),
                            HomeSectionHeader(
                              title: feedState.activeSectionTitle!,
                              onExit: _exitHomeSection,
                            ),
                          ],
                        ],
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

    // Inside a section sub-view, system back / edge swipe and desktop Esc
    // exit the sub-view instead of popping (or exiting) the app.
    return PopScope(
      canPop: !hasActiveHomeSubView,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop && hasActiveHomeSubView) _exitHomeSection();
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: (node, event) {
          if (hasActiveHomeSubView &&
              event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            _exitHomeSection();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: page,
      ),
    );
  }
}
