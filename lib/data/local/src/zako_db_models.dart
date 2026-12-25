import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import 'package:zako_viewer/data/models/models_api.dart';
import 'zako_db_row_helpers.dart';

/// Room v4 compatible entity for `favorite_folders`.
@immutable
class FavoriteFolderEntity {
  const FavoriteFolderEntity({
    required this.id,
    this.parentId,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
    this.isNsfw = false,
  });

  factory FavoriteFolderEntity.fromRow(QueryRow row) {
    final parentId = row.readNullable<int>('parentId');
    return FavoriteFolderEntity(
      id: row.read<int>('id'),
      parentId: parentId,
      name: row.read<String>('name'),
      createdAt: row.read<int>('createdAt'),
      updatedAt: row.read<int>('updatedAt'),
      isNsfw:
          parentId != null && readOptionalBool(row, 'is_nsfw', fallback: false),
    );
  }

  factory FavoriteFolderEntity.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final parentId = json['parentId'] == null ? null : asInt(json['parentId']);
    return FavoriteFolderEntity(
      id: asInt(json['id']),
      parentId: parentId,
      name: (json['name'] as String?) ?? '',
      createdAt: asInt(json['createdAt'], fallback: now),
      updatedAt: asInt(json['updatedAt'], fallback: now),
      isNsfw:
          parentId != null &&
          asBool(json['isNsfw'] ?? json['is_nsfw'], fallback: false),
    );
  }

  final int id;
  final int? parentId;
  final String name;
  final int createdAt;
  final int updatedAt;
  final bool isNsfw;

  Map<String, dynamic> toJson() => {
    'id': id,
    'parentId': parentId,
    'name': name,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
    'isNsfw': isNsfw,
  };

  FavoriteFolderEntity copyWith({
    int? id,
    int? parentId,
    bool clearParentId = false,
    String? name,
    int? createdAt,
    int? updatedAt,
    bool? isNsfw,
  }) => FavoriteFolderEntity(
    id: id ?? this.id,
    parentId: clearParentId ? null : (parentId ?? this.parentId),
    name: name ?? this.name,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    isNsfw: isNsfw ?? this.isNsfw,
  );
}

/// Room v4 compatible entity for `favorite_items`.
@immutable
class FavoriteItemEntity {
  const FavoriteItemEntity({
    required this.id,
    required this.folderId,
    required this.videoId,
    required this.title,
    this.coverUrl = '',
    this.duration = '',
    this.author = '',
    this.viewsLabel = '',
    this.isVip = false,
    this.isNsfw = true,
    required this.addedAt,
  });

  factory FavoriteItemEntity.fromRow(QueryRow row) => FavoriteItemEntity(
    id: row.read<int>('id'),
    folderId: row.read<int>('folderId'),
    videoId: row.read<String>('videoId'),
    title: row.read<String>('title'),
    coverUrl: row.read<String>('coverUrl'),
    duration: row.read<String>('duration'),
    author: readOptionalString(row, 'author'),
    viewsLabel: readOptionalString(row, 'viewsLabel'),
    isVip: row.read<int>('isVip') != 0,
    isNsfw: readOptionalBool(row, 'is_nsfw', fallback: true),
    addedAt: row.read<int>('addedAt'),
  );

  factory FavoriteItemEntity.fromJson(Map<String, dynamic> json) =>
      FavoriteItemEntity(
        id: asInt(json['id']),
        folderId: asInt(json['folderId']),
        videoId: (json['videoId'] as String?) ?? '',
        title: (json['title'] as String?) ?? '',
        coverUrl: (json['coverUrl'] as String?) ?? '',
        duration: (json['duration'] as String?) ?? '',
        author: (json['author'] as String?) ?? '',
        viewsLabel: (json['viewsLabel'] as String?) ?? '',
        isVip: asBool(json['isVip']),
        isNsfw: asBool(json['isNsfw'] ?? json['is_nsfw'], fallback: true),
        addedAt: asInt(
          json['addedAt'],
          fallback: DateTime.now().millisecondsSinceEpoch,
        ),
      );

