import 'dart:io';

import '../../../core/duration/video_duration_manager.dart';
import '../../models/video_models.dart';
import 'cos_json_helpers.dart';

/// Exception thrown when the CosAV API returns an HTTP or business error.
class CosApiException implements IOException {
  const CosApiException(this.code, this.rawMessage);

  final int code;
  final String rawMessage;

  @override
  String toString() => '[$code] $rawMessage';
}

/// Outer encrypted API envelope returned by CosAV endpoints.
class CosApiResponse {
  const CosApiResponse({
    this.code = 0,
    this.status,
    this.data,
    this.msg,
    this.message,
  });

  factory CosApiResponse.fromJson(Map<String, dynamic> json) {
    return CosApiResponse(
      code: lenientCosInt(json['code']) ?? 0,
      status: lenientCosInt(json['status']),
      data: json['data']?.toString(),
      msg: json['msg']?.toString(),
      message: json['message']?.toString(),
    );
  }

  final int code;
  final int? status;
  final String? data;
  final String? msg;
  final String? message;
}

/// Comment DTO returned inside `CosVideoItem`.
class CosComment {
  const CosComment({
    this.cid,
    this.id,
    this.username,
    this.nickname,
    this.userAvatar,
    this.avatar,
    this.comment,
    this.content,
    this.addtime,
    this.createdAt,
  });

  factory CosComment.fromJson(Map<String, dynamic> json) {
    return CosComment(
      cid: nonEmptyCosStr(json['CID']),
      id: nonEmptyCosStr(json['id']),
      username: nonEmptyCosStr(json['username']),
      nickname: nonEmptyCosStr(json['nickname']),
      userAvatar: nonEmptyCosStr(json['user_avatar']),
      avatar: nonEmptyCosStr(json['avatar']),
      comment: nonEmptyCosStr(json['comment']),
      content: nonEmptyCosStr(json['content']),
      addtime: nonEmptyCosStr(json['addtime']),
      createdAt: nonEmptyCosStr(json['created_at']),
    );
  }

  final String? cid;
  final String? id;
  final String? username;
  final String? nickname;
  final String? userAvatar;
  final String? avatar;
  final String? comment;
  final String? content;
  final String? addtime;
  final String? createdAt;

  String get displayAuthor =>
      (username != null && username!.isNotEmpty)
          ? username!
          : (nickname ?? '匿名用户');

  String get displayAvatar =>
      (userAvatar != null && userAvatar!.isNotEmpty)
          ? userAvatar!
          : (avatar ?? '');

  String get displayContent =>
      (comment != null && comment!.isNotEmpty)
          ? comment!
          : (content ?? '');

  CommentItem toCommentItem() {
    return CommentItem(
      author: displayAuthor,
      date: addtime ?? createdAt ?? '',
      content: displayContent,
    );
  }
}

/// Lenient video item DTO compatible with CosAV list and detail payloads.
class CosVideoItem {
  const CosVideoItem({
    required this.id,
    required this.title,
    this.photo,
    this.videoImg,
    this.img,
    this.cover,
    this.duration,
    this.viewnumber,
    this.hits,
    this.views,
    this.adddate,
    this.addtime,
    this.addtimestamp,
    this.barcode,
    this.author,
    this.cosRole,
    this.cosWorks,
    this.company,
    this.series,
    this.channelName,
    this.tags,
    this.isExclusive,
    this.isVip,
    this.isVipLimitedTime,
    this.vipLimitedTimeStart,
    this.vipLimitedTimeEnd,
    this.unlockDays,
    this.unlockTime,
    this.canPlay,
    this.canPlayStatus,
    this.canPlayMsg,
    this.type,
    this.username,
    this.videoUrls = const [],
    this.videoUrlsVip = const [],
    this.videoUrlsMp4 = const [],
    this.videoUrlsMp4Vip = const [],
    this.videoUrlsCompat = const [],
    this.videoUrlsCompatVip = const [],
    this.comments = const [],
    this.relatedVideos = const [],
  });

