import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import '../source_filter_catalog.dart';
import '../video_data_source.dart';
import 'cos_crypto.dart';
import 'cos_models.dart';

/// Callback type for diagnostic logging inside [CosApiClient].
typedef CosApiDiagnosticLogger =
    void Function(ZakoLogLevel level, String tag, String message);

/// Encrypted CosAV REST API client backed by Dio and background-isolate crypto.
class CosApiClient {
  CosApiClient({
    required this.dio,
    this.baseUrlOverride,
    String? cloudConfigUrl,
    this.onLog,
  }) : _cloudConfigUrl = cloudConfigUrl ?? defaultCloudServerUrl,
       _deviceId = _generateDeviceId();

  static const String _tag = 'CosApiClient';
  static const int defaultPageSize = 30;
  static const String defaultCloudServerUrl =
      'https://di4n3-c01.tos-cn-hongkong.bytepluses.com/cossvr2025.txt';
  static const String defaultApiBaseUrl = 'https://api.cos-dkop.net/api/app/v1';

  final Dio dio;
  final String? baseUrlOverride;
  final String _cloudConfigUrl;
  final CosApiDiagnosticLogger? onLog;
  final String _deviceId;
  String? _resolvedBaseUrl;

  static String _generateDeviceId() {
    final rng = Random.secure();
    const hexChars = '0123456789abcdef';
    return List.generate(32, (_) => hexChars[rng.nextInt(16)]).join();
  }

  String _generateTokenParam() {
    final unixSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return 'CosAppMakeBigMoney,$unixSeconds';
  }

  void _log(ZakoLogLevel level, String message) {
    onLog?.call(level, _tag, message);
  }

