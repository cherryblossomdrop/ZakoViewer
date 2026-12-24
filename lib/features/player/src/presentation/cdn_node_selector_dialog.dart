import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import '../../../../core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_select_tile.dart';

/// Opens the CDN node selector dialog backed by real [CdnSmartRouter] probing.
Future<String?> showCdnNodeSelectorDialog({
  required BuildContext context,
  required WidgetRef ref,
  required bool isLocalPlayback,
  List<VideoStreamLine> candidateLines = const [],
  List<String> candidateUrls = const [],
  String? currentSelectedNode,
  String? sourceId,
}) {
  final tokens = AppTokens.of(context);
  final effectiveSourceId = (sourceId != null && sourceId.trim().isNotEmpty)
      ? sourceId.trim()
      : ref.read(settingsProvider).activeSourceId;
  return showDialog<String>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (_) => _CdnNodeSelectorDialog(
      isLocalPlayback: isLocalPlayback,
      candidateLines: candidateLines,
      candidateUrls: candidateUrls,
      currentSelectedNode: currentSelectedNode,
      sourceId: effectiveSourceId,
    ),
  );
}

/// CDN node probing entry displayed in CDN selector dialog.
@immutable
class CdnNodeEntry {
  const CdnNodeEntry({
    required this.index, required this.name, required this.latencyMs, required this.bandwidthLabel,
    this.url = '', this.isTesting = false, this.hasTested = false, this.testSuccess = false,
  });

  final int index;
  final String name;
  final int latencyMs;
  final String bandwidthLabel;
  final String url;
  final bool isTesting;
  final bool hasTested;
  final bool testSuccess;
}

/// Immutable CDN probing state managed by [CdnProbeNotifier].
@immutable
class CdnProbeState {
  const CdnProbeState({this.isTesting = false, required this.nodes});
  final bool isTesting;
  final List<CdnNodeEntry> nodes;
}

/// Manages real [CdnSmartRouter] probing for named or `线路 1..N` candidate lines.
class CdnProbeNotifier extends Notifier<CdnProbeState> {
  CdnSmartRouter? _activeRouter;
  RequestCancelToken? _embedCancelToken;
  List<VideoStreamLine> _candidateLines = const [];
  String? _activeSourceId;

  @override
  CdnProbeState build() {
    ref.onDispose(() {
      _embedCancelToken?.cancel('Disposed');
      _activeRouter?.cancelTesting();
      _activeRouter = null;
    });
    return const CdnProbeState(isTesting: false, nodes: []);
  }

  List<VideoStreamLine> _normalizeLines({
    List<VideoStreamLine> lines = const [],
    List<String> urls = const [],
  }) {
    final seen = <String>{};
    final result = <VideoStreamLine>[];
    if (lines.isNotEmpty) {
      for (final l in lines) {
        final u = l.url.trim();
        if (isHttpUrl(u) && seen.add(u)) {
          final name = l.name.trim().isNotEmpty ? l.name.trim() : '线路 ${result.length + 1}';
          result.add(VideoStreamLine(id: l.id, name: name, url: u, headers: l.headers, isDirect: l.isDirect));
        }
      }
      return result;
    }
    for (final raw in urls) {
      final u = raw.trim();
      if (isHttpUrl(u) && seen.add(u)) {
        result.add(VideoStreamLine(name: '线路 ${result.length + 1}', url: u, isDirect: true));
      }
    }
    return result;
  }

  void setCandidateUrls(List<String> urls, {String? sourceId}) =>
      setCandidateLines(_normalizeLines(urls: urls), sourceId: sourceId);

