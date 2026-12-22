import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'cdn_hls_probe_helper.dart';
import 'cdn_node_model.dart';
import 'cdn_probe_diagnostics.dart';

export 'cdn_node_model.dart' show CdnNode;

/// Concurrent Range probe engine for CDN lines.
class CdnSpeedTester {
  CdnSpeedTester({
    required this.dio,
    this.onDiagnostic,
    @visibleForTesting this.allowLoopbackForTest = false,
    @visibleForTesting this.dnsLookup,
    @visibleForTesting this.socketConnector,
  });

  static const int testChunkBytes = 512 * 1024;
  static const int hlsSegmentProbeBytes = 256 * 1024;
  static const int hlsSegmentMaxWindowMs = 2000;
  static const int fastStartupChunkBytes = 32 * 1024;
  static const int maxProbeWindowMs = 1500;
  static const int minThroughputBytes = 16 * 1024;
  static const int minThroughputElapsedMs = 20;
  static const int maxRedirects = 5;

  final Dio dio;
  final void Function(ZakoLogLevel level, String tag, String message)? onDiagnostic;
  final bool allowLoopbackForTest;
  final JsDnsLookup? dnsLookup;
  final JsSocketConnector? socketConnector;

  ({
    List<String> urls,
    List<String> names,
    List<Map<String, String>> lineHeaders,
  }) _sanitizeAndCapNodes(
    List<String> urls, {
    List<String>? names,
    List<Map<String, String>>? lineHeaders,
  }) => sanitizeAndCapCdnNodes(
    urls,
    maxNodes: CdnSmartRouter.maxCandidateNodes,
    allowLoopbackForTest: allowLoopbackForTest,
    names: names,
    lineHeaders: lineHeaders,
    onDiagnostic: onDiagnostic,
  );

  ({Dio dio, bool ownsDio}) _createGuardedProbeDio() {
    if (dio.httpClientAdapter is! IOHttpClientAdapter &&
        dio.httpClientAdapter is! ZakoCanonicalHttpAdapter) {
      return (dio: dio, ownsDio: false);
    }
    final opts = dio.options;
    final guarded = Dio(
      BaseOptions(
        connectTimeout: opts.connectTimeout,
        receiveTimeout: opts.receiveTimeout,
        sendTimeout: opts.sendTimeout,
        headers: Map<String, dynamic>.of(opts.headers),
        followRedirects: false,
        maxRedirects: 0,
        validateStatus: (status) => status != null && status < 500,
      ),
    )..httpClientAdapter = JsNetworkGuard.createPinnedCanonicalAdapter(
        connectionTimeout: opts.connectTimeout,
        dnsLookup: dnsLookup,
        socketConnector: socketConnector,
        allowLoopbackForTest: allowLoopbackForTest,
      );
    return (dio: guarded, ownsDio: true);
  }

  /// Compares two probed nodes without penalizing fast large-payload transfers
  /// that finished in under [minThroughputElapsedMs] (where `speedBps` is `-1`
  /// to prevent 1ms display distortion).
  static int compareNodesByRank(CdnNode a, CdnNode b) {
    if (a.testSuccess != b.testSuccess) return a.testSuccess ? -1 : 1;
    final aScore = a.speedBps >= 0 ? a.speedBps : (a.probedBytes >= minThroughputBytes ? (a.probedBytes * 1000) ~/ minThroughputElapsedMs : -1);
    final bScore = b.speedBps >= 0 ? b.speedBps : (b.probedBytes >= minThroughputBytes ? (b.probedBytes * 1000) ~/ minThroughputElapsedMs : -1);
    final speedCmp = bScore.compareTo(aScore);
    if (speedCmp != 0) return speedCmp;
    if (a.latencyMs < 0 && b.latencyMs < 0) return a.index.compareTo(b.index);
    if (a.latencyMs < 0) return 1;
    if (b.latencyMs < 0) return -1;
    return a.latencyMs.compareTo(b.latencyMs);
  }

