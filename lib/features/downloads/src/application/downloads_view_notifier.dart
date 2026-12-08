import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/config/app_settings_state.dart';
import '../../../../core/platform/platform_providers.dart';
import '../../../../data/models/library_models.dart';
import '../../../../data/repositories/catalog_repository.dart';
import '../../../../data/repositories/library_notifiers.dart';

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
    state = state.copyWith(
      isSelectionMode: true,
      selectedIds: {...state.selectedIds, videoId},
    );
  }

  void exitSelection() {
    if (!state.isSelectionMode && state.selectedIds.isEmpty) return;
    state = state.copyWith(
      isSelectionMode: false,
      selectedIds: const <String>{},
    );
  }

  void toggleSelect(String videoId) {
    final next = Set<String>.of(state.selectedIds);
    if (!next.remove(videoId)) {
      next.add(videoId);
    }
    state = state.copyWith(
      isSelectionMode: next.isNotEmpty,
      selectedIds: next,
    );
  }

  void toggleSelectAll(List<DownloadTask> currentTasks) {
    final ids = currentTasks.map((t) => t.videoId).toSet();
    final allSelected = ids.isNotEmpty && ids.every(state.selectedIds.contains);
    final next = Set<String>.of(state.selectedIds);
    if (allSelected) {
      next.removeAll(ids);
    } else {
      next.addAll(ids);
    }
    state = state.copyWith(selectedIds: next);
  }

  void deleteSingle(String videoId) {
    ref.read(downloadsStoreProvider.notifier).deleteTasks({videoId});
    if (state.selectedIds.contains(videoId)) {
      final next = Set<String>.of(state.selectedIds)..remove(videoId);
      state = state.copyWith(
        isSelectionMode: next.isNotEmpty && state.isSelectionMode,
        selectedIds: next,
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
  final tasks = ref.watch(downloadsStoreProvider.select((s) => s.tasks));
  return List<DownloadTask>.unmodifiable(tasks.where((t) => t.isCompleted));
});

/// Derived list of active (in-progress or paused) download tasks.
final activeDownloadTasksProvider = Provider<List<DownloadTask>>((ref) {
  final tasks = ref.watch(downloadsStoreProvider.select((s) => s.tasks));
  return List<DownloadTask>.unmodifiable(tasks.where((t) => !t.isCompleted));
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