  void setCandidateLines(List<VideoStreamLine> lines, {String? sourceId}) {
    final normalized = _normalizeLines(lines: lines);
    _candidateLines = normalized;
    final targetSource = (sourceId != null && sourceId.trim().isNotEmpty)
        ? sourceId.trim()
        : (_activeSourceId ?? ref.read(settingsProvider).activeSourceId);
    _activeSourceId = targetSource;
    if (normalized.isEmpty) {
      state = const CdnProbeState(isTesting: false, nodes: []);
      return;
    }
    ref
        .read(sourceLineCacheProvider.notifier)
        .recordLines(targetSource, [for (final l in normalized) l.name]);

    final router = ref.read(cdnSmartRouterProvider);
    final routerNodes = router.nodes;
    final urls = [for (final l in normalized) l.url];
    final matchesRouter = listEquals(router.sourceUrls, urls) ||
        (routerNodes.length == normalized.length &&
            listEquals([for (final n in routerNodes) n.name], [for (final l in normalized) l.name]));
    final routerHasResults = !router.isTesting &&
        routerNodes.any((n) => n.testSuccess || n.latencyMs >= 0 || n.speedBps >= 0);
    if (matchesRouter && routerHasResults && routerNodes.length == normalized.length) {
      state = CdnProbeState(isTesting: false, nodes: _mapNodes(routerNodes, forceHasTested: true));
      return;
    }

    final routerByName = matchesRouter ? {for (final n in routerNodes) n.name: n} : const <String, CdnNode>{};
    state = CdnProbeState(
      isTesting: false,
      nodes: [
        for (var i = 0; i < normalized.length; i++)
          _entryFromLineOrRouter(i, normalized[i], routerByName[normalized[i].name]),
      ],
    );
  }

  CdnNodeEntry _entryFromLineOrRouter(int index, VideoStreamLine line, CdnNode? cached) {
    final hasCached = cached != null &&
        !cached.isTesting &&
        (cached.testSuccess || cached.latencyMs >= 0 || cached.speedBps >= 0);
    return CdnNodeEntry(
      index: index,
      name: line.name,
      latencyMs: hasCached ? cached.latencyMs : -1,
      bandwidthLabel: hasCached ? cached.displaySpeed : '--',
      url: line.url,
      isTesting: false,
      hasTested: hasCached,
      testSuccess: hasCached && cached.testSuccess,
    );
  }

  List<CdnNodeEntry> _mapNodes(List<CdnNode> nodes, {bool forceHasTested = false}) => [
    for (final n in nodes)
      CdnNodeEntry(
        index: n.index,
        name: n.name,
        latencyMs: n.latencyMs,
        bandwidthLabel: n.displaySpeed,
        url: n.url,
        isTesting: n.isTesting,
        hasTested: forceHasTested || !n.isTesting,
        testSuccess: n.testSuccess,
      ),
  ];

  Future<String?> runSpeedTest({
    required bool isLocalPlayback,
    List<VideoStreamLine>? candidateLines,
    List<String>? candidateUrls,
    String? sourceId,
  }) async {
    if (state.isTesting) return null;
    final effectiveLines = (candidateLines != null || candidateUrls != null)
        ? _normalizeLines(lines: candidateLines ?? const [], urls: candidateUrls ?? const [])
        : _candidateLines;
    if (effectiveLines.isEmpty) {
      state = const CdnProbeState(isTesting: false, nodes: []);
      return null;
    }

    _candidateLines = effectiveLines;
    final targetSource = (sourceId != null && sourceId.trim().isNotEmpty)
        ? sourceId.trim()
        : (_activeSourceId ?? ref.read(settingsProvider).activeSourceId);
    _activeSourceId = targetSource;
    ref
        .read(sourceLineCacheProvider.notifier)
        .recordLines(targetSource, [for (final l in effectiveLines) l.name]);
    state = CdnProbeState(
      isTesting: true,
      nodes: [
        for (var i = 0; i < effectiveLines.length; i++)
          CdnNodeEntry(
            index: i, name: effectiveLines[i].name, latencyMs: -1,
            bandwidthLabel: '--', url: effectiveLines[i].url, isTesting: true,
          ),
      ],
    );

    try {
      final router = ref.read(cdnSmartRouterProvider);
      _activeRouter = router;
      final hasResolver = ref
              .read(playbackSourceCoordinatorProvider)
              .resolverForSource(targetSource) !=
          null;
      final needsResolve = hasResolver && effectiveLines.any((l) => !l.isDirect);
      final best = needsResolve
          ? await _runEmbedSpeedTest(router, effectiveLines)
          : await router.autoSelectFastestNode(
              [for (final l in effectiveLines) l.url],
              names: [for (final l in effectiveLines) l.name],
              lineHeaders: [for (final l in effectiveLines) l.headers],
              onUpdate: (updated) {
                if (ref.mounted) state = CdnProbeState(isTesting: true, nodes: _mapNodes(updated));
              },
            );
      if (!ref.mounted) return null;
      if (!needsResolve) {
        state = CdnProbeState(isTesting: false, nodes: _mapNodes(router.nodes, forceHasTested: true));
      }
      if (!isLocalPlayback) {
        ref
            .read(settingsProvider.notifier)
            .setPreferredCdnNode(best.name, sourceId: targetSource);
      }
      return best.name;
    } catch (_) {
      if (!ref.mounted) return null;
      state = CdnProbeState(
        isTesting: false,
        nodes: [
          for (final n in state.nodes)
            CdnNodeEntry(
              index: n.index, name: n.name, latencyMs: n.latencyMs,
              bandwidthLabel: n.bandwidthLabel, url: n.url, hasTested: true, testSuccess: n.testSuccess,
            ),
        ],
      );
      return null;
    }
  }