  /// Probes all [urls] concurrently and returns nodes sorted by success,
  /// descending throughput (`speedBps`), and ascending latency (`latencyMs`).
  Future<List<CdnNode>> testAllNodes(
    List<String> urls, {
    List<String>? names,
    List<Map<String, String>>? lineHeaders,
    void Function(CdnNode node)? onNodeTested,
    CancelToken? cancelToken,
  }) async {
    final filtered = _sanitizeAndCapNodes(
      urls,
      names: names,
      lineHeaders: lineHeaders,
    );
    if (filtered.urls.isEmpty) return const [];
    final futures = <Future<CdnNode>>[
      for (var i = 0; i < filtered.urls.length; i++)
        testSingleNode(
          i,
          filtered.urls[i],
          name: filtered.names[i],
          headers: filtered.lineHeaders[i],
          cancelToken: cancelToken,
        ).then((node) {
          onNodeTested?.call(node);
          return node;
        }),
    ];
    final results = await Future.wait(futures);
    final sorted = List<CdnNode>.from(results)
      ..sort(compareNodesByRank);
    return sorted;
  }

  /// Measures TTFB latency and burst throughput for a single CDN URL.
  Future<CdnNode> testSingleNode(
    int index,
    String url, {
    String? name,
    Map<String, String> headers = const {},
    int chunkBytes = testChunkBytes,
    Duration? connectTimeout,
    Duration? receiveTimeout,
    CancelToken? cancelToken,
  }) async {
    final nodeName = (name != null && name.trim().isNotEmpty) ? name.trim() : '线路 ${index + 1}';
    var probeKind = inferCdnProbeKind(url);
    Uri currentUri;
    Map<String, String> safeHeaders;
    try {
      currentUri = JsNetworkGuard.validateDownstreamUrl(
        url,
        allowLoopbackForTest: allowLoopbackForTest,
      );
      safeHeaders = sanitizeHttpHeaders(headers);
    } on JsSecurityViolationException catch (e) {
      onDiagnostic?.call(
        ZakoLogLevel.warn,
        'CdnSpeedTester',
        'Blocked CDN probe ($nodeName): ${e.message}',
      );
      return CdnNode(
        index: index, name: nodeName, url: url, testSuccess: false,
        probeKind: probeKind, errorType: describeCdnProbeError(e),
      );
    }

    final guarded = _createGuardedProbeDio();
    final probeDio = guarded.dio;
    final connectWatch = Stopwatch()..start();
    try {
      final baseHeaders = <String, String>{
        'User-Agent': kDefaultNetworkUserAgent,
        ...safeHeaders,
      };
      if (isHlsProbeCandidate(currentUri.toString())) {
        return await _probeHlsNode(
          probeDio: probeDio, index: index, nodeName: nodeName, originalUrl: url,
          manifestUri: currentUri, baseHeaders: baseHeaders, safeHeaders: safeHeaders,
          chunkBytes: chunkBytes, connectWatch: connectWatch,
          connectTimeout: connectTimeout, receiveTimeout: receiveTimeout,
          cancelToken: cancelToken,
        );
      }
      final fetched = await fetchGuardedProbeResponse(
        dio: probeDio, startUri: currentUri,
        headers: {...baseHeaders, 'Range': 'bytes=0-${chunkBytes - 1}'},
        maxRedirects: maxRedirects, allowLoopbackForTest: allowLoopbackForTest,
        connectTimeout: connectTimeout, receiveTimeout: receiveTimeout, cancelToken: cancelToken,
      );
      final latencyMs = connectWatch.elapsedMilliseconds;
      final response = fetched.response;
      if (response == null) {
        return CdnNode(
          index: index, name: nodeName, url: url, headers: safeHeaders,
          statusCode: fetched.failedStatusCode, probeKind: probeKind,
          testSuccess: false, errorType: fetched.errorType ?? 'redirect_failed',
        );
      }
      final statusCode = response.statusCode ?? 0;
      probeKind = inferCdnProbeKind(
        fetched.finalUri.toString(), contentType: response.headers.value('content-type'),
      );
      if (statusCode < 200 || statusCode >= 300 || response.data == null) {
        final bodyPreview = await HttpDiagnosticFormatter.readBodyPreviewFromStream(
          response.data?.stream,
          contentType: response.headers.value('content-type'),
          declaredByteLength: int.tryParse(response.headers.value('content-length') ?? ''),
        );
        final clues = HttpDiagnosticFormatter.formatCompactUpstreamClues(
          responseHeaders: response.headers,
          bodyPreview: bodyPreview,
        );
        return CdnNode(
          index: index, name: nodeName, url: url, headers: safeHeaders,
          latencyMs: latencyMs, statusCode: statusCode, probeKind: probeKind,
          testSuccess: false, errorType: 'HttpStatus($statusCode)',
          errorDetail: clues.isEmpty ? null : clues,
        );
      }
      if (isHlsProbeCandidate(
        fetched.finalUri.toString(), contentType: response.headers.value('content-type'),
      )) {
        await response.data!.stream.drain<void>().catchError((_) {});
        return CdnNode(
          index: index, name: nodeName, url: url, headers: safeHeaders,
          latencyMs: latencyMs, statusCode: statusCode, probeKind: 'manifest_only',
          testSuccess: false, errorType: 'manifest_without_segment',
        );
      }
      return await _readProbeBody(
        index: index, nodeName: nodeName, nodeUrl: fetched.finalUri.toString(),
        safeHeaders: safeHeaders, stream: response.data!.stream,
        latencyMs: latencyMs, statusCode: statusCode, probeKind: probeKind,
        byteCap: chunkBytes, maxWindowMs: maxProbeWindowMs, cancelToken: cancelToken,
      );
    } on JsSecurityViolationException catch (e) {
      onDiagnostic?.call(
        ZakoLogLevel.warn,
        'CdnSpeedTester',
        'Blocked CDN probe redirect ($nodeName): ${e.message}',
      );
      return CdnNode(
        index: index, name: nodeName, url: url, headers: safeHeaders,
        probeKind: probeKind, testSuccess: false, errorType: describeCdnProbeError(e),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
      return CdnNode(
        index: index, name: nodeName, url: url, headers: safeHeaders,
        statusCode: e.response?.statusCode, probeKind: probeKind,
        testSuccess: false, errorType: describeCdnProbeError(e),
      );
    } catch (e) {
      return CdnNode(
        index: index, name: nodeName, url: url, headers: safeHeaders,
        probeKind: probeKind, testSuccess: false, errorType: describeCdnProbeError(e),
      );
    } finally {
      if (guarded.ownsDio) {
        probeDio.close(force: true);
      }
    }
  }

  Future<CdnNode> _probeHlsNode({
    required Dio probeDio, required int index, required String nodeName,
    required String originalUrl, required Uri manifestUri,
    required Map<String, String> baseHeaders, required Map<String, String> safeHeaders,
    required int chunkBytes, required Stopwatch connectWatch,
    Duration? connectTimeout, Duration? receiveTimeout, CancelToken? cancelToken,
  }) async {
    final hlsRes = await resolveFirstHlsSegment(
      dio: probeDio, manifestUri: manifestUri, headers: baseHeaders,
      maxRedirects: maxRedirects, allowLoopbackForTest: allowLoopbackForTest,
      connectWatch: connectWatch, connectTimeout: connectTimeout,
      receiveTimeout: receiveTimeout, cancelToken: cancelToken,
    );
    final segUri = hlsRes.segmentUri;
    if (segUri == null) {
      return CdnNode(
        index: index, name: nodeName, url: originalUrl, headers: safeHeaders,
        latencyMs: hlsRes.manifestLatencyMs, statusCode: hlsRes.manifestStatusCode,
        probeKind: 'manifest_only', testSuccess: false,
        errorType: hlsRes.errorType ?? 'manifest_unresolved',
        errorDetail: hlsRes.errorDetail,
      );
    }
    final segWatch = Stopwatch()..start();
    try {
      final segFetched = await fetchGuardedProbeResponse(
        dio: probeDio, startUri: segUri, headers: hlsRes.segmentHeaders,
        maxRedirects: maxRedirects, allowLoopbackForTest: allowLoopbackForTest,
        connectTimeout: connectTimeout, receiveTimeout: receiveTimeout,
        cancelToken: cancelToken,
      );
      final segLatencyMs = segWatch.elapsedMilliseconds;
      final segResp = segFetched.response;
      final segStatus = segResp?.statusCode ?? segFetched.failedStatusCode ?? 0;
      if (segResp == null || segStatus < 200 || segStatus >= 300 || segResp.data == null) {
        final bodyPreview = await HttpDiagnosticFormatter.readBodyPreviewFromStream(
          segResp?.data?.stream,
          contentType: segResp?.headers.value('content-type'),
          declaredByteLength: int.tryParse(segResp?.headers.value('content-length') ?? ''),
        );
        final clues = segResp == null
            ? ''
            : HttpDiagnosticFormatter.formatCompactUpstreamClues(
                responseHeaders: segResp.headers,
                bodyPreview: bodyPreview,
              );
        return CdnNode(
          index: index, name: nodeName, url: originalUrl, headers: safeHeaders,
          latencyMs: segLatencyMs, statusCode: segStatus > 0 ? segStatus : null,
          probeKind: 'segment', testSuccess: false,
          errorType: segStatus > 0 ? 'segment_http_$segStatus' : (segFetched.errorType ?? 'segment_failed'),
          errorDetail: clues.isEmpty ? null : clues,
        );
      }
      return await _readProbeBody(
        index: index, nodeName: nodeName, nodeUrl: originalUrl, safeHeaders: safeHeaders,
        stream: segResp.data!.stream, latencyMs: segLatencyMs, statusCode: segStatus,
        probeKind: 'segment', byteCap: math.min(chunkBytes, hlsSegmentProbeBytes),
        maxWindowMs: hlsSegmentMaxWindowMs, cancelToken: cancelToken,
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
      return CdnNode(
        index: index, name: nodeName, url: originalUrl, headers: safeHeaders,
        latencyMs: segWatch.elapsedMilliseconds, statusCode: e.response?.statusCode,
        probeKind: 'segment', testSuccess: false, errorType: describeCdnProbeError(e),
      );
    } catch (e) {
      return CdnNode(
        index: index, name: nodeName, url: originalUrl, headers: safeHeaders,
        latencyMs: segWatch.elapsedMilliseconds, probeKind: 'segment',
        testSuccess: false, errorType: describeCdnProbeError(e),
      );
    }
  }

  Future<CdnNode> _readProbeBody({
    required int index, required String nodeName, required String nodeUrl,
    required Map<String, String> safeHeaders, required Stream<List<int>> stream,
    required int latencyMs, required int statusCode, required String probeKind,
    required int byteCap, required int maxWindowMs, CancelToken? cancelToken,
  }) async {
    var totalRead = 0;
    final readWatch = Stopwatch()..start();
    await for (final chunk in stream) {
      if (cancelToken?.isCancelled ?? false) break;
      totalRead += chunk.length;
      if (totalRead >= byteCap || readWatch.elapsedMilliseconds >= maxWindowMs) break;
    }
    readWatch.stop();
    final rawElapsedMs = readWatch.elapsedMilliseconds;
    final speedBps = (totalRead >= minThroughputBytes && rawElapsedMs >= minThroughputElapsedMs)
        ? (totalRead * 1000) ~/ rawElapsedMs
        : -1;
    return CdnNode(
      index: index, name: nodeName, url: nodeUrl, headers: safeHeaders,
      latencyMs: latencyMs, speedBps: speedBps, statusCode: statusCode,
      probedBytes: totalRead, probeKind: probeKind, isTesting: false,
      testSuccess: totalRead > 0, errorType: totalRead > 0 ? null : 'empty_body',
    );
  }
}

/// Smart CDN line router that coordinates probing and active node selection.
class CdnSmartRouter {
  CdnSmartRouter({required this.speedTester});

  static const int maxCandidateNodes = 12;
  static const Duration _hostCacheTtl = Duration(minutes: 10);

  final CdnSpeedTester speedTester;
  List<String> _sourceUrls = const [];
  List<CdnNode> _nodes = const [];
  CdnNode? _selectedNode;
  bool _isTesting = false;
  CancelToken? _activeCancelToken;
  String? _lastFastestHost;
  DateTime? _lastFastestAt;

  List<String> get sourceUrls => _sourceUrls;
  List<CdnNode> get nodes => _nodes;
  CdnNode? get selectedNode => _selectedNode;
  bool get isTesting => _isTesting;

  void initializeNodes(
    List<String> urls, {
    List<String>? names,
    List<Map<String, String>>? lineHeaders,
  }) {
    final filtered = speedTester._sanitizeAndCapNodes(
      urls,
      names: names,
      lineHeaders: lineHeaders,
    );
    _sourceUrls = List<String>.unmodifiable(filtered.urls);
    _nodes = [
      for (var i = 0; i < filtered.urls.length; i++)
        CdnNode(
          index: i,
          name: filtered.names[i],
          url: filtered.urls[i],
          headers: filtered.lineHeaders[i],
        ),
    ];
    if (_nodes.isEmpty) {
      _selectedNode = null;
    } else if (_selectedNode == null || !_sourceUrls.contains(_selectedNode!.url)) {
      _selectedNode = _nodes.first;
    }
  }

  /// Fast startup selection using winning-host cache and a Happy-Eyeballs race.
  Future<CdnNode> selectFastestForStartup(
    List<String> urls, {
    List<String>? names,
    List<Map<String, String>>? lineHeaders,
  }) async {
    initializeNodes(urls, names: names, lineHeaders: lineHeaders);
    if (_nodes.isEmpty) return const CdnNode(index: 0, name: '线路 1', url: '');
    if (_nodes.length == 1) {
      _selectedNode = _nodes.first;
      return _nodes.first;
    }

    if (_lastFastestHost != null &&
        _lastFastestAt != null &&
        DateTime.now().difference(_lastFastestAt!) < _hostCacheTtl) {
      for (final node in _nodes) {
        if (Uri.tryParse(node.url)?.host == _lastFastestHost) {
          _selectedNode = node;
          speedTester.onDiagnostic?.call(
            ZakoLogLevel.info,
            'CdnSmartRouter',
            formatCdnProbeRoundSummary(
              mode: 'startup',
              nodes: _nodes,
              selected: node,
              reason: 'host_cache_hit',
            ),
          );
          return node;
        }
      }
    }

    final raceToken = CancelToken();
    final completer = Completer<CdnNode>();
    final winners = <CdnNode>[];
    final observedByIdx = <int, CdnNode>{};
    var finishedCount = 0;
    Timer? graceTimer;
    Timer? hardTimer;

    CdnNode pickBestWinner() {
      winners.sort(CdnSpeedTester.compareNodesByRank);
      return winners.first;
    }

    void finishRace(CdnNode winner, String reason) {
      if (completer.isCompleted) return;
      graceTimer?.cancel();
      hardTimer?.cancel();
      if (!raceToken.isCancelled) raceToken.cancel('Startup race completed');
      _selectedNode = winner;
      final host = Uri.tryParse(winner.url)?.host;
      if (winner.testSuccess && host != null && host.isNotEmpty) {
        _lastFastestHost = host;
        _lastFastestAt = DateTime.now();
      }
      _nodes = [for (final n in _nodes) observedByIdx[n.index] ?? (n.index == winner.index ? winner : n)];
      speedTester.onDiagnostic?.call(
        ZakoLogLevel.info,
        'CdnSmartRouter',
        formatCdnProbeRoundSummary(mode: 'startup', nodes: _nodes, selected: winner, reason: reason),
      );
      completer.complete(winner);
    }

    hardTimer = Timer(const Duration(milliseconds: 900), () {
      finishRace(
        winners.isNotEmpty ? pickBestWinner() : _nodes.first,
        winners.isNotEmpty ? 'hard_timeout_best_winner' : 'hard_timeout_fallback_first',
      );
    });

    for (var i = 0; i < _nodes.length; i++) {
      final candidate = _nodes[i];
      unawaited(
        speedTester
            .testSingleNode(
              i, candidate.url, name: candidate.name, headers: candidate.headers,
              chunkBytes: CdnSpeedTester.fastStartupChunkBytes,
              connectTimeout: const Duration(milliseconds: 1200),
              receiveTimeout: const Duration(milliseconds: 1200),
              cancelToken: raceToken,
            )
            .then(
              (node) {
                observedByIdx[i] = node;
                finishedCount++;
                if (node.testSuccess) {
                  winners.add(node);
                  if (winners.length == 1 && !completer.isCompleted) {
                    graceTimer = Timer(
                      const Duration(milliseconds: 80),
                      () => finishRace(pickBestWinner(), 'fastest_startup_race'),
                    );
                  }
                }
                if (finishedCount >= _nodes.length && !completer.isCompleted) {
                  finishRace(
                    winners.isNotEmpty ? pickBestWinner() : _nodes.first,
                    winners.isNotEmpty ? 'all_finished_best' : 'all_failed_fallback_first',
                  );
                }
              },
              onError: (Object err) {
                observedByIdx[i] = candidate.copyWith(testSuccess: false, errorType: describeCdnProbeError(err));
                finishedCount++;
                if (finishedCount >= _nodes.length && !completer.isCompleted) {
                  finishRace(
                    winners.isNotEmpty ? pickBestWinner() : _nodes.first,
                    winners.isNotEmpty ? 'all_finished_best' : 'all_failed_fallback_first',
                  );
                }
              },
            ),
      );
    }

    return completer.future;
  }

  /// Concurrently benchmarks [urls] and selects the highest-throughput node.
  Future<CdnNode> autoSelectFastestNode(
    List<String> urls, {
    List<String>? names,
    List<Map<String, String>>? lineHeaders,
    void Function(List<CdnNode> nodes)? onUpdate,
  }) async {
    cancelTesting();
    initializeNodes(urls, names: names, lineHeaders: lineHeaders);
    _nodes = [for (final n in _nodes) n.copyWith(isTesting: true)];
    _isTesting = true;
    onUpdate?.call(_nodes);

    final token = CancelToken();
    _activeCancelToken = token;

    try {
      final tested = await speedTester.testAllNodes(
        _sourceUrls,
        names: [for (final n in _nodes) n.name],
        lineHeaders: [for (final n in _nodes) n.headers],
        cancelToken: token,
        onNodeTested: (testedNode) {
          _nodes = [
            for (final existing in _nodes)
              if (existing.index == testedNode.index) testedNode else existing,
          ];
          onUpdate?.call(_nodes);
        },
      );
      _nodes = tested;
      _isTesting = false;
      onUpdate?.call(_nodes);

      final hasWinner = tested.any((n) => n.testSuccess);
      final best = tested.where((n) => n.testSuccess).firstOrNull ??
          tested.firstOrNull ??
          CdnNode(index: 0, name: '线路 1', url: _sourceUrls.firstOrNull ?? '');
      _selectedNode = best;
      final host = Uri.tryParse(best.url)?.host;
      if (best.testSuccess && host != null && host.isNotEmpty) {
        _lastFastestHost = host;
        _lastFastestAt = DateTime.now();
      }
      speedTester.onDiagnostic?.call(
        ZakoLogLevel.info,
        'CdnSmartRouter',
        formatCdnProbeRoundSummary(
          mode: 'full',
          nodes: tested,
          selected: best,
          reason: hasWinner ? 'highest_throughput' : 'all_failed_fallback_first',
        ),
      );
      return best;
    } finally {
      _isTesting = false;
      if (identical(_activeCancelToken, token)) _activeCancelToken = null;
    }
  }

  void selectNode(CdnNode node) {
    _selectedNode = node;
  }

  void invalidateHostCache() {
    _lastFastestHost = null;
    _lastFastestAt = null;
  }

  void cancelTesting() {
    _isTesting = false;
    _activeCancelToken?.cancel('Cancelled CDN probing');
    _activeCancelToken = null;
  }
}

/// Provides a lazily constructed [CdnSmartRouter] wired to `speedTestDio`.
final cdnSmartRouterProvider = Provider<CdnSmartRouter>((ref) {
  final clients = ref.watch(networkClientsProvider);
  final logs = ref.read(logsProvider.notifier);
  final router = CdnSmartRouter(
    speedTester: CdnSpeedTester(
      dio: clients.speedTestDio,
      onDiagnostic: (level, tag, message) =>
          logs.appendLog(level.label, tag, message),
    ),
  );
  ref.onDispose(router.cancelTesting);
  return router;
});
