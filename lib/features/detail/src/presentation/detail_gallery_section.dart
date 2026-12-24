import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_video_cover.dart';

/// Lazy horizontal preview thumbnail strip shown on the video detail page.
/// Reuses [ZakoVideoCover] and [CoverCacheManager] without any `BackdropFilter`.
class DetailGalleryStrip extends StatelessWidget {
  const DetailGalleryStrip({
    super.key,
    required this.galleryUrls,
    required this.sourceId,
    this.coverHeaders = const {},
    this.title = '预览图集',
  });

  final List<String> galleryUrls;
  final String sourceId;
  final Map<String, String> coverHeaders;
  final String title;

  @override
  Widget build(BuildContext context) {
    if (galleryUrls.isEmpty) return const SizedBox.shrink();
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final thumbHeight = tokens.compactThumbHeight;
    final thumbWidth = thumbHeight * tokens.cardThumbAspectRatio;

    return SizedBox(
      width: double.infinity,
      child: ZakoGlassSurface(
        padding: EdgeInsets.all(tokens.md),
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  title.trim().isNotEmpty ? title.trim() : '预览图集',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: tokens.headingWeight,
                  ),
                ),
                SizedBox(width: tokens.xs),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: tokens.controlFillColor,
                    borderRadius: BorderRadius.circular(tokens.pillRadius),
                  ),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.sm,
                      vertical: tokens.xxs,
                    ),
                    child: Text(
                      '${galleryUrls.length}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(height: tokens.sm),
            SizedBox(
              height: thumbHeight,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                scrollCacheExtent: ScrollCacheExtent.pixels(
                  tokens.scrollCacheExtent,
                ),
                itemCount: galleryUrls.length,
                separatorBuilder: (_, _) => SizedBox(width: tokens.sm),
                itemBuilder: (context, index) {
                  final url = galleryUrls[index];
                  return SizedBox(
                    width: thumbWidth,
                    height: thumbHeight,
                    child: ZakoCard(
                      padding: EdgeInsets.zero,
                      borderRadius:
                          BorderRadius.circular(tokens.cardInnerRadius),
                      onTap: () => showDetailGalleryViewer(
                        context: context,
                        galleryUrls: galleryUrls,
                        initialIndex: index,
                        sourceId: sourceId,
                        coverHeaders: coverHeaders,
                      ),
                      child: ClipRRect(
                        borderRadius:
                            BorderRadius.circular(tokens.cardInnerRadius),
                        child: ZakoVideoCover(
                          videoId: CoverCacheManager.galleryCacheKey(url),
                          sourceId: sourceId,
                          coverUrl: url,
                          coverHeaders: coverHeaders,
                          posterSeed: index,
                          showScrimAndBadges: false,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens a lightweight fullscreen swipe/zoom viewer for detail gallery images.
Future<void> showDetailGalleryViewer({
  required BuildContext context,
  required List<String> galleryUrls,
  required int initialIndex,
  required String sourceId,
  Map<String, String> coverHeaders = const {},
}) {
  if (galleryUrls.isEmpty) return Future<void>.value();
  final safeIndex = initialIndex.clamp(0, galleryUrls.length - 1);
  return showDialog<void>(
    context: context,
    useSafeArea: false,
    barrierColor: AppTokens.of(context).overlayScrimColor,
    builder: (_) => _DetailGalleryViewerDialog(
      galleryUrls: galleryUrls,
      initialIndex: safeIndex,
      sourceId: sourceId,
      coverHeaders: coverHeaders,
    ),
  );
}

class _DetailGalleryViewerDialog extends StatefulWidget {
  const _DetailGalleryViewerDialog({
    required this.galleryUrls,
    required this.initialIndex,
    required this.sourceId,
    required this.coverHeaders,
  });

  final List<String> galleryUrls;
  final int initialIndex;
  final String sourceId;
  final Map<String, String> coverHeaders;

  @override
  State<_DetailGalleryViewerDialog> createState() =>
      _DetailGalleryViewerDialogState();
}

class _DetailGalleryViewerDialogState
    extends State<_DetailGalleryViewerDialog> {
  late final PageController _pageController = PageController(
    initialPage: widget.initialIndex,
  );
  late int _currentIndex = widget.initialIndex;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _stepPage(int delta) {
    final target = _currentIndex + delta;
    if (target < 0 || target >= widget.galleryUrls.length) return;
    _pageController.animateToPage(
      target,
      duration: AppMotion.fast,
      curve: AppMotion.standard,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final total = widget.galleryUrls.length;
    final canPrev = _currentIndex > 0;
    final canNext = _currentIndex < total - 1;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _stepPage(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _stepPage(1),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: tokens.badgeBgColor.withValues(alpha: 0.94),
          body: Stack(
            children: [
              Positioned.fill(
                child: PageView.builder(
                  controller: _pageController,
                  itemCount: total,
                  onPageChanged: (index) =>
                      setState(() => _currentIndex = index),
                  itemBuilder: (context, index) {
                    final url = widget.galleryUrls[index];
                    return _ZoomableGallerySlide(
                      url: url,
                      index: index,
                      sourceId: widget.sourceId,
                      coverHeaders: widget.coverHeaders,
                    );
                  },
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.md,
                      vertical: tokens.sm,
                    ),
                    child: Row(
                      children: [
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: tokens.badgeBgColor,
                            borderRadius:
                                BorderRadius.circular(tokens.pillRadius),
                          ),
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: tokens.md,
                              vertical: tokens.xs,
                            ),
                            child: Text(
                              '${_currentIndex + 1} / $total',
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: tokens.badgeFgColor,
                                fontWeight: tokens.headingWeight,
                              ),
                            ),
                          ),
                        ),
                        const Spacer(),
                        ZakoIconButton(
                          icon: icons.close,
                          tooltip: '关闭预览',
                          tonal: true,
                          onPressed: () => Navigator.of(context).maybePop(),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (total > 1) ...[
                Positioned(
                  left: tokens.md,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: ZakoIconButton(
                      icon: icons.arrowBack,
                      tooltip: '上一张',
                      tonal: true,
                      onPressed: canPrev ? () => _stepPage(-1) : null,
                    ),
                  ),
                ),
                Positioned(
                  right: tokens.md,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: ZakoIconButton(
                      icon: icons.arrowForward,
                      tooltip: '下一张',
                      tonal: true,
                      onPressed: canNext ? () => _stepPage(1) : null,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ZoomableGallerySlide extends StatefulWidget {
  const _ZoomableGallerySlide({
    required this.url,
    required this.index,
    required this.sourceId,
    required this.coverHeaders,
  });

  final String url;
  final int index;
  final String sourceId;
  final Map<String, String> coverHeaders;

  @override
  State<_ZoomableGallerySlide> createState() => _ZoomableGallerySlideState();
}

class _ZoomableGallerySlideState extends State<_ZoomableGallerySlide> {
  final TransformationController _transform = TransformationController();

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _toggleDoubleTapZoom() {
    final zoomed = _transform.value.getMaxScaleOnAxis() > 1.05;
    _transform.value = zoomed
        ? Matrix4.identity()
        : (Matrix4.identity()..scaleByDouble(2.0, 2.0, 1.0, 1.0));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    return GestureDetector(
      onDoubleTap: _toggleDoubleTapZoom,
      child: InteractiveViewer(
        transformationController: _transform,
        minScale: 1.0,
        maxScale: 4.0,
        child: Center(
          child: Padding(
            padding: EdgeInsets.all(tokens.md),
            child: AspectRatio(
              aspectRatio: tokens.cardThumbAspectRatio,
              child: ZakoVideoCover(
                videoId: CoverCacheManager.galleryCacheKey(widget.url),
                sourceId: widget.sourceId,
                coverUrl: widget.url,
                coverHeaders: widget.coverHeaders,
                posterSeed: widget.index,
                fit: BoxFit.contain,
                showScrimAndBadges: false,
                respectCoverBlur: false,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
