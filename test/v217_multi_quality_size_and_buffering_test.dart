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
  Future<void> open(String uriOrPath, {Map<String, String> headers = const {}, bool autoPlay = true, Duration? initialPosition}) async {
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

class _StubDirectProbeSource extends VideoDataSource {
  _StubDirectProbeSource(this._dio);
  final Dio _dio;

  @override
  String get id => 'mock_alpha';
  @override
  String get displayName => 'Mock Alpha';
  @override
  Dio get probeDio => _dio;
  @override
  Map<String, String> get defaultStreamHeaders => const {'Referer': 'https://alpha.example/'};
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

class _StubMultiQualitySource extends VideoDataSource {
  _StubMultiQualitySource(this.resolver);
  final StreamLineResolver resolver;

  @override
  String get id => 'mock_beta';
  @override
  String get displayName => 'Mock Beta';
  @override
  bool get supportsQualitySelection => true;
  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('mb_');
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
  group('1. Source contract: Direct size probe & multi-quality probe', () {
    test('Single-quality VideoDataSource probes size via HEAD and Range fallback with Referer', () async {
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

      final alpha = _StubDirectProbeSource(dio);
      expect(alpha.supportsQualitySelection, isFalse);
      expect(await alpha.estimateStreamBytes(url: 'https://cdn.alpha.test/head_ok.mp4'), 204800000);
      expect(await alpha.estimateStreamBytes(url: 'https://cdn.alpha.test/range_fallback.mp4'), 104857600);
      expect(recordedRefs, everyElement('https://alpha.example/'));
    });

    test('Multi-quality VideoDataSource resolves quality variants & estimatedBytes via DownloadProbeService', () async {
      final multiSource = _StubMultiQualitySource(
        _StubResolver((line, _) async {
          if (line.url.endsWith('/master.m3u8')) {
            return const ResolvedStreamResult(
              url: 'https://cdn.beta.test/master.m3u8',
              capabilities: StreamLineCapabilities(supportsQualitySelection: true, isHls: true),
              qualities: [
                StreamQualityOption(id: 'auto', label: '自动', url: 'https://cdn.beta.test/master.m3u8', isAuto: true),
                StreamQualityOption(id: '1080p', label: '1080P', url: 'https://cdn.beta.test/1080.m3u8', height: 1080, estimatedBytes: 50000000),
                StreamQualityOption(id: '720p', label: '720P', url: 'https://cdn.beta.test/720.m3u8', height: 720, estimatedBytes: 25000000),
                StreamQualityOption(id: '480p', label: '480P', url: 'https://cdn.beta.test/480.m3u8', height: 480, estimatedBytes: 10000000),
              ],
            );
          }
          return const ResolvedStreamResult(
            url: 'https://cdn.beta.test/direct.mp4',
            estimatedBytes: 88000000,
          );
        }),
      );
      final container = ProviderContainer(
        overrides: [
          liveNetworkModeProvider.overrideWithValue(true),
          dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([multiSource])),
        ],
      );
      addTearDown(container.dispose);

      final probeService = container.read(downloadProbeServiceProvider);
      final multiSnap = await probeService.probeForDownload(
        video: _makeVideo(
          id: 'mb_master',
          sourceId: 'mock_beta',
          namedLines: const [VideoStreamLine(name: 'STREAM 1', url: 'https://cdn.beta.test/master.m3u8')],
        ),
      );
      expect(multiSnap.supportsQualitySelection, isTrue);
      expect(multiSnap.qualities.map((q) => q.label).toList(), ['自动', '1080P', '720P', '480P']);
      expect(multiSnap.qualities[1].estimatedBytes, 50000000);
      expect(multiSnap.qualities[2].estimatedBytes, 25000000);
      expect(multiSnap.qualities[3].estimatedBytes, 10000000);

      final singleSnap = await probeService.probeForDownload(
        video: _makeVideo(
          id: 'mb_direct',
          sourceId: 'mock_beta',
          namedLines: const [
            VideoStreamLine(
              name: 'STREAM 2',
              url: 'https://cdn.beta.test/direct.mp4',
              isEmbed: true,
            ),
          ],
        ),
      );
      expect(singleSnap.supportsQualitySelection, isFalse);
      expect(singleSnap.qualities, isEmpty);
      expect(singleSnap.estimatedBytes, 88000000);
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
        id: 'mb_pill_1', sourceId: 'mock_beta',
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
      final singleVideo = _makeVideo(id: 'ma_single', videoLines: const ['https://cdn.example.com/single.mp4']);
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
        id: 'mb_multi', sourceId: 'mock_beta',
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
      await multiContainer
          .read(playerSessionProvider(PlayerSessionArgs(videoId: multiVideo.id)).notifier)
          .selectQuality('720p');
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
      expect(probeService.supportsQualitySelectionFor(_makeVideo(id: 'mb_dl', sourceId: 'mock_beta')), isTrue);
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
          id: 'mb_dl', sourceId: 'mock_beta',
          namedLines: const [VideoStreamLine(name: 'STREAM 1', url: 'https://beta.example.com/embed/dl', isEmbed: true)],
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