  factory CosVideoItem.fromJson(Map<String, dynamic> json) {
    return CosVideoItem(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      photo: nonEmptyCosStr(json['photo']),
      videoImg: nonEmptyCosStr(json['video_img']),
      img: nonEmptyCosStr(json['img']),
      cover: nonEmptyCosStr(json['cover']),
      duration: nonEmptyCosStr(json['duration']),
      viewnumber: nonEmptyCosStr(json['viewnumber']),
      hits: json['hits'],
      views: json['views'],
      adddate: nonEmptyCosStr(json['adddate']),
      addtime: nonEmptyCosStr(json['addtime']),
      addtimestamp: json['addtimestamp'],
      barcode: nonEmptyCosStr(json['barcode']),
      author: nonEmptyCosStr(json['author']),
      cosRole: nonEmptyCosStr(json['cos_role']),
      cosWorks: nonEmptyCosStr(json['cos_works']),
      company: nonEmptyCosStr(json['company']),
      series: nonEmptyCosStr(json['series']),
      channelName: nonEmptyCosStr(json['channel_name']),
      tags: json['tags'],
      isExclusive: json['is_exclusive'],
      isVip: json['is_vip'],
      isVipLimitedTime: json['is_vip_limited_time'],
      vipLimitedTimeStart: json['vip_limited_time_start'],
      vipLimitedTimeEnd: json['vip_limited_time_end'],
      unlockDays:
          json['unlock_days'] ??
          json['vip_unlock_days'] ??
          json['free_days'] ??
          json['remaining_days'],
      unlockTime:
          json['unlock_time'] ?? json['unlock_date'] ?? json['free_time'],
      canPlay: json['can_play'],
      canPlayStatus: json['can_play_status'],
      canPlayMsg: nonEmptyCosStr(json['can_play_msg']),
      type: nonEmptyCosStr(json['type']),
      username: nonEmptyCosStr(json['username']),
      videoUrls: lenientCosStringList(json['video_url']),
      videoUrlsVip: lenientCosStringList(json['video_url_vip']),
      videoUrlsMp4: lenientCosStringList(json['video_url_mp4']),
      videoUrlsMp4Vip: lenientCosStringList(json['video_url_mp4_vip']),
      videoUrlsCompat: lenientCosStringList(json['video_url_compat']),
      videoUrlsCompatVip: lenientCosStringList(json['video_url_compat_vip']),
      comments: lenientCosCommentList(json['comments']),
      relatedVideos: lenientCosVideoList(json['cnxh']),
    );
  }

  final String id;
  final String title;
  final String? photo;
  final String? videoImg;
  final String? img;
  final String? cover;
  final String? duration;
  final String? viewnumber;
  final dynamic hits;
  final dynamic views;
  final String? adddate;
  final String? addtime;
  final dynamic addtimestamp;
  final String? barcode;
  final String? author;
  final String? cosRole;
  final String? cosWorks;
  final String? company;
  final String? series;
  final String? channelName;
  final dynamic tags;
  final dynamic isExclusive;
  final dynamic isVip;
  final dynamic isVipLimitedTime;
  final dynamic vipLimitedTimeStart;
  final dynamic vipLimitedTimeEnd;
  final dynamic unlockDays;
  final dynamic unlockTime;
  final dynamic canPlay;
  final dynamic canPlayStatus;
  final String? canPlayMsg;
  final String? type;
  final String? username;
  final List<String> videoUrls;
  final List<String> videoUrlsVip;
  final List<String> videoUrlsMp4;
  final List<String> videoUrlsMp4Vip;
  final List<String> videoUrlsCompat;
  final List<String> videoUrlsCompatVip;
  final List<CosComment> comments;
  final List<CosVideoItem> relatedVideos;

  String get displayCover =>
      photo ?? videoImg ?? img ?? cover ?? '';

  bool get isVipEarlyAccess {
    final exclusive = lenientCosBool(isExclusive);
    final cantPlay =
        canPlay != null ? !lenientCosBool(canPlay, defaultValue: true) : false;
    final hasUnlockMsg = canPlayMsg != null &&
        canPlayMsg!.isNotEmpty &&
        (canPlayMsg!.contains('解锁') ||
            canPlayMsg!.contains('VIP') ||
            canPlayMsg!.contains('天后'));
    if (canPlay != null || canPlayMsg != null) {
      return (cantPlay && (hasUnlockMsg || canPlayStatus != null)) ||
          (exclusive && cantPlay);
    }
    return exclusive;
  }

