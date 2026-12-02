import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zako_viewer/core/config/app_settings_state.dart';
import 'package:zako_viewer/core/config/app_version.dart';
import 'package:zako_viewer/core/logger/zako_logger.dart';
import 'package:zako_viewer/core/share/share_cipher_codec.dart';
import 'package:zako_viewer/data/models/video_models.dart';
import 'package:zako_viewer/data/repositories/catalog_repository.dart';
import 'package:zako_viewer/data/repositories/library_notifiers.dart';
import 'package:zako_viewer/features/detail/application/video_detail_notifier.dart';
import 'package:zako_viewer/features/downloads/application/downloads_view_notifier.dart';
import 'package:zako_viewer/features/favorites/application/favorites_view_notifier.dart';
import 'package:zako_viewer/features/history/application/watch_history_view_notifier.dart';
import 'package:zako_viewer/features/home/application/home_feed_notifier.dart';
import 'package:zako_viewer/features/player/application/player_session_notifier.dart';
import 'package:zako_viewer/features/player/presentation/player_dialogs.dart';
import 'package:zako_viewer/features/settings/application/backup_restore_notifier.dart';
import 'package:zako_viewer/features/settings/application/diagnostics_and_unlock_notifier.dart';
import 'package:zako_viewer/features/watchlater/application/watch_later_view_notifier.dart';

