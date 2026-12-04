import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/config/app_settings_state.dart';
import '../../core/duration/video_duration_manager.dart';
import '../../core/network/network_client_provider.dart';
import '../../core/theme/app_icons.dart';
import '../../core/theme/app_tokens.dart';
import 'zako_card.dart';

enum ZakoVideoCardVariant { grid, list }

/// Immutable presentation payload for [ZakoVideoCard].
@immutable
class ZakoVideoCardData {
  const ZakoVideoCardData({
    required this.id,
    required this.title,
    required this.author,
    required this.viewsLabel,
    required this.dateLabel,
    required this.duration,
    required this.sizeLabel,
    required this.category,
    required this.isLocalCached,
    this.isVipEarlyAccess = false,
    this.posterSeed = 0,
    this.coverUrl = '',
    this.localCoverPath = '',
  });

  final String id;
  final String title;
  final String author;
  final String viewsLabel;
  final String dateLabel;
  final String duration;
  final String sizeLabel;
  final String category;
  final bool isLocalCached;
  final bool isVipEarlyAccess;
  final int posterSeed;
  final String coverUrl;
  final String localCoverPath;
}

/// Atomic video card backed by [ZakoCard] and unified [onContextMenu].
/// Never uses `BackdropFilter` inside scrolling items.
class ZakoVideoCard extends StatelessWidget {
  const ZakoVideoCard({
    super.key,
    required this.data,
    required this.variant,
    required this.onTap,
    this.onContextMenu,
  });

  final ZakoVideoCardData data;
  final ZakoVideoCardVariant variant;
  final VoidCallback onTap;
  final ZakoContextMenuCallback? onContextMenu;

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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: tokens.cardThumbAspectRatio,
          child: ClipRRect(
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(
                math.max(0.0, tokens.cardRadius - tokens.cardBorderWidth),
              ),
            ),
            child: _VideoPosterCover(data: data),
          ),
        ),
        Expanded(
          child: Padding(
            padding: EdgeInsets.all(tokens.intermediate),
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
                      height: 1.42,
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
                        data.viewsLabel.trim().isEmpty
                            ? data.category
                            : '播放: ${data.viewsLabel}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    SizedBox(width: tokens.xs),
                    Text(
                      data.dateLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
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
    final metaLine = [
      data.author,
      data.viewsLabel,
      data.sizeLabel,
    ].map((s) => s.trim()).where((s) => s.isNotEmpty).join(' · ');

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
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: thumbWidth,
                child: AspectRatio(
                  aspectRatio: tokens.cardThumbAspectRatio,
                  child: ClipRRect(
                    borderRadius:
                        BorderRadius.circular(tokens.cardInnerRadius),
                    child: _VideoPosterCover(data: data),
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
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: tokens.emphasisWeight,
                      ),
                    ),
                    if (metaLine.isNotEmpty) ...[
                      SizedBox(height: tokens.xs),
                      Text(
                        metaLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (data.isLocalCached) ...[
                      SizedBox(height: tokens.xxs),
                      Text(
                        '本地已缓存',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.primary,
                          fontWeight: tokens.emphasisWeight,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _VideoPosterCover extends ConsumerWidget {
  const _VideoPosterCover({required this.data});

  final ZakoVideoCardData data;

  List<Color> _paletteFor(ColorScheme scheme, int seed) {
    final palettes = [
      [scheme.primary, scheme.tertiary],
      [scheme.secondary, scheme.primary],
      [scheme.tertiary, scheme.secondary],
      [scheme.primaryContainer, scheme.tertiaryContainer],
      [scheme.secondaryContainer, scheme.primary],
    ];
    return palettes[seed % palettes.length];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final coverBlurEnabled = ref.watch(coverBlurEnabledProvider);
    final pair = _paletteFor(colorScheme, data.posterSeed);

    final fallbackArtwork = Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                pair[0].withValues(alpha: 0.82),
                pair[1].withValues(alpha: 0.90),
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
            icons.playOverlay,
            size: tokens.iconLg,
            color: tokens.badgeFgColor.withValues(alpha: 0.82),
          ),
        ),
      ],
    );

    final Widget artwork;
    if (data.localCoverPath.isNotEmpty) {
      artwork = Image.file(
        File(data.localCoverPath),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallbackArtwork,
      );
    } else if (isHttpUrl(data.coverUrl)) {
      artwork = Image.network(
        data.coverUrl,
        fit: BoxFit.cover,
        loadingBuilder: (_, child, progress) =>
            progress == null ? child : fallbackArtwork,
        errorBuilder: (_, _, _) => fallbackArtwork,
      );
    } else {
      artwork = fallbackArtwork;
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        if (coverBlurEnabled)
          ClipRect(
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(
                sigmaX: tokens.coverBlurSigma,
                sigmaY: tokens.coverBlurSigma,
              ),
              child: artwork,
            ),
          )
        else
          artwork,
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
        if (data.isVipEarlyAccess)
          Positioned(
            left: tokens.compact,
            bottom: tokens.compact,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.vipBadgeBg,
                borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
              ),
              child: Padding(
                padding: EdgeInsets.all(tokens.xs),
                child: Icon(
                  icons.vip,
                  size: tokens.iconXs,
                  color: tokens.vipBadgeFg,
                ),
              ),
            ),
          ),
        if (DurationFormatter.format(data.duration).isNotEmpty)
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
                  DurationFormatter.format(data.duration),
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: tokens.badgeFgColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
