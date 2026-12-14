import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/local/local_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/detail/detail_api.dart';
import 'package:zako_viewer/features/player/player_api.dart';
import 'package:zako_viewer/shared/widgets/download_confirm_dialog.dart';

class _SpyQualityKernel implements PlayerKernel {
  final _pos = StreamController<Duration>.broadcast();
  final _dur = StreamController<Duration>.broadcast();
  final _buf = StreamController<Duration>.broadcast();
  final _play = StreamController<bool>.broadcast();
  final _buffering = StreamController<bool>.broadcast();
  final _speed = StreamController<int?>.broadcast();
  final _done = StreamController<bool>.broadcast();
  final _size = StreamController<PlayerVideoSize>.broadcast();
  final List<({String uri, bool autoPlay})> openCalls = [];
  final List<Duration> seekCalls = [];

  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<Duration> get durationStream => _dur.stream;
  @override
  Stream<Duration> get bufferStream => _buf.stream;
  @override
  Stream<bool> get playingStream => _play.stream;
  @override
  Stream<bool> get bufferingStream => _buffering.stream;
  @override
  Stream<int?> get bufferingSpeedStream => _speed.stream;
  @override
  Stream<bool> get completedStream => _done.stream;
  @override
  Stream<PlayerVideoSize> get videoSizeStream => _size.stream;
  @override
  VideoController? get videoController => null;

  void emitDuration(Duration d) => _dur.add(d);
  void emitPosition(Duration p) => _pos.add(p);
  void emitBuffering(bool b) => _buffering.add(b);
  void emitBufferingSpeed(int? bps) => _speed.add(bps);

  @override
  Future<void> open(String uriOrPath, {Map<String, String> headers = const {}, bool autoPlay = true}) async {
    openCalls.add((uri: uriOrPath, autoPlay: autoPlay));
    _play.add(autoPlay);
  }

  @override
  Future<void> play() async => _play.add(true);
  @override
  Future<void> pause() async => _play.add(false);
  @override
  Future<void> seek(Duration position) async {
    seekCalls.add(position);
    _pos.add(position);
  }

  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<void> setVolume(double volumeZeroToOne) async {}
  @override
  Future<void> setHardwareDecoding(String hwDecMode) async {}

  @override
  Future<void> dispose() async => Future.wait([
    _pos.close(), _dur.close(), _buf.close(), _play.close(),
    _buffering.close(), _speed.close(), _done.close(), _size.close(),
  ]);
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this._handler);
  final Future<ResponseBody> Function(RequestOptions options) _handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      _handler(options);

  @override
  void close({bool force = false}) {}
}

class _StubResolver implements StreamLineResolver {
  _StubResolver(this.onResolve);
  final Future<ResolvedStreamResult?> Function(VideoStreamLine line, bool forceRefresh) onResolve;

  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => null;

  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {CancelToken? cancelToken, bool forceRefresh = false, int? durationSeconds,
  }) => onResolve(line, forceRefresh);
}

class _StubMultiQualitySource extends VideoDataSource {
  _StubMultiQualitySource(this.resolver);
  final StreamLineResolver resolver;

  @override
  String get id => 'javguru';
  @override
  String get displayName => 'JavGuru';
  @override
  bool get supportsQualitySelection => true;
  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('jg_');
  @override
  StreamLineResolver? get streamResolver => resolver;

  @override
  Future<VideoItem?> getVideoDetail(String id, {CancelToken? cancelToken}) async => null;
  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async => const [];
  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1, String order = '', String keyword = '', String channel = '',
    String tags = '', int limit = 20, CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);
  @override
  Future<VideoPageResult> searchVideos(String keyword, {int page = 1, CancelToken? cancelToken}) async =>
      const VideoPageResult(items: [], totalCount: 0, page: 1);
}

VideoItem _makeVideo({
  required String id,
  String title = 'Test Video',
  String sourceId = '',
  List<String> videoLines = const [],
  List<VideoStreamLine> namedLines = const [],
}) => VideoItem(
  id: id, title: title, barcode: 'ZAKO-$id', author: 'Tester',
  viewsCount: 100, viewsLabel: '100', publishDate: '2026-12-01',
  timestampDaysAgo: 0, duration: '05:00', sizeLabel: '', resolution: '1080P',
  category: '测试', tags: const ['Test'], company: 'Zako', series: 'Test',
  isVip: false, posterSeed: 1, sourceId: sourceId,
  videoLines: videoLines, namedLines: namedLines,
);

