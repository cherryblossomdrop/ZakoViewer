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

/// Unified stream line resolver backed by a sandboxed JS plugin's `resolveStream`
/// export (falling back to direct URL pass-through when `line.isDirect == true`
/// and `resolveStream` is not exported) and gated by [JsPayloadValve].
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
            'id': line.effectiveId,
            'name': line.name,
            'url': safeLineUrl,
            'headers': line.headers,
            'isDirect': line.isDirect,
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
      if (line.isDirect && e.message.contains('Exported method not found')) {
        return _directFallback(safeLineUrl, line.headers);
      }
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
      if (line.isDirect) {
        return _directFallback(safeLineUrl, line.headers);
      }
      onLog?.call(
        ZakoLogLevel.debug,
        '[JsStreamResolver:$pluginId]',
        'Stream resolve returned empty/rejected payload: ${formatLogFields({'line': line.name, 'rawNull': raw == null})}',
      );
    }
    return sanitized;
  }

  ResolvedStreamResult _directFallback(
    String safeUrl,
    Map<String, String> rawHeaders,
  ) {
    final headers = valve.sanitizeHeadersMap(rawHeaders, sourceId: pluginId);
    return ResolvedStreamResult(
      url: safeUrl,
      headers: headers,
      capabilities: StreamLineCapabilities(
        isHls: safeUrl.toLowerCase().contains('.m3u8'),
        supportsSizeEstimate: true,
      ),
    );
  }

  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) =>
      _durationCache[rawLineUrl];
}

/// Generic [VideoDataSource] adapter executing a sandboxed `apiVersion: 2` JS
/// plugin and passing every response through [JsPayloadValve].
class JsVideoDataSource extends VideoDataSource {
  JsVideoDataSource({
    required this.manifest,
    required this.runtime,
    required this.ensureLoaded,
    this.probeDio,
    JsPluginLogCallback? onLog,
    this.supportsHomeSections = false,
    this.supportsQualitySelection = true,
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
  final bool supportsHomeSections;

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
  Future<List<HomeSection>> getHomeSections({CancelToken? cancelToken}) async {
    try {
      await ensureLoaded();
      final raw = await runtime.invoke(
        id,
        'getHomeSections',
        cancelToken: _bridgeDioCancelToken(cancelToken),
      );
      return _valve.sanitizeHomeSections(
        raw,
        sourceId: id,
        sourceIsNsfw: isNsfw,
      );
    } on CloudflareChallengeException {
      rethrow;
    } on JsSandboxException catch (e) {
      if (isJsPluginQuarantineError(e)) rethrow;
      if (e.message.contains('Exported method not found')) {
        return const [];
      }
      if (e.message.contains('429')) {
        throw DataSourceException(429, e.message);
      }
      throw DataSourceException(500, e.message);
    }
  }

  @override
  Future<VideoPageResult> getFeed({
    int page = 1,
    String category = '',
    String sort = '',
    String keyword = '',
    Map<String, Object?> filters = const {},
    VideoEntityFilter? entityFilter,
    int limit = 20,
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
      'category': category,
      'sort': sort,
      'keyword': keyword,
      'limit': limit.clamp(1, JsPayloadValve.kMaxVideosPerPage),
      if (cleanFilters.isNotEmpty) 'filters': cleanFilters,
      if (entityFilter != null && entityFilter.value.trim().isNotEmpty)
        'entityFilter': entityFilter.toQueryMap(),
    };
    final raw = await _invokeOrThrowDataSource(
      'getFeed',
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
  Future<VideoItem?> getDetail(
    String id, {
    CancelToken? cancelToken,
  }) async {
    await ensureLoaded();
    final raw = await _invokeOrThrowDataSource(
      'getDetail',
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
  Future<VideoCommentsPage> getComments(
    String id, {
    int page = 1,
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    await ensureLoaded();
    final trimmedCursor = cursor?.trim();
    final query = <String, Object?>{
      'id': id,
      'page': page < 1 ? 1 : page,
      if (trimmedCursor != null && trimmedCursor.isNotEmpty)
        'cursor': trimmedCursor,
    };
    final raw = await _invokeOrThrowDataSource(
      'getComments',
      args: [query],
      cancelToken: cancelToken,
    );
    return _valve.sanitizeCommentsPage(raw, sourceId: this.id);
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
