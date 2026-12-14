import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import '../source_filter_catalog.dart';
import '../video_data_source.dart';
import 'jav_guru_dom_helpers.dart';
import 'jav_guru_hls_quality_helper.dart';
import 'jav_guru_parser.dart';
import 'jav_guru_stream_resolver.dart';

/// Reads the persisted Cookie & User-Agent clearance pair for a source.
typedef SourceClearanceReader = ({String cookie, String userAgent}) Function();

/// Diagnostic logger callback shared by data sources.
typedef SourceDiagnosticLogger =
    void Function(ZakoLogLevel level, String tag, String message);

/// Callback invoked when WordPress taxonomy links are discovered in HTML pages.
typedef JavGuruTaxonomyListener =
    void Function(
      List<({String label, String slug})> categories,
      List<({String label, String slug})> tags,
    );

/// [VideoDataSource] plugin scraping `jav.guru` HTML pages and propagating
/// [CloudflareChallengeException] when manual human verification is required.
class JavGuruDataSource extends VideoDataSource {
  JavGuruDataSource({
    required this.dio,
    required this.clearanceReader,
    this.baseUrl = defaultBaseUrl,
    this.onLog,
    this.onTaxonomiesDiscovered,
  });

  static const String _tag = 'JavGuruDataSource';
  static const String defaultBaseUrl = 'https://jav.guru';

  final Dio dio;
  final SourceClearanceReader clearanceReader;
  final String baseUrl;
  final SourceDiagnosticLogger? onLog;
  final JavGuruTaxonomyListener? onTaxonomiesDiscovered;
  JavGuruStreamResolver? _streamResolver;

  @override
  String get id => JavGuruParser.sourceId;

  @override
  String get displayName => 'JavGuru';

  @override
  SourceFilterCatalog get defaultFilterCatalog => kDefaultJavGuruFilterCatalog;

  @override
  String? get webChallengeEntryUrl => '$_cleanBaseUrl/';

  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('jg_');

  @override
  bool get supportsQualitySelection => true;

  @override
  Dio? get probeDio => dio;

  @override
  StreamLineResolver? get streamResolver => _streamResolver ??= JavGuruStreamResolver(
        dio: dio,
        clearanceReader: clearanceReader,
        onLog: onLog,
      );

  @override
  Future<int?> estimateStreamBytes({
    required String url,
    Map<String, String> headers = const {},
    int? durationSeconds,
    int? bandwidth,
    CancelToken? cancelToken,
  }) {
    final clearance = clearanceReader();
    final ua = clearance.userAgent.trim().isNotEmpty
        ? clearance.userAgent.trim()
        : kDefaultNetworkUserAgent;
    final cookie = clearance.cookie.trim();
    final mergedHeaders = <String, String>{
      'User-Agent': ua,
      'Referer': '$_cleanBaseUrl/',
      if (cookie.isNotEmpty) 'Cookie': cookie,
      ...headers,
    };
    return JavGuruHlsQualityHelper.estimateHlsUrlBytes(
      dio: dio,
      url: url,
      headers: mergedHeaders,
      durationSeconds: durationSeconds,
      bandwidth: bandwidth,
      cancelToken: cancelToken,
    );
  }

  String get _cleanBaseUrl => baseUrl.endsWith('/')
      ? baseUrl.substring(0, baseUrl.length - 1)
      : baseUrl;