  Future<CdnNode> _runEmbedSpeedTest(CdnSmartRouter router, List<VideoStreamLine> lines) async {
    _embedCancelToken?.cancel();
    final token = RequestCancelToken();
    _embedCancelToken = token;
    final targetSource = _activeSourceId ?? ref.read(settingsProvider).activeSourceId;
    final resolver = ref.read(playbackSourceCoordinatorProvider).resolverForSource(targetSource);
    final working = [
      for (var i = 0; i < lines.length; i++)
        CdnNode(index: i, name: lines[i].name, url: lines[i].url, headers: lines[i].headers, isTesting: true),
    ];

    Future<CdnNode> probeAt(int idx) async {
      final line = lines[idx];
      var targetUrl = line.url;
      var targetHeaders = line.headers;
      if (!line.isDirect) {
        try {
          final resolved = await resolver?.resolve(line, cancelToken: token);
          if (resolved == null) {
            return CdnNode(
              index: idx, name: line.name, url: line.url, testSuccess: false,
              probeKind: 'manifest', errorType: 'embed_resolve_empty',
            );
          }
          targetUrl = resolved.url;
          targetHeaders = resolved.headers;
        } catch (e) {
          return CdnNode(
            index: idx, name: line.name, url: line.url, testSuccess: false,
            probeKind: 'manifest', errorType: describeCdnProbeError(e),
          );
        }
      }
      return router.speedTester.testSingleNode(
        idx,
        targetUrl,
        name: line.name,
        headers: targetHeaders,
        cancelToken: token,
      );
    }

    final tested = await Future.wait([
      for (var i = 0; i < lines.length; i++)
        probeAt(i).then((node) {
          working[i] = node;
          if (ref.mounted) state = CdnProbeState(isTesting: true, nodes: _mapNodes(working));
          return node;
        }),
    ]);
    final sorted = List<CdnNode>.from(tested)
      ..sort(CdnSpeedTester.compareNodesByRank);
    final hasWinner = sorted.any((n) => n.testSuccess);
    final best = sorted.where((n) => n.testSuccess).firstOrNull ?? sorted.first;
    router.selectNode(best);
    if (ref.mounted) {
      ref.read(logsProvider.notifier).info(
        'CdnProbe',
        formatCdnProbeRoundSummary(
          mode: 'embed',
          nodes: sorted,
          selected: best,
          reason: hasWinner ? 'highest_throughput' : 'all_failed_fallback_first',
        ),
      );
      state = CdnProbeState(isTesting: false, nodes: _mapNodes(sorted, forceHasTested: true));
    }
    return best;
  }
}

final cdnProbeProvider =
    NotifierProvider.autoDispose<CdnProbeNotifier, CdnProbeState>(
      CdnProbeNotifier.new,
    );

class _CdnNodeSelectorDialog extends ConsumerStatefulWidget {
  const _CdnNodeSelectorDialog({
    required this.isLocalPlayback,
    required this.candidateLines,
    required this.candidateUrls,
    this.currentSelectedNode,
    required this.sourceId,
  });

  final bool isLocalPlayback;
  final List<VideoStreamLine> candidateLines;
  final List<String> candidateUrls;
  final String? currentSelectedNode;
  final String sourceId;

  @override
  ConsumerState<_CdnNodeSelectorDialog> createState() =>
      _CdnNodeSelectorDialogState();
}

