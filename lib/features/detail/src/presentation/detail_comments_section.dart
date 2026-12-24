import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_card.dart';
import '../../../../shared/widgets/zako_video_cover.dart';
import '../application/detail_comments_notifier.dart';
import '../application/video_detail_notifier.dart';

/// Strictly lazy collapsible comments section backed by on-demand paginated
/// `getComments` via [detailCommentsProvider].
class DetailCommentsSection extends ConsumerWidget {
  const DetailCommentsSection({
    super.key,
    required this.videoId,
    required this.video,
    this.title = '留言评论',
    this.initialCount,
  });

  final String videoId;
  final VideoItem video;
  final String title;
  final int? initialCount;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final expanded = ref.watch(
      videoDetailSessionProvider(videoId).select((s) => s.areCommentsExpanded),
    );
    final commentsState = ref.watch(detailCommentsProvider(videoId));

    final effectiveComments = commentsState.items;
    final badgeCount = commentsState.hasLoadedRemote
        ? (commentsState.totalCount ?? commentsState.items.length)
        : initialCount;
    final headerTitle = title.trim().isNotEmpty ? title.trim() : '留言评论';
    final headerLabel =
        badgeCount != null ? '$headerTitle ($badgeCount)' : headerTitle;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tokens.lg),
      child: ZakoCard(
        padding: EdgeInsets.all(tokens.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                final willExpand = !expanded;
                ref
                    .read(videoDetailSessionProvider(videoId).notifier)
                    .toggleCommentsExpanded();
                if (willExpand) {
                  unawaited(
                    ref
                        .read(detailCommentsProvider(videoId).notifier)
                        .loadInitialIfNeeded(video),
                  );
                }
              },
              child: Row(
                children: [
                  Icon(icons.comment, size: tokens.iconIntermediate),
                  SizedBox(width: tokens.sm),
                  Expanded(
                    child: Text(
                      headerLabel,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  AnimatedRotation(
                    turns: expanded ? 0.25 : 0.0,
                    duration: AppMotion.fast,
                    child: Icon(
                      icons.chevronRight,
                      size: tokens.iconMd,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (expanded) ...[
              SizedBox(height: tokens.md),
              if (commentsState.isLoading)
                Row(
                  children: [
                    SizedBox(
                      width: tokens.iconSm,
                      height: tokens.iconSm,
                      child: const CircularProgressIndicator(strokeWidth: 2),
                    ),
                    SizedBox(width: tokens.sm),
                    Text(
                      '正在加载评论...',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                )
              else if (commentsState.errorMessage != null &&
                  effectiveComments.isEmpty)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        commentsState.errorMessage!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.error,
                        ),
                      ),
                    ),
                    SizedBox(width: tokens.sm),
                    ZakoButton(
                      label: '重试',
                      variant: ZakoButtonVariant.outlined,
                      compact: true,
                      onPressed: () => ref
                          .read(detailCommentsProvider(videoId).notifier)
                          .retry(video),
                    ),
                  ],
                )
              else if (effectiveComments.isEmpty)
                Text(
                  '暂无留言评论',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                )
              else ...[
                for (var i = 0; i < effectiveComments.length; i++) ...[
                  if (i > 0) Divider(color: tokens.borderColor),
                  _RichCommentTile(
                    comment: effectiveComments[i],
                    videoId: video.id,
                    sourceId: video.sourceId,
                    coverHeaders: video.coverHeaders,
                  ),
                ],
                if (commentsState.errorMessage != null) ...[
                  SizedBox(height: tokens.sm),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          commentsState.errorMessage!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.error,
                          ),
                        ),
                      ),
                      ZakoButton(
                        label: '重试',
                        variant: ZakoButtonVariant.ghost,
                        compact: true,
                        onPressed: () => ref
                            .read(detailCommentsProvider(videoId).notifier)
                            .retry(video),
                      ),
                    ],
                  ),
                ],
                if (commentsState.hasLoadedRemote && commentsState.hasMore) ...[
                  SizedBox(height: tokens.md),
                  Center(
                    child: ZakoButton(
                      label: commentsState.isLoadingMore ? '加载中...' : '加载更多',
                      variant: ZakoButtonVariant.outlined,
                      compact: true,
                      onPressed: commentsState.isLoadingMore
                          ? null
                          : () => ref
                                .read(detailCommentsProvider(videoId).notifier)
                                .loadMore(video),
                    ),
                  ),
                ],
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _RichCommentTile extends StatefulWidget {
  const _RichCommentTile({
    required this.comment,
    required this.videoId,
    required this.sourceId,
    required this.coverHeaders,
    this.isReply = false,
  });

  final CommentItem comment;
  final String videoId;
  final String sourceId;
  final Map<String, String> coverHeaders;
  final bool isReply;

  @override
  State<_RichCommentTile> createState() => _RichCommentTileState();
}

class _RichCommentTileState extends State<_RichCommentTile> {
  static const int _kCollapsedReplyPreview = 2;

  bool _spoilerRevealed = false;
  bool _repliesExpanded = false;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final comment = widget.comment;
    final replies = comment.replies;
    final visibleReplies = _repliesExpanded ||
            replies.length <= _kCollapsedReplyPreview
        ? replies
        : replies.take(_kCollapsedReplyPreview).toList(growable: false);
    final hiddenReplyCount = replies.length - visibleReplies.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (comment.avatarUrl != null &&
                comment.avatarUrl!.startsWith('https://')) ...[
              _SafeCachedAvatar(
                avatarUrl: comment.avatarUrl!,
                videoId: widget.videoId,
                sourceId: widget.sourceId,
                coverHeaders: widget.coverHeaders,
                size: widget.isReply ? tokens.iconMd : tokens.iconLg,
              ),
              SizedBox(width: tokens.xs),
            ],
            Expanded(
              child: Text(
                comment.author.isEmpty ? '匿名用户' : comment.author,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (comment.likesCount != null && comment.likesCount! > 0) ...[
              Icon(
                icons.thumbUp,
                size: tokens.iconXs,
                color: colorScheme.onSurfaceVariant,
              ),
              SizedBox(width: tokens.xxs),
              Text(
                '${comment.likesCount}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              SizedBox(width: tokens.sm),
            ],
            if (comment.date.isNotEmpty)
              Text(
                comment.date,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
        SizedBox(height: tokens.xs),
        if (comment.isSpoiler && !_spoilerRevealed)
          ZakoCard(
            backgroundColor: tokens.controlFillColor,
            padding: EdgeInsets.symmetric(
              horizontal: tokens.sm,
              vertical: tokens.xs,
            ),
            onTap: () => setState(() => _spoilerRevealed = true),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icons.visibilityOff,
                  size: tokens.iconXs,
                  color: colorScheme.onSurfaceVariant,
                ),
                SizedBox(width: tokens.xs),
                Text(
                  '剧透内容，点击查看',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          )
        else
          Text(comment.content, style: theme.textTheme.bodySmall),
        if (!widget.isReply && replies.isNotEmpty) ...[
          SizedBox(height: tokens.sm),
          Padding(
            padding: EdgeInsets.only(left: tokens.lg),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.controlFillColor,
                borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
                border: Border.all(
                  color: tokens.borderColor,
                  width: tokens.borderWidth,
                ),
              ),
              child: Padding(
                padding: EdgeInsets.all(tokens.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < visibleReplies.length; i++) ...[
                      if (i > 0) Divider(color: tokens.borderColor),
                      _RichCommentTile(
                        comment: visibleReplies[i],
                        videoId: widget.videoId,
                        sourceId: widget.sourceId,
                        coverHeaders: widget.coverHeaders,
                        isReply: true,
                      ),
                    ],
                    if (replies.length > _kCollapsedReplyPreview) ...[
                      SizedBox(height: tokens.xs),
                      ZakoButton(
                        label: _repliesExpanded
                            ? '收起回复'
                            : '展开其余回复 ($hiddenReplyCount)',
                        variant: ZakoButtonVariant.ghost,
                        compact: true,
                        onPressed: () => setState(
                          () => _repliesExpanded = !_repliesExpanded,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Renders an HTTPS comment avatar strictly via [ZakoVideoCover] ->
/// [CoverCacheManager] disk cache (supporting source default headers & proxy
/// routing), never raw `Image.network`.
class _SafeCachedAvatar extends StatelessWidget {
  const _SafeCachedAvatar({
    required this.avatarUrl,
    required this.videoId,
    required this.sourceId,
    required this.coverHeaders,
    required this.size,
  });

  final String avatarUrl;
  final String videoId;
  final String sourceId;
  final Map<String, String> coverHeaders;
  final double size;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(tokens.pillRadius),
      child: SizedBox(
        width: size,
        height: size,
        child: ZakoVideoCover(
          videoId: 'avatar_${avatarUrl.hashCode.abs()}',
          sourceId: sourceId,
          coverUrl: avatarUrl,
          coverHeaders: coverHeaders,
          fallbackIcon: icons.profile,
          showScrimAndBadges: false,
          respectCoverBlur: false,
        ),
      ),
    );
  }
}
