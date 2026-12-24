import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/share/share_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../player/player_api.dart'
    show playerSessionProvider, promptAndEnqueueVideoDownload;
import '../application/video_detail_notifier.dart';
import '../../../../shared/widgets/folder_tree_dialog.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_toast.dart';
import 'detail_description_and_links.dart';
import 'detail_gallery_section.dart';

/// Video title, VIP badge, 4-column core actions, and clickable metadata tags.
class DetailInfoAndActionsSection extends ConsumerWidget {
  const DetailInfoAndActionsSection({
    super.key,
    required this.video,
    this.sessionVideoId,
    this.offlineNotice,
  });

  final VideoItem video;
  final String? sessionVideoId;
  final String? offlineNotice;

  String get _sessionId {
    final trimmed = sessionVideoId?.trim() ?? '';
    return trimmed.isNotEmpty ? trimmed : video.id;
  }

  void _searchTag(BuildContext context, String tag) {
    context.go('/home?q=${Uri.encodeComponent(tag)}');
  }

  void _openEntityFilter(BuildContext context, VideoMetadataLink link) {
    final params = <String, String>{
      'entityKind': link.kind.wireValue,
      'entityValue': link.queryValue,
      'entityLabel': link.label,
    };
    final query = Uri(queryParameters: params).query;
    context.go('/home?$query');
  }

  Future<void> _launchExternalPlayer(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final resolved = await ref.read(playbackSourceCoordinatorProvider).resolve(
          videoId: _sessionId,
          forceOnline: false,
          video: video,
          useProxy: false,
        );
    if (!context.mounted) return;
    if (resolved == null) {
      ZakoToast.show(context, '当前视频暂无可播放源');
      return;
    }
    final capabilities = ref.read(platformCapabilitiesBridgeProvider);
    final players = await capabilities.queryExternalPlayers();
    final preferredName = ref.read(settingsProvider).externalPlayerName;
    final matched =
        players.where((p) => p.name == preferredName).firstOrNull;
    final launched = await capabilities.launchExternalPlayer(
      urlOrPath: resolved.uriOrPath,
      playerId: matched?.id,
      title: video.title,
      headers: resolved.headers,
    );
    if (!context.mounted) return;
    ZakoToast.show(
      context,
      launched ? '已唤起外部播放器' : '未检测到可用的外部播放器',
    );
  }

  Future<void> _copyShareCipher(BuildContext context) async {
    final cipher = ShareCipherCodec.encode(video.id);
    await Clipboard.setData(ClipboardData(text: cipher));
    if (context.mounted) {
      ZakoToast.show(context, '已复制分享暗号');
    }
  }