  /// Resolves the API base URL from cloud config, falling back to [defaultApiBaseUrl].
  Future<String> getBaseUrl({CancelToken? cancelToken}) async {
    final override = baseUrlOverride?.trim();
    if (override != null && override.isNotEmpty) {
      return override.endsWith('/')
          ? override.substring(0, override.length - 1)
          : override;
    }
    if (_resolvedBaseUrl != null) return _resolvedBaseUrl!;

    try {
      _log(
        ZakoLogLevel.debug,
        'Resolving CosAV base URL from $_cloudConfigUrl',
      );
      final resp = await dio.get<String>(
        _cloudConfigUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 3),
          sendTimeout: const Duration(seconds: 3),
          headers: const {'User-Agent': kDefaultNetworkUserAgent},
        ),
      );
      final statusCode = resp.statusCode ?? 0;
      if (statusCode >= 200 && statusCode < 300) {
        final encrypted = (resp.data ?? '').trim();
        if (encrypted.isNotEmpty) {
          final decrypted = (await CosCrypto.decryptInIsolate(encrypted)).trim();
          if (isHttpUrl(decrypted)) {
            final normalized = decrypted.endsWith('/')
                ? decrypted.substring(0, decrypted.length - 1)
                : decrypted;
            _resolvedBaseUrl = normalized;
            _log(ZakoLogLevel.info, 'Resolved cloud API URL: $normalized');
            return normalized;
          }
        }
      }
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
      _log(
        ZakoLogLevel.warn,
        'Cloud bootstrap failed, falling back to default API URL: ${e.message}',
      );
    } catch (e) {
      _log(
        ZakoLogLevel.warn,
        'Cloud bootstrap error, falling back to default API URL: $e',
      );
    }

    _resolvedBaseUrl = defaultApiBaseUrl;
    return defaultApiBaseUrl;
  }

  Future<dynamic> _executeGet(
    String pathAndQuery, {
    CancelToken? cancelToken,
  }) async {
    final baseUrl = await getBaseUrl(cancelToken: cancelToken);
    final url = '$baseUrl$pathAndQuery';

    final response = await dio.get<String>(
      url,
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.plain,
        headers: {
          'Content-Type': 'application/json',
          'Tokenparam': _generateTokenParam(),
          'userParams': '',
          'X-Device-Id': _deviceId,
          'User-Agent': kDefaultNetworkUserAgent,
        },
      ),
    );

    final statusCode = response.statusCode ?? 0;
    if (statusCode == 429) {
      throw const CosApiException(429, '搜索请求过于频繁，请稍候再试');
    }
    if (statusCode < 200 || statusCode >= 300) {
      throw CosApiException(statusCode, 'API error: HTTP $statusCode');
    }

    final rawBody = response.data ?? '';
    if (rawBody.trim().isEmpty) {
      throw const CosApiException(-1, '服务端返回空响应');
    }

    final envelopeResult =
        await CosCrypto.parseAndDecryptEnvelopeInIsolate(rawBody);
    if (envelopeResult.hasError) {
      final code = envelopeResult.errorCode ?? -1;
      final msg = envelopeResult.errorMessage ?? '服务业务异常 (code=$code)';
      _log(ZakoLogLevel.warn, 'API error on $pathAndQuery: [$code] $msg');
      throw CosApiException(code, msg);
    }
    return envelopeResult.payload;
  }

  /// Fetches recommended videos (`/video/recommend`).
  Future<List<CosVideoItem>> getVideoRecommend({
    CancelToken? cancelToken,
  }) async {
    final payload = await _executeGet(
      '/video/recommend',
      cancelToken: cancelToken,
    );
    if (payload is List) {
      return [
        for (final item in payload)
          if (item is Map<String, dynamic>)
            CosVideoItem.fromJson(item)
          else if (item is Map)
            CosVideoItem.fromJson(Map<String, dynamic>.from(item)),
      ];
    }
    if (payload is Map<String, dynamic>) {
      return CosVideoListResponse.fromJson(payload).items;
    }
    if (payload is Map) {
      return CosVideoListResponse.fromJson(
        Map<String, dynamic>.from(payload),
      ).items;
    }
    return const [];
  }

  /// Fetches available video channels (`/video/categories`).
  Future<List<({String chid, String name})>> getVideoCategories({
    CancelToken? cancelToken,
  }) async {
    final payload = await _executeGet(
      '/video/categories',
      cancelToken: cancelToken,
    );
    final rawList = switch (payload) {
      List() => payload,
      Map() => payload['categories'] ?? payload['lists'] ?? payload['data'],
      _ => null,
    };
    if (rawList is! List) return const [];

    final channels = <({String chid, String name})>[];
    for (final item in rawList) {
      if (item is! Map) continue;
      final chid = (item['CHID'] ?? item['chid'] ?? item['id'] ?? '')
          .toString()
          .trim();
      final name = (item['name'] ?? item['title'] ?? '').toString().trim();
      if (chid.isEmpty ||
          name.isEmpty ||
          chid.toLowerCase() == 'cos' ||
          name == 'COS图') {
        continue;
      }
      channels.add((chid: chid, name: name));
    }
    return channels;
  }

  /// Fetches paginated video lists (`/video/lists`) translating 1-based domain
  /// [page] to CosAV's 0-based backend `page` (`currentPage - 1`).
  Future<CosVideoListResponse> getVideoLists({
    int page = 1,
    String order = '',
    String keyword = '',
    String channel = '',
    String tags = '',
    int limit = defaultPageSize,
    CancelToken? cancelToken,
  }) async {
    final safePage = page < 1 ? 1 : page;
    final apiPage = safePage - 1;
    final params = <String>[];
    if (keyword.isNotEmpty) {
      params.add('kw=${Uri.encodeQueryComponent(keyword)}');
    }
    if (channel.isNotEmpty) {
      params.add('ct=${Uri.encodeQueryComponent(channel)}');
    }
    if (tags.isNotEmpty) {
      params.add('tags=${Uri.encodeQueryComponent(tags)}');
    }
    if (order.isNotEmpty) {
      params.add('order=${Uri.encodeQueryComponent(order)}');
    }
    params.add('page=$apiPage');
    params.add('limit=$limit');

    final pathAndQuery = '/video/lists?${params.join('&')}';
    final payload = await _executeGet(pathAndQuery, cancelToken: cancelToken);
    final parsed = switch (payload) {
      Map<String, dynamic>() => CosVideoListResponse.fromJson(payload),
      Map() => CosVideoListResponse.fromJson(Map<String, dynamic>.from(payload)),
      _ => const CosVideoListResponse(),
    };

    if (parsed.code != null && parsed.code != 0 && parsed.code != 200) {
      final errMsg = parsed.msg ??
          parsed.message ??
          (parsed.code == 429
              ? '搜索请求过于频繁，请稍候再试'
              : '服务端返回异常 (code=${parsed.code})');
      throw CosApiException(parsed.code!, errMsg);
    }
    return parsed;
  }

  /// Fetches full video metadata, lines, comments, and `cnxh` related items.
  Future<CosVideoItem?> getVideoDetail(
    String id, {
    CancelToken? cancelToken,
  }) async {
    final encodedId = Uri.encodeQueryComponent(id);
    final payload = await _executeGet(
      '/video/videoinfo?id=$encodedId',
      cancelToken: cancelToken,
    );
    if (payload is Map<String, dynamic>) {
      return CosVideoItem.fromJson(payload);
    }
    if (payload is Map) {
      return CosVideoItem.fromJson(Map<String, dynamic>.from(payload));
    }
    return null;
  }

  /// Searches videos by [keyword] at 1-based [page] matching original CosAV search parameters.
  Future<CosVideoListResponse> searchVideos(
    String keyword, {
    int page = 1,
    String order = '',
    int limit = defaultPageSize,
    CancelToken? cancelToken,
  }) {
    return getVideoLists(
      page: page,
      order: order,
      keyword: keyword,
      limit: limit,
      cancelToken: cancelToken,
    );
  }
}

/// Built-in CosAV data source backed by [CosApiClient].
class CosAvDataSource extends VideoDataSource {
  CosAvDataSource(this._apiClient);

  final CosApiClient _apiClient;

  @override
  String get id => 'cosav';

  @override
  String get displayName => 'CosAV';

  @override
  SourceFilterCatalog get defaultFilterCatalog => kDefaultCosAvFilterCatalog;

  @override
  Map<String, String> get defaultStreamHeaders => const {
        'Referer': 'https://api.cos-dkop.net/',
      };

  @override
  Dio? get probeDio => _apiClient.dio;

  @override
  Future<List<({String chid, String name})>> fetchRemoteCategories({
    CancelToken? cancelToken,
  }) =>
      _apiClient.getVideoCategories(cancelToken: cancelToken);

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

/// Provides the shared [CosApiClient] instance.
final cosApiClientProvider = Provider<CosApiClient>((ref) {
  final clients = ref.watch(networkClientsProvider);
  return CosApiClient(
    dio: clients.apiDio,
    onLog: createSourceLogForwarder(ref),
  );
});