  final int id;
  final int folderId;
  final String videoId;
  final String title;
  final String coverUrl;
  final String duration;
  final String author;
  final String viewsLabel;
  final bool isVip;
  final bool isNsfw;
  final int addedAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'folderId': folderId,
    'videoId': videoId,
    'title': title,
    'coverUrl': coverUrl,
    'duration': duration,
    'author': author,
    'viewsLabel': viewsLabel,
    'isVip': isVip,
    'isNsfw': isNsfw,
    'addedAt': addedAt,
  };

  FavoriteItemEntity copyWith({
    int? id,
    int? folderId,
    String? coverUrl,
    String? duration,
    String? author,
    String? viewsLabel,
    bool? isNsfw,
  }) => FavoriteItemEntity(
    id: id ?? this.id,
    folderId: folderId ?? this.folderId,
    videoId: videoId,
    title: title,
    coverUrl: coverUrl ?? this.coverUrl,
    duration: duration ?? this.duration,
    author: author ?? this.author,
    viewsLabel: viewsLabel ?? this.viewsLabel,
    isVip: isVip,
    isNsfw: isNsfw ?? this.isNsfw,
    addedAt: addedAt,
  );
}

/// Room v4 compatible entity for `watch_history`.
@immutable
class WatchHistoryEntity {
  const WatchHistoryEntity({
    required this.videoId,
    required this.title,
    this.coverUrl = '',
    this.duration = '',
    this.author = '',
    this.viewsLabel = '',
    this.isVip = false,
    this.isNsfw = true,
    required this.watchedAt,
    this.playbackPositionMs = 0,
    this.totalDurationMs = 0,
  });

  factory WatchHistoryEntity.fromRow(QueryRow row) => WatchHistoryEntity(
    videoId: readOptionalString(row, 'videoId'),
    title: readOptionalString(row, 'title'),
    coverUrl: readOptionalString(row, 'coverUrl'),
    duration: readOptionalString(row, 'duration'),
    author: readOptionalString(row, 'author'),
    viewsLabel: readOptionalString(row, 'viewsLabel'),
    isVip: (row.readNullable<int>('isVip') ?? 0) != 0,
    isNsfw: readOptionalBool(row, 'is_nsfw', fallback: true),
    watchedAt: row.readNullable<int>('watchedAt') ?? 0,
    playbackPositionMs: row.readNullable<int>('playbackPositionMs') ?? 0,
    totalDurationMs: row.readNullable<int>('totalDurationMs') ?? 0,
  );

  factory WatchHistoryEntity.fromJson(Map<String, dynamic> json) =>
      WatchHistoryEntity(
        videoId: (json['videoId'] as String?) ?? '',
        title: (json['title'] as String?) ?? '',
        coverUrl: (json['coverUrl'] as String?) ?? '',
        duration: (json['duration'] as String?) ?? '',
        author: (json['author'] as String?) ?? '',
        viewsLabel: (json['viewsLabel'] as String?) ?? '',
        isVip: asBool(json['isVip']),
        isNsfw: asBool(json['isNsfw'] ?? json['is_nsfw'], fallback: true),
        watchedAt: asInt(
          json['watchedAt'],
          fallback: DateTime.now().millisecondsSinceEpoch,
        ),
        playbackPositionMs: asInt(json['playbackPositionMs']),
        totalDurationMs: asInt(json['totalDurationMs']),
      );

  final String videoId;
  final String title;
  final String coverUrl;
  final String duration;
  final String author;
  final String viewsLabel;
  final bool isVip;
  final bool isNsfw;
  final int watchedAt;
  final int playbackPositionMs;
  final int totalDurationMs;

  Map<String, dynamic> toJson() => {
    'videoId': videoId,
    'title': title,
    'coverUrl': coverUrl,
    'duration': duration,
    'author': author,
    'viewsLabel': viewsLabel,
    'isVip': isVip,
    'isNsfw': isNsfw,
    'watchedAt': watchedAt,
    'playbackPositionMs': playbackPositionMs,
    'totalDurationMs': totalDurationMs,
  };

