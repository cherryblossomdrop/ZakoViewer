import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart'
    show dataSourceRegistryProvider;
import '../../../player/player_api.dart' show playerSessionProvider;
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_page_topbar.dart';
import '../application/video_detail_notifier.dart';
import 'detail_info_and_related.dart';
import 'detail_inline_player.dart';
import 'detail_section_renderer.dart';

/// Responsive video detail screen:
/// - `< 840dp`: inline 16:9 player scrolling naturally inside single-column scroll
/// - `>= 840dp`: 60% left column (player + info/actions) / 40% right column (comments + related)
class VideoDetailPage extends ConsumerStatefulWidget {
  const VideoDetailPage({
    super.key,
    required this.videoId,
    this.routeObserver,
  });

  final String videoId;
  final RouteObserver<PageRoute<dynamic>>? routeObserver;

  @override
  ConsumerState<VideoDetailPage> createState() => _VideoDetailPageState();
}

class _VideoDetailPageState extends ConsumerState<VideoDetailPage>
    with RouteAware {
  late final PlatformWindowBridge _windowBridge;
  late final ScreenOrientationCoordinator _orientationCoordinator;
  RouteObserver<PageRoute<dynamic>>? _routeObserver;
  PageRoute<dynamic>? _subscribedRoute;
  bool _hasInlinePlayer = false;

  @override
  void initState() {
    super.initState();
    _windowBridge = ref.read(windowBridgeProvider);
    _orientationCoordinator = ref.read(screenOrientationCoordinatorProvider);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncRouteSubscription();
  }

  @override
  void didUpdateWidget(covariant VideoDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.routeObserver != widget.routeObserver) {
      _syncRouteSubscription();
    }
  }

  void _syncRouteSubscription() {
    final route = ModalRoute.of(context);
    final observer = widget.routeObserver;
    if (observer == _routeObserver && route == _subscribedRoute) return;
    _routeObserver?.unsubscribe(this);
    _routeObserver = null;
    _subscribedRoute = null;
    if (observer != null && route is PageRoute<dynamic>) {
      _routeObserver = observer;
      _subscribedRoute = route;
      observer.subscribe(this, route);
    }
  }

  @override
  void didPushNext() {
    if (!_hasInlinePlayer) return;
    final args = PlayerSessionArgs(videoId: widget.videoId);
    ref
        .read(playerSessionProvider(args).notifier)
        .pauseForRouteCovered(fromHost: PlayerViewHost.inline);
  }

  @override
  void didPop() {
    if (!_hasInlinePlayer) return;
    final args = PlayerSessionArgs(videoId: widget.videoId);
    ref
        .read(playerSessionProvider(args).notifier)
        .stopForRoutePop(fromHost: PlayerViewHost.inline);
  }

  @override
  void dispose() {
    _routeObserver?.unsubscribe(this);
    _routeObserver = null;
    _subscribedRoute = null;
    if (_windowBridge.supportsScreenOrientation) {
      unawaited(_orientationCoordinator.resetToSystemDefault());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
    final (
      isLoadingDetail,
      detailError,
      sessionVideo,
      offlineNotice,
      offlineChallenge,
      hasOfflineRemoteFailure,
    ) = ref.watch(
      videoDetailSessionProvider(widget.videoId).select(
        (s) => (
          s.isLoadingDetail,
          s.detailError,
          s.resolvedVideo,
          s.offlineNotice,
          s.offlineChallenge,
          s.hasOfflineRemoteFailure,
        ),
      ),
    );
    final rawVideo = sessionVideo ?? ref.watch(videosByIdProvider)[widget.videoId];
    final hiddenBySfw = sfwOnly && (rawVideo?.isNsfw ?? false);
    final video = hiddenBySfw ? null : rawVideo;
    _hasInlinePlayer = video != null;

    if (video == null) {
      return Scaffold(
        backgroundColor: tokens.surfaceColor,
        appBar: const ZakoPageTopBar(title: '视频详情'),
        body: Center(
          child: !hiddenBySfw && isLoadingDetail
              ? const CircularProgressIndicator()
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      hiddenBySfw
                          ? '当前已开启仅 SFW 模式，该内容已隐藏'
                          : (detailError ?? '未找到对应视频 (${widget.videoId})'),
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (!hiddenBySfw && detailError != null) ...[
                      SizedBox(height: tokens.md),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (offlineChallenge != null) ...[
                            ZakoButton(
                              label: '手动验证',
                              variant: ZakoButtonVariant.tonal,
                              onPressed: () => verifyDetailWebChallenge(
                                context: context,
                                ref: ref,
                                challenge: offlineChallenge,
                                onVerified: () => ref
                                    .read(
                                      videoDetailSessionProvider(
                                        widget.videoId,
                                      ).notifier,
                                    )
                                    .refreshRemoteDetail(),
                              ),
                            ),
                            SizedBox(width: tokens.sm),
                          ],
                          ZakoButton(
                            label: '重新加载',
                            onPressed: () => ref
                                .read(
                                  videoDetailSessionProvider(
                                    widget.videoId,
                                  ).notifier,
                                )
                                .refreshRemoteDetail(),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
        ),
      );
    }

    final completedDownloads = ref.watch(completedDownloadsProvider);
    final dataSourceRegistry = ref.watch(dataSourceRegistryProvider);
    final sections = video.sections;

    return Scaffold(
      backgroundColor: tokens.surfaceColor,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final layout = AppLayoutSpec.fromSize(constraints.biggest);

            if (!layout.isSplitDetail) {
              final Widget playerSliverChild;
              if (layout.isShortViewport) {
                final maxPlayerHeight = math.min(
                  constraints.maxWidth / tokens.cardThumbAspectRatio,
                  constraints.maxHeight * 0.55,
                );
                playerSliverChild = SizedBox(
                  height: maxPlayerHeight,
                  child: ColoredBox(
                    color: tokens.badgeBgColor.withValues(alpha: 1.0),
                    child: Center(
                      child: DetailInlinePlayerSection(
                        video: video,
                        sessionVideoId: widget.videoId,
                      ),
                    ),
                  ),
                );
              } else {
                playerSliverChild = DetailInlinePlayerSection(
                  video: video,
                  sessionVideoId: widget.videoId,
                );
              }

              return CustomScrollView(
                scrollCacheExtent: ScrollCacheExtent.pixels(
                  tokens.scrollCacheExtent,
                ),
                slivers: [
                  SliverToBoxAdapter(child: playerSliverChild),
                  SliverToBoxAdapter(
                    child: DetailInfoAndActionsSection(
                      video: video,
                      sessionVideoId: widget.videoId,
                      offlineNotice: offlineNotice,
                      offlineChallenge: offlineChallenge,
                      hasOfflineRemoteFailure: hasOfflineRemoteFailure,
                    ),
                  ),
                  ...buildDetailSectionSlivers(
                    context: context,
                    ref: ref,
                    video: video,
                    sessionVideoId: widget.videoId,
                    sections: sections,
                    availableWidth: constraints.maxWidth,
                    completedDownloads: completedDownloads,
                    dataSourceRegistry: dataSourceRegistry,
                  ),
                  SliverPadding(padding: EdgeInsets.only(bottom: tokens.xl)),
                ],
              );
            }

            final leftSections = <DetailSection>[
              for (final s in sections)
                if (s is DetailMetricsSection ||
                    s is DetailTextSection ||
                    s is DetailChipsSection ||
                    s is DetailGallerySection)
                  s,
            ];
            final rightSections = <DetailSection>[
              for (final s in sections)
                if (s is DetailPlaylistSection ||
                    s is DetailCommentsSection ||
                    s is DetailMediaRailSection ||
                    s is DetailMediaGridSection)
                  s,
            ];

            final leftInfoScroll = CustomScrollView(
              scrollCacheExtent: ScrollCacheExtent.pixels(
                tokens.scrollCacheExtent,
              ),
              slivers: [
                SliverToBoxAdapter(
                  child: DetailInlinePlayerSection(
                    video: video,
                    sessionVideoId: widget.videoId,
                  ),
                ),
                SliverToBoxAdapter(
                  child: DetailInfoAndActionsSection(
                    video: video,
                    sessionVideoId: widget.videoId,
                    offlineNotice: offlineNotice,
                    offlineChallenge: offlineChallenge,
                    hasOfflineRemoteFailure: hasOfflineRemoteFailure,
                  ),
                ),
                ...buildDetailSectionSlivers(
                  context: context,
                  ref: ref,
                  video: video,
                  sessionVideoId: widget.videoId,
                  sections: leftSections,
                  availableWidth: constraints.maxWidth * 0.6,
                  completedDownloads: completedDownloads,
                  dataSourceRegistry: dataSourceRegistry,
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
                  child: leftInfoScroll,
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
                      ),
                      ...buildDetailSectionSlivers(
                        context: context,
                        ref: ref,
                        video: video,
                        sessionVideoId: widget.videoId,
                        sections: rightSections,
                        availableWidth: constraints.maxWidth * 0.4,
                        completedDownloads: completedDownloads,
                        dataSourceRegistry: dataSourceRegistry,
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
