import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'active_content_source.dart';
import 'plugin/js_plugin_manager.dart';
import 'plugin/js_video_data_source.dart';
import 'source_filter_catalog.dart';
import 'stream_quality_models.dart';

/// Unified contract for resolving any [VideoStreamLine] into playable media URLs
/// and authoritative quality options.
abstract interface class StreamLineResolver {
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  });

  double? lookupCachedDurationSeconds(String rawLineUrl);
}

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

/// Paginated domain video list returned by `VideoDataSource.getFeed`.
@immutable
class VideoPageResult {
  const VideoPageResult({
    required this.items,
    required this.totalCount,
    required this.page,
    this.pageSize = 20,
    this.hasMore,
  });

  final List<VideoItem> items;
  final int totalCount;
  final int page;
  final int pageSize;
  final bool? hasMore;
}

/// Declarative source-level capabilities returned by optional `getCapabilities()`.
@immutable
class VideoSourceCapabilities {
  const VideoSourceCapabilities({
    this.defaultCoverHeaders = const {},
  });

  final Map<String, String> defaultCoverHeaders;
}

/// Abstract plugin interface for remote video catalog & detail sources (`apiVersion: 2`).
abstract class VideoDataSource {
  String get id;

  String get displayName;

  /// Whether this data source is rated NSFW (strictly Fail-Closed default `true`).
  bool get isNsfw => true;

  /// Baseline filter catalog when runtime catalog enrichment has not run yet.
  SourceFilterCatalog get defaultFilterCatalog =>
      defaultFilterCatalogForSource(id);

  /// Default HTTP headers (e.g. Referer) required when streaming/downloading.
  Map<String, String> get defaultStreamHeaders => const {};

  /// Declarative safe HTTP headers applied when fetching covers/galleries.
  Map<String, String> get defaultCoverHeaders => const {};

  /// Web entry URL used for manual human verification, or `null` if not needed.
  String? get webChallengeEntryUrl => null;

  /// Optional allowed domains enforced by WebView navigation & cookie guards.
  List<String> get webChallengeAllowedDomains => const [];

  /// Unified stream resolver owned by this source.
  StreamLineResolver? get streamResolver => null;

  /// Whether this data source exports `getHomeSections`.
  bool get supportsHomeSections => false;

  /// Whether this data source can expose multi-quality variants.
  bool get supportsQualitySelection => false;

  /// Whether this data source exports on-demand paginated `getComments`.
  bool get supportsPaginatedComments => false;

  /// Optional shared [Dio] client used for lightweight stream byte estimation.
  Dio? get probeDio => null;

  /// Estimates the byte size of [url] using `HEAD` + `Range: bytes=0-0` fallback.
  Future<int?> estimateStreamBytes({
    required String url,
    Map<String, String> headers = const {},
    int? durationSeconds,
    int? bandwidth,
    CancelToken? cancelToken,
  }) {
    return estimateDirectHttpStreamBytes(
      url: url,
      dio: probeDio,
      headers: {...defaultStreamHeaders, ...headers},
      durationSeconds: durationSeconds,
      bandwidth: bandwidth,
      cancelToken: cancelToken,
    );
  }

  /// Returns whether [videoId] belongs specifically to this source.
  bool ownsVideoId(String videoId) => false;

  /// Fetches the full dynamic filter catalog when supported by this source.
  Future<SourceFilterCatalog?> fetchFilterCatalog({
    CancelToken? cancelToken,
  }) async => null;

  /// Fetches declarative source capabilities such as `defaultCoverHeaders`.
  Future<VideoSourceCapabilities> fetchCapabilities({
    CancelToken? cancelToken,
  }) async => VideoSourceCapabilities(defaultCoverHeaders: defaultCoverHeaders);

  /// Fetches controlled Home page sections (`getHomeSections`).
  /// Returning empty falls back cleanly to `getFeed(page: 1)`.
  Future<List<HomeSection>> getHomeSections({
    CancelToken? cancelToken,
  }) async => const [];

  /// Unified paginated feed & search query (`getFeed`).
  Future<VideoPageResult> getFeed({
    int page = 1,
    String category = '',
    String sort = '',
    String keyword = '',
    Map<String, Object?> filters = const {},
    VideoEntityFilter? entityFilter,
    int limit = 20,
    CancelToken? cancelToken,
  });