  WatchHistoryEntity copyWith({
    String? coverUrl,
    String? duration,
    String? author,
    String? viewsLabel,
    bool? isNsfw,
  }) => WatchHistoryEntity(
    videoId: videoId,
    title: title,
    coverUrl: coverUrl ?? this.coverUrl,
    duration: duration ?? this.duration,
    author: author ?? this.author,
    viewsLabel: viewsLabel ?? this.viewsLabel,
    isVip: isVip,
    isNsfw: isNsfw ?? this.isNsfw,
    watchedAt: watchedAt,
    playbackPositionMs: playbackPositionMs,
    totalDurationMs: totalDurationMs,
  );
}

/// Room v4 compatible entity for `watch_later`.
@immutable
class WatchLaterEntity {
  const WatchLaterEntity({
    required this.videoId,
    required this.title,
    this.coverUrl = '',
    this.duration = '',
    this.author = '',
    this.viewsLabel = '',
    this.isVip = false,
    this.isNsfw = true,
    required this.addedAt,
  });

  factory WatchLaterEntity.fromRow(QueryRow row) => WatchLaterEntity(
    videoId: row.read<String>('videoId'),
    title: row.read<String>('title'),
    coverUrl: row.read<String>('coverUrl'),
    duration: row.read<String>('duration'),
    author: readOptionalString(row, 'author'),
    viewsLabel: readOptionalString(row, 'viewsLabel'),
    isVip: row.read<int>('isVip') != 0,
    isNsfw: readOptionalBool(row, 'is_nsfw', fallback: true),
    addedAt: row.read<int>('addedAt'),
  );

  factory WatchLaterEntity.fromJson(Map<String, dynamic> json) =>
      WatchLaterEntity(
        videoId: (json['videoId'] as String?) ?? '',
        title: (json['title'] as String?) ?? '',
        coverUrl: (json['coverUrl'] as String?) ?? '',
        duration: (json['duration'] as String?) ?? '',
        author: (json['author'] as String?) ?? '',
        viewsLabel: (json['viewsLabel'] as String?) ?? '',
        isVip: asBool(json['isVip']),
        isNsfw: asBool(json['isNsfw'] ?? json['is_nsfw'], fallback: true),
        addedAt: asInt(
          json['addedAt'],
          fallback: DateTime.now().millisecondsSinceEpoch,
        ),
      );

  final String videoId;
  final String title;
  final String coverUrl;
  final String duration;
  final String author;
  final String viewsLabel;
  final bool isVip;
  final bool isNsfw;
  final int addedAt;

  Map<String, dynamic> toJson() => {
    'videoId': videoId,
    'title': title,
    'coverUrl': coverUrl,
    'duration': duration,
    'author': author,
    'viewsLabel': viewsLabel,
    'isVip': isVip,
    'isNsfw': isNsfw,
    'addedAt': addedAt,
  };

  VideoItem toVideoItem() {
    final trimmedAuthor = author.trim();
    final trimmedViews = viewsLabel.trim();
    return VideoItem(
      id: videoId,
      title: title,
      coverUrl: coverUrl,
      duration: duration,
      isNsfw: isNsfw,
      posterSeed: videoId.hashCode.abs() % 5,
      subtitle: trimmedAuthor.isNotEmpty ? trimmedAuthor : trimmedViews,
      badges: trimmedAuthor.isNotEmpty && trimmedViews.isNotEmpty
          ? [trimmedViews]
          : const [],
      accessLock: isVip
          ? const MediaAccessLock(badge: '受限', title: '当前内容受限，暂不可播放')
          : null,
    );
  }

  WatchLaterEntity copyWith({
    String? coverUrl,
    String? duration,
    String? author,
    String? viewsLabel,
    bool? isNsfw,
  }) => WatchLaterEntity(
    videoId: videoId,
    title: title,
    coverUrl: coverUrl ?? this.coverUrl,
    duration: duration ?? this.duration,
    author: author ?? this.author,
    viewsLabel: viewsLabel ?? this.viewsLabel,
    isVip: isVip,
    isNsfw: isNsfw ?? this.isNsfw,
    addedAt: addedAt,
  );
}

