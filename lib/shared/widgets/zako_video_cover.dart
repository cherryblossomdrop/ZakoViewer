import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import '../../core/cover/cover_api.dart';
import 'package:zako_viewer/core/duration/duration_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';

/// Shared video thumbnail with disk-cache lookup, source-aware HTTP headers,
/// optional cover-blur privacy guard, VIP badge, and normalized duration pill.
///
/// Strictly avoids `BackdropFilter` inside scrolling items.
class ZakoVideoCover extends ConsumerStatefulWidget {
  const ZakoVideoCover({
    super.key,
    required this.videoId,
    this.sourceId = '',
    this.coverUrl = '',
    this.localCoverPath = '',
    this.posterSeed = 0,
    this.duration = '',
    this.isVipEarlyAccess = false,
    this.fallbackIcon,
  });

  final String videoId;
  final String sourceId;
  final String coverUrl;
  final String localCoverPath;
  final int posterSeed;
  final String duration;
  final bool isVipEarlyAccess;
  final IconData? fallbackIcon;

  @override
  ConsumerState<ZakoVideoCover> createState() => _ZakoVideoCoverState();
}

class _ZakoVideoCoverState extends ConsumerState<ZakoVideoCover> {
  File? _cachedFile;
  String _lastResolvedKey = '';

  @override
  void initState() {
    super.initState();
    _resolveDiskCover();
  }

  @override
  void didUpdateWidget(covariant ZakoVideoCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videoId != widget.videoId ||
        oldWidget.coverUrl != widget.coverUrl ||
        oldWidget.localCoverPath != widget.localCoverPath) {
      _cachedFile = null;
      _resolveDiskCover();
    }
  }

  void _resolveDiskCover() {
    final key = '${widget.videoId}|${widget.coverUrl}|${widget.localCoverPath}';
    if (_lastResolvedKey == key) return;
    _lastResolvedKey = key;

    if (widget.localCoverPath.trim().isNotEmpty) return;
    if (widget.videoId.trim().isEmpty) return;

    final coverManager = ref.read(coverCacheManagerProvider);
    if (coverManager.cacheDir.isEmpty) return;

    unawaited(_loadOrPersistCover(coverManager, key));
  }

  Future<void> _loadOrPersistCover(
    CoverCacheManager coverManager,
    String requestKey,
  ) async {
    final existing = await coverManager.findExistingCover(widget.videoId);
    if (!mounted || _lastResolvedKey != requestKey) return;
    if (existing != null) {
      setState(() => _cachedFile = existing);
      return;
    }

    if (!ref.read(liveNetworkModeProvider) || !isHttpUrl(widget.coverUrl)) {
      return;
    }
    final settings = ref.read(settingsProvider);
    final effectiveSourceId = widget.sourceId.trim().isNotEmpty
        ? widget.sourceId.trim()
        : settings.activeSourceId;
    final headers = CoverCacheManager.buildRequestHeaders(
      videoId: widget.videoId,
      coverUrl: widget.coverUrl,
      sourceId: effectiveSourceId,
      sourceCookies: settings.sourceCookies,
      sourceUserAgents: settings.sourceUserAgents,
    );
    final persisted = await coverManager.ensureCoverPersisted(
      widget.videoId,
      widget.coverUrl,
      headers: headers,
    );
    if (!mounted || _lastResolvedKey != requestKey || persisted == null) return;
    setState(() => _cachedFile = persisted);
  }

  List<Color> _paletteFor(ColorScheme scheme, int seed) {
    final palettes = [
      [scheme.primary, scheme.tertiary],
      [scheme.secondary, scheme.primary],
      [scheme.tertiary, scheme.secondary],
      [scheme.primaryContainer, scheme.tertiaryContainer],
      [scheme.secondaryContainer, scheme.primary],
    ];
    return palettes[seed.abs() % palettes.length];
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final coverBlurEnabled = ref.watch(coverBlurEnabledProvider);
    final sourceCookies = ref.watch(
      settingsProvider.select((s) => s.sourceCookies),
    );
    final sourceUserAgents = ref.watch(
      settingsProvider.select((s) => s.sourceUserAgents),
    );
    final activeSourceId = ref.watch(
      settingsProvider.select((s) => s.activeSourceId),
    );
    final effectiveSourceId = widget.sourceId.trim().isNotEmpty
        ? widget.sourceId.trim()
        : activeSourceId;
    final pair = _paletteFor(colorScheme, widget.posterSeed);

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
            widget.fallbackIcon ?? icons.playOverlay,
            size: tokens.iconLg,
            color: tokens.badgeFgColor.withValues(alpha: 0.82),
          ),
        ),
      ],
    );

    Widget buildNetworkOrFallback() {
      if (!isHttpUrl(widget.coverUrl)) return fallbackArtwork;
      final headers = CoverCacheManager.buildRequestHeaders(
        videoId: widget.videoId,
        coverUrl: widget.coverUrl,
        sourceId: effectiveSourceId,
        sourceCookies: sourceCookies,
        sourceUserAgents: sourceUserAgents,
      );
      return Image.network(
        widget.coverUrl.trim(),
        headers: headers,
        fit: BoxFit.cover,
        loadingBuilder: (_, child, progress) =>
            progress == null ? child : fallbackArtwork,
        errorBuilder: (_, _, _) => fallbackArtwork,
      );
    }

    final Widget artwork;
    if (widget.localCoverPath.trim().isNotEmpty) {
      artwork = Image.file(
        File(widget.localCoverPath.trim()),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => buildNetworkOrFallback(),
      );
    } else if (_cachedFile != null) {
      artwork = Image.file(
        _cachedFile!,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => buildNetworkOrFallback(),
      );
    } else {
      artwork = buildNetworkOrFallback();
    }

    final formattedDuration = DurationFormatter.format(widget.duration);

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
        if (widget.isVipEarlyAccess)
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
        if (formattedDuration.isNotEmpty)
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
                  formattedDuration,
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