void main() {
  group('HomeFeedNotifier', () {
    test('handles dataSourceDisabled -> unlock cipher, share ciphers, filters, pagination, and retry', () {
      final container = ProviderContainer(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(
            InMemoryCatalogRepository(requiresActivation: true),
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(homeFeedProvider).status, HomeFeedStatus.dataSourceDisabled);
      final notifier = container.read(homeFeedProvider.notifier);

      notifier.setStatus(HomeFeedStatus.loading);
      expect(container.read(homeFeedProvider).status, HomeFeedStatus.loading);
      notifier.setStatus(HomeFeedStatus.error, errorMessage: 'network error');
      expect(container.read(homeFeedProvider).errorMessage, 'network error');

      // Retry while still disabled returns to dataSourceDisabled.
      notifier.retry();
      expect(container.read(homeFeedProvider).status, HomeFeedStatus.dataSourceDisabled);
      expect(container.read(homeFeedProvider).errorMessage, isNull);

      // Unlock via version Base64 cipher.
      final unlockOutcome = notifier.submitSearch(kAppVersionUnlockCipher);
      expect(unlockOutcome.action, HomeSearchAction.unlockedDataSource);
      expect(container.read(settingsProvider).cosAvUnlocked, isTrue);
      expect(container.read(settingsProvider).cosAvEnabled, isTrue);
      expect(container.read(settingsProvider).coverBlurEnabled, isTrue);
      expect(container.read(homeFeedProvider).status, HomeFeedStatus.ready);

      notifier.setStatus(HomeFeedStatus.error, errorMessage: 'transient');
      notifier.retry();
      expect(container.read(homeFeedProvider).status, HomeFeedStatus.ready);

      // Share cipher outcomes.
      final validShare = notifier.submitSearch(ShareCipherCodec.encode('v04'));
      expect(validShare.action, HomeSearchAction.navigateToVideo);
      expect(validShare.targetVideoId, 'v04');

      final invalidShare = notifier.submitSearch('${ShareCipherCodec.cipherMarker}【松】');
      expect(invalidShare.action, HomeSearchAction.invalidShareCipher);

      // Compound query filtering, VIP/timeRange/sort, and 1-based page clamping.
      final searchOutcome = notifier.submitSearch('+WinUI -Android');
      expect(searchOutcome.action, HomeSearchAction.appliedSearch);
      expect(container.read(searchHistoryProvider).first, '+WinUI -Android');

      final filtered = container.read(
        homeFilteredVideosProvider(container.read(homeFeedProvider).query),
      );
      expect(filtered.map((v) => v.id).toList(), ['v01']);

      notifier.applyExternalQuery('libmpv');
      expect(container.read(homeFeedProvider).searchQuery, 'libmpv');
      notifier.setSearchQuery('');
      notifier.selectCategory('精选');
      notifier.applyFilter(includeVip: false, timeRange: HomeTimeRange.thirtyDays);
      notifier.applySort(dimension: HomeSortDimension.duration, direction: HomeSortDirection.asc);
      notifier.toggleLayoutMode();
      expect(container.read(homeFeedProvider).isPaginatedMode, isTrue);

      final customFiltered = container.read(
        homeFilteredVideosProvider(container.read(homeFeedProvider).query),
      );
      expect(customFiltered.every((v) => !v.isVip && v.category == '精选'), isTrue);

      notifier.goToPage(99, totalPages: 3);
      expect(container.read(homeFeedProvider).currentPage, 3);
      notifier.goToPage(0, totalPages: 3);
      expect(container.read(homeFeedProvider).currentPage, 1);
      notifier.goToPage(5, totalPages: 0);
      expect(container.read(homeFeedProvider).currentPage, 1);
    });
  });

  group('FavoritesViewNotifier', () {
    test('navigates folders, filters subtree recursively, and handles 3-state batch selection', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final viewNotifier = container.read(favoritesViewProvider.notifier);
      final rootSlice = container.read(favoritesVisibleSliceProvider);
      expect(rootSlice.folders.length, greaterThanOrEqualTo(2));

      final counts = container.read(favoritesDirectChildCountsProvider);
      expect(counts['root'], greaterThan(0));
      viewNotifier.setSearchQuery('MD3E');
      expect(
        container.read(favoritesVisibleSliceProvider).items.any((i) => i.videoId == 'v09'),
        isTrue,
      );
      viewNotifier.setSearchQuery('');

      // 3-state selection: none -> videosOnly -> foldersOnly -> mixed.
      expect(container.read(favoritesViewProvider).selectionKind, FavoriteSelectionKind.none);
      viewNotifier.enterSelectionWithItem(rootSlice.items.first.id);
      expect(container.read(favoritesViewProvider).selectionKind, FavoriteSelectionKind.videosOnly);

      final folderId = rootSlice.folders.first.id;
      viewNotifier.enterSelectionWithFolder(folderId);
      expect(container.read(favoritesViewProvider).selectionKind, FavoriteSelectionKind.foldersOnly);

      viewNotifier.toggleItemSelection(rootSlice.items.first.id);
      expect(container.read(favoritesViewProvider).selectionKind, FavoriteSelectionKind.mixed);

      viewNotifier.toggleSelectAll(visibleFolders: rootSlice.folders, visibleItems: rootSlice.items);
      expect(
        container.read(favoritesViewProvider).selectedCount,
        rootSlice.folders.length + rootSlice.items.length,
      );
      viewNotifier.toggleSelectAll(visibleFolders: rootSlice.folders, visibleItems: rootSlice.items);
      expect(container.read(favoritesViewProvider).selectedCount, 0);

      viewNotifier.enterSelectionWithItem(rootSlice.items.first.id);
      expect(viewNotifier.addSelectedItemsToWatchLater(), 1);
      expect(container.read(favoritesViewProvider).isSelectionMode, isFalse);

      final targetFolder = container.read(favoritesStoreProvider.notifier).createFolder('归档目录');
      final tempFolder = container.read(favoritesStoreProvider.notifier).createFolder('临时目录');
      viewNotifier.enterSelectionWithFolder(tempFolder);
      viewNotifier.moveSelected(targetFolder);
      expect(
        container.read(favoritesStoreProvider).folders.firstWhere((f) => f.id == tempFolder).parentId,
        targetFolder,
      );

      viewNotifier.enterFolder(targetFolder);
      expect(container.read(favoritesStoreProvider).breadcrumbs.last.id, targetFolder);
      viewNotifier.navigateToBreadcrumb('root');
      expect(container.read(favoritesStoreProvider).currentFolderId, 'root');

      viewNotifier.enterSelectionWithFolder(targetFolder);
      viewNotifier.deleteSelected();
      expect(
        container.read(favoritesStoreProvider).folders.any((f) => f.id == targetFolder || f.id == tempFolder),
        isFalse,
      );
    });
  });

  group('VideoDetailNotifier, PlayerSessionNotifier & CdnProbeNotifier', () {
    testWidgets('manages playback timers, scrubs, gesture guards, CDN probe, and clean teardown', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      // VideoDetailNotifier.
      final detailSub = container.listen(videoDetailSessionProvider('v01'), (_, _) {});
      addTearDown(detailSub.close);
      final detailNotifier = container.read(videoDetailSessionProvider('v01').notifier);
      final detailInitial = container.read(videoDetailSessionProvider('v01')).currentSeconds;

      detailNotifier.setSpeed(1.5);
      detailNotifier.togglePlayPause();
      expect(container.read(videoDetailSessionProvider('v01')).isPlaying, isTrue);
      await tester.pump(const Duration(seconds: 2));
      expect(
        container.read(videoDetailSessionProvider('v01')).currentSeconds,
        closeTo(detailInitial + 3.0, 0.01),
      );

      detailNotifier.beginScrub(100);
      detailNotifier.updateScrub(120);
      expect(container.read(videoDetailSessionProvider('v01')).displaySeconds, 120);
      detailNotifier.commitScrub(125);
      expect(container.read(videoDetailSessionProvider('v01')).currentSeconds, 125);
      expect(container.read(videoDetailSessionProvider('v01')).scrubSeconds, isNull);

      detailNotifier.toggleOverlay();
      detailNotifier.toggleCommentsExpanded();
      detailNotifier.selectCdnNode('线路 2');
      detailNotifier.pauseForFullscreen();
      expect(container.read(videoDetailSessionProvider('v01')).isPlaying, isFalse);

      // PlayerSessionNotifier.
      const args = PlayerSessionArgs(videoId: 'v01');
      final playerSub = container.listen(playerSessionProvider(args), (_, _) {});
      addTearDown(playerSub.close);
      final playerNotifier = container.read(playerSessionProvider(args).notifier);

      final pInitial = container.read(playerSessionProvider(args)).currentSeconds;
      await tester.pump(const Duration(seconds: 2));
      expect(
        container.read(playerSessionProvider(args)).currentSeconds,
        closeTo(pInitial + 2.0, 0.01),
      );

      playerNotifier.beginScrub(200);
      playerNotifier.commitScrub(210);
      expect(container.read(playerSessionProvider(args)).currentSeconds, 210);

      playerNotifier.beginHorizontalSeek();
      playerNotifier.updateHorizontalSeek(85, 1000);
      expect(container.read(playerSessionProvider(args)).hud?.kind, PlayerHudKind.seek);
      playerNotifier.endHorizontalSeek();
      expect(container.read(playerSessionProvider(args)).currentSeconds, greaterThan(210));

      // Vertical brightness/volume guard.
      container.read(settingsProvider.notifier).setSwipeBrightnessVolume(false);
      final prevBrightness = container.read(playerSessionProvider(args)).brightness;
      playerNotifier.beginVerticalAdjust(true);
      playerNotifier.updateVerticalAdjust(-100, 500);
      expect(container.read(playerSessionProvider(args)).brightness, prevBrightness);

      container.read(settingsProvider.notifier).setSwipeBrightnessVolume(true);
      playerNotifier.beginVerticalAdjust(true);
      playerNotifier.updateVerticalAdjust(-65, 500);
      expect(container.read(playerSessionProvider(args)).brightness, greaterThan(prevBrightness));
      final prevVolume = container.read(playerSessionProvider(args)).volume;
      playerNotifier.beginVerticalAdjust(false);
      playerNotifier.updateVerticalAdjust(-65, 500);
      expect(container.read(playerSessionProvider(args)).volume, greaterThan(prevVolume));

      // Double-tap guard.
      container.read(settingsProvider.notifier).setDoubleTapPause(false);
      playerNotifier.handleDoubleTap();
      expect(container.read(playerSessionProvider(args)).isPlaying, isTrue);

      container.read(settingsProvider.notifier).setDoubleTapPause(true);
      playerNotifier.handleDoubleTap();
      expect(container.read(playerSessionProvider(args)).isPlaying, isFalse);

      // Long-press speed boost.
      container.read(settingsProvider.notifier).setLongPressSpeed(3.0);
      playerNotifier.setPlaybackSpeed(1.25);
      playerNotifier.startLongPressSpeed();
      expect(container.read(playerSessionProvider(args)).isLongPressSpeeding, isTrue);
      expect(container.read(playerSessionProvider(args)).playbackSpeed, 3.0);
      playerNotifier.stopLongPressSpeed();
      expect(container.read(playerSessionProvider(args)).playbackSpeed, 1.25);

      // Lock & aspect ratio.
      playerNotifier.toggleLock();
      expect(container.read(playerSessionProvider(args)).isLocked, isTrue);
      playerNotifier.handleDoubleTap();
      expect(container.read(playerSessionProvider(args)).isPlaying, isFalse);
      playerNotifier.toggleLock();
      expect(playerNotifier.cycleAspectRatio(), '填充');

      // CdnProbeNotifier.
      final cdnSub = container.listen(cdnProbeProvider, (_, _) {});
      addTearDown(cdnSub.close);
      final cdnNotifier = container.read(cdnProbeProvider.notifier);
      expect(container.read(cdnProbeProvider).nodes, isEmpty);
      final emptyBest = await cdnNotifier.runSpeedTest(isLocalPlayback: false);
      expect(emptyBest, isNull);
      expect(container.read(cdnProbeProvider).nodes, isEmpty);

      cdnNotifier.setCandidateUrls([
        'https://example.com/1.mp4',
        'https://example.com/2.mp4',
      ]);
      expect(
        container.read(cdnProbeProvider).nodes.map((n) => n.name).toList(),
        ['线路 1', '线路 2'],
      );

      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('DownloadsViewNotifier, WatchHistoryViewNotifier & WatchLaterViewNotifier', () {
    test('DownloadsViewNotifier coordinates tabs, selection auto-exit, and library transfers', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(downloadsViewProvider.notifier);
      final completed = container.read(completedDownloadTasksProvider);
      expect(completed.every((t) => t.isCompleted), isTrue);
      expect(container.read(activeDownloadTasksProvider).every((t) => !t.isCompleted), isTrue);
      expect(container.read(resolvedDownloadDirProvider), contains('downloads'));

      notifier.enterSelection(completed.first.videoId);
      notifier.toggleSelect(completed.first.videoId);
      expect(container.read(downloadsViewProvider).isSelectionMode, isFalse);

      notifier.toggleSelectAll(completed);
      expect(container.read(downloadsViewProvider).selectedIds.length, completed.length);
      notifier.selectTab(1);
      expect(container.read(downloadsViewProvider).selectedTab, 1);
      expect(container.read(downloadsViewProvider).selectedIds, isEmpty);

      notifier.addVideosToFolder(['v01'], 'root');
      expect(container.read(favoritesStoreProvider).items.any((i) => i.videoId == 'v01'), isTrue);
      expect(notifier.addVideosToWatchLater(['v01', 'v02']), 1);

      final targetId = container.read(activeDownloadTasksProvider).first.videoId;
      notifier.enterSelection(targetId);
      notifier.deleteSingle(targetId);
      expect(container.read(downloadsViewProvider).isSelectionMode, isFalse);

      final nextId = container.read(activeDownloadTasksProvider).first.videoId;
      notifier.enterSelection(nextId);
      notifier.deleteSelected();
      expect(container.read(downloadsStoreProvider).tasks.any((t) => t.videoId == nextId), isFalse);
    });

    test('WatchHistoryViewNotifier groups by day bucket, filters, transfers, and auto-exits selection', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(watchHistoryViewProvider.notifier);
      final groups = container.read(groupedWatchHistoryProvider);
      expect(groups.map((g) => g.dayBucket).toList(), ['今天', '昨天', '更早']);

      notifier.setSearchQuery('v01');
      expect(container.read(filteredWatchHistoryEntriesProvider).length, 1);
      notifier.setSearchQuery('');

      final allEntries = container.read(filteredWatchHistoryEntriesProvider);
      notifier.enterSelection(allEntries.first.videoId);
      notifier.toggleSelect(allEntries.first.videoId);
      expect(container.read(watchHistoryViewProvider).isSelectionMode, isFalse);

      notifier.enterSelection(allEntries.first.videoId);
      notifier.addVideosToFolder([allEntries.first.videoId], 'root');
      expect(notifier.addVideosToWatchLater(['v04']), 1);
      notifier.deleteSelected();
      expect(container.read(watchHistoryViewProvider).isSelectionMode, isFalse);

      notifier.clearAll();
      expect(container.read(watchHistoryStoreProvider), isEmpty);
    });

    test('WatchLaterViewNotifier filters, auto-exits selection, and batch transfers/removes', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(watchLaterViewProvider.notifier);
      notifier.setSearchQuery('莫奈');
      expect(container.read(filteredWatchLaterVideosProvider).map((v) => v.id), ['v02']);
      notifier.setSearchQuery('');

      final visible = container.read(filteredWatchLaterVideosProvider);
      notifier.enterSelection(visible.first.id);
      notifier.toggleSelect(visible.first.id);
      expect(container.read(watchLaterViewProvider).isSelectionMode, isFalse);

      notifier.toggleSelectAll(visible);
      notifier.addVideosToFolder(container.read(watchLaterViewProvider).selectedIds, 'root');
      notifier.removeSingle(visible.first.id);
      expect(container.read(watchLaterStoreProvider).any((v) => v.id == visible.first.id), isFalse);

      notifier.removeSelected();
      expect(container.read(watchLaterStoreProvider), isEmpty);
      expect(container.read(watchLaterViewProvider).isSelectionMode, isFalse);
    });
  });

  group('Settings Application Notifiers', () {
    testWidgets('BackupRestoreNotifier runs export/restore workflows and emits logs', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(backupRestoreProvider.notifier);
      notifier.toggleIncludeOfflineVideos();
      expect(container.read(backupRestoreProvider).includeOfflineVideos, isTrue);

      final exportFuture = notifier.exportBackup();
      expect(container.read(backupRestoreProvider).isBusy, isTrue);
      expect(await notifier.restoreBackup('merge'), isFalse);

      await tester.pump(const Duration(milliseconds: 350));
      expect(container.read(backupRestoreProvider).progress, 0.72);
      await tester.pump(const Duration(milliseconds: 400));
      expect(await exportFuture, isTrue);
      expect(container.read(backupRestoreProvider).progress, 1.0);
      expect(container.read(logsProvider).any((r) => r.tag == 'BackupManager'), isTrue);

      final restoreFuture = notifier.restoreBackup('merge');
      await tester.pump(const Duration(milliseconds: 500));
      expect(await restoreFuture, isTrue);
      expect(container.read(backupRestoreProvider).statusText, '已完成合并导入');
    });

    test('LogViewerFilterNotifier filters by level/keyword, exports, and clears', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final filterNotifier = container.read(logViewerFilterProvider.notifier);
      filterNotifier.setSelectedLevel('ERROR');
      expect(container.read(filteredLogsProvider).every((r) => r.level == 'ERROR'), isTrue);

      filterNotifier.setSelectedLevel('全部');
      filterNotifier.setQuery('CdnProbe');
      final filtered = container.read(filteredLogsProvider);
      expect(filtered.length, 1);
      expect(filtered.first.tag, 'CdnProbe');

      final exported = filterNotifier.exportLogs(filtered);
      expect(exported, contains('CdnProbe'));
      expect(container.read(logsProvider).any((r) => r.tag == 'LogViewer'), isTrue);

      filterNotifier.clearAllLogs();
      expect(container.read(logsProvider), isEmpty);
    });

    test('AboutUnlockNotifier is inert in SFW mode and unlocks share settings on 5 taps when cosAvUnlocked', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(aboutUnlockProvider.notifier);
      final t0 = DateTime(2026, 11, 27, 12, 0, 0);

      // (a) Default SFW mode (cosAvUnlocked: false): 5 taps do NOT unlock anything.
      for (var i = 0; i < 5; i++) {
        expect(
          notifier.registerTap(now: t0.add(Duration(milliseconds: i * 100))),
          AboutVersionTapOutcome.counting,
        );
      }
      expect(container.read(aboutUnlockProvider).tapCount, 0);
      expect(container.read(settingsProvider).cosAvUnlocked, isFalse);
      expect(container.read(settingsProvider).longPressShareUnlocked, isFalse);

      // (b) Once cosAvUnlocked is true (with longPressShareUnlocked: false),
      // 5 taps within 1200ms unlock longPressShareUnlocked and reset on timeout.
      container.read(settingsProvider.notifier)
        ..unlockCosAv()
        ..setLongPressShareUnlocked(false);

      expect(notifier.registerTap(now: t0), AboutVersionTapOutcome.counting);
      expect(notifier.registerTap(now: t0.add(const Duration(milliseconds: 200))), AboutVersionTapOutcome.counting);
      expect(container.read(aboutUnlockProvider).tapCount, 2);

      // Exceeding 1200ms resets streak to 1.
      final resetTime = t0.add(const Duration(milliseconds: 1500));
      expect(notifier.registerTap(now: resetTime), AboutVersionTapOutcome.counting);
      expect(container.read(aboutUnlockProvider).tapCount, 1);

      expect(notifier.registerTap(now: resetTime.add(const Duration(milliseconds: 100))), AboutVersionTapOutcome.counting);
      expect(notifier.registerTap(now: resetTime.add(const Duration(milliseconds: 200))), AboutVersionTapOutcome.counting);
      expect(notifier.registerTap(now: resetTime.add(const Duration(milliseconds: 300))), AboutVersionTapOutcome.counting);
      expect(notifier.registerTap(now: resetTime.add(const Duration(milliseconds: 400))), AboutVersionTapOutcome.unlockedNow);
      expect(container.read(settingsProvider).longPressShareUnlocked, isTrue);
      expect(container.read(settingsProvider).cosAvUnlocked, isTrue);

      expect(notifier.registerTap(now: resetTime.add(const Duration(milliseconds: 500))), AboutVersionTapOutcome.alreadyUnlocked);
    });
  });
}
