import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_toast.dart';
import '../../../../shared/widgets/zako_video_card.dart';
import 'detail_comments_section.dart' as comments_ui;
import 'detail_gallery_section.dart';
import 'detail_playlist_section.dart' as playlist_ui;

/// Builds lazy Slivers for the v4.0.0 Detail page controlled section engine.
///
/// Renders plugin-ordered [DetailSection] blocks: `metrics`, `text`, `chips`,
/// `playlist`, `gallery`, `media_rail`, `media_grid`, and `comments`.
List<Widget> buildDetailSectionSlivers({
  required BuildContext context,
  required WidgetRef ref,
  required VideoItem video,
  required String sessionVideoId,
  required List<DetailSection> sections,
  required double availableWidth,
  required CompletedDownloadsIndex completedDownloads,
  DataSourceRegistry? dataSourceRegistry,
}) {
  final tokens = AppTokens.of(context);
  final slivers = <Widget>[];

  for (final section in sections) {
    switch (section) {
      case DetailMetricsSection():
        if (section.items.isEmpty) continue;
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.fromLTRB(tokens.lg, 0, tokens.lg, tokens.md),
            sliver: SliverToBoxAdapter(
              child: _DetailMetricsCard(section: section, sourceId: video.sourceId),
            ),
          ),
        );
      case DetailTextSection():
        if (section.content.trim().isEmpty) continue;
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.fromLTRB(tokens.lg, 0, tokens.lg, tokens.md),
            sliver: SliverToBoxAdapter(
              child: _DetailTextCard(section: section),
            ),
          ),
        );
      case DetailChipsSection():
        if (section.items.isEmpty) continue;
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.fromLTRB(tokens.lg, 0, tokens.lg, tokens.md),
            sliver: SliverToBoxAdapter(
              child: _DetailChipsCard(section: section, sourceId: video.sourceId),
            ),
          ),
        );
      case DetailPlaylistSection():
        if (!section.playlist.hasMultiple) continue;
        slivers.add(
          SliverToBoxAdapter(
            child: playlist_ui.DetailPlaylistSection(
              video: video,
              sessionVideoId: sessionVideoId,
              playlist: section.playlist,
            ),
          ),
        );
      case DetailGallerySection():
        if (section.items.isEmpty) continue;
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.fromLTRB(tokens.lg, 0, tokens.lg, tokens.md),
            sliver: SliverToBoxAdapter(
              child: DetailGalleryStrip(
                galleryUrls: [for (final item in section.items) item.url],
                sourceId: video.sourceId,
                coverHeaders: video.coverHeaders,
                title: section.title,
              ),
            ),
          ),
        );
      case DetailMediaRailSection():
        if (section.items.isEmpty) continue;
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.only(bottom: tokens.md),
            sliver: SliverToBoxAdapter(
              child: _DetailMediaRailBlock(
                section: section,
                completedDownloads: completedDownloads,
                dataSourceRegistry: dataSourceRegistry,
                onTapItem: (item) => _openRelatedVideo(
                  context,
                  ref,
                  item,
                  section.items,
                ),
              ),
            ),
          ),
        );
      case DetailMediaGridSection():
        if (section.items.isEmpty) continue;
        if (section.title.isNotEmpty) {
          slivers.add(
            SliverPadding(
              padding: EdgeInsets.fromLTRB(tokens.lg, tokens.xs, tokens.lg, tokens.sm),
              sliver: SliverToBoxAdapter(
                child: Text(
                  section.title,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: tokens.headingWeight,
                  ),
                ),
              ),
            ),
          );
        }
        final isPortrait = section.cardAspect == MediaCardAspect.portrait;
        final minWidth = isPortrait
            ? tokens.gridMinItemWidth * 0.68
            : tokens.gridMinItemWidth;
        final usableWidth = math.max(1.0, availableWidth - tokens.lg * 2);
        final crossAxisCount = math.max(2, (usableWidth / minWidth).floor());
        final spacingTotal = tokens.intermediate * (crossAxisCount - 1);
        final cardWidth = math.max(
          1.0,
          (usableWidth - spacingTotal) / crossAxisCount,
        );
        final aspectRatio = section.cardAspect.aspectRatio;
        final mainAxisExtent =
            (cardWidth / aspectRatio) + tokens.gridCardFooterExtent;
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.fromLTRB(tokens.lg, 0, tokens.lg, tokens.md),
            sliver: SliverGrid(
              delegate: SliverChildBuilderDelegate(
                (_, index) {
                  final item = section.items[index];
                  final completedTask = completedDownloads[item.id];
                  return ZakoVideoCard(
                    data: _toCardData(
                      item,
                      completedTask,
                      aspectRatioOverride: aspectRatio,
                      sourceName:
                          dataSourceRegistry?.displayNameForVideo(
                            sourceId: item.sourceId,
                            videoId: item.id,
                          ) ??
                          '',
                    ),
                    variant: ZakoVideoCardVariant.grid,
                    onTap: () => _openRelatedVideo(
                      context,
                      ref,
                      item,
                      section.items,
                    ),
                  );
                },
                childCount: section.items.length,
              ),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                crossAxisSpacing: tokens.intermediate,
                mainAxisSpacing: tokens.intermediate,
                mainAxisExtent: mainAxisExtent,
              ),
            ),
          ),
        );
      case DetailCommentsSection():
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.only(bottom: tokens.md),
            sliver: SliverToBoxAdapter(
              child: comments_ui.DetailCommentsSection(
                videoId: sessionVideoId,
                video: video,
                title: section.title,
                initialCount: section.totalCount,
              ),
            ),
          ),
        );
    }
  }
  return slivers;
}

