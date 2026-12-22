import 'dart:async';

import 'package:dio/dio.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';

import '../source_filter_catalog.dart';
import '../stream_quality_models.dart';
import '../video_data_source.dart';
import 'js_payload_valve.dart';

RequestCancelToken? _bridgeDioCancelToken(CancelToken? cancelToken) {
  if (cancelToken == null) return null;
  final bridged = RequestCancelToken();
  if (cancelToken.isCancelled) {
    bridged.cancel(cancelToken.cancelError);
    return bridged;
  }
  unawaited(
    cancelToken.whenCancel.then((err) {
      bridged.cancel(err);
    }),
  );
  return bridged;
}

/// Stream line resolver backed by a sandboxed JS plugin's `resolveStream` export
/// and gated by [JsPayloadValve].
class JsStreamLineResolver implements StreamLineResolver {
  JsStreamLineResolver({
    required this.pluginId,
    required this.runtime,
    required this.ensureLoaded,
    required this.valve,
    this.onLog,
  });

  final String pluginId;
  final JsSandboxRuntime runtime;
  final Future<void> Function() ensureLoaded;
  final JsPayloadValve valve;
  final JsPluginLogCallback? onLog;

  final Map<String, double> _durationCache = {};

  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  }) async {
    await ensureLoaded();
    final safeLineUrl = valve.sanitizeUrlOrNull(
      line.url,
      sourceId: pluginId,
      field: 'resolveLine',
    );
    if (safeLineUrl == null) {
      onLog?.call(
        ZakoLogLevel.warn,
        '[JsStreamResolver:$pluginId]',
        'Blocked resolve line URL: ${formatLogFields({'line': line.name, 'reason': 'URL_SANITIZE_REJECTED'})}',
      );
      return null;
    }

    final Object? raw;
    try {
      raw = await runtime.invoke(
        pluginId,
        'resolveStream',
        args: [
          {
            'name': line.name,
            'url': safeLineUrl,
            'headers': line.headers,
            'isEmbed': line.isEmbed,
            'forceRefresh': forceRefresh,
            'durationSeconds': ?durationSeconds,
          },
        ],
        cancelToken: _bridgeDioCancelToken(cancelToken),
      );
    } on CloudflareChallengeException catch (e) {
      onLog?.call(
        ZakoLogLevel.info,
        '[JsStreamResolver:$pluginId]',
        'Stream resolve requires challenge: ${formatLogFields({'line': line.name, 'errorType': e.runtimeType, 'error': sanitizeLogText(e.message, maxLength: 180)})}',
      );
      rethrow;
    } on JsSandboxException catch (e) {
      if (isJsPluginQuarantineError(e)) {
        onLog?.call(
          ZakoLogLevel.warn,
          '[JsStreamResolver:$pluginId]',
          'Stream resolve rejected (${e.code}): ${formatLogFields({'line': line.name, 'errorType': e.runtimeType, 'error': sanitizeLogText(e.message, maxLength: 200)})}',
        );
      } else if (!isRequestCancelledError(e)) {
        onLog?.call(
          ZakoLogLevel.warn,
          '[JsStreamResolver:$pluginId]',
          'Stream resolve failed: ${formatLogFields({'line': line.name, 'errorType': e.runtimeType, 'error': sanitizeLogText(e.toString(), maxLength: 240)})}',
        );
      }
      rethrow;
    } catch (e) {
      if (!isRequestCancelledError(e)) {
        onLog?.call(
          ZakoLogLevel.warn,
          '[JsStreamResolver:$pluginId]',
          'Stream resolve failed: ${formatLogFields({'line': line.name, 'errorType': e.runtimeType, 'error': sanitizeLogText(e.toString(), maxLength: 240)})}',
        );
      }
      rethrow;
    }

    if (raw is Map && raw['durationSeconds'] is num) {
      final d = (raw['durationSeconds']! as num).toDouble();
      if (d > 0) _durationCache[line.url] = d;
    }
    final sanitized = valve.sanitizeResolvedStream(raw, sourceId: pluginId);
    if (sanitized == null) {
      onLog?.call(
        ZakoLogLevel.debug,
        '[JsStreamResolver:$pluginId]',
        'Stream resolve returned empty/rejected payload: ${formatLogFields({'line': line.name, 'rawNull': raw == null})}',
      );
    }
    return sanitized;
  }

  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) =>
      _durationCache[rawLineUrl];
}

/// Generic [VideoDataSource] adapter executing a sandboxed JS plugin and passing
/// every response through [JsPayloadValve].
class JsVideoDataSource extends VideoDataSource {
  JsVideoDataSource({
    required this.manifest,
    required this.runtime,
    required this.ensureLoaded,
    this.probeDio,
    JsPluginLogCallback? onLog,
    this.supportsQualitySelection = false,
    this.supportsPaginatedComments = false,
    Map<String, String> defaultStreamHeaders = const {},
    Map<String, String> defaultCoverHeaders = const {},
    this.onCoverHeadersUpdated,
    this.webChallengeEntryUrl,
  }) : _defaultStreamHeaders = Map<String, String>.unmodifiable(
         defaultStreamHeaders,
       ),
       _valve = JsPayloadValve(onLog: onLog),
       _videoIdRegex = _compilePattern(manifest.videoIdPattern) {
    _defaultCoverHeaders = _valve.sanitizeCoverHeadersMap(
      defaultCoverHeaders,
      sourceId: manifest.id,
    );
    _streamResolver = JsStreamLineResolver(
      pluginId: manifest.id,
      runtime: runtime,
      ensureLoaded: ensureLoaded,
      valve: _valve,
      onLog: onLog,
    );
  }

