import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_card.dart';
import 'zako_video_cover.dart';

enum ZakoVideoCardVariant { grid, list }

/// Page-level trimming configuration for horizontal list [ZakoVideoCard] items.
@immutable
class ZakoVideoCardListConfig {
  const ZakoVideoCardListConfig({
    this.showDownloadedTag = true,
    this.showAuthor = true,
    this.showViews = true,
    this.showSize = true,
    this.titleMaxLines = 2,
    this.metaMaxLines = 2,
  });

  final bool showDownloadedTag;
  final bool showAuthor;
  final bool showViews;
  final bool showSize;
  final int titleMaxLines;
  final int metaMaxLines;
}

/// Immutable presentation payload for [ZakoVideoCard].
@immutable
class ZakoVideoCardData {
  const ZakoVideoCardData({
    required this.id,
    required this.title,
    this.subtitle = '',
    this.badges = const [],
    this.accessLockBadge,
    this.aspectRatioOverride,
    this.author = '',
    this.viewsLabel = '',
    this.dateLabel = '',
    this.duration = '',
    this.sizeLabel = '',
    this.category = '',
    this.isLocalCached = false,
    this.posterSeed = 0,
    this.coverUrl = '',
    this.sourceId = '',
    this.sourceName = '',
    this.coverHeaders = const {},
    this.localCoverPath = '',
    this.extraMetaSegments = const [],
  });

  final String id;
  final String title;
  final String subtitle;
  final List<String> badges;
  final String? accessLockBadge;
  final double? aspectRatioOverride;
  final String author;
  final String viewsLabel;
  final String dateLabel;
  final String duration;
  final String sizeLabel;
  final String category;
  final bool isLocalCached;
  final int posterSeed;
  final String coverUrl;
  final String sourceId;

  /// Owning data source display name, shown plainly as the first meta
  /// segment (no prefix). Empty when unresolved: nothing is rendered.
  /// Callers resolve it via the data source registry, since this shared
  /// layer must not depend on the data/source module.
  final String sourceName;
  final Map<String, String> coverHeaders;
  final String localCoverPath;
  final List<String> extraMetaSegments;
}

/// Unified Zygote video card backed by [ZakoCard] and [ZakoVideoCover].
/// Supports grid and horizontal list layouts with per-page trimming via [listConfig].
/// Never uses `BackdropFilter` inside scrolling items.
class ZakoVideoCard extends StatelessWidget {
  const ZakoVideoCard({
    super.key,
    required this.data,
    required this.variant,
    required this.onTap,
    this.onContextMenu,
    this.listConfig = const ZakoVideoCardListConfig(),
    this.trailing,
    this.bottomSlot,
    this.fallbackCoverIcon,
  });

  final ZakoVideoCardData data;
  final ZakoVideoCardVariant variant;
  final VoidCallback onTap;
  final ZakoContextMenuCallback? onContextMenu;
  final ZakoVideoCardListConfig listConfig;
  final Widget? trailing;
  final Widget? bottomSlot;
  final IconData? fallbackCoverIcon;

  static String _cleanAuthor(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final lower = trimmed.toLowerCase();
    if (lower == 'zakoviewer' ||
        trimmed == '未知' ||
        trimmed == '未知人物' ||
        trimmed == '--') {
      return '';
    }
    return trimmed;
  }

