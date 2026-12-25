export 'src/catalog_repository.dart'
    show
        InMemoryCatalogRepository,
        activeSourceFilterCatalogProvider,
        catalogRepositoryProvider,
        catalogVideosProvider,
        relatedVideosProvider,
        remoteVideosCacheProvider,
        videosByIdProvider;
export 'src/download_keep_alive_coordinator.dart'
    show
        DownloadKeepAliveCoordinator,
        buildDownloadNotificationPayload,
        downloadKeepAliveCoordinatorProvider;
export 'src/download_legacy_rename.dart'
    show
        LegacyDownloadRenamer,
        LegacyRenameFailure,
        LegacyRenameItem,
        LegacyRenamePlan,
        LegacyRenameResult,
        planLegacyDownloadRenamesAsync;
export 'src/download_missing_scan_notifier.dart'
    show
        MissingDownloadScanState,
        downloadFileExistsProvider,
        missingDownloadScanProvider,
        pruneMissingDownloadIds,
        scanMissingCompletedDownloadIds,
        scanMissingCompletedDownloadIdsAsync,
        scanRepairingDownloadIds;
export 'src/download_scan_outcome.dart'
    show
        MissingScanOutcome,
        missingScanToastMessage,
        resolveMissingScanOutcome,
        scanPausedRepairingDownloadIds,
        scanPausedUnfinishedDownloadIds,
        scanUnfinishedDownloadIds;
export 'src/download_probe_service.dart'
    show
        DownloadProbeResult,
        DownloadProbeService,
        downloadProbeServiceProvider,
        selectQualityUrlFromResolved;
export 'src/download_resolve_diagnostics.dart'
    show DownloadPendingChallenge, formatDownloadErrorReason;
export 'src/downloads_store_notifier.dart'
    show
        completedDownloadsProvider,
        downloadsStoreProvider;
export 'src/drift_history_repository.dart' show DriftHistoryRepository;
export 'src/drift_library_repositories.dart'
    show DriftDownloadsRepository, DriftFavoritesRepository;
export 'src/favorites_store_notifier.dart' show favoritesStoreProvider;
export 'src/library_notifiers.dart'
    show searchHistoryProvider, watchLaterStoreProvider;
export 'src/library_repositories.dart'
    show
        HistoryRepository,
        InMemoryDownloadsRepository,
        InMemoryFavoritesRepository,
        InMemoryHistoryRepository,
        downloadsRepositoryProvider,
        favoritesRepositoryProvider,
        historyRepositoryProvider;
export 'src/source_line_loader.dart' show sourceLineLoaderProvider;
export 'src/video_detail_remote_helper.dart'
    show
        buildVideoItemFromDownloadTask,
        fetchAndCacheRemoteVideoDetail,
        findMatchingDownloadTask,
        hasValidCompletedDownloadFile,
        healVideoDurationOnProbe,
        kOfflineDownloadDetailNotice;
export 'src/video_id_alias_index.dart'
    show
        discoverOfflineAliasIdsForVideo,
        videoIdAliasIndexProvider;
export 'src/video_metadata_resolver.dart'
    show VideoMetadataResolver, videoCoverFallbackMapProvider;
export 'src/watch_history_store_notifier.dart'
    show
        WatchHistoryStoreNotifier,
        resolveVideoForWatchHistory,
        watchHistoryStoreProvider;
