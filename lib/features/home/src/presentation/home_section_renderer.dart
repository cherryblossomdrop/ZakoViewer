import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_video_card.dart';
import '../../../../shared/widgets/zako_video_cover.dart';
import 'home_action_helper.dart';

/// Callback when a user taps a video item inside a [HomeSection].
typedef HomeSectionVideoTap = void Function(
  VideoItem item,
  List<VideoItem> queueVideos,
);

/// Callback when a user opens the context menu on a video item.
typedef HomeSectionVideoContextMenu = void Function(
  VideoItem item,
  DownloadTask? completedTask,
  List<VideoItem> queueVideos,
  Offset? globalPosition,
);

/// Builds lazy Slivers for the v4.0.0 controlled Home section engine.
///
/// Supports `carousel`, `horizontal_rail` (with optional `moreQuery`), and
/// `grid`, honoring `MediaCardAspect` (`landscape` 16:9 / `portrait` 2:3) with
/// zero `BackdropFilter` inside scrolling cards.
List<Widget> buildHomeSectionSlivers({
  required BuildContext context,
  required List<HomeSection> sections,
  required BoxConstraints constraints,
  required double topOffset,
  required CompletedDownloadsIndex completedDownloads,
  DataSourceRegistry? dataSourceRegistry,
  required HomeSectionVideoTap onTapVideo,
  required HomeSectionVideoContextMenu onVideoContextMenu,
  required ValueChanged<FeedQuery> onOpenMore,
}) {
  final tokens = AppTokens.of(context);
  final layout = AppLayoutSpec.fromSize(constraints.biggest);
  final slivers = <Widget>[
    SliverToBoxAdapter(child: SizedBox(height: topOffset + tokens.md)),
  ];

  for (var i = 0; i < sections.length; i++) {
    final section = sections[i];
    if (section.items.isEmpty) continue;
    switch (section) {
      case HomeCarouselSection():
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.fromLTRB(tokens.md, 0, tokens.md, tokens.md),
            sliver: SliverToBoxAdapter(
              child: _HomeCarouselBlock(
                section: section,
                maxWidth: constraints.maxWidth - tokens.md * 2,
                completedDownloads: completedDownloads,
                onTapVideo: onTapVideo,
                onVideoContextMenu: onVideoContextMenu,
              ),
            ),
          ),
        );
      case HomeHorizontalRailSection():
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.only(bottom: tokens.md),
            sliver: SliverToBoxAdapter(
              child: _HomeHorizontalRailBlock(
                section: section,
                viewportWidth: constraints.maxWidth,
                completedDownloads: completedDownloads,
                dataSourceRegistry: dataSourceRegistry,
                onTapVideo: onTapVideo,
                onVideoContextMenu: onVideoContextMenu,
                onOpenMore: onOpenMore,
              ),
            ),
          ),
        );
      case HomeGridSection():
        if (section.title.isNotEmpty) {
          slivers.add(
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                tokens.md,
                0,
                tokens.md,
                tokens.compact,
              ),
              sliver: SliverToBoxAdapter(
                child: HomeSectionHeader(title: section.title),
              ),
            ),
          );
        }
        final isPortrait = section.cardAspect == MediaCardAspect.portrait;
        final minWidth = isPortrait
            ? tokens.gridMinItemWidth * 0.68
            : tokens.gridMinItemWidth;
        final crossAxisCount = layout.gridColumns(minItemWidth: minWidth);
        final horizontalPadding = tokens.md * 2;
        final spacingTotal = tokens.intermediate * (crossAxisCount - 1);
        final cardWidth = math.max(
          1.0,
          (constraints.maxWidth - horizontalPadding - spacingTotal) /
              crossAxisCount,
        );
        final aspectRatio = section.cardAspect.aspectRatio;
        final mainAxisExtent =
            (cardWidth / aspectRatio) + tokens.gridCardFooterExtent;
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.fromLTRB(tokens.md, 0, tokens.md, tokens.md),
            sliver: SliverGrid(
              delegate: SliverChildBuilderDelegate((_, index) {
                final item = section.items[index];
                final completedTask = completedDownloads[item.id];
                return ZakoVideoCard(
                  data: HomeFeedHelpers.toVideoCardData(
                    item,
                    completedTask != null,
                    completedTask: completedTask,
                    aspectRatioOverride: aspectRatio,
                    sourceName:
                        dataSourceRegistry?.displayNameForVideo(
                          sourceId: item.sourceId,
                          videoId: item.id,
                        ) ??
                        '',
                  ),
                  variant: ZakoVideoCardVariant.grid,
                  onTap: () => onTapVideo(item, section.items),
                  onContextMenu: (pos) => onVideoContextMenu(
                    item,
                    completedTask,
                    section.items,
                    pos,
                  ),
                );
              }, childCount: section.items.length),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                crossAxisSpacing: tokens.intermediate,
                mainAxisSpacing: tokens.intermediate,
                mainAxisExtent: mainAxisExtent,
              ),
            ),
          ),
        );
    }
  }
  return slivers;
}