/// Pushes entity aggregation above the detail route (never `go`), carrying
/// the detail video's [sourceId] so the aggregation queries that source
/// even when Home currently shows another one. System back / edge swipe
/// therefore returns to this detail page instead of exiting the app.
void _openEntityAggregation(
  BuildContext context,
  VideoEntityFilter filter,
  String sourceId,
) {
  final params = <String, String>{
    'entityKind': filter.kind,
    'entityValue': filter.value,
    'entityLabel': filter.label,
    if (filter.title.trim().isNotEmpty) 'entityTitle': filter.title.trim(),
    if (sourceId.trim().isNotEmpty) 'entitySourceId': sourceId.trim(),
  };
  context.push('/entity?${Uri(queryParameters: params).query}');
}

Future<void> _copyChipText(BuildContext context, String text) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) ZakoToast.show(context, '已复制 $text');
}

void _openRelatedVideo(
  BuildContext context,
  WidgetRef ref,
  VideoItem item,
  List<VideoItem> siblings,
) {
  final completed = ref.read(completedDownloadsProvider);
  ref.read(playbackQueueProvider.notifier).setVideoIds(
    'detail_related',
    siblings.map((v) => v.id),
    completedDownloads: completed,
  );
  if (!ref.read(settingsProvider).incognitoMode) {
    ref.read(watchHistoryStoreProvider.notifier).recordWatch(item);
  }
  context.pushReplacement('/video/${item.id}');
}

ZakoVideoCardData _toCardData(
  VideoItem item,
  DownloadTask? completedTask, {
  double? aspectRatioOverride,
  String sourceName = '',
}) {
  final parts = item.publishDate.split('-');
  final shortDate =
      parts.length == 3 ? '${parts[1]}-${parts[2]}' : item.publishDate;
  return ZakoVideoCardData(
    id: item.id,
    title: item.title,
    subtitle: VideoMetadataResolver.sanitizeSubtitle(item.subtitle),
    badges: item.badges,
    accessLockBadge: item.accessLock?.effectiveBadge,
    aspectRatioOverride: aspectRatioOverride,
    dateLabel: shortDate,
    duration: item.duration,
    isLocalCached: completedTask != null,
    posterSeed: item.posterSeed,
    coverUrl: item.coverUrl,
    sourceId: item.sourceId,
    sourceName: sourceName,
    coverHeaders: item.coverHeaders,
  );
}

class _DetailMetricsCard extends StatelessWidget {
  const _DetailMetricsCard({required this.section, required this.sourceId});

  final DetailMetricsSection section;
  final String sourceId;

