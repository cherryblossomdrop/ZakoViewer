import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'zako_adaptive_overlay.dart';
import 'zako_button.dart';
import 'zako_select_tile.dart';

/// Single selectable download quality item displayed by [showZakoDownloadConfirmDialog].
@immutable
class ZakoDownloadQualityChoice {
  const ZakoDownloadQualityChoice({
    required this.id,
    required this.label,
    required this.url,
    this.headers = const {},
    this.estimatedBytes,
    this.isAuto = false,
  });

  final String id;
  final String label;
  final String url;
  final Map<String, String> headers;
  final int? estimatedBytes;
  final bool isAuto;
}

/// Probe result snapshot consumed by [showZakoDownloadConfirmDialog].
@immutable
class ZakoDownloadProbeSnapshot {
  const ZakoDownloadProbeSnapshot({
    required this.supportsQualitySelection,
    this.qualities = const [],
    this.resolvedUrl,
    this.headers = const {},
    this.estimatedBytes,
  });

  final bool supportsQualitySelection;
  final List<ZakoDownloadQualityChoice> qualities;
  final String? resolvedUrl;
  final Map<String, String> headers;
  final int? estimatedBytes;

  List<ZakoDownloadQualityChoice> get concreteQualities =>
      List.unmodifiable([for (final q in qualities) if (!q.isAuto) q]);
}

/// User selection confirmed from [showZakoDownloadConfirmDialog].
@immutable
class ZakoDownloadConfirmResult {
  const ZakoDownloadConfirmResult({
    this.selectedUrl,
    this.qualityLabel,
    this.headers = const {},
    this.estimatedBytes,
  });

  final String? selectedUrl;
  final String? qualityLabel;
  final Map<String, String> headers;
  final int? estimatedBytes;
}

/// Opens a source-capability-driven offline download confirmation dialog.
///
/// Multi-quality lines render a single-select quality list with per-variant
/// estimated file sizes; single-quality sources omit any quality picker UI
/// and show the probed estimated byte size directly.
Future<ZakoDownloadConfirmResult?> showZakoDownloadConfirmDialog({
  required BuildContext context,
  required String videoTitle,
  required bool supportsQualitySelection,
  ZakoDownloadProbeSnapshot? initialSnapshot,
  Future<ZakoDownloadProbeSnapshot> Function()? onProbe,
}) {
  final tokens = AppTokens.of(context);
  return showDialog<ZakoDownloadConfirmResult>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (dialogContext) => _ZakoDownloadConfirmDialog(
      videoTitle: videoTitle,
      supportsQualitySelection: supportsQualitySelection,
      initialSnapshot: initialSnapshot,
      onProbe: onProbe,
    ),
  );
}

class _ZakoDownloadConfirmDialog extends StatefulWidget {
  const _ZakoDownloadConfirmDialog({
    required this.videoTitle,
    required this.supportsQualitySelection,
    this.initialSnapshot,
    this.onProbe,
  });

  final String videoTitle;
  final bool supportsQualitySelection;
  final ZakoDownloadProbeSnapshot? initialSnapshot;
  final Future<ZakoDownloadProbeSnapshot> Function()? onProbe;

  @override
  State<_ZakoDownloadConfirmDialog> createState() =>
      _ZakoDownloadConfirmDialogState();
}

class _ZakoDownloadConfirmDialogState
    extends State<_ZakoDownloadConfirmDialog> {
  late ZakoDownloadProbeSnapshot _snapshot;
  late bool _isProbing;
  String? _selectedQualityId;

  @override
  void initState() {
    super.initState();
    _snapshot = widget.initialSnapshot ??
        ZakoDownloadProbeSnapshot(
          supportsQualitySelection: widget.supportsQualitySelection,
        );
    _selectedQualityId = _snapshot.concreteQualities.firstOrNull?.id;
    final hasConcreteQualities = _snapshot.concreteQualities.length > 1;
    final hasSingleSize =
        !widget.supportsQualitySelection && _snapshot.estimatedBytes != null;
    _isProbing = widget.onProbe != null &&
        !(hasConcreteQualities || hasSingleSize);
    if (_isProbing) {
      unawaited(_runProbe());
    }
  }

  Future<void> _runProbe() async {
    try {
      final result = await widget.onProbe!();
      if (!mounted) return;
      setState(() {
        _snapshot = result;
        _isProbing = false;
        final concrete = result.concreteQualities;
        if (concrete.isNotEmpty &&
            !concrete.any((q) => q.id == _selectedQualityId)) {
          _selectedQualityId = concrete.first.id;
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _isProbing = false);
    }
  }

  String _formatQualitySubtitle(int? bytes) {
    if (bytes != null && bytes > 0) {
      return '约 ${StorageByteFormatter.formatBytes(bytes)}';
    }
    return _isProbing ? '估算中…' : '大小未知';
  }

  String _formatSingleSizeText(int? bytes) {
    if (bytes != null && bytes > 0) {
      return '预计大小：${StorageByteFormatter.formatBytes(bytes)}';
    }
    return _isProbing ? '预计大小：估算中…' : '预计大小：大小未知';
  }

  void _confirm() {
    final concrete = _snapshot.concreteQualities;
    if (_snapshot.supportsQualitySelection && concrete.length > 1) {
      final chosen = concrete
              .where((q) => q.id == _selectedQualityId)
              .firstOrNull ??
          concrete.first;
      Navigator.of(context).pop(
        ZakoDownloadConfirmResult(
          selectedUrl: chosen.url,
          qualityLabel: chosen.label,
          headers: <String, String>{
            ..._snapshot.headers,
            ...chosen.headers,
          },
          estimatedBytes: chosen.estimatedBytes,
        ),
      );
      return;
    }
    Navigator.of(context).pop(
      ZakoDownloadConfirmResult(
        selectedUrl: _snapshot.resolvedUrl,
        headers: _snapshot.headers,
        estimatedBytes: _snapshot.estimatedBytes,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final concrete = _snapshot.concreteQualities;
    final showQualityPicker =
        _snapshot.supportsQualitySelection && concrete.length > 1;

    return ZakoDialogShell(
      title: '离线下载',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.videoTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: tokens.emphasisWeight,
            ),
          ),
          SizedBox(height: tokens.sm),
          if (showQualityPicker) ...[
            Text(
              '选择下载画质',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            SizedBox(height: tokens.xs),
            Flexible(
              child: ZakoDialogScrollableList(
                itemCount: concrete.length,
                itemBuilder: (context, index) {
                  final choice = concrete[index];
                  return ZakoDialogOptionTile(
                    title: '${choice.label} · ${_formatQualitySubtitle(choice.estimatedBytes)}',
                    selected: choice.id == (_selectedQualityId ?? concrete.first.id),
                    onTap: () => setState(() => _selectedQualityId = choice.id),
                  );
                },
              ),
            ),
          ] else ...[
            Row(
              children: [
                if (_isProbing) ...[
                  SizedBox(
                    width: tokens.iconXs,
                    height: tokens.iconXs,
                    child: CircularProgressIndicator(
                      strokeWidth: tokens.borderWidth * 2,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  SizedBox(width: tokens.xs),
                ],
                Expanded(
                  child: Text(
                    _formatSingleSizeText(_snapshot.estimatedBytes),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
      actions: [
        ZakoButton(
          label: '取消操作',
          variant: ZakoButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        ZakoButton(
          label: '开始下载',
          variant: ZakoButtonVariant.filled,
          onPressed: _confirm,
        ),
      ],
    );
  }
}