const _kPaths = AppStoragePaths(
  rootDir: '/tmp/zako/data', dbDir: '/tmp/zako/data/db',
  cacheDir: '/tmp/zako/data/cache', logsDir: '/tmp/zako/data/logs', configDir: '/tmp/zako/data/config',
);

ThemeData _darkTheme() => AppThemeBuilder.buildMaterialTheme(
  colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFEC407A), brightness: Brightness.dark),
  visualStyle: AppVisualStyle.material3,
  supportsNativeWindowEffects: false,
);

ProviderContainer _makePlayerContainer({
  required VideoItem video,
  required PlayerKernelFactory kernelFactory,
  List<VideoDataSource> sources = const [],
}) => ProviderContainer(
  overrides: [
    liveNetworkModeProvider.overrideWithValue(true),
    windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
    storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
    storagePathsProvider.overrideWithValue(_kPaths),
    platformCapabilitiesBridgeProvider.overrideWithValue(NoopCapabilitiesBridge()),
    platformMediaControlBridgeProvider.overrideWithValue(NoopMediaControlBridge(brightnessSupported: true)),
    appPreferencesStoreProvider.overrideWithValue(
      InMemoryAppPreferencesStore(const AppPreferencesSnapshot(settings: AppSettingsState(autoCdnRoute: false))),
    ),
    catalogRepositoryProvider.overrideWithValue(InMemoryCatalogRepository(seed: [video])),
    historyRepositoryProvider.overrideWithValue(InMemoryHistoryRepository()),
    playerKernelFactoryProvider.overrideWithValue(kernelFactory),
    if (sources.isNotEmpty) dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry(sources)),
  ],
);

Widget _wrapPlayerApp(ProviderContainer container, Widget home) => UncontrolledProviderScope(
  container: container,
  child: MaterialApp(theme: _darkTheme(), home: Scaffold(body: Center(child: SizedBox(width: 640, child: home)))),
);

Future<void> _drainWidgetTimers(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 5));
}

