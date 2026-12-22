import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';

/// Hard quotas and pure egress sanitizers for v3.2.0-sdk.2 playlist and
/// paginated rich comment payloads.
const int kMaxPlaylistItems = 100;
const int kMaxPlaylistTitleChars = 128;
const int kMaxPlaylistLabelChars = 64;
const int kMaxPlaylistDurationChars = 32;

const int kMaxCommentsPerPage = 100;
const int kMaxCommentReplies = 20;
const int kMaxCommentLikesCount = 1000000000;
const int kMaxCommentReplyCount = 1000000;
const int kMaxCommentCursorChars = 256;
const int kMaxCommentAuthorChars = 64;
const int kMaxCommentDateChars = 32;
const int kMaxCommentBodyChars = 1000;

typedef ValveUrlSanitizer =
    String? Function(
      Object? raw, {
      required String sourceId,
      required String field,
    });

typedef ValveIdSanitizer =
    String? Function(Object? raw, {required String sourceId});

/// Parses a non-negative integer bounded by [max], rejecting booleans,
/// non-integer doubles, negative values, and values above [max].
int? sanitizeBoundedNonNegativeInt(Object? raw, {required int max}) {
  if (raw == null || raw is bool) return null;
  int? value;
  if (raw is int) {
    value = raw;
  } else if (raw is double) {
    if (!raw.isFinite || raw != raw.truncateToDouble()) return null;
    value = raw.toInt();
  } else if (raw is String) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    value = int.tryParse(trimmed);
  }
  if (value == null || value < 0 || value > max) return null;
  return value;
}

String _cleanBoundedText(Object? raw, {required int maxLength}) {
  if (raw == null) return '';
  return sanitizeDisplayText(raw.toString().trim(), maxLength: maxLength);
}

/// Sanitizes an optional ordered [VideoPlaylist] payload returned by a plugin.
VideoPlaylist? sanitizeVideoPlaylist(
  Object? raw, {
  required String sourceId,
  required String currentVideoId,
  required ValveUrlSanitizer sanitizeUrlOrNull,
  required ValveIdSanitizer safeIdOrNull,
}) {
  if (raw is! Map) return null;
  final map = Map<String, Object?>.from(raw);
  final rawItems = map['items'];
  if (rawItems is! List) return null;

  final entries = <VideoPlaylistEntry>[];
  final seenIds = <String>{};
  for (final entry in rawItems) {
    if (entries.length >= kMaxPlaylistItems) break;
    if (entry is! Map) continue;
    final eMap = Map<String, Object?>.from(entry);
    final id = safeIdOrNull(eMap['id'], sourceId: sourceId);
    final title = _cleanBoundedText(
      eMap['title'],
      maxLength: kMaxPlaylistTitleChars,
    );
    if (id == null || title.isEmpty || !seenIds.add(id)) continue;

    final label = _cleanBoundedText(
      eMap['label'],
      maxLength: kMaxPlaylistLabelChars,
    );
    final duration = _cleanBoundedText(
      eMap['duration'],
      maxLength: kMaxPlaylistDurationChars,
    );
    final coverUrl = sanitizeUrlOrNull(
      eMap['coverUrl'],
      sourceId: sourceId,
      field: 'playlistCover',
    );
    entries.add(
      VideoPlaylistEntry(
        id: id,
        title: title,
        label: label,
        coverUrl: coverUrl ?? '',
        duration: duration,
        isCurrent: eMap['isCurrent'] == true,
      ),
    );
  }

  if (entries.isEmpty) return null;

  final rawIndex = sanitizeBoundedNonNegativeInt(
    map['currentIndex'],
    max: entries.length - 1,
  );
  int? resolvedIndex = rawIndex;
  if (resolvedIndex == null) {
    final markedIdx = entries.indexWhere((e) => e.isCurrent);
    if (markedIdx >= 0) {
      resolvedIndex = markedIdx;
    } else if (currentVideoId.isNotEmpty) {
      final matchedIdx = entries.indexWhere((e) => e.id == currentVideoId);
      if (matchedIdx >= 0) resolvedIndex = matchedIdx;
    }
  }

  final normalized = <VideoPlaylistEntry>[
    for (var i = 0; i < entries.length; i++)
      VideoPlaylistEntry(
        id: entries[i].id,
        title: entries[i].title,
        label: entries[i].label,
        coverUrl: entries[i].coverUrl,
        duration: entries[i].duration,
        isCurrent: resolvedIndex != null ? i == resolvedIndex : entries[i].isCurrent,
      ),
  ];

  final title = _cleanBoundedText(
    map['title'],
    maxLength: kMaxPlaylistTitleChars,
  );
  return VideoPlaylist(
    title: title,
    currentIndex: resolvedIndex,
    items: List<VideoPlaylistEntry>.unmodifiable(normalized),
  );
}