  /// Resolves remaining unlock days (`> 0`) for VIP early-access items, or `null`.
  int? resolveVipUnlockDays({DateTime? now}) {
    return parseCosVipUnlockDays(
      canPlayMsg: canPlayMsg,
      unlockDaysRaw: unlockDays,
      unlockTimeRaw: unlockTime ?? vipLimitedTimeEnd,
      now: now,
    );
  }

  List<String> get tagList {
    final raw = tags;
    if (raw is List) {
      return [
        for (final entry in raw)
          if (entry != null && entry.toString().trim().isNotEmpty)
            entry.toString().trim(),
      ];
    }
    if (raw is String) {
      return raw
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
    return const [];
  }

  int get displayViews {
    final vn = int.tryParse((viewnumber ?? '').trim());
    if (vn != null) return vn;
    final h = lenientCosInt(hits);
    if (h != null) return h;
    final v = lenientCosInt(views);
    if (v != null) return v;
    return 0;
  }

  String get formattedDuration => DurationFormatter.format(duration);

  List<String> get allVideoLines {
    final primary = _collectUniqueUrls([videoUrls, videoUrlsVip]);
    if (primary.isNotEmpty) return primary;
    return _collectUniqueUrls([videoUrlsCompat, videoUrlsCompatVip]);
  }

  List<String> get allMp4Lines =>
      _collectUniqueUrls([videoUrlsMp4, videoUrlsMp4Vip]);

  List<String> _collectUniqueUrls(List<List<String>> lists) {
    final merged = <String>[];
    for (final list in lists) {
      for (final url in list) {
        final trimmed = url.trim();
        if (trimmed.isNotEmpty && !merged.contains(trimmed)) {
          merged.add(trimmed);
        }
      }
    }
    return merged;
  }

  VideoItem toVideoItem() {
    final viewsVal = displayViews;
    final viewsLabel = viewsVal >= 10000
        ? '${(viewsVal / 10000).toStringAsFixed(1)}万'
        : '$viewsVal';
    final publishDate = _resolvePublishDate();
    final mergedTags = <String>[];
    for (final candidate in [cosRole, cosWorks, ...tagList]) {
      final cleaned = candidate?.trim() ?? '';
      if (cleaned.isNotEmpty && !mergedTags.contains(cleaned)) {
        mergedTags.add(cleaned);
      }
    }
    return VideoItem(
      id: id,
      title: title.trim(),
      barcode: (barcode != null && barcode!.isNotEmpty) ? barcode! : id,
      author: author ?? username ?? cosRole ?? 'CosAV',
      viewsCount: viewsVal,
      viewsLabel: viewsLabel,
      publishDate: publishDate,
      timestampDaysAgo: _resolveDaysAgo(publishDate),
      duration: formattedDuration,
      sizeLabel: '在线流媒体',
      resolution: allMp4Lines.isNotEmpty || allVideoLines.isNotEmpty
          ? '1080P'
          : 'HD',
      category: channelName ?? type ?? '推荐',
      tags: mergedTags,
      company: company ?? '',
      series: series ?? cosWorks ?? '',
      isVip: isVipEarlyAccess,
      posterSeed: id.hashCode.abs() % 5,
      vipUnlockDays: isVipEarlyAccess ? resolveVipUnlockDays() : null,
      vipUnlockMessage: canPlayMsg,
      comments: [for (final c in comments) c.toCommentItem()],
      coverUrl: displayCover,
      videoLines: allVideoLines,
      mp4Lines: allMp4Lines,
      relatedVideos: [for (final rel in relatedVideos) rel.toVideoItem()],
      sourceId: 'cosav',
    );
  }

  String _resolvePublishDate() {
    if (adddate != null && adddate!.isNotEmpty) return adddate!;
    if (addtime != null && addtime!.isNotEmpty) {
      return addtime!.split(' ').first;
    }
    final ts = lenientCosInt(addtimestamp);
    if (ts != null && ts > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
      final mm = dt.month.toString().padLeft(2, '0');
      final dd = dt.day.toString().padLeft(2, '0');
      return '${dt.year}-$mm-$dd';
    }
    return '';
  }

  int _resolveDaysAgo(String publishDate) {
    final ts = lenientCosInt(addtimestamp);
    if (ts != null && ts > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
      return DateTime.now().difference(dt).inDays.clamp(0, 36500);
    }
    final parsed = DateTime.tryParse(publishDate);
    if (parsed != null) {
      return DateTime.now().difference(parsed).inDays.clamp(0, 36500);
    }
    return 0;
  }
}

/// Paginated list response returned by `/video/lists`.
class CosVideoListResponse {
  const CosVideoListResponse({
    this.code,
    this.status,
    this.msg,
    this.message,
    this.list,
    this.lists,
    this.totalCnt,
    this.total,
    this.lastpage,
    this.page = 0,
    this.limit = 30,
  });

