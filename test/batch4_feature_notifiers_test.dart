import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/core/share/share_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/downloads/downloads_api.dart';
import 'package:zako_viewer/features/favorites/favorites_api.dart';
import 'package:zako_viewer/features/history/history_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/features/watchlater/watchlater_api.dart';

import 'support/seed_fixtures.dart';

void main() {
  group('HomeFeedNotifier', () {
    test('handles dataSourceDisabled -> content-driven activation, share ciphers, filters, pagination, and retry', () {
      final container = ProviderContainer(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(
            InMemoryCatalogRepository(
              seed: kSeedVideos,
              requiresActivation: true,
            ),
          ),
          activeContentSourceProvider.overrideWith((ref) {
            final activeId = ref.watch(settingsProvider.select((s) => s.activeSourceId));
            if (activeId == 'mock_video') {
              return const ActiveContentSource(
                kind: ActiveContentSourceKind.video,
                sourceId: 'mock_video',
                displayName: 'Mock Video',
                isJsPlugin: true,
              );
            }
            return const ActiveContentSource.none();
          }),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(homeFeedProvider).status, HomeFeedStatus.dataSourceDisabled);
      final notifier = container.read(homeFeedProvider.notifier);

      notifier.setStatus(HomeFeedStatus.loading);
      expect(container.read(homeFeedProvider).status, HomeFeedStatus.loading);
      notifier.setStatus(HomeFeedStatus.error, errorMessage: 'network error');
      expect(container.read(homeFeedProvider).errorMessage, 'network error');

      // Retry while still in article/disabled video mode returns to dataSourceDisabled.
      notifier.retry();
      expect(container.read(homeFeedProvider).status, HomeFeedStatus.dataSourceDisabled);
      expect(container.read(homeFeedProvider).errorMessage, isNull);

      // Enable and select video source -> switches HomeFeed to ready.
      container.read(settingsProvider.notifier).setActiveSourceId('mock_video');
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
      final container = ProviderContainer(overrides: seedRepositoryOverrides());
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
      final container = ProviderContainer(overrides: seedRepositoryOverrides());
      addTearDown(container.dispose);

      // VideoDetailNotifier (pure detail metadata & comments UI state).
      final detailSub = container.listen(videoDetailSessionProvider('v01'), (_, _) {});
      addTearDown(detailSub.close);
      final detailNotifier = container.read(videoDetailSessionProvider('v01').notifier);
      expect(container.read(videoDetailSessionProvider('v01')).areCommentsExpanded, isFalse);
      detailNotifier.toggleCommentsExpanded();
      expect(container.read(videoDetailSessionProvider('v01')).areCommentsExpanded, isTrue);

      // Unified PlayerSessionNotifier (shared by inline & fullscreen views).
      const args = PlayerSessionArgs(videoId: 'v01');
      final playerSub = container.listen(playerSessionProvider(args), (_, _) {});
      addTearDown(playerSub.close);
      final playerNotifier = container.read(playerSessionProvider(args).notifier);
      final pInitial = container.read(playerSessionProvider(args)).currentSeconds;

      playerNotifier.setPlaybackSpeed(1.5);
      await tester.pump(const Duration(seconds: 2));
      expect(
        container.read(playerSessionProvider(args)).currentSeconds,
        closeTo(pInitial + 3.0, 0.01),
      );
      playerNotifier.setPlaybackSpeed(1.0);
      playerNotifier.toggleControls();
      playerNotifier.selectCdnNode('线路 2');

      playerNotifier.beginScrub(200);
      playerNotifier.beginScrub(205);
      expect(container.read(playerSessionProvider(args)).displaySeconds, 205);
      playerNotifier.commitScrub(210);
      expect(container.read(playerSessionProvider(args)).currentSeconds, 210);
      expect(container.read(playerSessionProvider(args)).scrubSeconds, isNull);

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
      final container = ProviderContainer(overrides: seedRepositoryOverrides());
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
      final container = ProviderContainer(overrides: seedRepositoryOverrides());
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
      final container = ProviderContainer(overrides: seedRepositoryOverrides());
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

    test('LogViewerFilterNotifier filters by level/keyword newest-first, exports chronologically, and clears', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final filterNotifier = container.read(logViewerFilterProvider.notifier);

      // Unfiltered view is strictly newest-first while logsProvider stays chronological.
      final rawLogs = container.read(logsProvider);
      final initialFiltered = container.read(filteredLogsProvider);
      expect(initialFiltered.length, rawLogs.length);
      expect(initialFiltered.first.tag, 'VideoCache');
      expect(initialFiltered.last.tag, 'Bootstrap');
      expect(initialFiltered, rawLogs.reversed.toList());

      // Level filtering preserves newest-first order.
      filterNotifier.setSelectedLevel('INFO');
      final infoLogs = container.read(filteredLogsProvider);
      expect(infoLogs.every((r) => r.level == 'INFO'), isTrue);
      expect(
        infoLogs.map((r) => r.tag).toList(),
        ['Router', 'WindowBridge', 'StorageBridge', 'Bootstrap'],
      );

      // Keyword search preserves newest-first order across matching records.
      filterNotifier.setSelectedLevel('全部');
      filterNotifier.setQuery('Bridge');
      final bridgeLogs = container.read(filteredLogsProvider);
      expect(bridgeLogs.map((r) => r.tag).toList(), ['WindowBridge', 'StorageBridge']);

      // Exporting newest-first filtered list restores chronological order.
      final exportedBridge = filterNotifier.exportLogs(bridgeLogs);
      expect(
        exportedBridge.indexOf('StorageBridge'),
        lessThan(exportedBridge.indexOf('WindowBridge')),
      );

      // Newly appended live logs immediately land at index 0 under level filter and unfiltered view.
      filterNotifier.setQuery('');
      filterNotifier.setSelectedLevel('ERROR');
      expect(container.read(filteredLogsProvider).every((r) => r.level == 'ERROR'), isTrue);
      container.read(logsProvider.notifier).error('LiveErr', 'brand new failure');
      final errorWithLive = container.read(filteredLogsProvider);
      expect(errorWithLive.first.tag, 'LiveErr');
      expect(errorWithLive.last.tag, 'VideoCache');

      filterNotifier.setSelectedLevel('全部');
      expect(container.read(filteredLogsProvider).first.tag, 'LiveErr');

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

    testWidgets('LogViewerPage renders newest logs at top and places live logs above older ones', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final scheme = AppThemeBuilder.resolveColorScheme(brightness: Brightness.light);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppThemeBuilder.buildMaterialTheme(
              colorScheme: scheme,
              visualStyle: AppVisualStyle.material3,
              supportsNativeWindowEffects: false,
            ),
            home: const LogViewerPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final newestSeedTop = tester.getTopLeft(find.textContaining('VideoCache')).dy;
      final oldestSeedTop = tester.getTopLeft(find.textContaining('Bootstrap')).dy;
      expect(newestSeedTop, lessThan(oldestSeedTop));

      container.read(logsProvider.notifier).info('LiveUiTag', 'live top entry');
      await tester.pump();

      final liveTop = tester.getTopLeft(find.textContaining('LiveUiTag')).dy;
      final prevNewestTop = tester.getTopLeft(find.textContaining('VideoCache')).dy;
      expect(liveTop, lessThan(prevNewestTop));
    });

    test('AboutUnlockNotifier unlocks external plugins on 5 taps within 2500ms and resets on timeout', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(aboutUnlockProvider.notifier);
      final t0 = DateTime(2026, 11, 27, 12, 0, 0);

      expect(container.read(externalPluginsUnlockedProvider), isFalse);
      expect(notifier.registerTap(now: t0), AboutVersionTapOutcome.counting);
      expect(notifier.registerTap(now: t0.add(const Duration(milliseconds: 200))), AboutVersionTapOutcome.counting);
      expect(container.read(aboutUnlockProvider).tapCount, 2);

      // Exceeding 2500ms resets streak to 1.
      final resetTime = t0.add(const Duration(milliseconds: 2800));
      expect(notifier.registerTap(now: resetTime), AboutVersionTapOutcome.counting);
      expect(container.read(aboutUnlockProvider).tapCount, 1);

      expect(notifier.registerTap(now: resetTime.add(const Duration(milliseconds: 200))), AboutVersionTapOutcome.counting);
      expect(notifier.registerTap(now: resetTime.add(const Duration(milliseconds: 400))), AboutVersionTapOutcome.counting);
      expect(notifier.registerTap(now: resetTime.add(const Duration(milliseconds: 600))), AboutVersionTapOutcome.counting);
      expect(notifier.registerTap(now: resetTime.add(const Duration(milliseconds: 800))), AboutVersionTapOutcome.unlockedNow);
      expect(container.read(externalPluginsUnlockedProvider), isTrue);

      expect(notifier.registerTap(now: resetTime.add(const Duration(milliseconds: 1000))), AboutVersionTapOutcome.alreadyUnlocked);
    });

    test('Global SFW Only hides NSFW library items without deleting data and restores on disable', () {
      const sfwVideo = VideoItem(
        id: 'v_sfw',
        title: 'Safe Clip',
        barcode: 'SFW-1',
        author: 'A',
        viewsCount: 10,
        viewsLabel: '10',
        publishDate: '2026-12-01',
        timestampDaysAgo: 1,
        duration: '01:00',
        sizeLabel: '10 MB',
        resolution: '720P',
        category: '推荐',
        tags: [],
        company: '',
        series: '',
        isVip: false,
        posterSeed: 1,
        sourceId: 'sfw_vid',
        isNsfw: false,
      );
      const nsfwVideo = VideoItem(
        id: 'v_nsfw',
        title: 'Restricted Clip',
        barcode: 'NSFW-1',
        author: 'B',
        viewsCount: 20,
        viewsLabel: '20',
        publishDate: '2026-12-01',
        timestampDaysAgo: 1,
        duration: '02:00',
        sizeLabel: '20 MB',
        resolution: '1080P',
        category: '推荐',
        tags: [],
        company: '',
        series: '',
        isVip: false,
        posterSeed: 2,
        sourceId: 'nsfw_vid',
        isNsfw: true,
      );

      final container = ProviderContainer(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(
            InMemoryCatalogRepository(
              seed: const [sfwVideo, nsfwVideo],
              requiresActivation: false,
            ),
          ),
          favoritesRepositoryProvider.overrideWithValue(
            InMemoryFavoritesRepository(seedItems: const []),
          ),
          historyRepositoryProvider.overrideWithValue(
            InMemoryHistoryRepository(
              seedEntries: const [],
              seedWatchLaterIds: const [],
              seedSearchHistory: const [],
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final baseRootCount = container.read(favoritesDirectChildCountsProvider)['root'] ?? 0;
      container.read(settingsProvider.notifier).setActiveSourceId('nsfw_vid');
      container.read(favoritesStoreProvider.notifier).addVideoToFolder('v_sfw', 'root');
      container.read(favoritesStoreProvider.notifier).addVideoToFolder('v_nsfw', 'root');
      container.read(watchHistoryStoreProvider.notifier).recordWatch(sfwVideo);
      container.read(watchHistoryStoreProvider.notifier).recordWatch(nsfwVideo);
      container.read(watchLaterStoreProvider.notifier).addAllByIds(const ['v_sfw', 'v_nsfw']);
      container.read(searchHistoryProvider.notifier).add('safe query', isNsfw: false);
      container.read(searchHistoryProvider.notifier).add('restricted query', isNsfw: true);

      expect(container.read(favoritesDirectChildCountsProvider)['root'], baseRootCount + 2);
      expect(container.read(favoritesVisibleSliceProvider).items.length, 2);
      expect(container.read(filteredWatchHistoryEntriesProvider).length, 2);
      expect(container.read(filteredWatchLaterVideosProvider).length, 2);
      expect(container.read(searchHistoryProvider), containsAll(['safe query', 'restricted query']));

      // Enable SFW Only: switches away from NSFW source and hides all NSFW records.
      container.read(settingsProvider.notifier).setSfwOnly(
        true,
        currentSourceIsNsfw: true,
        fallbackSfwSourceId: kBundledMsnPluginId,
      );
      expect(container.read(sfwOnlyEnabledProvider), isTrue);
      expect(container.read(settingsProvider).activeSourceId, kBundledMsnPluginId);
      expect(container.read(favoritesDirectChildCountsProvider)['root'], baseRootCount + 1);
      expect(container.read(favoritesVisibleSliceProvider).items.map((e) => e.videoId), ['v_sfw']);
      expect(container.read(filteredWatchHistoryEntriesProvider).map((e) => e.videoId), ['v_sfw']);
      expect(container.read(filteredWatchLaterVideosProvider).map((e) => e.id), ['v_sfw']);
      expect(container.read(searchHistoryProvider), ['safe query']);

      // Zero deletion guarantee: raw stores still contain both records.
      expect(container.read(favoritesStoreProvider).items.length, 2);
      expect(container.read(watchHistoryStoreProvider).length, 2);
      expect(container.read(watchLaterStoreProvider).length, 2);

      // Disable SFW Only: restores previous active source and all hidden records.
      container.read(settingsProvider.notifier).setSfwOnly(false);
      expect(container.read(sfwOnlyEnabledProvider), isFalse);
      expect(container.read(settingsProvider).activeSourceId, 'nsfw_vid');
      expect(container.read(favoritesDirectChildCountsProvider)['root'], baseRootCount + 2);
      expect(container.read(favoritesVisibleSliceProvider).items.length, 2);
      expect(container.read(filteredWatchHistoryEntriesProvider).length, 2);
      expect(container.read(filteredWatchLaterVideosProvider).length, 2);
      expect(container.read(searchHistoryProvider), containsAll(['safe query', 'restricted query']));
    });

    test('custom NSFW subfolder hides folder, nested descendants, counts, search and redirects currentFolderId under SFW Only', () {
      const sfwVideo = VideoItem(
        id: 'v_safe_in_nsfw_folder',
        title: 'Safe Inside Hidden Folder',
        barcode: 'SAFE-2',
        author: 'A',
        viewsCount: 10,
        viewsLabel: '10',
        publishDate: '2026-12-01',
        timestampDaysAgo: 1,
        duration: '01:00',
        sizeLabel: '10 MB',
        resolution: '1080P',
        category: '推荐',
        tags: [],
        company: '',
        series: '',
        isVip: false,
        posterSeed: 1,
        sourceId: kBundledMsnPluginId,
        isNsfw: false,
      );

      final container = ProviderContainer(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(
            InMemoryCatalogRepository(
              seed: const [sfwVideo],
              requiresActivation: false,
            ),
          ),
          favoritesRepositoryProvider.overrideWithValue(
            InMemoryFavoritesRepository(
              seedFolders: const [
                FavoriteFolder(id: 'root', parentId: null, name: '根目录', createdAt: '2026-12-01'),
                FavoriteFolder(id: 'f_safe', parentId: 'root', name: '日常', createdAt: '2026-12-01'),
                FavoriteFolder(id: 'f_vr', parentId: 'root', name: 'VR', createdAt: '2026-12-01'),
                FavoriteFolder(id: 'f_vr_sub', parentId: 'f_vr', name: 'VR子目录', createdAt: '2026-12-01'),
              ],
              seedItems: const [
                FavoriteVideo(
                  id: 'fav_nested',
                  folderId: 'f_vr_sub',
                  videoId: 'v_safe_in_nsfw_folder',
                  customTitle: 'Safe Inside Hidden Folder',
                  addedAt: '2026-12-01',
                  isNsfw: false,
                ),
              ],
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Root folder cannot be marked NSFW.
      expect(container.read(favoritesStoreProvider.notifier).toggleFolderNsfw('root'), isFalse);
      // Mark VR subfolder as NSFW.
      expect(container.read(favoritesStoreProvider.notifier).toggleFolderNsfw('f_vr'), isTrue);
      expect(
        collectEffectiveNsfwFolderIds(container.read(favoritesStoreProvider).folders),
        containsAll(['f_vr', 'f_vr_sub']),
      );

      // Navigate into nested subfolder and keep FavoritesViewNotifier active.
      container.read(favoritesViewProvider.notifier).enterFolder('f_vr_sub');
      expect(container.read(favoritesStoreProvider).currentFolderId, 'f_vr_sub');

      // Enable SFW Only: auto-exits NSFW subtree back to root and hides VR + descendant + counts + search.
      container.read(settingsProvider.notifier).setSfwOnly(true);
      expect(container.read(favoritesStoreProvider).currentFolderId, 'root');
      expect(container.read(favoritesDirectChildCountsProvider)['root'], 1);
      expect(
        container.read(favoritesVisibleSliceProvider).folders.map((f) => f.id),
        ['f_safe'],
      );
      container.read(favoritesViewProvider.notifier).setSearchQuery('VR');
      expect(container.read(favoritesVisibleSliceProvider).folders, isEmpty);
      container.read(favoritesViewProvider.notifier).setSearchQuery('Safe Inside');
      expect(container.read(favoritesVisibleSliceProvider).items, isEmpty);

      // Disable SFW Only: restores folder and nested item with zero data loss.
      container.read(favoritesViewProvider.notifier).setSearchQuery('');
      container.read(settingsProvider.notifier).setSfwOnly(false);
      expect(container.read(favoritesDirectChildCountsProvider)['root'], 2);
      expect(
        container.read(favoritesVisibleSliceProvider).folders.map((f) => f.id),
        containsAll(['f_safe', 'f_vr']),
      );
    });
  });
}