  void _log(ZakoLogLevel level, String message) {
    onLog?.call(level, _tag, message);
  }

  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async {
    final result = await getVideoLists(page: 1, cancelToken: cancelToken);
    return result.items;
  }

  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1,
    String order = '',
    String keyword = '',
    String channel = '',
    String tags = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) async {
    final safePage = page < 1 ? 1 : page;
    final requestUrl = _buildListUrl(
      page: safePage,
      order: order,
      keyword: keyword,
      channel: channel,
      tags: tags,
    );

    final html = await _fetchHtml(requestUrl, cancelToken: cancelToken);
    final parsed = await JavGuruParser.parseListWithTaxonomiesAsync(html);
    if (parsed.categories.isNotEmpty || parsed.tags.isNotEmpty) {
      onTaxonomiesDiscovered?.call(parsed.categories, parsed.tags);
    }
    final items = parsed.items;
    final totalCount = items.isEmpty
        ? 0
        : (parsed.hasNextPage || items.length >= limit)
        ? safePage * items.length + items.length
        : (safePage - 1) * limit + items.length;

    return VideoPageResult(
      items: items,
      totalCount: totalCount,
      page: safePage,
    );
  }

  @override
  Future<VideoItem?> getVideoDetail(
    String id, {
    CancelToken? cancelToken,
  }) async {
    final detailUrl = JavGuruDomHelpers.buildDetailUrl(id, baseUrl: _cleanBaseUrl);
    final html = await _fetchHtml(detailUrl, cancelToken: cancelToken);
    return JavGuruParser.parseDetailAsync(id, html);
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
      cancelToken: cancelToken,
    );
  }

  String _slugify(String raw) =>
      Uri.encodeComponent(raw.toLowerCase().replaceAll(RegExp(r'\s+'), '-'));

  String _buildListUrl({
    required int page,
    required String order,
    required String keyword,
    required String channel,
    required String tags,
  }) {
    final trimmedKeyword = keyword.trim();
    final trimmedChannel = channel.trim();
    final trimmedTags = tags.trim();
    final normalizedOrder = order.trim().toLowerCase();

    String url;
    if (trimmedChannel.isNotEmpty) {
      final catSlug = _slugify(trimmedChannel);
      url = page == 1
          ? '$_cleanBaseUrl/category/$catSlug/'
          : '$_cleanBaseUrl/category/$catSlug/page/$page/';
      final combinedSearch = [
        if (trimmedKeyword.isNotEmpty) trimmedKeyword,
        if (trimmedTags.isNotEmpty) trimmedTags.replaceAll('-', ' '),
      ].join(' ').trim();
      if (combinedSearch.isNotEmpty) {
        url = '$url?s=${Uri.encodeQueryComponent(combinedSearch)}';
      }
    } else if (trimmedTags.isNotEmpty) {
      final tagSlug = _slugify(trimmedTags);
      url = page == 1
          ? '$_cleanBaseUrl/tag/$tagSlug/'
          : '$_cleanBaseUrl/tag/$tagSlug/page/$page/';
      if (trimmedKeyword.isNotEmpty) {
        url = '$url?s=${Uri.encodeQueryComponent(trimmedKeyword)}';
      }
    } else if (trimmedKeyword.isNotEmpty) {
      final encoded = Uri.encodeQueryComponent(trimmedKeyword);
      url = page == 1
          ? '$_cleanBaseUrl/?s=$encoded'
          : '$_cleanBaseUrl/page/$page/?s=$encoded';
    } else {
      url = page == 1 ? '$_cleanBaseUrl/' : '$_cleanBaseUrl/page/$page/';
    }

    if (normalizedOrder == 'mv') {
      final uri = Uri.parse(url);
      final nextParams = Map<String, String>.from(uri.queryParameters)
        ..['orderby'] = 'views';
      return uri.replace(queryParameters: nextParams).toString();
    }
    return url;
  }

  Future<String> _fetchHtml(
    String requestUrl, {
    CancelToken? cancelToken,
  }) async {
    final clearance = clearanceReader();
    final ua = clearance.userAgent.trim().isNotEmpty
        ? clearance.userAgent.trim()
        : kDefaultNetworkUserAgent;
    final cookie = clearance.cookie.trim();

    final headers = <String, dynamic>{
      'User-Agent': ua,
      'Referer': '$_cleanBaseUrl/',
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      if (cookie.isNotEmpty) 'Cookie': cookie,
    };

    _log(ZakoLogLevel.debug, 'GET $requestUrl');
    final response = await dio.get<String>(
      requestUrl,
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.plain,
        headers: headers,
        validateStatus: (code) => code != null && code < 600,
      ),
    );

    final statusCode = response.statusCode;
    final body = response.data ?? '';

    if (JavGuruParser.isCloudflareChallenge(
      statusCode: statusCode,
      body: body,
      headers: response.headers.map,
    )) {
      _log(
        ZakoLogLevel.warn,
        'Cloudflare challenge encountered ($statusCode) at $requestUrl',
      );
      throw CloudflareChallengeException(
        sourceId: id,
        targetUrl: requestUrl,
      );
    }

    if (statusCode == null || statusCode < 200 || statusCode >= 400) {
      _log(ZakoLogLevel.warn, 'HTTP $statusCode from $requestUrl');
      throw DioException.badResponse(
        statusCode: statusCode ?? 0,
        requestOptions: response.requestOptions,
        response: response,
      );
    }

    return body;
  }
}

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
    onLog: createSourceLogForwarder(ref),
    onTaxonomiesDiscovered: (categories, tags) {
      ref
          .read(sourceFilterCatalogStoreProvider.notifier)
          .mergeJavGuruTaxonomies(categories: categories, tags: tags);
    },
  );
});