  factory CosVideoListResponse.fromJson(Map<String, dynamic> json) {
    return CosVideoListResponse(
      code: lenientCosInt(json['code']),
      status: lenientCosInt(json['status']),
      msg: nonEmptyCosStr(json['msg']),
      message: nonEmptyCosStr(json['message']),
      list: json['list'] != null ? lenientCosVideoList(json['list']) : null,
      lists: json['lists'] != null ? lenientCosVideoList(json['lists']) : null,
      totalCnt: json['totalCnt'],
      total: json['total'],
      lastpage: json['lastpage'],
      page: lenientCosInt(json['page']) ?? 0,
      limit: lenientCosInt(json['limit']) ?? 30,
    );
  }

  final int? code;
  final int? status;
  final String? msg;
  final String? message;
  final List<CosVideoItem>? list;
  final List<CosVideoItem>? lists;
  final dynamic totalCnt;
  final dynamic total;
  final dynamic lastpage;
  final int page;
  final int limit;

  List<CosVideoItem> get items => list ?? lists ?? const [];

  int get totalCount =>
      lenientCosInt(totalCnt) ?? lenientCosInt(total) ?? items.length;
}

/// Extracts strictly positive remaining unlock days from CosAV fields or `null`.
int? parseCosVipUnlockDays({
  String? canPlayMsg,
  dynamic unlockDaysRaw,
  dynamic unlockTimeRaw,
  DateTime? now,
}) {
  final explicitDays = lenientCosInt(unlockDaysRaw);
  if (explicitDays != null && explicitDays > 0) {
    return explicitDays;
  }

  final msg = (canPlayMsg ?? '').trim();
  if (msg.isNotEmpty) {
    final daysMatch = RegExp(
      r'(\d+)\s*(?:天(?:后|内|解锁|免费)?|日后|days?)',
      caseSensitive: false,
    ).firstMatch(msg);
    if (daysMatch != null) {
      final parsedDays = int.tryParse(daysMatch.group(1)!);
      if (parsedDays != null && parsedDays > 0) {
        return parsedDays;
      }
      return null;
    }
  }

  final referenceNow = now ?? DateTime.now();
  final target = _parseCosUnlockDateTime(unlockTimeRaw) ??
      _parseEmbeddedUnlockDate(msg);
  if (target != null) {
    final diffSeconds = target.difference(referenceNow).inSeconds;
    if (diffSeconds > 0) {
      return (diffSeconds / Duration.secondsPerDay).ceil();
    }
  }
  return null;
}

DateTime? _parseCosUnlockDateTime(dynamic raw) {
  if (raw == null) return null;
  final numVal = lenientCosInt(raw);
  if (numVal != null) {
    if (numVal >= 100000000000) {
      return DateTime.fromMillisecondsSinceEpoch(numVal);
    }
    if (numVal > 1000000000) {
      return DateTime.fromMillisecondsSinceEpoch(numVal * 1000);
    }
    return null;
  }
  final str = raw.toString().trim();
  if (str.isEmpty) return null;
  final isoParsed = DateTime.tryParse(str.replaceAll('/', '-'));
  if (isoParsed != null) return isoParsed;
  return _parseEmbeddedUnlockDate(str);
}

DateTime? _parseEmbeddedUnlockDate(String text) {
  if (text.isEmpty) return null;
  final match = RegExp(
    r'(\d{4})[-/年](\d{1,2})[-/月](\d{1,2})日?',
  ).firstMatch(text);
  if (match == null) return null;
  final year = int.tryParse(match.group(1)!);
  final month = int.tryParse(match.group(2)!);
  final day = int.tryParse(match.group(3)!);
  if (year == null || month == null || day == null) return null;
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  return DateTime(year, month, day);
}