void main() {
  group('1. Source contract: CosAV size probe & JavGuru HLS variants', () {
    test('CosAvDataSource reports supportsQualitySelection=false and probes size via HEAD and Range fallback', () async {
      final recordedRefs = <String>[];
      final dio = Dio()
        ..httpClientAdapter = _FakeAdapter((opts) async {
          recordedRefs.add((opts.headers['Referer'] ?? '').toString());
          if (opts.uri.path == '/head_ok.mp4' && opts.method == 'HEAD') {
            return ResponseBody.fromString(
              '',
              200,
              headers: {
                'content-type': ['video/mp4'],
                'content-length': ['204800000'],
              },
            );
          }
          if (opts.uri.path == '/range_fallback.mp4') {
            if (opts.method == 'HEAD') {
              return ResponseBody.fromString('', 405);
            }
            if (opts.method == 'GET' && opts.headers['Range'] == 'bytes=0-0') {
              return ResponseBody.fromString(
                'x',
                206,
                headers: {
                  'content-type': ['video/mp4'],
                  'content-range': ['bytes 0-0/104857600'],
                },
              );
            }
          }
          return ResponseBody.fromString('', 404);
        });
      addTearDown(() => dio.close(force: true));

      final cos = CosAvDataSource(CosApiClient(dio: dio));
      expect(cos.supportsQualitySelection, isFalse);
      expect(await cos.estimateStreamBytes(url: 'https://cdn.cos.test/head_ok.mp4'), 204800000);
      expect(await cos.estimateStreamBytes(url: 'https://cdn.cos.test/range_fallback.mp4'), 104857600);
      expect(recordedRefs, everyElement('https://api.cos-dkop.net/'));
    });

    test('JavGuruDataSource extracts multi-quality HLS variants & estimates bytes, while single-quality line keeps empty qualities', () async {
      final dio = Dio()
        ..httpClientAdapter = _FakeAdapter((opts) async {
          if (opts.uri.path == '/master.m3u8') {
            return ResponseBody.fromString(
              '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080\nv1080/index.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720\nv720/index.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=854x480\nv480/index.m3u8\n',
              200,
            );
          }
          if (opts.uri.path == '/v1080/index.m3u8' || opts.uri.path == '/single.m3u8') {
            return ResponseBody.fromString(
              '#EXTM3U\n#EXTINF:50.0,\nseg0.ts\n#EXTINF:50.0,\nseg1.ts\n#EXT-X-ENDLIST\n',
              200,
            );
          }
          if (opts.uri.path == '/v1080/seg0.ts' || opts.uri.path == '/seg0.ts') {
            return ResponseBody.fromString(
              '',
              200,
              headers: {
                'content-type': ['video/mp2t'],
                'content-length': ['5000000'],
              },
            );
          }
          if (opts.uri.path == '/direct.mp4' && opts.method == 'HEAD') {
            return ResponseBody.fromString(
              '',
              200,
              headers: {
                'content-type': ['video/mp4'],
                'content-length': ['88000000'],
              },
            );
          }
          return ResponseBody.fromString('', 404);
        });
      addTearDown(() => dio.close(force: true));

      final jg = JavGuruDataSource(dio: dio, clearanceReader: () => (cookie: '', userAgent: 'ZakoTest/1.0'));
      expect(jg.supportsQualitySelection, isTrue);

      final masterRes = await jg.streamResolver!.resolve(
        const VideoStreamLine(name: 'STREAM 1', url: 'https://cdn.jg.test/master.m3u8'),
      );
      expect(masterRes, isNotNull);
      expect(masterRes!.capabilities.supportsQualitySelection, isTrue);
      expect(masterRes.qualities.map((q) => q.label).toList(), ['自动', '1080P', '720P', '480P']);
      expect(masterRes.qualities[1].estimatedBytes, 50000000);
      expect(masterRes.qualities[2].estimatedBytes, 25000000);
      expect(masterRes.qualities[3].estimatedBytes, 10000000);

      final singleRes = await jg.streamResolver!.resolve(
        const VideoStreamLine(name: 'STREAM 2', url: 'https://cdn.jg.test/single.m3u8'),
      );
      expect(singleRes, isNotNull);
      expect(singleRes!.capabilities.supportsQualitySelection, isFalse);
      expect(singleRes.qualities, isEmpty);
      expect(singleRes.estimatedBytes, 10000000);

      final directRes = await jg.streamResolver!.resolve(
        const VideoStreamLine(name: 'STREAM 3', url: 'https://cdn.jg.test/direct.mp4'),
      );
      expect(directRes, isNotNull);
      expect(directRes!.capabilities.supportsQualitySelection, isFalse);
      expect(directRes.qualities, isEmpty);
      expect(directRes.estimatedBytes, 88000000);
    });
  });

  group('2. Playback quality switching & borderless buffering speed pill', () {
    test('formatBufferingSpeedLabel formats MB/s, KB/s, and null/zero fallback', () {
      expect(formatBufferingSpeedLabel(null), '正在缓冲...');
      expect(formatBufferingSpeedLabel(0), '正在缓冲...');
      expect(formatBufferingSpeedLabel(2202010), '正在缓冲 2.1 MB/s');
      expect(formatBufferingSpeedLabel(460800), '正在缓冲 450 KB/s');
    });

    testWidgets('online buffering renders borderless speed pill; local buffering hides speed pill', (tester) async {
      final onlineKernel = _SpyQualityKernel();
      final onlineVideo = _makeVideo(
        id: 'jg_pill_1', sourceId: 'javguru',
        namedLines: const [VideoStreamLine(name: 'STREAM 1', url: 'https://cdn.example.com/a.mp4')],
      );
      final container = _makePlayerContainer(
        video: onlineVideo,
        kernelFactory: () => onlineKernel,
        sources: [_StubMultiQualitySource(_StubResolver((_, _) async => const ResolvedStreamResult(url: 'https://cdn.example.com/a.mp4')))],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(_wrapPlayerApp(container, DetailInlinePlayerSection(video: onlineVideo)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      onlineKernel.emitBuffering(true);
      onlineKernel.emitBufferingSpeed(2202010);
      await tester.pump();

      expect(find.byType(PlayerBufferingSpeedPill), findsOneWidget);
      expect(find.text('正在缓冲 2.1 MB/s'), findsOneWidget);
      final pillBox = tester.widget<DecoratedBox>(
        find.descendant(of: find.byType(PlayerBufferingSpeedPill), matching: find.byType(DecoratedBox)).first,
      );
      expect((pillBox.decoration as BoxDecoration).border, isNull);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: _darkTheme(),
            home: const Scaffold(
              body: PlayerViewportCanvas(
                aspectRatio: 16 / 9, brightness: 0.8, isPlaying: true,
                videoId: 'local_1', video: null, isLocalPlayback: true,
                localPath: '/tmp/local.mp4', opaqueBlack: Colors.black,
                isBuffering: true, bufferingSpeedBytesPerSec: 2202010,
              ),
            ),
          ),
        ),
      );
      expect(find.byType(PlayerBufferingSpeedPill), findsNothing);
      expect(find.textContaining('MB/s'), findsNothing);
      await _drainWidgetTimers(tester);
    });

    testWidgets('single-quality hides QualityBadge; multi-quality switches URL & preserves position', (tester) async {
      final spyKernel = _SpyQualityKernel();
      final singleVideo = _makeVideo(id: 'cos_single', videoLines: const ['https://cdn.example.com/single.mp4']);
      final singleContainer = _makePlayerContainer(video: singleVideo, kernelFactory: () => spyKernel);
      addTearDown(singleContainer.dispose);

      await tester.pumpWidget(_wrapPlayerApp(singleContainer, DetailInlinePlayerSection(video: singleVideo)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(QualityBadge), findsNothing);
      final singleMenu = tester.widget<PlayerMoreMenuButton>(find.byType(PlayerMoreMenuButton));
      expect(singleMenu.items.any((i) => i.id == 'quality'), isFalse);
      await _drainWidgetTimers(tester);

      final multiKernel = _SpyQualityKernel();
      final multiVideo = _makeVideo(
        id: 'jg_multi', sourceId: 'javguru',
        namedLines: const [VideoStreamLine(name: 'STREAM 1', url: 'https://cdn.example.com/master.m3u8')],
      );
      final multiContainer = _makePlayerContainer(
        video: multiVideo,
        kernelFactory: () => multiKernel,
        sources: [
          _StubMultiQualitySource(
            _StubResolver((_, _) async => const ResolvedStreamResult(
              url: 'https://cdn.example.com/master.m3u8',
              capabilities: StreamLineCapabilities(supportsQualitySelection: true, isHls: true),
              qualities: [
                StreamQualityOption(id: 'auto', label: '自动', url: 'https://cdn.example.com/master.m3u8', isAuto: true),
                StreamQualityOption(id: '1080p', label: '1080P', url: 'https://cdn.example.com/1080.m3u8', height: 1080, estimatedBytes: 1000000000),
                StreamQualityOption(id: '720p', label: '720P', url: 'https://cdn.example.com/720.m3u8', height: 720, estimatedBytes: 500000000),
              ],
            )),
          ),
        ],
      );
      addTearDown(multiContainer.dispose);

      await tester.pumpWidget(_wrapPlayerApp(multiContainer, DetailInlinePlayerSection(video: multiVideo)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      multiKernel.emitDuration(const Duration(seconds: 300));
      multiKernel.emitPosition(const Duration(seconds: 75));
      await tester.pump();

      expect(find.byType(QualityBadge), findsOneWidget);
      final multiMenu = tester.widget<PlayerMoreMenuButton>(find.byType(PlayerMoreMenuButton));
      expect(multiMenu.items.any((i) => i.id == 'quality'), isTrue);
      await multiContainer.read(videoDetailSessionProvider(multiVideo.id).notifier).selectQuality('720p');
      await tester.pump();

      expect(multiKernel.openCalls.last.uri, 'https://cdn.example.com/720.m3u8');
      expect(find.text('已切换至 720P'), findsOneWidget);
      multiKernel.emitDuration(const Duration(seconds: 300));
      await tester.pump();
      expect(multiKernel.seekCalls.last.inSeconds, 75);
      await _drainWidgetTimers(tester);
    });
  });

  group('3. Download confirmation dialog, size probe, and resume quality match', () {
    testWidgets('single-quality dialog hides quality picker and displays probed size', (tester) async {
      final probeCompleter = Completer<ZakoDownloadProbeSnapshot>();
      ZakoDownloadConfirmResult? confirmResult;

      await tester.pumpWidget(
        MaterialApp(
          theme: _darkTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  confirmResult = await showZakoDownloadConfirmDialog(
                    context: context, videoTitle: 'Single Source Film',
                    supportsQualitySelection: false, onProbe: () => probeCompleter.future,
                  );
                },
                child: const Text('OpenSingle'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OpenSingle'));
      await tester.pump();
      expect(find.text('预计大小：估算中…'), findsOneWidget);
      expect(find.text('选择下载画质'), findsNothing);

      probeCompleter.complete(const ZakoDownloadProbeSnapshot(
        supportsQualitySelection: false, resolvedUrl: 'https://cdn.example.com/single.mp4', estimatedBytes: 205940326,
      ));
      await tester.pump();
      expect(find.text('预计大小：196.4 MB'), findsOneWidget);
      expect(find.text('选择下载画质'), findsNothing);

      await tester.tap(find.text('开始下载'));
      await tester.pumpAndSettle();
      expect(confirmResult?.qualityLabel, isNull);
      expect(confirmResult?.estimatedBytes, 205940326);
    });

    testWidgets('multi-quality dialog enqueues chosen 720P quality and resume matches 720P variant', (tester) async {
      final db = ZakoDatabase.inMemory();
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          zakoDatabaseProvider.overrideWithValue(db),
          downloadsRepositoryProvider.overrideWithValue(DriftDownloadsRepository(db)),
          appPreferencesStoreProvider.overrideWithValue(InMemoryAppPreferencesStore()),
          liveNetworkModeProvider.overrideWithValue(false),
          storagePathsProvider.overrideWithValue(_kPaths),
          dataSourceRegistryProvider.overrideWithValue(
            DataSourceRegistry([_StubMultiQualitySource(_StubResolver((_, _) async => null))]),
          ),
        ],
      );
      addTearDown(container.dispose);

      final DownloadProbeService probeService = container.read(downloadProbeServiceProvider);
      expect(probeService.supportsQualitySelectionFor(_makeVideo(id: 'jg_dl', sourceId: 'javguru')), isTrue);
      expect(
        selectQualityUrlFromResolved(
          const ResolvedStreamResult(
            url: 'https://cdn.example.com/master.m3u8',
            qualities: [
              StreamQualityOption(id: 'auto', label: '自动', url: 'https://cdn.example.com/master.m3u8', isAuto: true),
              StreamQualityOption(id: '1080p', label: '1080P', url: 'https://cdn.example.com/1080.m3u8', height: 1080),
              StreamQualityOption(id: '720p', label: '720P', url: 'https://cdn.example.com/720_v2.m3u8', height: 720),
            ],
          ),
          '720P',
        ),
        'https://cdn.example.com/720_v2.m3u8',
      );

      ZakoDownloadConfirmResult? confirmed;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: _darkTheme(),
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () async {
                    confirmed = await showZakoDownloadConfirmDialog(
                      context: context, videoTitle: 'Multi Quality Download', supportsQualitySelection: true,
                      initialSnapshot: const ZakoDownloadProbeSnapshot(
                        supportsQualitySelection: true,
                        qualities: [
                          ZakoDownloadQualityChoice(id: 'auto', label: '自动', url: 'https://cdn.example.com/master.m3u8', isAuto: true),
                          ZakoDownloadQualityChoice(id: '1080p', label: '1080P', url: 'https://cdn.example.com/1080.m3u8', estimatedBytes: 1105954078),
                          ZakoDownloadQualityChoice(id: '720p', label: '720P', url: 'https://cdn.example.com/720.m3u8', estimatedBytes: 545259520),
                        ],
                      ),
                    );
                  },
                  child: const Text('OpenMulti'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OpenMulti'));
      await tester.pumpAndSettle();
      expect(find.text('选择下载画质'), findsOneWidget);
      expect(find.text('1080P · 约 1.03 GB'), findsOneWidget);
      expect(find.text('720P · 约 520.0 MB'), findsOneWidget);

      await tester.tap(find.text('720P · 约 520.0 MB'));
      await tester.pump();
      await tester.tap(find.text('开始下载'));
      await tester.pumpAndSettle();

      container.read(downloadsStoreProvider.notifier).addDownload(
        _makeVideo(
          id: 'jg_dl', sourceId: 'javguru',
          namedLines: const [VideoStreamLine(name: 'STREAM 1', url: 'https://jav.guru/embed/dl', isEmbed: true)],
        ),
        qualityLabel: confirmed!.qualityLabel,
        selectedQualityUrl: confirmed!.selectedUrl,
        estimatedBytes: confirmed!.estimatedBytes,
      );

      final task = container.read(downloadsStoreProvider).tasks.first;
      expect(task.quality, '720P');
      expect(task.resolution, '720P');
    });
  });
}
