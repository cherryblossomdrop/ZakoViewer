import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'cosav/cos_api_client.dart';
import 'javguru/jav_guru_data_source.dart';
import 'source_filter_catalog.dart';

/// Unified exception thrown when a [VideoDataSource] returns an HTTP or
/// business-level error (e.g., rate limiting or upstream API error payloads).
class DataSourceException implements IOException {
  const DataSourceException(this.code, this.message);

  final int code;
  final String message;

  /// Whether this error represents an upstream HTTP/business 429 rate limit.
  bool get isRateLimited => code == 429;

  @override
  String toString() => '[$code] $message';
}

/// Paginated domain video list returned by a [VideoDataSource].
@immutable
class VideoPageResult {
  const VideoPageResult({
    required this.items,
    required this.totalCount,
    required this.page,
    this.pageSize = 20,
  });

  final List<VideoItem> items;
  final int totalCount;
  final int page;
  final int pageSize;
}

/// Abstract plugin interface for remote video catalog & detail sources.
abstract interface class VideoDataSource {
  String get id;

  String get displayName;

  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken});

  Future<VideoPageResult> getVideoLists({
    int page = 1,
    String order = '',
    String keyword = '',
    String channel = '',
    String tags = '',
    int limit = 20,
    CancelToken? cancelToken,
  });

  Future<VideoItem?> getVideoDetail(String id, {CancelToken? cancelToken});

  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  });
}

/// Built-in CosAV data source backed by [CosApiClient].
class CosAvDataSource implements VideoDataSource {
  CosAvDataSource(this._apiClient);

  final CosApiClient _apiClient;

  @override
  String get id => 'cosav';

  @override
  String get displayName => 'CosAV';

  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async {
    final list = await _apiClient.getVideoRecommend(cancelToken: cancelToken);
    return [for (final item in list) item.toVideoItem()];
  }

  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1,
    String order = '',
    String keyword = '',
    String channel = '',
    String tags = '',
    int limit = CosApiClient.defaultPageSize,
    CancelToken? cancelToken,
  }) async {
    final safePage = page < 1 ? 1 : page;
    final resp = await _apiClient.getVideoLists(
      page: safePage,
      order: order,
      keyword: keyword,
      channel: channel,
      tags: tags,
      limit: limit,
      cancelToken: cancelToken,
    );
    return VideoPageResult(
      items: [for (final item in resp.items) item.toVideoItem()],
      totalCount: resp.totalCount,
      page: safePage,
      pageSize: limit,
    );
  }

  @override
  Future<VideoItem?> getVideoDetail(
    String id, {
    CancelToken? cancelToken,
  }) async {
    final item = await _apiClient.getVideoDetail(id, cancelToken: cancelToken);
    return item?.toVideoItem();
  }

  @override
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) {
    return getVideoLists(
      page: page,
      keyword: keyword,
      limit: CosApiClient.defaultPageSize,
      cancelToken: cancelToken,
    );
  }
}

/// Registry managing available [VideoDataSource] plugins.
class DataSourceRegistry {
  DataSourceRegistry([Iterable<VideoDataSource> initialSources = const []]) {
    for (final source in initialSources) {
      register(source);
    }
  }

  final Map<String, VideoDataSource> _sources = {};

  void register(VideoDataSource source) {
    _sources[source.id] = source;
  }

  VideoDataSource? findById(String id) => _sources[id];

  List<VideoDataSource> get allSources => List.unmodifiable(_sources.values);
}

void Function(ZakoLogLevel level, String tag, String message) _logForwarder(
  Ref ref,
) {
  final logs = ref.read(logsProvider.notifier);
  return (level, tag, message) {
    switch (level) {
      case ZakoLogLevel.debug:
        logs.debug(tag, message);
      case ZakoLogLevel.info:
        logs.info(tag, message);
      case ZakoLogLevel.warn:
        logs.warn(tag, message);
      case ZakoLogLevel.error:
      case ZakoLogLevel.fatal:
        logs.error(tag, message);
    }
  };
}

/// Provides the shared [CosApiClient] instance.
final cosApiClientProvider = Provider<CosApiClient>((ref) {
  final clients = ref.watch(networkClientsProvider);
  return CosApiClient(
    dio: clients.apiDio,
    onLog: _logForwarder(ref),
  );
});

/// Provides the built-in [JavGuruDataSource] plugin instance.
final javGuruDataSourceProvider = Provider<JavGuruDataSource>((ref) {
  final clients = ref.watch(networkClientsProvider);
  return JavGuruDataSource(
    dio: clients.apiDio,
    clearanceReader: () {
      final s = ref.read(settingsProvider);
      return (
        cookie: s.sourceCookies['javguru'] ?? '',
        userAgent: s.sourceUserAgents['javguru'] ?? '',
      );
    },
    onLog: _logForwarder(ref),
    onTaxonomiesDiscovered: (categories, tags) {
      ref
          .read(sourceFilterCatalogStoreProvider.notifier)
          .mergeJavGuruTaxonomies(categories: categories, tags: tags);
    },
  );
});

/// Registry of available data sources.
final dataSourceRegistryProvider = Provider<DataSourceRegistry>((ref) {
  final cosClient = ref.watch(cosApiClientProvider);
  final javGuru = ref.watch(javGuruDataSourceProvider);
  return DataSourceRegistry([
    CosAvDataSource(cosClient),
    javGuru,
  ]);
});

/// Active [VideoDataSource] resolved from [liveNetworkModeProvider] and user
/// source preferences (`cosAvUnlocked`, `activeSourceId`, per-source toggles).
final activeDataSourceProvider = Provider<VideoDataSource?>((ref) {
  final liveMode = ref.watch(liveNetworkModeProvider);
  final selection = ref.watch(
    settingsProvider.select(
      (s) => (
        cosAvUnlocked: s.cosAvUnlocked,
        activeSourceId: s.activeSourceId,
        cosAvEnabled: s.cosAvEnabled,
        javGuruEnabled: s.javGuruEnabled,
      ),
    ),
  );
  if (!liveMode || !selection.cosAvUnlocked) return null;
  final registry = ref.watch(dataSourceRegistryProvider);
  if (selection.activeSourceId == 'javguru') {
    return selection.javGuruEnabled
        ? registry.findById('javguru')
        : (selection.cosAvEnabled ? registry.findById('cosav') : null);
  }
  return selection.cosAvEnabled
      ? registry.findById('cosav')
      : (selection.javGuruEnabled ? registry.findById('javguru') : null);
});
