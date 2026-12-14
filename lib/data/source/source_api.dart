export 'src/msn/msn_news_client.dart' show MsnNewsClient, msnNewsClientProvider;
export 'src/msn/msn_news_models.dart'
    show MsnNewsArticle, kMsnCategories, kSeedMsnNewsArticles;
export 'src/source_filter_catalog.dart'
    show
        SourceCategoryOption,
        SourceFilterCatalog,
        buildOfflineFilterCatalog,
        defaultFilterCatalogForSource,
        kDefaultCosAvFilterCatalog,
        kDefaultJavGuruFilterCatalog,
        sourceFilterCatalogStoreProvider;
export 'src/stream_quality_models.dart'
    show ResolvedStreamResult, StreamLineCapabilities, StreamQualityOption;
export 'src/video_data_source.dart'
    show
        DataSourceException,
        DataSourceRegistry,
        StreamLineResolver,
        VideoDataSource,
        VideoPageResult,
        activeDataSourceProvider,
        dataSourceRegistryProvider;

// Test-only exports (direct unit tests for concrete data source implementations)
export 'src/cosav/cos_api_client.dart'
    show CosApiClient, CosAvDataSource, cosApiClientProvider;
export 'src/cosav/cos_crypto.dart' show CosCrypto;
export 'src/cosav/cos_models.dart'
    show CosApiException, CosVideoItem, parseCosVipUnlockDays;
export 'src/javguru/jav_guru_data_source.dart'
    show JavGuruDataSource, javGuruDataSourceProvider;
export 'src/javguru/jav_guru_parser.dart' show JavGuruParser;
export 'src/javguru/jav_guru_stream_resolver.dart' show JavGuruStreamResolver;