/// Room v4 compatible entity for `downloads`.
@immutable
class DownloadEntity {
  const DownloadEntity({
    required this.videoId,
    required this.title,
    this.coverUrl = '',
    required this.savePath,
    this.totalBytes = 0,
    this.downloadedBytes = 0,
    this.status = statusPending,
    this.errorMessage,
    this.speedBps = 0,
    this.activeNodesCount = 0,
    required this.createdAt,
    this.completedAt,
    this.cdnUrlsJson = '',
    this.duration = '',
    this.author = '',
    this.viewsLabel = '',
    this.sourceId = '',
    this.quality = '',
    this.lastLineName,
    this.isNsfw = true,
    this.isRepairing = false,
  });

  static const String statusPending = 'PENDING';
  static const String statusDownloading = 'DOWNLOADING';
  static const String statusPaused = 'PAUSED';
  static const String statusCompleted = 'COMPLETED';
  static const String statusFailed = 'FAILED';

  factory DownloadEntity.fromRow(QueryRow row) => DownloadEntity(
    videoId: row.read<String>('videoId'),
    title: row.read<String>('title'),
    coverUrl: row.read<String>('coverUrl'),
    savePath: row.read<String>('savePath'),
    totalBytes: row.read<int>('totalBytes'),
    downloadedBytes: row.read<int>('downloadedBytes'),
    status: row.read<String>('status'),
    errorMessage: row.readNullable<String>('errorMessage'),
    speedBps: row.read<int>('speedBps'),
    activeNodesCount: row.read<int>('activeNodesCount'),
    createdAt: row.read<int>('createdAt'),
    completedAt: row.readNullable<int>('completedAt'),
    cdnUrlsJson: row.read<String>('cdnUrlsJson'),
    duration: row.read<String>('duration'),
    author: readOptionalString(row, 'author'),
    viewsLabel: readOptionalString(row, 'viewsLabel'),
    sourceId: readOptionalString(row, 'sourceId'),
    quality: readOptionalString(row, 'quality'),
    lastLineName: readOptionalNullableString(row, 'lastLineName'),
    isNsfw: readOptionalBool(row, 'is_nsfw', fallback: true),
    isRepairing: readOptionalBool(row, 'is_repairing', fallback: false),
  );

  factory DownloadEntity.fromJson(Map<String, dynamic> json) {
    final sourceId = (json['sourceId'] as String?) ?? '';
    final defaultNsfw = sourceId.trim().toLowerCase() != 'msn_news';
    return DownloadEntity(
      videoId: (json['videoId'] as String?) ?? '',
      title: (json['title'] as String?) ?? '',
      coverUrl: (json['coverUrl'] as String?) ?? '',
      savePath: (json['savePath'] as String?) ?? '',
      totalBytes: asInt(json['totalBytes']),
      downloadedBytes: asInt(json['downloadedBytes']),
      status: (json['status'] as String?) ?? statusPending,
      errorMessage: json['errorMessage'] as String?,
      speedBps: asInt(json['speedBps']),
      activeNodesCount: asInt(json['activeNodesCount']),
      createdAt: asInt(
        json['createdAt'],
        fallback: DateTime.now().millisecondsSinceEpoch,
      ),
      completedAt:
          json['completedAt'] == null ? null : asInt(json['completedAt']),
      cdnUrlsJson: (json['cdnUrlsJson'] as String?) ?? '',
      duration: (json['duration'] as String?) ?? '',
      author: (json['author'] as String?) ?? '',
      viewsLabel: (json['viewsLabel'] as String?) ?? '',
      sourceId: sourceId,
      quality: (json['quality'] as String?) ?? '',
      lastLineName: normalizeOptionalString(json['lastLineName']),
      isNsfw: asBool(json['isNsfw'] ?? json['is_nsfw'], fallback: defaultNsfw),
      isRepairing: asBool(json['isRepairing'] ?? json['is_repairing']),
    );
  }