/// Section title bar shared by Home sections and the section sub-view.
///
/// With [onOpenMore] it shows the ghost `更多 >` action; with [onExit] it
/// shows the identical ghost button as `< 返回` to leave the sub-view.
class HomeSectionHeader extends StatelessWidget {
  const HomeSectionHeader({
    super.key,
    required this.title,
    this.onOpenMore,
    this.onExit,
  });

  final String title;
  final VoidCallback? onOpenMore;
  final VoidCallback? onExit;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: tokens.headingWeight,
            ),
          ),
        ),
        if (onExit != null)
          ZakoButton(
            label: '返回',
            icon: icons.arrowBack,
            variant: ZakoButtonVariant.ghost,
            compact: true,
            onPressed: onExit,
          )
        else if (onOpenMore != null)
          ZakoButton(
            label: '更多',
            icon: icons.arrowForward,
            trailingIcon: true,
            variant: ZakoButtonVariant.ghost,
            compact: true,
            onPressed: onOpenMore,
          ),
      ],
    );
  }
}

class _HomeCarouselBlock extends StatefulWidget {
  const _HomeCarouselBlock({
    required this.section,
    required this.maxWidth,
    required this.completedDownloads,
    required this.onTapVideo,
    required this.onVideoContextMenu,
  });

  final HomeCarouselSection section;
  final double maxWidth;
  final CompletedDownloadsIndex completedDownloads;
  final HomeSectionVideoTap onTapVideo;
  final HomeSectionVideoContextMenu onVideoContextMenu;

  @override
  State<_HomeCarouselBlock> createState() => _HomeCarouselBlockState();
}