  /// Fetches detail metadata, unified `lines`, and controlled `sections` (`getDetail`).
  Future<VideoItem?> getDetail(String id, {CancelToken? cancelToken});

  /// Fetches on-demand paginated rich comments for [id] (`getComments`).
  Future<VideoCommentsPage> getComments(
    String id, {
    int page = 1,
    String? cursor,
    CancelToken? cancelToken,
  }) async => const VideoCommentsPage();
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

  /// Sources that expose a manual web human-verification entry URL.
  List<VideoDataSource> get webChallengeSources => List.unmodifiable([
    for (final source in _sources.values)
      if (source.webChallengeEntryUrl != null) source,
  ]);

  /// Resolves the owning [VideoDataSource] for [videoId], or [fallback].
  VideoDataSource? resolveForVideoId(
    String videoId, {
    VideoDataSource? fallback,
  }) {
    for (final source in _sources.values) {
      if (source.ownsVideoId(videoId)) return source;
    }
    return fallback;
  }

  /// Dynamic source lookup alias matching plugin manifest `videoIdPattern`s.
  VideoDataSource? resolveSourceForVideoId(
    String videoId, {
    VideoDataSource? fallback,
  }) => resolveForVideoId(videoId, fallback: fallback);

  /// Display name of the source owning a video, for card meta lines.
  ///
  /// An explicit [sourceId] is authoritative: when it is not registered
  /// (for example its plugin was removed) the result is empty rather than
  /// borrowing another source that merely claims [videoId]. Ownership
  /// inference from [videoId] only applies when [sourceId] is empty.
  /// Empty means unresolved and callers must render no placeholder.
  String displayNameForVideo({String sourceId = '', String videoId = ''}) {
    final id = sourceId.trim();
    if (id.isNotEmpty) return findById(id)?.displayName.trim() ?? '';
    final vid = videoId.trim();
    if (vid.isEmpty) return '';
    return resolveSourceForVideoId(vid)?.displayName.trim() ?? '';
  }
}

/// Creates a log forwarder callback bound to [logsProvider].
void Function(ZakoLogLevel level, String tag, String message)
createSourceLogForwarder(Ref ref) {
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
        logs.error(tag, message);
      case ZakoLogLevel.fatal:
        logs.error(tag, message);
    }
  };
}

/// Registry of dynamically enabled JS video plugin data sources.
final dataSourceRegistryProvider = Provider<DataSourceRegistry>((ref) {
  final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
  final pluginState = ref.watch(
    jsPluginManagerProvider.select(
      (s) => (records: s.enabledVideoRecords, revision: s.revision),
    ),
  );
  final manager = ref.read(jsPluginManagerProvider.notifier);
  final runtime = ref.watch(jsPluginRuntimeProvider);
  final probeDio = ref.watch(networkClientsProvider).speedTestDio;
  final onLog = createSourceLogForwarder(ref);

  return DataSourceRegistry([
    for (final record in pluginState.records)
      if (!sfwOnly || !record.isNsfw)
        JsVideoDataSource(
          manifest: record.manifest,
          runtime: runtime,
          ensureLoaded: () => manager.ensurePluginLoaded(record.id),
          probeDio: probeDio,
          onLog: onLog,
          supportsHomeSections: record.supportsHomeSections,
          supportsQualitySelection: true,
          supportsPaginatedComments: record.supportsPaginatedComments,
          onCoverHeadersUpdated: (sourceId, headers) {
            ref
                .read(sourceCoverHeadersProvider.notifier)
                .setSourceHeaders(sourceId, headers);
          },
        ),
  ]);
});

/// Active [VideoDataSource] resolved from [liveNetworkModeProvider] and
/// [activeContentSourceProvider] (returns `null` when offline or article/none).
final activeDataSourceProvider = Provider<VideoDataSource?>((ref) {
  final liveMode = ref.watch(liveNetworkModeProvider);
  if (!liveMode) return null;
  final activeContent = ref.watch(activeContentSourceProvider);
  final sourceId = activeContent.sourceId;
  if (!activeContent.isVideo || sourceId == null) return null;
  final registry = ref.watch(dataSourceRegistryProvider);
  return registry.findById(sourceId);
});
