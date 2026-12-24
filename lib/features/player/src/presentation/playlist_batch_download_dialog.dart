import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../../shared/widgets/zako_adaptive_overlay.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_controls.dart';
import '../../../../shared/widgets/zako_toast.dart';

const List<String> _kDefaultBatchQualityOptions = <String>[
  '最高画质',
  '1080p',
  '720p',
  '480p',
];

/// Opens the playlist multi-select batch download dialog (adaptive sheet/dialog)
/// and enqueues selected episodes in playlist order into [downloadsStoreProvider].
///
/// Returns the number of newly enqueued episodes, or `null` if cancelled.
Future<int?> showPlaylistBatchDownloadDialog({
  required BuildContext context,
  required WidgetRef ref,
  required VideoPlaylist playlist,
  required VideoItem parentVideo,
  List<String> qualityLabels = const [],
}) async {
  if (playlist.items.isEmpty) return null;
  final tokens = AppTokens.of(context);
  final tasks = ref.read(downloadsStoreProvider).tasks;
  final existingTaskById = <String, DownloadTask>{
    for (final t in tasks) t.videoId.trim(): t,
  };

  final result = await showDialog<_BatchDownloadSelection?>(
    context: context,
    barrierColor: tokens.overlayScrimColor,
    builder: (_) => _PlaylistBatchDownloadDialog(
      playlist: playlist,
      existingTaskById: existingTaskById,
      qualityLabels: qualityLabels,
    ),
  );
  if (result == null || result.entries.isEmpty || !context.mounted) return null;

  final catalogById = ref.read(videosByIdProvider);
  final downloadsNotifier = ref.read(downloadsStoreProvider.notifier);
  final qualityLabel =
      result.qualityLabel == '最高画质' ? null : result.qualityLabel;

  var enqueued = 0;
  for (final entry in result.entries) {
    final existing = existingTaskById[entry.id.trim()];
    if (existing != null) continue;
    final cached = catalogById[entry.id];
    final epTitle = entry.title.trim().isNotEmpty
        ? entry.title.trim()
        : (parentVideo.title.trim().isNotEmpty
            ? '${parentVideo.title.trim()} · ${entry.displayLabel}'
            : entry.displayLabel);
    final epVideo = cached ??
        VideoItem(
          id: entry.id,
          sourceId: parentVideo.sourceId,
          title: epTitle,
          coverUrl: entry.coverUrl.trim().isNotEmpty
              ? entry.coverUrl.trim()
              : parentVideo.coverUrl,
          coverHeaders: parentVideo.coverHeaders,
          duration: entry.duration.trim().isNotEmpty
              ? entry.duration.trim()
              : parentVideo.duration,
          publishDate: parentVideo.publishDate,
          isNsfw: parentVideo.isNsfw,
          posterSeed: entry.id.hashCode.abs(),
        );
    downloadsNotifier.addDownload(
      epVideo,
      qualityLabel: qualityLabel,
    );
    enqueued++;
  }

  if (context.mounted && enqueued > 0) {
    ZakoToast.show(context, '已将 $enqueued 集加入下载队列');
  }
  return enqueued;
}

@immutable
class _BatchDownloadSelection {
  const _BatchDownloadSelection({
    required this.entries,
    required this.qualityLabel,
  });

  final List<VideoPlaylistEntry> entries;
  final String qualityLabel;
}

class _PlaylistBatchDownloadDialog extends StatefulWidget {
  const _PlaylistBatchDownloadDialog({
    required this.playlist,
    required this.existingTaskById,
    required this.qualityLabels,
  });

  final VideoPlaylist playlist;
  final Map<String, DownloadTask> existingTaskById;
  final List<String> qualityLabels;

  @override
  State<_PlaylistBatchDownloadDialog> createState() =>
      _PlaylistBatchDownloadDialogState();
}