/// Sanitizes a list of rich [CommentItem] entries, strictly capping nesting at
/// 1 level (replies cannot contain nested replies) and enforcing `https://`
/// avatars.
List<CommentItem> sanitizeRichComments(
  Object? raw, {
  required String sourceId,
  required ValveUrlSanitizer sanitizeUrlOrNull,
  int maxItems = kMaxCommentsPerPage,
  bool allowReplies = true,
}) {
  if (raw is! List) return const [];
  final out = <CommentItem>[];
  for (final entry in raw) {
    if (out.length >= maxItems) break;
    if (entry is! Map) continue;
    final map = Map<String, Object?>.from(entry);
    final content = _cleanBoundedText(
      map['content'],
      maxLength: kMaxCommentBodyChars,
    );
    if (content.isEmpty) continue;

    final rawAvatar = sanitizeUrlOrNull(
      map['avatarUrl'],
      sourceId: sourceId,
      field: 'commentAvatar',
    );
    final avatarUrl =
        (rawAvatar != null && rawAvatar.toLowerCase().startsWith('https://'))
        ? rawAvatar
        : null;

    final replies = allowReplies
        ? sanitizeRichComments(
            map['replies'],
            sourceId: sourceId,
            sanitizeUrlOrNull: sanitizeUrlOrNull,
            maxItems: kMaxCommentReplies,
            allowReplies: false,
          )
        : const <CommentItem>[];

    out.add(
      CommentItem(
        author: _cleanBoundedText(
          map['author'],
          maxLength: kMaxCommentAuthorChars,
        ),
        date: _cleanBoundedText(map['date'], maxLength: kMaxCommentDateChars),
        content: content,
        likesCount: sanitizeBoundedNonNegativeInt(
          map['likesCount'],
          max: kMaxCommentLikesCount,
        ),
        replyCount: sanitizeBoundedNonNegativeInt(
          map['replyCount'],
          max: kMaxCommentReplyCount,
        ),
        replies: replies,
        isSpoiler: map['isSpoiler'] == true,
        avatarUrl: avatarUrl,
      ),
    );
  }
  return out.isEmpty ? const [] : List<CommentItem>.unmodifiable(out);
}

/// Sanitizes a paginated comments payload returned by `getVideoComments`.
VideoCommentsPage sanitizeVideoCommentsPage(
  Object? raw, {
  required String sourceId,
  required ValveUrlSanitizer sanitizeUrlOrNull,
}) {
  if (raw is List) {
    final items = sanitizeRichComments(
      raw,
      sourceId: sourceId,
      sanitizeUrlOrNull: sanitizeUrlOrNull,
    );
    return VideoCommentsPage(
      items: items,
      totalCount: items.length,
      hasMore: false,
    );
  }
  if (raw is! Map) return const VideoCommentsPage();

  final map = Map<String, Object?>.from(raw);
  final items = sanitizeRichComments(
    map['items'],
    sourceId: sourceId,
    sanitizeUrlOrNull: sanitizeUrlOrNull,
  );
  final totalCount = sanitizeBoundedNonNegativeInt(
    map['totalCount'],
    max: kMaxCommentLikesCount,
  );
  final cleanCursor = _cleanBoundedText(
    map['nextCursor'],
    maxLength: kMaxCommentCursorChars,
  );
  final nextCursor = cleanCursor.isEmpty ? null : cleanCursor;
  final hasMore = map['hasMore'] is bool
      ? map['hasMore']! as bool
      : nextCursor != null;

  return VideoCommentsPage(
    items: items,
    totalCount: totalCount,
    nextCursor: nextCursor,
    hasMore: hasMore,
  );
}