  final String videoId;
  final String title;
  final String coverUrl;
  final String savePath;
  final int totalBytes;
  final int downloadedBytes;
  final String status;
  final String? errorMessage;
  final int speedBps;
  final int activeNodesCount;
  final int createdAt;
  final int? completedAt;
  final String cdnUrlsJson;
  final String duration;
  final String author;
  final String viewsLabel;
  final String sourceId;
  final String quality;
  final String? lastLineName;
  final bool isNsfw;

  /// Persisted repair marker (schema v11 `is_repairing`); pre-v11 rows
  /// and old backups read as false. Cleared when status completes.
  final bool isRepairing;

  double get progress =>
      totalBytes > 0 ? (downloadedBytes / totalBytes).clamp(0.0, 1.0) : 0.0;

  Map<String, dynamic> toJson() => {
    'videoId': videoId,
    'title': title,
    'coverUrl': coverUrl,
    'savePath': savePath,
    'totalBytes': totalBytes,
    'downloadedBytes': downloadedBytes,
    'status': status,
    'errorMessage': errorMessage,
    'speedBps': speedBps,
    'activeNodesCount': activeNodesCount,
    'createdAt': createdAt,
    'completedAt': completedAt,
    'cdnUrlsJson': cdnUrlsJson,
    'duration': duration,
    'author': author,
    'viewsLabel': viewsLabel,
    'sourceId': sourceId,
    'quality': quality,
    'lastLineName': lastLineName,
    'isNsfw': isNsfw,
    'isRepairing': isRepairing,
  };

  DownloadEntity copyWith({
    String? coverUrl,
    String? savePath,
    int? totalBytes,
    int? downloadedBytes,
    String? status,
    int? completedAt,
    String? duration,
    String? author,
    String? viewsLabel,
    String? sourceId,
    String? quality,
    String? lastLineName,
    bool clearLastLineName = false,
    bool? isNsfw,
    bool? isRepairing,
  }) => DownloadEntity(
    videoId: videoId,
    title: title,
    coverUrl: coverUrl ?? this.coverUrl,
    savePath: savePath ?? this.savePath,
    totalBytes: totalBytes ?? this.totalBytes,
    downloadedBytes: downloadedBytes ?? this.downloadedBytes,
    status: status ?? this.status,
    errorMessage: errorMessage,
    speedBps: speedBps,
    activeNodesCount: activeNodesCount,
    createdAt: createdAt,
    completedAt: completedAt ?? this.completedAt,
    cdnUrlsJson: cdnUrlsJson,
    duration: duration ?? this.duration,
    author: author ?? this.author,
    viewsLabel: viewsLabel ?? this.viewsLabel,
    sourceId: sourceId ?? this.sourceId,
    quality: quality ?? this.quality,
    lastLineName: clearLastLineName
        ? null
        : (lastLineName ?? this.lastLineName),
    isNsfw: isNsfw ?? this.isNsfw,
    isRepairing: isRepairing ?? this.isRepairing,
  );
}

/// Room v4 compatible entity for `search_history`.
@immutable
class SearchHistoryEntity {
  const SearchHistoryEntity({
    required this.query,
    required this.searchedAt,
    this.isNsfw = true,
  });

  factory SearchHistoryEntity.fromRow(QueryRow row) => SearchHistoryEntity(
    query: row.read<String>('query'),
    searchedAt: row.read<int>('searchedAt'),
    isNsfw: readOptionalBool(row, 'is_nsfw', fallback: true),
  );

  factory SearchHistoryEntity.fromJson(Map<String, dynamic> json) =>
      SearchHistoryEntity(
        query: (json['query'] as String?) ?? '',
        searchedAt: asInt(
          json['searchedAt'],
          fallback: DateTime.now().millisecondsSinceEpoch,
        ),
        isNsfw: asBool(json['isNsfw'] ?? json['is_nsfw'], fallback: true),
      );

  final String query;
  final int searchedAt;
  final bool isNsfw;

  Map<String, dynamic> toJson() => {
    'query': query,
    'searchedAt': searchedAt,
    'isNsfw': isNsfw,
  };
}