  static RegExp? _compilePattern(String? pattern) {
    if (pattern == null || pattern.trim().isEmpty) return null;
    try {
      validateSafeRegexPattern(pattern.trim());
      return RegExp(pattern.trim());
    } catch (_) {
      return null;
    }
  }

  final JsPluginManifest manifest;
  final JsSandboxRuntime runtime;
  final Future<void> Function() ensureLoaded;
  @override
  final Dio? probeDio;
  final Map<String, String> _defaultStreamHeaders;
  final void Function(String sourceId, Map<String, String> headers)?
      onCoverHeadersUpdated;
  final JsPayloadValve _valve;
  final RegExp? _videoIdRegex;
  late Map<String, String> _defaultCoverHeaders;
  late final JsStreamLineResolver _streamResolver;

  @override
  String get id => manifest.id;

  @override
  String get displayName => manifest.name;

  @override
  bool get isNsfw => manifest.contentRating.isNsfw;

  @override
  Map<String, String> get defaultStreamHeaders => _defaultStreamHeaders;

  @override
  Map<String, String> get defaultCoverHeaders => _defaultCoverHeaders;

  @override
  final String? webChallengeEntryUrl;

  @override
  List<String> get webChallengeAllowedDomains =>
      List<String>.unmodifiable(manifest.allowedDomains.toList()..sort());

  @override
  final bool supportsQualitySelection;

  @override
  final bool supportsPaginatedComments;

  @override
  StreamLineResolver? get streamResolver => _streamResolver;

  @override
  bool ownsVideoId(String videoId) {
    final regex = _videoIdRegex;
    if (regex != null) {
      return regex.hasMatch(videoId.trim());
    }
    return false;
  }

  @override
  Future<int?> estimateStreamBytes({
    required String url,
    Map<String, String> headers = const {},
    int? durationSeconds,
    int? bandwidth,
    CancelToken? cancelToken,
  }) async {
    final safeUrl = _valve.sanitizeUrlOrNull(
      url,
      sourceId: id,
      field: 'estimateStreamBytes',
    );
    if (safeUrl == null) return null;

    try {
      await ensureLoaded();
      final raw = await runtime.invoke(
        id,
        'estimateDownloadBytes',
        args: [
          {
            'url': safeUrl,
            'headers': _valve.sanitizeHeadersMap(headers, sourceId: id),
            'durationSeconds': ?durationSeconds,
            'bandwidth': ?bandwidth,
          },
        ],
        cancelToken: _bridgeDioCancelToken(cancelToken),
      );
      if (raw is num && raw > 0) return raw.toInt();
    } on CloudflareChallengeException {
      rethrow;
    } catch (_) {
      // Optional plugin hook; fall back cleanly to standard HTTP HEAD/Range probe.
    }

    return super.estimateStreamBytes(
      url: safeUrl,
      headers: _valve.sanitizeHeadersMap(headers, sourceId: id),
      durationSeconds: durationSeconds,
      bandwidth: bandwidth,
      cancelToken: cancelToken,
    );
  }

  /// Fetches the dynamic [SourceFilterCatalog] declared by this JS plugin.
  @override
  Future<SourceFilterCatalog> fetchFilterCatalog({
    CancelToken? cancelToken,
  }) async {
    try {
      await ensureLoaded();
      final raw = await runtime.invoke(
        id,
        'getFilterCatalog',
        cancelToken: _bridgeDioCancelToken(cancelToken),
      );
      return _valve.sanitizeFilterCatalog(raw, sourceId: id);
    } on CloudflareChallengeException {
      rethrow;
    } catch (_) {
      return defaultFilterCatalog;
    }
  }

  /// Fetches optional declarative source capabilities via `getCapabilities()`.
  @override
  Future<VideoSourceCapabilities> fetchCapabilities({
    CancelToken? cancelToken,
  }) async {
    try {
      await ensureLoaded();
      final raw = await runtime.invoke(
        id,
        'getCapabilities',
        cancelToken: _bridgeDioCancelToken(cancelToken),
      );
      final caps = _valve.sanitizeCapabilities(raw, sourceId: id);
      _defaultCoverHeaders = caps.defaultCoverHeaders;
      onCoverHeadersUpdated?.call(id, _defaultCoverHeaders);
      return caps;
    } on CloudflareChallengeException {
      rethrow;
    } catch (_) {
      return VideoSourceCapabilities(defaultCoverHeaders: _defaultCoverHeaders);
    }
  }