class _HomeCarouselBlockState extends State<_HomeCarouselBlock>
    with WidgetsBindingObserver {
  late final PageController _pageController = PageController(
    viewportFraction: widget.section.items.length > 1 ? 0.92 : 1.0,
  );
  Timer? _autoPlayTimer;
  int _activeIndex = 0;
  bool _isForeground = true;
  bool _isUserInteracting = false;

  bool get _canAutoPlay =>
      mounted &&
      _isForeground &&
      !_isUserInteracting &&
      widget.section.items.length > 1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _restartAutoPlay();
  }

  @override
  void didUpdateWidget(covariant _HomeCarouselBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.section.items.length != widget.section.items.length) {
      if (_activeIndex >= widget.section.items.length) _activeIndex = 0;
      _restartAutoPlay();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isForeground = state == AppLifecycleState.resumed;
    if (_isForeground) {
      _restartAutoPlay();
    } else {
      _autoPlayTimer?.cancel();
      _autoPlayTimer = null;
    }
  }

  void _restartAutoPlay() {
    _autoPlayTimer?.cancel();
    _autoPlayTimer = null;
    if (!_canAutoPlay) return;
    _autoPlayTimer = Timer.periodic(
      AppMotion.carouselAutoPlay,
      (_) => _advance(),
    );
  }

  void _advance() {
    if (!_canAutoPlay || !_pageController.hasClients) return;
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final next = (_activeIndex + 1) % widget.section.items.length;
    _pageController.animateToPage(
      next,
      duration: AppMotion.slow,
      curve: AppMotion.standard,
    );
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _isUserInteracting = true;
      _autoPlayTimer?.cancel();
      _autoPlayTimer = null;
    } else if (notification is ScrollEndNotification && _isUserInteracting) {
      _isUserInteracting = false;
      _restartAutoPlay();
    }
    return false;
  }

  @override
  void dispose() {
    _autoPlayTimer?.cancel();
    _autoPlayTimer = null;
    WidgetsBinding.instance.removeObserver(this);
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final items = widget.section.items;
    final height = (widget.maxWidth / 2.2).clamp(172.0, 268.0);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: height,
          child: NotificationListener<ScrollNotification>(
            onNotification: _onScrollNotification,
            child: PageView.builder(
              controller: _pageController,
              itemCount: items.length,
              onPageChanged: (index) => setState(() => _activeIndex = index),
              itemBuilder: (context, index) {
                final item = items[index];
                final completedTask = widget.completedDownloads[item.id];
                final subtitle = item.subtitle.trim();
                return Padding(
                  padding: EdgeInsets.only(
                    right: items.length > 1 ? tokens.sm : 0,
                  ),
                  child: ZakoCard(
                    onTap: () => widget.onTapVideo(item, items),
                    onContextMenu: (pos) => widget.onVideoContextMenu(
                      item,
                      completedTask,
                      items,
                      pos,
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(
                        math.max(
                          0.0,
                          tokens.cardRadius - tokens.cardBorderWidth,
                        ),
                      ),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ZakoVideoCover(
                            videoId: item.id,
                            sourceId: item.sourceId,
                            coverUrl: item.coverUrl,
                            coverHeaders: item.coverHeaders,
                            posterSeed: item.posterSeed,
                            duration: item.duration,
                            accessLockBadge: item.accessLock?.effectiveBadge,
                            badges: item.badges,
                          ),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    tokens.badgeBgColor.withValues(alpha: 0),
                                    tokens.badgeBgColor.withValues(alpha: 0.88),
                                  ],
                                ),
                              ),
                              child: Padding(
                                padding: EdgeInsets.fromLTRB(
                                  tokens.md,
                                  tokens.lg,
                                  tokens.md,
                                  tokens.sm,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      item.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            color: tokens.badgeFgColor,
                                            fontWeight: tokens.headingWeight,
                                          ),
                                    ),
                                    if (subtitle.isNotEmpty) ...[
                                      SizedBox(height: tokens.xxs),
                                      Text(
                                        subtitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: tokens.badgeFgColor
                                                  .withValues(alpha: 0.85),
                                            ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        if (items.length > 1) ...[
          SizedBox(height: tokens.xs),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < math.min(items.length, 10); i++)
                AnimatedContainer(
                  duration: AppMotion.fast,
                  margin: EdgeInsets.symmetric(horizontal: tokens.xxs),
                  width: i == _activeIndex ? tokens.md : tokens.xs,
                  height: tokens.xs * 0.75,
                  decoration: BoxDecoration(
                    color: i == _activeIndex
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(tokens.pillRadius),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _HomeHorizontalRailBlock extends StatelessWidget {
  const _HomeHorizontalRailBlock({
    required this.section,
    required this.viewportWidth,
    required this.completedDownloads,
    this.dataSourceRegistry,
    required this.onTapVideo,
    required this.onVideoContextMenu,
    required this.onOpenMore,
  });

  final HomeHorizontalRailSection section;
  final double viewportWidth;
  final CompletedDownloadsIndex completedDownloads;
  final DataSourceRegistry? dataSourceRegistry;
  final HomeSectionVideoTap onTapVideo;
  final HomeSectionVideoContextMenu onVideoContextMenu;
  final ValueChanged<FeedQuery> onOpenMore;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final isPortrait = section.cardAspect == MediaCardAspect.portrait;
    final cardWidth = AppLayoutSpec.railCardWidth(
      viewportWidth: viewportWidth,
      horizontalPadding: tokens.md,
      spacing: tokens.intermediate,
      visibleTarget: isPortrait
          ? tokens.railPortraitVisibleTarget
          : tokens.railLandscapeVisibleTarget,
      maxCardWidth: isPortrait
          ? tokens.railPortraitCardMaxWidth
          : tokens.railLandscapeCardMaxWidth,
    );
    final aspectRatio = section.cardAspect.aspectRatio;
    final cardHeight = (cardWidth / aspectRatio) + tokens.gridCardFooterExtent;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (section.title.isNotEmpty || section.moreQuery != null) ...[
          Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.md),
            child: HomeSectionHeader(
              title: section.title,
              onOpenMore: section.moreQuery == null
                  ? null
                  : () => onOpenMore(section.moreQuery!),
            ),
          ),
          SizedBox(height: tokens.compact),
        ],
        SizedBox(
          height: cardHeight,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: tokens.md),
            itemCount: section.items.length,
            separatorBuilder: (_, _) => SizedBox(width: tokens.intermediate),
            itemBuilder: (_, index) {
              final item = section.items[index];
              final completedTask = completedDownloads[item.id];
              return SizedBox(
                width: cardWidth,
                child: ZakoVideoCard(
                  data: HomeFeedHelpers.toVideoCardData(
                    item,
                    completedTask != null,
                    completedTask: completedTask,
                    aspectRatioOverride: aspectRatio,
                    sourceName:
                        dataSourceRegistry?.displayNameForVideo(
                          sourceId: item.sourceId,
                          videoId: item.id,
                        ) ??
                        '',
                  ),
                  variant: ZakoVideoCardVariant.grid,
                  onTap: () => onTapVideo(item, section.items),
                  onContextMenu: (pos) => onVideoContextMenu(
                    item,
                    completedTask,
                    section.items,
                    pos,
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