class _PlaylistBatchDownloadDialogState
    extends State<_PlaylistBatchDownloadDialog> {
  bool _skipDownloaded = true;
  late String _selectedQuality;
  late Set<String> _selectedIds;

  List<String> get _qualityOptions {
    final out = <String>['最高画质'];
    final seen = <String>{'最高画质'};
    for (final raw in widget.qualityLabels) {
      final cleaned = raw.trim();
      if (cleaned.isNotEmpty &&
          cleaned != '自动' &&
          seen.add(cleaned)) {
        out.add(cleaned);
      }
    }
    if (out.length == 1) {
      return _kDefaultBatchQualityOptions;
    }
    return out;
  }

  bool _isAlreadyQueuedOrDone(VideoPlaylistEntry entry) =>
      widget.existingTaskById.containsKey(entry.id.trim());

  List<VideoPlaylistEntry> get _selectableEntries => [
    for (final e in widget.playlist.items)
      if (!_skipDownloaded || !_isAlreadyQueuedOrDone(e)) e,
  ];

  @override
  void initState() {
    super.initState();
    _selectedQuality = _qualityOptions.first;
    _selectedIds = {
      for (final e in widget.playlist.items)
        if (!_isAlreadyQueuedOrDone(e)) e.id,
    };
  }

  void _toggleSelectAll() {
    final candidates = _selectableEntries;
    final allSelected =
        candidates.isNotEmpty &&
        candidates.every((e) => _selectedIds.contains(e.id));
    setState(() {
      if (allSelected) {
        _selectedIds = {};
      } else {
        _selectedIds = {for (final e in candidates) e.id};
      }
    });
  }

  void _toggleSkipDownloaded(bool value) {
    setState(() {
      _skipDownloaded = value;
      if (_skipDownloaded) {
        _selectedIds = {
          for (final id in _selectedIds)
            if (!widget.existingTaskById.containsKey(id.trim())) id,
        };
      }
    });
  }

  void _toggleEntry(VideoPlaylistEntry entry) {
    if (_skipDownloaded && _isAlreadyQueuedOrDone(entry)) return;
    setState(() {
      final next = Set<String>.of(_selectedIds);
      if (!next.remove(entry.id)) {
        next.add(entry.id);
      }
      _selectedIds = next;
    });
  }

  List<VideoPlaylistEntry> get _effectiveSelectedEntries => [
    for (final e in widget.playlist.items)
      if (_selectedIds.contains(e.id) &&
          (!_skipDownloaded || !_isAlreadyQueuedOrDone(e)))
        e,
  ];

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final selectedEntries = _effectiveSelectedEntries;
    final candidates = _selectableEntries;
    final allSelected =
        candidates.isNotEmpty &&
        candidates.every((e) => _selectedIds.contains(e.id));

    return ZakoDialogShell(
      title: '批量下载',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: tokens.sm,
            runSpacing: tokens.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ZakoChip(
                label: allSelected ? '取消全选' : '全选合集',
                selected: allSelected,
                onTap: _toggleSelectAll,
              ),
              ZakoChip(
                label: '跳过已下',
                selected: _skipDownloaded,
                onTap: () => _toggleSkipDownloaded(!_skipDownloaded),
              ),
              Text(
                '已选 ${selectedEntries.length} / ${widget.playlist.items.length}',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          SizedBox(height: tokens.sm),
          Text(
            '目标画质',
            style: theme.textTheme.labelMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          SizedBox(height: tokens.xs),
          Wrap(
            spacing: tokens.xs,
            runSpacing: tokens.xs,
            children: [
              for (final q in _qualityOptions)
                ZakoChip(
                  label: q,
                  selected: _selectedQuality == q,
                  onTap: () => setState(() => _selectedQuality = q),
                ),
            ],
          ),
          SizedBox(height: tokens.sm),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: widget.playlist.items.length,
                separatorBuilder: (_, _) => SizedBox(height: tokens.xs),
                itemBuilder: (context, index) {
                final entry = widget.playlist.items[index];
                final existing = widget.existingTaskById[entry.id.trim()];
                final isDisabled = _skipDownloaded && existing != null;
                final isChecked =
                    !isDisabled && _selectedIds.contains(entry.id);
                final statusTag = existing == null
                    ? null
                    : (existing.isCompleted ? '已下载' : '队列中');

                return InkWell(
                  borderRadius: BorderRadius.circular(tokens.cardInnerRadius),
                  onTap: isDisabled ? null : () => _toggleEntry(entry),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.xs,
                      vertical: tokens.xs,
                    ),
                    child: Row(
                      children: [
                        ZakoCheckbox(
                          value: isChecked,
                          onChanged: isDisabled
                              ? null
                              : (_) => _toggleEntry(entry),
                        ),
                        SizedBox(width: tokens.sm),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                entry.displayLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: isDisabled
                                      ? colorScheme.onSurfaceVariant
                                      : colorScheme.onSurface,
                                  fontWeight: isChecked
                                      ? tokens.emphasisWeight
                                      : FontWeight.normal,
                                ),
                              ),
                              if (entry.duration.trim().isNotEmpty)
                                Text(
                                  entry.duration.trim(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (statusTag != null) ...[
                          SizedBox(width: tokens.xs),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: tokens.controlFillColor,
                              borderRadius: BorderRadius.circular(
                                tokens.pillRadius,
                              ),
                            ),
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: tokens.sm,
                                vertical: tokens.xxs,
                              ),
                              child: Text(
                                statusTag,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
            ),
          ),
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
          onPressed: selectedEntries.isEmpty
              ? null
              : () => Navigator.of(context).pop(
                  _BatchDownloadSelection(
                    entries: selectedEntries,
                    qualityLabel: _selectedQuality,
                  ),
                ),
        ),
      ],
    );
  }
}
