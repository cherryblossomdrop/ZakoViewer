import 'dart:io';

import '../../../core/duration/video_duration_manager.dart';
import '../../models/video_models.dart';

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
      code: _lenientInt(json['code']) ?? 0,
      status: _lenientInt(json['status']),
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
      cid: _nonEmptyStr(json['CID']),
      id: _nonEmptyStr(json['id']),
      username: _nonEmptyStr(json['username']),
      nickname: _nonEmptyStr(json['nickname']),
      userAvatar: _nonEmptyStr(json['user_avatar']),
      avatar: _nonEmptyStr(json['avatar']),
      comment: _nonEmptyStr(json['comment']),
      content: _nonEmptyStr(json['content']),
      addtime: _nonEmptyStr(json['addtime']),
      createdAt: _nonEmptyStr(json['created_at']),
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
      photo: _nonEmptyStr(json['photo']),
      videoImg: _nonEmptyStr(json['video_img']),
      img: _nonEmptyStr(json['img']),
      cover: _nonEmptyStr(json['cover']),
      duration: _nonEmptyStr(json['duration']),
      viewnumber: _nonEmptyStr(json['viewnumber']),
      hits: json['hits'],
      views: json['views'],
      adddate: _nonEmptyStr(json['adddate']),
      addtime: _nonEmptyStr(json['addtime']),
      addtimestamp: json['addtimestamp'],
      barcode: _nonEmptyStr(json['barcode']),
      author: _nonEmptyStr(json['author']),
      cosRole: _nonEmptyStr(json['cos_role']),
      cosWorks: _nonEmptyStr(json['cos_works']),
      company: _nonEmptyStr(json['company']),
      series: _nonEmptyStr(json['series']),
      channelName: _nonEmptyStr(json['channel_name']),
      tags: json['tags'],
      isExclusive: json['is_exclusive'],
      isVip: json['is_vip'],
      canPlay: json['can_play'],
      canPlayStatus: json['can_play_status'],
      canPlayMsg: _nonEmptyStr(json['can_play_msg']),
      type: _nonEmptyStr(json['type']),
      username: _nonEmptyStr(json['username']),
      videoUrls: _lenientStringList(json['video_url']),
      videoUrlsVip: _lenientStringList(json['video_url_vip']),
      videoUrlsMp4: _lenientStringList(json['video_url_mp4']),
      videoUrlsMp4Vip: _lenientStringList(json['video_url_mp4_vip']),
      videoUrlsCompat: _lenientStringList(json['video_url_compat']),
      videoUrlsCompatVip: _lenientStringList(json['video_url_compat_vip']),
      comments: _lenientCommentList(json['comments']),
      relatedVideos: _lenientVideoList(json['cnxh']),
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
    final exclusive = _lenientBool(isExclusive);
    final cantPlay = canPlay != null ? !_lenientBool(canPlay, defaultValue: true) : false;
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
    final h = _lenientInt(hits);
    if (h != null) return h;
    final v = _lenientInt(views);
    if (v != null) return v;
    return 0;
  }

  String get formattedDuration {
    final dur = duration?.trim() ?? '';
    if (dur.isEmpty) return '';
    if (dur.contains(':')) return dur;
    final formatted = DurationFormatter.format(dur);
    return formatted.isNotEmpty ? formatted : dur;
  }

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
      tags: tagList,
      company: company ?? '',
      series: series ?? cosWorks ?? '',
      isVip: isVipEarlyAccess,
      posterSeed: id.hashCode.abs() % 5,
      comments: [for (final c in comments) c.toCommentItem()],
      coverUrl: displayCover,
      videoLines: allVideoLines,
      mp4Lines: allMp4Lines,
      relatedVideos: [for (final rel in relatedVideos) rel.toVideoItem()],
    );
  }

  String _resolvePublishDate() {
    if (adddate != null && adddate!.isNotEmpty) return adddate!;
    if (addtime != null && addtime!.isNotEmpty) {
      return addtime!.split(' ').first;
    }
    final ts = _lenientInt(addtimestamp);
    if (ts != null && ts > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
      final mm = dt.month.toString().padLeft(2, '0');
      final dd = dt.day.toString().padLeft(2, '0');
      return '${dt.year}-$mm-$dd';
    }
    return '';
  }

  int _resolveDaysAgo(String publishDate) {
    final ts = _lenientInt(addtimestamp);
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
    this.page = 1,
    this.limit = 20,
  });

  factory CosVideoListResponse.fromJson(Map<String, dynamic> json) {
    return CosVideoListResponse(
      code: _lenientInt(json['code']),
      status: _lenientInt(json['status']),
      msg: _nonEmptyStr(json['msg']),
      message: _nonEmptyStr(json['message']),
      list: json['list'] != null ? _lenientVideoList(json['list']) : null,
      lists: json['lists'] != null ? _lenientVideoList(json['lists']) : null,
      totalCnt: json['totalCnt'],
      total: json['total'],
      lastpage: json['lastpage'],
      page: _lenientInt(json['page']) ?? 1,
      limit: _lenientInt(json['limit']) ?? 20,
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
      _lenientInt(totalCnt) ?? _lenientInt(total) ?? items.length;
}

String? _nonEmptyStr(dynamic value) {
  if (value == null) return null;
  final str = value.toString().trim();
  return str.isEmpty ? null : str;
}

int? _lenientInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

bool _lenientBool(dynamic value, {bool defaultValue = false}) {
  if (value is bool) return value;
  if (value is num) return value.toInt() == 1;
  if (value is String) {
    final lower = value.trim().toLowerCase();
    if (lower == '1' || lower == 'true') return true;
    if (lower == '0' || lower == 'false') return false;
  }
  return defaultValue;
}

List<String> _lenientStringList(dynamic value) {
  if (value is! List) return const [];
  return [
    for (final entry in value)
      if (entry != null && entry.toString().trim().isNotEmpty)
        entry.toString().trim(),
  ];
}

List<CosComment> _lenientCommentList(dynamic value) {
  if (value is! List) return const [];
  final result = <CosComment>[];
  for (final entry in value) {
    if (entry is Map<String, dynamic>) {
      result.add(CosComment.fromJson(entry));
    } else if (entry is Map) {
      result.add(CosComment.fromJson(Map<String, dynamic>.from(entry)));
    }
  }
  return result;
}

List<CosVideoItem> _lenientVideoList(dynamic value) {
  if (value is! List) return const [];
  final result = <CosVideoItem>[];
  for (final entry in value) {
    if (entry is Map<String, dynamic>) {
      result.add(CosVideoItem.fromJson(entry));
    } else if (entry is Map) {
      result.add(CosVideoItem.fromJson(Map<String, dynamic>.from(entry)));
    }
  }
  return result;
}