  @override
  Future<List<({String chid, String name})>> fetchRemoteCategories({
    CancelToken? cancelToken,
  }) async {
    try {
      final catalog = await fetchFilterCatalog(cancelToken: cancelToken);
      return [
        for (final cat in catalog.categories)
          if (cat.channelId.isNotEmpty) (chid: cat.channelId, name: cat.label),
      ];
    } on CloudflareChallengeException {
      rethrow;
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async {
    await ensureLoaded();
    final raw = await _invokeOrThrowDataSource(
      'getRecommend',
      cancelToken: cancelToken,
    );
    return _valve.sanitizeVideoList(
      raw,
      sourceId: id,
      sourceIsNsfw: isNsfw,
    );
  }

  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1,
    String order = '',
    String keyword = '',
    String channel = '',
    String tags = '',
    int limit = 20,
    Map<String, Object?> filters = const {},
    VideoEntityFilter? entityFilter,
    CancelToken? cancelToken,
  }) async {
    await ensureLoaded();
    final cleanFilters = <String, Object?>{};
    for (final entry in filters.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) continue;
      final value = entry.value;
      if (value is String) {
        final trimmed = value.trim();
        if (trimmed.isNotEmpty) cleanFilters[key] = trimmed;
      } else if (value is List) {
        final list = [
          for (final item in value)
            if (item != null && item.toString().trim().isNotEmpty)
              item.toString().trim(),
        ];
        if (list.isNotEmpty) cleanFilters[key] = list;
      }
    }
    final query = <String, Object?>{
      'page': page < 1 ? 1 : page,
      'order': order,
      'keyword': keyword,
      'channel': channel,
      'tags': tags,
      'limit': limit.clamp(1, JsPayloadValve.kMaxVideosPerPage),
      if (cleanFilters.isNotEmpty) 'filters': cleanFilters,
      if (entityFilter != null && entityFilter.value.trim().isNotEmpty)
        'entityFilter': entityFilter.toQueryMap(),
    };
    final raw = await _invokeOrThrowDataSource(
      'getVideoLists',
      args: [query],
      cancelToken: cancelToken,
    );
    return _valve.sanitizeVideoPage(
      raw,
      sourceId: id,
      sourceIsNsfw: isNsfw,
      fallbackPage: page < 1 ? 1 : page,
      fallbackPageSize: limit,
    );
  }

  @override
  Future<VideoPageResult> queryVideoLists({
    int page = 1,
    String order = '',
    String keyword = '',
    String channel = '',
    String tags = '',
    int limit = 20,
    Map<String, Object?> filters = const {},
    VideoEntityFilter? entityFilter,
    CancelToken? cancelToken,
  }) {
    return getVideoLists(
      page: page,
      order: order,
      keyword: keyword,
      channel: channel,
      tags: tags,
      limit: limit,
      filters: filters,
      entityFilter: entityFilter,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<VideoItem?> getVideoDetail(
    String id, {
    CancelToken? cancelToken,
  }) async {
    await ensureLoaded();
    final raw = await _invokeOrThrowDataSource(
      'getVideoDetail',
      args: [id],
      cancelToken: cancelToken,
    );
    return _valve.sanitizeVideoItem(
      raw,
      sourceId: this.id,
      sourceIsNsfw: isNsfw,
    );
  }

  @override
  Future<VideoCommentsPage> getVideoComments(
    String videoId, {
    int page = 1,
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    await ensureLoaded();
    final trimmedCursor = cursor?.trim();
    final query = <String, Object?>{
      'videoId': videoId,
      'page': page < 1 ? 1 : page,
      if (trimmedCursor != null && trimmedCursor.isNotEmpty)
        'cursor': trimmedCursor,
    };
    final raw = await _invokeOrThrowDataSource(
      'getVideoComments',
      args: [query],
      cancelToken: cancelToken,
    );
    return _valve.sanitizeCommentsPage(raw, sourceId: id);
  }

  @override
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) async {
    await ensureLoaded();
    final raw = await _invokeOrThrowDataSource(
      'searchVideos',
      args: [
        {
          'keyword': keyword,
          'page': page < 1 ? 1 : page,
        },
      ],
      cancelToken: cancelToken,
    );
    return _valve.sanitizeVideoPage(
      raw,
      sourceId: id,
      sourceIsNsfw: isNsfw,
      fallbackPage: page < 1 ? 1 : page,
    );
  }

  Future<Object?> _invokeOrThrowDataSource(
    String methodName, {
    Object? args,
    CancelToken? cancelToken,
  }) async {
    try {
      return await runtime.invoke(
        id,
        methodName,
        args: args,
        cancelToken: _bridgeDioCancelToken(cancelToken),
      );
    } on CloudflareChallengeException {
      rethrow;
    } on DataSourceException {
      rethrow;
    } on JsSandboxException catch (e) {
      if (isJsPluginQuarantineError(e)) rethrow;
      if (e.message.contains('429')) {
        throw DataSourceException(429, e.message);
      }
      throw DataSourceException(500, e.message);
    }
  }
}