  IconData? _resolveIcon(AppIconSet icons, String name) {
    return switch (name.trim().toLowerCase()) {
      'like' || 'thumb_up' || 'rating' => icons.favorites,
      'view' || 'views' || 'play' => icons.play,
      'code' || 'id' || 'copy' => icons.copy,
      'date' || 'time' || 'calendar' => icons.history,
      'info' => icons.info,
      _ => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);

    return SizedBox(
      width: double.infinity,
      child: ZakoGlassSurface(
        padding: EdgeInsets.all(tokens.md),
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        child: Wrap(
          spacing: tokens.sm,
          runSpacing: tokens.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final item in section.items)
              Builder(
                builder: (context) {
                  final entity = item.entityFilter;
                  return ZakoChip(
                    avatarIcon: _resolveIcon(icons, item.icon),
                    // Person entities show the name only: a generic role
                    // label must not misstate who this person is.
                    label: entity != null
                        ? item.value.trim()
                        : item.label.trim().isNotEmpty
                        ? '${item.label.trim()} ${item.value}'
                        : item.value,
                    onTap: entity != null
                        ? () => _openEntityAggregation(context, entity, sourceId)
                        : () => _copyChipText(context, item.value),
                    onContextMenu: (_) => _copyChipText(context, item.value),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}

class _DetailTextCard extends StatefulWidget {
  const _DetailTextCard({required this.section});

  final DetailTextSection section;

  @override
  State<_DetailTextCard> createState() => _DetailTextCardState();
}

class _DetailTextCardState extends State<_DetailTextCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final text = widget.section.content.trim();
    const collapsedLines = 3;
    final isLong = text.length > 120 || '\n'.allMatches(text).length >= collapsedLines;

    return SizedBox(
      width: double.infinity,
      child: ZakoGlassSurface(
        padding: EdgeInsets.all(tokens.md),
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.section.title.trim().isNotEmpty) ...[
              Text(
                widget.section.title.trim(),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: tokens.headingWeight,
                ),
              ),
              SizedBox(height: tokens.xs),
            ],
            Text(
              text,
              maxLines: _expanded ? null : collapsedLines,
              overflow: _expanded ? TextOverflow.visible : TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.5,
              ),
            ),
            if (isLong) ...[
              SizedBox(height: tokens.xs),
              ZakoButton(
                label: _expanded ? '收起简介' : '展开全部',
                variant: ZakoButtonVariant.ghost,
                compact: true,
                onPressed: () => setState(() => _expanded = !_expanded),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DetailChipsCard extends StatelessWidget {
  const _DetailChipsCard({required this.section, required this.sourceId});

  final DetailChipsSection section;
  final String sourceId;

  void _openChip(BuildContext context, DetailChipItem chip) {
    _openEntityAggregation(
      context,
      chip.entityFilter(sectionTitle: section.title),
      sourceId,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);

    return SizedBox(
      width: double.infinity,
      child: ZakoGlassSurface(
        padding: EdgeInsets.all(tokens.md),
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (section.title.trim().isNotEmpty) ...[
              Text(
                section.title.trim(),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: tokens.headingWeight,
                ),
              ),
              SizedBox(height: tokens.sm),
            ],
            Wrap(
              spacing: tokens.xs,
              runSpacing: tokens.xs,
              children: [
                for (final chip in section.items)
                  ZakoChip(
                    label: chip.label,
                    onTap: () => _openChip(context, chip),
                    onContextMenu: (_) => _copyChipText(context, chip.label),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailMediaRailBlock extends StatelessWidget {
  const _DetailMediaRailBlock({
    required this.section,
    required this.completedDownloads,
    this.dataSourceRegistry,
    required this.onTapItem,
  });

  final DetailMediaRailSection section;
  final CompletedDownloadsIndex completedDownloads;
  final DataSourceRegistry? dataSourceRegistry;
  final ValueChanged<VideoItem> onTapItem;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final isPortrait = section.cardAspect == MediaCardAspect.portrait;
    final cardWidth = isPortrait ? 136.0 : 210.0;
    final aspectRatio = section.cardAspect.aspectRatio;
    final cardHeight = (cardWidth / aspectRatio) + tokens.gridCardFooterExtent;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (section.title.trim().isNotEmpty) ...[
          Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.lg),
            child: Text(
              section.title.trim(),
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: tokens.headingWeight,
              ),
            ),
          ),
          SizedBox(height: tokens.sm),
        ],
        SizedBox(
          height: cardHeight,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: tokens.lg),
            itemCount: section.items.length,
            separatorBuilder: (_, _) => SizedBox(width: tokens.intermediate),
            itemBuilder: (_, index) {
              final item = section.items[index];
              final completedTask = completedDownloads[item.id];
              return SizedBox(
                width: cardWidth,
                child: ZakoVideoCard(
                  data: _toCardData(
                    item,
                    completedTask,
                    aspectRatioOverride: aspectRatio,
                    sourceName:
                        dataSourceRegistry?.displayNameForVideo(
                          sourceId: item.sourceId,
                          videoId: item.id,
                        ) ??
                        '',
                  ),
                  variant: ZakoVideoCardVariant.grid,
                  onTap: () => onTapItem(item),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