class _CdnNodeSelectorDialogState extends ConsumerState<_CdnNodeSelectorDialog> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (!mounted) return;
      final notifier = ref.read(cdnProbeProvider.notifier);
      if (widget.candidateLines.isNotEmpty) {
        notifier.setCandidateLines(
          widget.candidateLines,
          sourceId: widget.sourceId,
        );
      } else {
        notifier.setCandidateUrls(
          widget.candidateUrls,
          sourceId: widget.sourceId,
        );
      }
      final hasAny =
          widget.candidateLines.isNotEmpty ||
          widget.candidateUrls.where(isHttpUrl).isNotEmpty;
      if (!widget.isLocalPlayback &&
          hasAny &&
          ref.read(cdnProbeProvider).nodes.every((n) => !n.hasTested)) {
        unawaited(
          notifier.runSpeedTest(
            isLocalPlayback: false,
            candidateLines: widget.candidateLines.isNotEmpty
                ? widget.candidateLines
                : null,
            candidateUrls: widget.candidateLines.isEmpty
                ? widget.candidateUrls
                : null,
            sourceId: widget.sourceId,
          ),
        );
      }
    });
  }

  String _subtitleFor(CdnNodeEntry node, bool globalTesting) {
    if (node.testSuccess) {
      return node.bandwidthLabel == '--'
          ? '延迟 ${node.latencyMs}ms'
          : '延迟 ${node.latencyMs}ms · 速度 ${node.bandwidthLabel}';
    }
    if (node.isTesting || globalTesting) return '正在测速…';
    return node.hasTested ? '测速失败或连接不可用' : '未测速，点击可切换或测速';
  }

  @override
  Widget build(BuildContext context) {
    final isLocalPlayback = widget.isLocalPlayback;
    final currentSelectedNode = widget.currentSelectedNode;
    final sourceId = widget.sourceId;
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final preferredNode = ref.watch(
      settingsProvider.select((s) => s.preferredNodeForSource(sourceId)),
    );
    final activeNode = currentSelectedNode ?? preferredNode;
    final probe = ref.watch(cdnProbeProvider);
    final probeNotifier = ref.read(cdnProbeProvider.notifier);
    final isShortViewport =
        AppLayoutSpec.fromSize(MediaQuery.sizeOf(context)).isShortViewport;

    return ZakoDialogShell(
      icon: icons.cdnNode,
      title: '选择 CDN 播放节点',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (probe.nodes.isEmpty)
            Text(
              isLocalPlayback ? '当前正在播放本地离线视频，无需在线线路节点。' : '当前视频暂无可用的在线流媒体节点。',
              style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            )
          else ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    probe.isTesting
                        ? '正在并发测速，完成后将自动优选最快线路…'
                        : isLocalPlayback
                        ? '当前正在播放本地缓存，切换线路仅影响在线播放：'
                        : '已按测速排序，点击可手动切换线路：',
                    style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                ),
                if (probe.isTesting) ...[
                  SizedBox(width: tokens.sm),
                  SizedBox(
                    width: tokens.iconSm,
                    height: tokens.iconSm,
                    child: CircularProgressIndicator(
                      strokeWidth: tokens.borderWidth * 2,
                      color: colorScheme.primary,
                    ),
                  ),
                ],
              ],
            ),
            SizedBox(height: isShortViewport ? tokens.sm : tokens.md),
            Flexible(
              child: ZakoDialogScrollableList(
                itemCount: probe.nodes.length,
                itemBuilder: (context, index) {
                  final node = probe.nodes[index];
                  return ZakoDialogOptionTile(
                    leadingIcon: icons.cdnNode,
                    title: (!isLocalPlayback && node.name == activeNode)
                        ? '${node.name} (当前)'
                        : node.name,
                    subtitle: _subtitleFor(node, probe.isTesting),
                    selected: !isLocalPlayback && node.name == activeNode,
                    onTap: () {
                      ref
                          .read(settingsProvider.notifier)
                          .setPreferredCdnNode(node.name, sourceId: sourceId);
                      Navigator.of(context).pop(node.name);
                    },
                  );
                },
              ),
            ),
          ],
        ],
      ),
      actions: [
        ZakoButton(
          label: '一键测速',
          icon: icons.refresh,
          variant: ZakoButtonVariant.ghost,
          onPressed: (probe.isTesting || probe.nodes.isEmpty)
              ? null
              : () => probeNotifier.runSpeedTest(isLocalPlayback: isLocalPlayback),
        ),
        ZakoButton(
          label: '关闭弹窗',
          variant: ZakoButtonVariant.filled,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}
