import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'cdn_node_model.dart';
import 'cdn_probe_diagnostics.dart';
import 'cdn_speed_tester.dart';

export 'cdn_node_model.dart' show CdnNode;
export 'cdn_speed_tester.dart' show CdnSpeedTester;

/// Smart CDN line router that coordinates probing and active node selection.
class CdnSmartRouter {
  CdnSmartRouter({required this.speedTester});

  static const int maxCandidateNodes = kMaxCdnCandidateNodes;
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
    final filtered = speedTester.sanitizeAndCapNodes(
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
