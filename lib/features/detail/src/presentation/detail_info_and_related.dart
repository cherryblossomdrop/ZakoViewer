import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/share/share_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import '../../../player/player_api.dart'
    show playerSessionProvider, promptAndEnqueueVideoDownload;
import '../application/video_detail_notifier.dart';
import '../../../../shared/widgets/folder_tree_dialog.dart';
import '../../../../shared/widgets/web_challenge_dialog.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_glass_surface.dart';
import '../../../../shared/widgets/zako_toast.dart';

/// Runs the shared manual human-verification flow for a detail-page
/// challenge; on clearance it applies the result (same order as Home) and
/// invokes [onVerified] to refresh. Cancelling leaves state untouched, so
/// the offline banner and local playback stay as they are.
bool _detailChallengeVerifying = false;

Future<void> verifyDetailWebChallenge({
  required BuildContext context,
  required WidgetRef ref,
  required CloudflareChallengeException challenge,
  required Future<void> Function() onVerified,
}) async {
  if (_detailChallengeVerifying) return;
  _detailChallengeVerifying = true;
  try {
    await _verifyDetailWebChallenge(context, ref, challenge, onVerified);
  } finally {
    _detailChallengeVerifying = false;
  }
}

Future<void> _verifyDetailWebChallenge(
  BuildContext context,
  WidgetRef ref,
  CloudflareChallengeException challenge,
  Future<void> Function() onVerified,
) async {
  final result = await showWebChallengeDialog(
    context: context,
    ref: ref,
    sourceId: challenge.sourceId,
    initialUrl: challenge.targetUrl,
    allowedDomains: challenge.allowedDomains,
  );
  if (result == null || !result.hasClearance || !context.mounted) return;
  try {
    await ref.read(jsPluginManagerProvider.notifier).applyWebChallengeResult(
      challenge.sourceId,
      result,
      targetUrl: challenge.targetUrl,
    );
  } catch (_) {
    // The dialog already persisted the captured clearance; a failure to
    // sync it into the plugin runtime must not strand the offline banner
    // after a verification the user completed — still refresh below.
  }
  if (context.mounted) await onVerified();
}

/// Fixed upper detail section: access-lock badge, title, core metadata strip,
/// 4-column core actions, and unified stream quality/size card.
class DetailInfoAndActionsSection extends ConsumerWidget {
  const DetailInfoAndActionsSection({
    super.key,
    required this.video,
    this.sessionVideoId,
    this.offlineNotice,
    this.offlineChallenge,
    this.hasOfflineRemoteFailure = false,
  });

  final VideoItem video;
  final String? sessionVideoId;
  final String? offlineNotice;
  final CloudflareChallengeException? offlineChallenge;
  final bool hasOfflineRemoteFailure;

  String get _sessionId {
    final trimmed = sessionVideoId?.trim() ?? '';
    return trimmed.isNotEmpty ? trimmed : video.id;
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
    // A completed record whose physical file is gone must not dead-end on
    // the "already downloaded" toast: it is re-downloadable instead.
    final completedFileMissing =
        downloadTask != null &&
        downloadTask.isCompleted &&
        !localFileExistsSync(downloadTask.savePath.trim());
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

    final (availableQualities, selectedQualityId, activeNodeLabel) = ref.watch(
      playerSessionProvider(PlayerSessionArgs(videoId: sid)).select(
        (s) => (s.availableQualities, s.selectedQualityId, s.activeNodeLabel),
      ),
    );
    final selectedQuality = availableQualities
            .where((q) => q.id == selectedQualityId)
            .firstOrNull ??
        availableQualities.where((q) => !q.isAuto).firstOrNull;
    final resolvedSize = VideoMetadataResolver.resolveVideoSizeLabel(
      completedTask: downloadTask?.isCompleted == true ? downloadTask : null,
      catalogSizeLabel: selectedQuality?.estimatedBytes != null &&
              selectedQuality!.estimatedBytes! > 0
          ? '约 ${StorageByteFormatter.formatBytes(selectedQuality.estimatedBytes!)}'
          : '',
    );
    final selectedLabel = selectedQuality?.label.trim() ?? '';
    final nodeLabel = activeNodeLabel?.trim() ?? '';
    final qualitySummary = [
      if (selectedLabel.isNotEmpty) selectedLabel,
      if (resolvedSize.isNotEmpty) resolvedSize,
      if (nodeLabel.isNotEmpty) nodeLabel,
      if (selectedQuality == null && resolvedSize.isEmpty) '在线流媒体',
    ].join(' · ');

    final lockBadge = video.accessLock?.effectiveBadge;
    final cleanSubtitle = VideoMetadataResolver.sanitizeSubtitle(video.subtitle);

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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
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
                      if (!hasOfflineRemoteFailure)
                        ZakoIconButton(
                          icon: icons.refresh,
                          tooltip: '重新加载',
                          onPressed: () => ref
                              .read(videoDetailSessionProvider(sid).notifier)
                              .refreshRemoteDetail(),
                        ),
                    ],
                  ),
                  if (hasOfflineRemoteFailure) ...[
                    SizedBox(height: tokens.sm),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        if (offlineChallenge != null) ...[
                          ZakoButton(
                            label: '手动验证',
                            icon: icons.dataSource,
                            variant: ZakoButtonVariant.tonal,
                            compact: true,
                            onPressed: () => verifyDetailWebChallenge(
                              context: context,
                              ref: ref,
                              challenge: offlineChallenge!,
                              onVerified: () => ref
                                  .read(
                                    videoDetailSessionProvider(sid).notifier,
                                  )
                                  .refreshRemoteDetail(),
                            ),
                          ),
                          SizedBox(width: tokens.sm),
                        ],
                        ZakoButton(
                          label: '重新加载',
                          icon: icons.refresh,
                          variant: ZakoButtonVariant.outlined,
                          compact: true,
                          onPressed: () => ref
                              .read(videoDetailSessionProvider(sid).notifier)
                              .refreshRemoteDetail(),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            SizedBox(height: tokens.sm),
          ],
          if (lockBadge != null && lockBadge.trim().isNotEmpty) ...[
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
                      lockBadge.trim(),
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
              if (cleanSubtitle.isNotEmpty)
                Text(
                  cleanSubtitle,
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
              for (final badge in video.badges.take(4))
                if (badge.trim().isNotEmpty)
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
                        badge.trim(),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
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
                  icon: downloadTask == null || completedFileMissing
                      ? icons.downloadOffline
                      : (downloadTask.isCompleted
                            ? icons.downloadDone
                            : icons.downloading),
                  label: downloadTask == null
                      ? '离线下载'
                      : completedFileMissing
                      ? '重新下载'
                      : (downloadTask.isCompleted ? '已经下载' : '正在下载'),
                  active: downloadTask != null && !completedFileMissing,
                  onTap: () {
                    if (downloadTask != null && !completedFileMissing) {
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
                      // Keep the stale record's source identity when the
                      // detail item itself carries none.
                      final enqueueVideo =
                          video.sourceId.trim().isNotEmpty ||
                              downloadTask == null ||
                              downloadTask.sourceId.trim().isEmpty
                          ? video
                          : video.copyWith(
                              sourceId: downloadTask.sourceId.trim(),
                            );
                      promptAndEnqueueVideoDownload(
                        context: context,
                        ref: ref,
                        video: enqueueVideo,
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
              child: Text(
                '画质与体积: $qualitySummary',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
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
