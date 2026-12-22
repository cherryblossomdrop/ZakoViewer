import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import '../../../../shared/widgets/zako_selectable_page_scaffold.dart';

/// Immutable UI state for the Downloads page tabs and batch selection.
@immutable
class DownloadsViewState {
  const DownloadsViewState({
    this.selectedTab = 0,
    this.isSelectionMode = false,
    this.selectedIds = const <String>{},
  });

  final int selectedTab;
  final bool isSelectionMode;
  final Set<String> selectedIds;

  DownloadsViewState copyWith({
    int? selectedTab,
    bool? isSelectionMode,
    Set<String>? selectedIds,
  }) {
    return DownloadsViewState(
      selectedTab: selectedTab ?? this.selectedTab,
      isSelectionMode: isSelectionMode ?? this.isSelectionMode,
      selectedIds: selectedIds != null
          ? Set<String>.unmodifiable(selectedIds)
          : this.selectedIds,
    );
  }
}

/// View state machine coordinating Downloads tabs, multi-selection, and library actions.
class DownloadsViewNotifier extends Notifier<DownloadsViewState> {
  @override
  DownloadsViewState build() => const DownloadsViewState();

  void selectTab(int tabIndex) {
    if (state.selectedTab == tabIndex) return;
    state = DownloadsViewState(
      selectedTab: tabIndex,
      isSelectionMode: false,
      selectedIds: const <String>{},
    );
  }

  void enterSelection(String videoId) {
    final next = SingleIdSelectionHelper.enter(state.selectedIds, videoId);
    state = state.copyWith(
      isSelectionMode: next.isSelectionMode,
      selectedIds: next.selectedIds,
    );
  }

  void exitSelection() {
    if (!state.isSelectionMode && state.selectedIds.isEmpty) return;
    final next = SingleIdSelectionHelper.exit();
    state = state.copyWith(
      isSelectionMode: next.isSelectionMode,
      selectedIds: next.selectedIds,
    );
  }

  void toggleSelect(String videoId) {
    final next = SingleIdSelectionHelper.toggle(state.selectedIds, videoId);
    state = state.copyWith(
      isSelectionMode: next.isSelectionMode,
      selectedIds: next.selectedIds,
    );
  }

  void toggleSelectAll(List<DownloadTask> currentTasks) {
    state = state.copyWith(
      selectedIds: SingleIdSelectionHelper.toggleAll(
        state.selectedIds,
        currentTasks.map((t) => t.videoId),
      ),
    );
  }

  void deleteSingle(String videoId) {
    ref.read(downloadsStoreProvider.notifier).deleteTasks({videoId});
    final next = SingleIdSelectionHelper.removeId(
      isSelectionMode: state.isSelectionMode,
      current: state.selectedIds,
      id: videoId,
    );
    if (next.selectedIds != state.selectedIds) {
      state = state.copyWith(
        isSelectionMode: next.isSelectionMode,
        selectedIds: next.selectedIds,
      );
    }
  }

  void deleteSelected() {
    if (state.selectedIds.isEmpty) return;
    final toDelete = Set<String>.of(state.selectedIds);
    ref.read(downloadsStoreProvider.notifier).deleteTasks(toDelete);
    exitSelection();
  }

  void addVideosToFolder(Iterable<String> videoIds, String folderId) {
    final favNotifier = ref.read(favoritesStoreProvider.notifier);
    for (final id in videoIds) {
      favNotifier.addVideoToFolder(id, folderId);
    }
  }

  int addVideosToWatchLater(Iterable<String> videoIds) {
    final videoMap = ref.read(videosByIdProvider);
    final validIds = [
      for (final id in videoIds)
        if (videoMap.containsKey(id)) id,
    ];
    if (validIds.isEmpty) return 0;
    final beforeCount = ref.read(watchLaterStoreProvider).length;
    ref.read(watchLaterStoreProvider.notifier).addAllByIds(validIds);
    final afterCount = ref.read(watchLaterStoreProvider).length;
    return afterCount - beforeCount;
  }
}

final downloadsViewProvider =
    NotifierProvider<DownloadsViewNotifier, DownloadsViewState>(
      DownloadsViewNotifier.new,
    );

/// Derived list of completed download tasks.
final completedDownloadTasksProvider = Provider<List<DownloadTask>>((ref) {
  final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
  final tasks = ref.watch(downloadsStoreProvider.select((s) => s.tasks));
  return List<DownloadTask>.unmodifiable(
    tasks.where((t) => t.isCompleted && (!sfwOnly || !t.isNsfw)),
  );
});

/// Derived list of active (in-progress or paused) download tasks.
final activeDownloadTasksProvider = Provider<List<DownloadTask>>((ref) {
  final sfwOnly = ref.watch(sfwOnlyEnabledProvider);
  final tasks = ref.watch(downloadsStoreProvider.select((s) => s.tasks));
  return List<DownloadTask>.unmodifiable(
    tasks.where((t) => !t.isCompleted && (!sfwOnly || !t.isNsfw)),
  );
});

/// Effective download directory resolved from user preference or portable storage paths.
final resolvedDownloadDirProvider = Provider<String>((ref) {
  final customDir = ref.watch(
    settingsProvider.select((s) => s.customDownloadDir),
  );
  if (customDir.trim().isNotEmpty) return customDir.trim();
  final paths = ref.watch(storagePathsProvider);
  if (paths.defaultDownloadsDir.trim().isNotEmpty) {
    return paths.defaultDownloadsDir.trim();
  }
  if (paths.cacheDir.isNotEmpty) return '${paths.cacheDir}/downloads';
  return './data/cache/downloads';
});