  static String _cleanViews(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed == '0' ||
        trimmed == '0次' ||
        trimmed == '0次播放' ||
        trimmed == '播放 0' ||
        trimmed == '播放: 0' ||
        trimmed == '--') {
      return '';
    }
    return trimmed;
  }

  static String _cleanSize(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed == '未知大小' ||
        trimmed == '在线流媒体' ||
        trimmed == '未知' ||
        trimmed == '--' ||
        trimmed == '0 B' ||
        trimmed == '0 MB') {
      return '';
    }
    return trimmed;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final content = variant == ZakoVideoCardVariant.grid
        ? _buildGridBody(context, tokens, theme, colorScheme)
        : _buildListBody(context, tokens, theme, colorScheme);

    return ZakoCard(
      onTap: onTap,
      onContextMenu: onContextMenu,
      child: content,
    );
  }

  Widget _buildGridBody(
    BuildContext context,
    AppTokens tokens,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    final subtitleText = data.subtitle.trim();
    final views = _cleanViews(data.viewsLabel);
    final leftLabel = subtitleText.isNotEmpty
        ? subtitleText
        : (views.isEmpty ? data.category.trim() : views);
    final sourceName = data.sourceName.trim();
    final metaLabel = sourceName.isEmpty || sourceName == leftLabel
        ? leftLabel
        : (leftLabel.isEmpty ? sourceName : '$sourceName · $leftLabel');
    final dateLabel = data.dateLabel.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: data.aspectRatioOverride ?? tokens.cardThumbAspectRatio,
          child: ClipRRect(
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(
                math.max(0.0, tokens.cardRadius - tokens.cardBorderWidth),
              ),
            ),
            child: ZakoVideoCover(
              videoId: data.id,
              sourceId: data.sourceId,
              coverUrl: data.coverUrl,
              coverHeaders: data.coverHeaders,
              localCoverPath: data.localCoverPath,
              posterSeed: data.posterSeed,
              duration: data.duration,
              accessLockBadge: data.accessLockBadge,
              badges: data.badges,
              fallbackIcon: fallbackCoverIcon,
            ),
          ),
        ),
        Expanded(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              tokens.intermediate,
              tokens.sm,
              tokens.intermediate,
              tokens.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Text(
                    data.title,
                    maxLines: tokens.gridTitleMaxLines,
                    overflow: TextOverflow.ellipsis,
                    strutStyle: const StrutStyle(
                      forceStrutHeight: true,
                      height: 1.3,
                    ),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: tokens.emphasisWeight,
                    ),
                  ),
                ),
                SizedBox(height: tokens.xs),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: Text(
                        metaLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (dateLabel.isNotEmpty) ...[
                      SizedBox(width: tokens.xs),
                      Flexible(
                        child: Text(
                          dateLabel,
                          maxLines: 1,
                          textAlign: TextAlign.end,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildListBody(
    BuildContext context,
    AppTokens tokens,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    final primarySub = data.subtitle.trim().isNotEmpty
        ? data.subtitle.trim()
        : _cleanAuthor(data.author);
    final sourceName = data.sourceName.trim();
    final segments = <String>[
      if (sourceName.isNotEmpty) sourceName,
      if (listConfig.showAuthor &&
          primarySub.isNotEmpty &&
          primarySub != sourceName)
        primarySub,
      if (listConfig.showViews && _cleanViews(data.viewsLabel).isNotEmpty)
        _cleanViews(data.viewsLabel),
      if (listConfig.showSize && _cleanSize(data.sizeLabel).isNotEmpty)
        _cleanSize(data.sizeLabel),
      for (final extra in data.extraMetaSegments)
        if (extra.trim().isNotEmpty && extra.trim() != sourceName)
          extra.trim(),
    ];
    final showDownloadedPrefix =
        listConfig.showDownloadedTag && data.isLocalCached;
    final hasMeta = showDownloadedPrefix || segments.isNotEmpty;
    final baseMetaStyle = theme.textTheme.bodySmall?.copyWith(
      color: colorScheme.onSurfaceVariant,
    );

    return Padding(
      padding: EdgeInsets.all(tokens.sm),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxW = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : tokens.compactThumbWidth * 3;
          final thumbWidth = math
              .min(tokens.compactThumbWidth, maxW * 0.36)
              .clamp(64.0, tokens.compactThumbWidth);

          final row = Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: thumbWidth,
                child: AspectRatio(
                  aspectRatio: tokens.cardThumbAspectRatio,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
                    child: ZakoVideoCover(
                      videoId: data.id,
                      sourceId: data.sourceId,
                      coverUrl: data.coverUrl,
                      coverHeaders: data.coverHeaders,
                      localCoverPath: data.localCoverPath,
                      posterSeed: data.posterSeed,
                      duration: data.duration,
                      accessLockBadge: data.accessLockBadge,
                      fallbackIcon: fallbackCoverIcon,
                    ),
                  ),
                ),
              ),
              SizedBox(width: tokens.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      data.title,
                      maxLines: listConfig.titleMaxLines,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: tokens.emphasisWeight,
                      ),
                    ),
                    if (hasMeta) ...[
                      SizedBox(height: tokens.xs),
                      Text.rich(
                        TextSpan(
                          style: baseMetaStyle,
                          children: [
                            if (showDownloadedPrefix)
                              TextSpan(
                                text: '已下载',
                                style: baseMetaStyle?.copyWith(
                                  color: colorScheme.primary,
                                  fontWeight: tokens.emphasisWeight,
                                ),
                              ),
                            if (showDownloadedPrefix && segments.isNotEmpty)
                              const TextSpan(text: ' · '),
                            if (segments.isNotEmpty)
                              TextSpan(text: segments.join(' · ')),
                          ],
                        ),
                        maxLines: listConfig.metaMaxLines,
                        softWrap: true,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[
                SizedBox(width: tokens.xs),
                trailing!,
              ],
            ],
          );

          if (bottomSlot == null) return row;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              row,
              SizedBox(height: tokens.sm),
              bottomSlot!,
            ],
          );
        },
      ),
    );
  }
}