  Future<void> _copyFullLinkIfEnabled(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final settings = ref.read(settingsProvider);
    if (!settings.longPressShareEnabled) {
      return;
    }
    final candidateUrl =
        PlaybackSourceCoordinator.collectCandidateLines(video).firstOrNull?.url;
    final fullLink = candidateUrl?.trim() ?? '';
    if (fullLink.isEmpty) {
      if (context.mounted) {
        ZakoToast.show(context, '当前视频暂无可复制的直链');
      }
      return;
    }
    await Clipboard.setData(ClipboardData(text: fullLink));
    if (context.mounted) {
      ZakoToast.show(context, '已复制完整链接');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final sid = _sessionId;
    final aliasIndex = ref.watch(videoIdAliasIndexProvider);
    final expandedIds = aliasIndex.expandAll(
      [sid, video.id],
      sourceId: video.sourceId,
    );
    final downloadTask = ref.watch(
      downloadsStoreProvider.select((s) {
        final offlineIds = discoverOfflineAliasIdsForVideo(
          video: video,
          downloadTasks: s.tasks,
        );
        return findMatchingDownloadTask(
          s.tasks,
          {...expandedIds, ...offlineIds},
          aliasIndex: aliasIndex,
          sourceId: video.sourceId,
        );
      }),
    );
    final candidateIds = <String>{
      ...expandedIds,
      if (downloadTask != null && downloadTask.videoId.trim().isNotEmpty)
        downloadTask.videoId.trim(),
    };
    final existingFav = ref.watch(
      favoritesStoreProvider.select((s) {
        final favOfflineIds = discoverOfflineAliasIdsForVideo(
          video: video,
          favorites: s.items,
        );
        final favIds = {...candidateIds, ...favOfflineIds};
        return s.items.where((i) => favIds.contains(i.videoId.trim())).firstOrNull;
      }),
    );
    final isFavorited = existingFav != null;
    final isInWatchLater = ref.watch(
      watchLaterStoreProvider.select(
        (list) => list.any((v) => candidateIds.contains(v.id.trim())),
      ),
    );

    final resolvedSize = VideoMetadataResolver.resolveVideoSizeLabel(
      completedTask: downloadTask?.isCompleted == true ? downloadTask : null,
      catalogSizeLabel: video.sizeLabel,
    );
    final qualitySummary = [
      if (video.resolution.trim().isNotEmpty) video.resolution.trim(),
      if (resolvedSize.isNotEmpty) resolvedSize,
      if (video.resolution.trim().isEmpty && resolvedSize.isEmpty) '在线流媒体',
    ].join(' · ');

    final ratingMetricText = _formatVideoRatingMetric(
      likesCount: video.likesCount,
      likeRatio: video.likeRatio,
    );

    return Padding(
      padding: EdgeInsets.all(tokens.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (offlineNotice != null && offlineNotice!.trim().isNotEmpty) ...[
            ZakoGlassSurface(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.md,
                vertical: tokens.sm,
              ),
              borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
              child: Row(
                children: [
                  Icon(
                    icons.info,
                    size: tokens.iconSm,
                    color: colorScheme.primary,
                  ),
                  SizedBox(width: tokens.sm),
                  Expanded(
                    child: Text(
                      offlineNotice!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  ZakoIconButton(
                    icon: icons.refresh,
                    tooltip: '重新加载',
                    onPressed: () => ref
                        .read(videoDetailSessionProvider(sid).notifier)
                        .refreshRemoteDetail(),
                  ),
                ],
              ),
            ),
            SizedBox(height: tokens.sm),
          ],
          if (video.isVip) ...[
            DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.vipBadgeBg,
                borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.sm,
                  vertical: tokens.xxs,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icons.vip, size: tokens.iconXs, color: tokens.vipBadgeFg),
                    SizedBox(width: tokens.xs),
                    Text(
                      'VIP抢先看',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: tokens.vipBadgeFg,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(height: tokens.sm),
          ],
          SelectableText(
            video.title,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          SizedBox(height: tokens.sm),
          Wrap(
            spacing: tokens.md,
            runSpacing: tokens.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (video.viewsLabel.trim().isNotEmpty)
                Text(
                  '播放 ${video.viewsLabel}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              if (video.publishDate.trim().isNotEmpty)
                Text(
                  '发布 ${video.publishDate}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              if (ratingMetricText != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      icons.thumbUp,
                      size: tokens.iconXs,
                      color: colorScheme.onSurfaceVariant,
                    ),
                    SizedBox(width: tokens.xxs),
                    Text(
                      ratingMetricText,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              if (video.barcode.trim().isNotEmpty)
                ZakoChip(
                  avatarIcon: icons.copy,
                  label: '编号 ${video.barcode}',
                  onTap: () async {
                    await Clipboard.setData(ClipboardData(text: video.barcode));
                    if (context.mounted) {
                      ZakoToast.show(context, '已复制编号 ${video.barcode}');
                    }
                  },
                ),
              ZakoChip(
                avatarIcon: icons.externalApp,
                label: '外部播放',
                onTap: () => _launchExternalPlayer(context, ref),
              ),
            ],
          ),
          SizedBox(height: tokens.md),
          // 4-column core action row (4-char labels)
          Row(
            children: [
              Expanded(
                child: _CoreActionButton(
                  icon: isFavorited ? icons.favoritesSelected : icons.favorites,
                  label: isFavorited ? '已加收藏' : '加入收藏',
                  active: isFavorited,
                  onTap: () => pickFavoriteFolderId(
                    context: context,
                    folders: ref.read(favoritesStoreProvider).folders,
                    onCreateFolder: (name, parentId) => ref
                        .read(favoritesStoreProvider.notifier)
                        .createFolder(name, parentId: parentId),
                    onSelected: (folderId) => ref
                        .read(favoritesStoreProvider.notifier)
                        .addVideoToFolder(existingFav?.videoId ?? video.id, folderId),
                    successToast: '已加入收藏夹',
                  ),
                ),
              ),
              SizedBox(width: tokens.sm),
              Expanded(
                child: _CoreActionButton(
                  icon: downloadTask == null
                      ? icons.downloadOffline
                      : (downloadTask.isCompleted
                            ? icons.downloadDone
                            : icons.downloading),
                  label: downloadTask == null
                      ? '离线下载'
                      : (downloadTask.isCompleted ? '已经下载' : '正在下载'),
                  active: downloadTask != null,
                  onTap: () {
                    if (downloadTask != null) {
                      ZakoToast.show(
                        context,
                        downloadTask.isCompleted ? '该视频已下载完成' : '视频正在下载队列中',
                      );
                    } else {
                      final preResolved = ref
                          .read(
                            playerSessionProvider(
                              PlayerSessionArgs(videoId: sid),
                            ).notifier,
                          )
                          .activeResolvedSource;
                      promptAndEnqueueVideoDownload(
                        context: context,
                        ref: ref,
                        video: video,
                        preResolvedSource: preResolved,
                        aliasVideoId: sid,
                      );
                    }
                  },
                ),
              ),
              SizedBox(width: tokens.sm),
              Expanded(
                child: _CoreActionButton(
                  icon: isInWatchLater
                      ? icons.watchLaterSelected
                      : icons.watchLater,
                  label: isInWatchLater ? '已加待看' : '稍后再看',
                  active: isInWatchLater,
                  onTap: () {
                    if (isInWatchLater) {
                      ref
                          .read(watchLaterStoreProvider.notifier)
                          .removeBatch(candidateIds);
                      ZakoToast.show(context, '已移出稍后再看');
                    } else {
                      ref.read(watchLaterStoreProvider.notifier).add(video);
                      ZakoToast.show(context, '已加入稍后再看');
                    }
                  },
                ),
              ),
              SizedBox(width: tokens.sm),
              Expanded(
                child: _CoreActionButton(
                  icon: icons.share,
                  label: '暗号分享',
                  active: false,
                  onTap: () => _copyShareCipher(context),
                  onContextMenu: (_) => _copyFullLinkIfEnabled(context, ref),
                ),
              ),
            ],
          ),
          SizedBox(height: tokens.lg),
          SizedBox(
            width: double.infinity,
            child: ZakoGlassSurface(
              padding: EdgeInsets.all(tokens.md),
              borderRadius: BorderRadius.circular(tokens.cardRadius),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '画质与体积: $qualitySummary',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  SizedBox(height: tokens.sm),
                  DetailMetadataLinksSection(
                    video: video,
                    onSelectEntity: (link) => _openEntityFilter(context, link),
                    onLegacySearchTag: (tag) => _searchTag(context, tag),
                  ),
                ],
              ),
            ),
          ),
          if (video.description.trim().isNotEmpty) ...[
            SizedBox(height: tokens.md),
            DetailDescriptionCard(description: video.description),
          ],
          if (video.galleryUrls.isNotEmpty) ...[
            SizedBox(height: tokens.md),
            DetailGalleryStrip(
              galleryUrls: video.galleryUrls,
              sourceId: video.sourceId,
              coverHeaders: video.coverHeaders,
            ),
          ],
        ],
      ),
    );
  }
}

String? _formatVideoRatingMetric({
  int? likesCount,
  double? likeRatio,
}) {
  final hasRatio =
      likeRatio != null && likeRatio.isFinite && likeRatio >= 0.0 && likeRatio <= 1.0;
  final hasLikes = likesCount != null && likesCount >= 0;
  if (!hasRatio && !hasLikes) return null;
  final ratioText = hasRatio ? '${(likeRatio * 100).round()}%' : null;
  final likesText = hasLikes ? _formatCompactLikesCount(likesCount) : null;
  if (ratioText != null && likesText != null) {
    return '$ratioText ($likesText)';
  }
  if (ratioText != null) return '$ratioText 好评';
  return likesText;
}

String _formatCompactLikesCount(int count) {
  if (count >= 100000) {
    return '${(count / 10000).round()}万';
  }
  if (count >= 10000) {
    final value = (count / 10000).toStringAsFixed(1);
    return value.endsWith('.0')
        ? '${value.substring(0, value.length - 2)}万'
        : '$value万';
  }
  return '$count';
}

class _CoreActionButton extends StatelessWidget {
  const _CoreActionButton({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
    this.onContextMenu,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final ZakoContextMenuCallback? onContextMenu;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ZakoCard(
      selected: false,
      backgroundColor: tokens.controlFillColor,
      borderColor: tokens.borderColor,
      borderWidth: tokens.borderWidth,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.xs,
        vertical: tokens.intermediate,
      ),
      onTap: onTap,
      onContextMenu: onContextMenu,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: tokens.iconMd,
            color: active ? colorScheme.primary : colorScheme.onSurfaceVariant,
          ),
          SizedBox(height: tokens.xs),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(
              color: active ? colorScheme.primary : colorScheme.onSurface,
              fontWeight: active ? tokens.headingWeight : tokens.emphasisWeight,
            ),
          ),
        ],
      ),
    );
  }
}
