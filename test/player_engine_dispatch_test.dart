import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';

class _FakeSystemVideoAdapter implements SystemVideoControllerAdapter {
  _FakeSystemVideoAdapter({
    this.target,
    SystemVideoSnapshot initial = const SystemVideoSnapshot(),
  }) : _snapshot = initial;

  final Object? target;
  final List<VoidCallback> _listeners = [];
  final List<String> calls = [];
  final List<Duration> seeks = [];
  final List<double> speeds = [];
  final List<double> volumes = [];
  bool disposed = false;
  SystemVideoSnapshot _snapshot;

  void emitSnapshot(SystemVideoSnapshot next) {
    _snapshot = next;
    for (final listener in List<VoidCallback>.of(_listeners)) {
      listener();
    }
  }

  @override
  SystemVideoSnapshot get snapshot => _snapshot;

  @override
  Object? get surfaceHandle => null;

  @override
  void addListener(VoidCallback listener) => _listeners.add(listener);

  @override
  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  @override
  Future<void> initialize() async {
    calls.add('initialize');
    _snapshot = SystemVideoSnapshot(
      isInitialized: true,
      duration: _snapshot.duration > Duration.zero
          ? _snapshot.duration
          : const Duration(minutes: 5),
      width: _snapshot.width > 0 ? _snapshot.width : 1920,
      height: _snapshot.height > 0 ? _snapshot.height : 1080,
      position: _snapshot.position,
      bufferedEnd: _snapshot.bufferedEnd,
      isPlaying: _snapshot.isPlaying,
      isBuffering: _snapshot.isBuffering,
      isCompleted: _snapshot.isCompleted,
      hasError: _snapshot.hasError,
      errorDescription: _snapshot.errorDescription,
    );
  }

  @override
  Future<void> play() async {
    calls.add('play');
    emitSnapshot(
      SystemVideoSnapshot(
        isInitialized: true,
        isPlaying: true,
        position: _snapshot.position,
        duration: _snapshot.duration,
        bufferedEnd: _snapshot.bufferedEnd,
        width: _snapshot.width,
        height: _snapshot.height,
      ),
    );
  }

  @override
  Future<void> pause() async {
    calls.add('pause');
    emitSnapshot(
      SystemVideoSnapshot(
        isInitialized: _snapshot.isInitialized,
        isPlaying: false,
        position: _snapshot.position,
        duration: _snapshot.duration,
        bufferedEnd: _snapshot.bufferedEnd,
        width: _snapshot.width,
        height: _snapshot.height,
      ),
    );
  }

  @override
  Future<void> seekTo(Duration position) async {
    calls.add('seekTo:${position.inMilliseconds}');
    seeks.add(position);
    emitSnapshot(
      SystemVideoSnapshot(
        isInitialized: _snapshot.isInitialized,
        isPlaying: _snapshot.isPlaying,
        position: position,
        duration: _snapshot.duration,
        bufferedEnd: _snapshot.bufferedEnd,
        width: _snapshot.width,
        height: _snapshot.height,
      ),
    );
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    calls.add('speed:$speed');
    speeds.add(speed);
  }

  @override
  Future<void> setVolume(double volumeZeroToOne) async {
    calls.add('volume:$volumeZeroToOne');
    volumes.add(volumeZeroToOne);
  }

  @override
  Future<void> dispose() async {
    calls.add('dispose');
    disposed = true;
    _listeners.clear();
  }
}

class _StubLibmpvKernel implements PlayerKernel, PlayerKernelDiagnostics {
  final _pos = StreamController<Duration>.broadcast();
  final _dur = StreamController<Duration>.broadcast();
  final _buf = StreamController<Duration>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _buffering = StreamController<bool>.broadcast();
  final _speed = StreamController<int?>.broadcast();
  final _completed = StreamController<bool>.broadcast();
  final _size = StreamController<PlayerVideoSize>.broadcast();
  final _err = StreamController<String>.broadcast();
  final _log = StreamController<PlayerKernelLogEntry>.broadcast();

  bool disposed = false;
  int openCount = 0;

  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<Duration> get durationStream => _dur.stream;
  @override
  Stream<Duration> get bufferStream => _buf.stream;
  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Stream<bool> get bufferingStream => _buffering.stream;
  @override
  Stream<int?> get bufferingSpeedStream => _speed.stream;
  @override
  Stream<bool> get completedStream => _completed.stream;
  @override
  Stream<PlayerVideoSize> get videoSizeStream => _size.stream;
  @override
  Stream<String> get errorStream => _err.stream;
  @override
  Stream<PlayerKernelLogEntry> get logStream => _log.stream;
  @override
  PlayerVideoHandle? get videoController => null;

  @override
  Future<void> open(
    String uriOrPath, {
    Map<String, String> headers = const {},
    bool autoPlay = true,
    Duration? initialPosition,
  }) async {
    openCount++;
  }

  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<void> setVolume(double volumeZeroToOne) async {}
  @override
  Future<void> setHardwareDecoding(String hwDecMode) async {}

  @override
  Future<void> dispose() async {
    disposed = true;
    await Future.wait([
      _pos.close(),
      _dur.close(),
      _buf.close(),
      _playing.close(),
      _buffering.close(),
      _speed.close(),
      _completed.close(),
      _size.close(),
      _err.close(),
      _log.close(),
    ]);
  }
}

void main() {
  group('Platform-honest player engine filtering & normalization', () {
    test('exposes both engines on Android and only libmpv on Windows', () {
      expect(kPlayerEngineOptions, kAndroidPlayerEngines);
      expect(kWindowsPlayerEngines, [kLibmpvPlayerEngine]);

      final androidContainer = ProviderContainer(
        overrides: [
          platformCapabilitiesBridgeProvider.overrideWithValue(
            NoopCapabilitiesBridge(supportedPlayerEngines: kAndroidPlayerEngines),
          ),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(
                settings: AppSettingsState(defaultEngine: kSystemPlayerEngine),
              ),
            ),
          ),
        ],
      );
      addTearDown(androidContainer.dispose);
      expect(
        androidContainer.read(effectivePlayerEnginesProvider),
        [kLibmpvPlayerEngine, kSystemPlayerEngine],
      );
      expect(
        androidContainer.read(settingsProvider).defaultEngine,
        kSystemPlayerEngine,
      );

      final windowsContainer = ProviderContainer(
        overrides: [
          platformCapabilitiesBridgeProvider.overrideWithValue(
            NoopCapabilitiesBridge(supportedPlayerEngines: kWindowsPlayerEngines),
          ),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(
                settings: AppSettingsState(defaultEngine: kSystemPlayerEngine),
              ),
            ),
          ),
        ],
      );
      addTearDown(windowsContainer.dispose);
      expect(
        windowsContainer.read(effectivePlayerEnginesProvider),
        [kLibmpvPlayerEngine],
      );
      expect(
        windowsContainer.read(settingsProvider).defaultEngine,
        kLibmpvPlayerEngine,
      );

      windowsContainer
          .read(settingsProvider.notifier)
          .setDefaultEngine(kSystemPlayerEngine);
      expect(
        windowsContainer.read(settingsProvider).defaultEngine,
        kLibmpvPlayerEngine,
      );
    });

    test('createConfiguredPlayerKernel instantiates system kernel only on Android', () async {
      var mediaKitCount = 0;
      var systemCount = 0;
      final created = <PlayerKernel>[];
      addTearDown(() async {
        for (final k in created) {
          await k.dispose();
        }
      });

      final androidSystem = createConfiguredPlayerKernel(
        configuredEngine: kSystemPlayerEngine,
        isAndroidOverride: true,
        createMediaKitKernel: () {
          mediaKitCount++;
          return _StubLibmpvKernel();
        },
        createSystemKernel: () {
          systemCount++;
          return SystemPlayerKernel(
            controllerFactory: (target) => _FakeSystemVideoAdapter(target: target),
          );
        },
      );
      created.add(androidSystem);
      expect(androidSystem, isA<SystemPlayerKernel>());
      expect(systemCount, 1);
      expect(mediaKitCount, 0);

      final androidMpv = createConfiguredPlayerKernel(
        configuredEngine: kLibmpvPlayerEngine,
        isAndroidOverride: true,
        createMediaKitKernel: () {
          mediaKitCount++;
          return _StubLibmpvKernel();
        },
        createSystemKernel: () {
          systemCount++;
          return SystemPlayerKernel(
            controllerFactory: (target) => _FakeSystemVideoAdapter(target: target),
          );
        },
      );
      created.add(androidMpv);
      expect(androidMpv, isA<_StubLibmpvKernel>());
      expect(systemCount, 1);
      expect(mediaKitCount, 1);

      final windowsNormalized = createConfiguredPlayerKernel(
        configuredEngine: kSystemPlayerEngine,
        isAndroidOverride: false,
        createMediaKitKernel: () {
          mediaKitCount++;
          return _StubLibmpvKernel();
        },
        createSystemKernel: () {
          systemCount++;
          return SystemPlayerKernel(
            controllerFactory: (target) => _FakeSystemVideoAdapter(target: target),
          );
        },
      );
      created.add(windowsNormalized);
      expect(windowsNormalized, isA<_StubLibmpvKernel>());
      expect(systemCount, 1);
      expect(mediaKitCount, 2);
    });
  });

  group('SystemPlayerKernel adapter semantics & diagnostics', () {
    test('normalizes 0..1 and 0..100 volume scales and forwards rate', () async {
      expect(SystemPlayerKernel.normalizeVolumeToUnit(-10.0), 0.0);
      expect(SystemPlayerKernel.normalizeVolumeToUnit(double.nan), 0.0);
      expect(SystemPlayerKernel.normalizeVolumeToUnit(0.0), 0.0);
      expect(SystemPlayerKernel.normalizeVolumeToUnit(0.5), 0.5);
      expect(SystemPlayerKernel.normalizeVolumeToUnit(1.0), 1.0);
      expect(SystemPlayerKernel.normalizeVolumeToUnit(50.0), 0.5);
      expect(SystemPlayerKernel.normalizeVolumeToUnit(100.0), 1.0);
      expect(SystemPlayerKernel.normalizeVolumeToUnit(150.0), 1.0);

      final adapters = <_FakeSystemVideoAdapter>[];
      final kernel = SystemPlayerKernel(
        controllerFactory: (target) {
          final a = _FakeSystemVideoAdapter(target: target);
          adapters.add(a);
          return a;
        },
      );
      addTearDown(kernel.dispose);

      await kernel.setVolume(50.0);
      await kernel.setRate(1.5);
      await kernel.open('https://cdn.example.com/demo.mp4', autoPlay: false);

      expect(adapters, hasLength(1));
      expect(adapters.first.volumes, [0.5]);
      expect(adapters.first.speeds, [1.5]);

      await kernel.setVolume(0.25);
      await kernel.setVolume(120.0);
      expect(adapters.first.volumes, [0.5, 0.25, 1.0]);
    });

    test('performs initialPosition seek before play and releases old adapter on re-open', () async {
      final adapters = <_FakeSystemVideoAdapter>[];
      final kernel = SystemPlayerKernel(
        controllerFactory: (target) {
          final a = _FakeSystemVideoAdapter(target: target);
          adapters.add(a);
          return a;
        },
      );
      addTearDown(kernel.dispose);

      await kernel.open(
        'https://cdn.example.com/resume.mp4',
        autoPlay: true,
        initialPosition: const Duration(seconds: 45),
      );
      expect(adapters, hasLength(1));
      expect(adapters.first.calls, ['initialize', 'seekTo:45000', 'play']);

      // Sub-3s initialPosition skips pre-play seek.
      await kernel.open(
        'https://cdn.example.com/fresh.mp4',
        autoPlay: false,
        initialPosition: const Duration(seconds: 2),
      );
      expect(adapters, hasLength(2));
      expect(adapters.first.disposed, isTrue);
      expect(adapters.last.calls, ['initialize']);
    });

    test('maps controller snapshots, forwards redacted SystemPlayer errors, and logs engine id on hot swap', () async {
      final adapters = <_FakeSystemVideoAdapter>[];
      final systemKernel = SystemPlayerKernel(
        controllerFactory: (target) {
          final a = _FakeSystemVideoAdapter(target: target);
          adapters.add(a);
          return a;
        },
      );
      final mpvKernel = _StubLibmpvKernel();
      final proxy = LocalStreamProxy(allowLoopbackForTest: true);
      final logs = <(ZakoLogLevel level, String tag, String message)>[];
      final controller = PlayerKernelSessionController(
        kernel: mpvKernel,
        streamProxy: proxy,
        videoId: 'v_swap',
        onLog: (level, tag, message) => logs.add((level, tag, message)),
      );
      addTearDown(() async {
        await controller.dispose();
        await proxy.dispose();
      });

      await controller.openResolvedSource(
        source: const ResolvedPlaybackSource(
          uriOrPath: 'https://cdn.example.com/video.mp4',
          isLocalFile: false,
          selectedNode: CdnNode(
            index: 0,
            name: '线路 1',
            url: 'https://cdn.example.com/video.mp4',
          ),
          proxyReason: 'libmpv_direct',
        ),
        hwDecMode: 'auto-safe',
        autoPlay: false,
      );
      expect(
        logs.any((l) => l.$2 == 'PlayerKernel' && l.$3.contains('engine=libmpv')),
        isTrue,
      );

      final positions = <Duration>[];
      final durations = <Duration>[];
      final buffers = <Duration>[];
      final playing = <bool>[];
      final buffering = <bool>[];
      final completed = <bool>[];
      final sizes = <PlayerVideoSize>[];
      final errors = <String>[];
      final subs = [
        systemKernel.positionStream.listen(positions.add),
        systemKernel.durationStream.listen(durations.add),
        systemKernel.bufferStream.listen(buffers.add),
        systemKernel.playingStream.listen(playing.add),
        systemKernel.bufferingStream.listen(buffering.add),
        systemKernel.completedStream.listen(completed.add),
        systemKernel.videoSizeStream.listen(sizes.add),
        systemKernel.errorStream.listen(errors.add),
      ];
      addTearDown(() async {
        for (final sub in subs) {
          await sub.cancel();
        }
      });

      controller.replaceKernel(systemKernel);
      await Future<void>.delayed(Duration.zero);
      expect(mpvKernel.disposed, isTrue);

      await controller.openResolvedSource(
        source: const ResolvedPlaybackSource(
          uriOrPath: 'https://cdn.example.com/video.m3u8',
          isLocalFile: false,
          usesProxy: true,
          selectedNode: CdnNode(
            index: 0,
            name: '线路 1',
            url: 'https://cdn.example.com/video.m3u8',
          ),
          proxyReason: 'system_engine_proxy',
        ),
        hwDecMode: 'auto-safe',
        autoPlay: true,
      );
      expect(
        logs.any(
          (l) =>
              l.$2 == 'PlayerKernel' &&
              l.$3.contains('engine=system_exoplayer') &&
              l.$3.contains('proxyReason=system_engine_proxy'),
        ),
        isTrue,
      );

      adapters.last.emitSnapshot(
        const SystemVideoSnapshot(
          isInitialized: true,
          position: Duration(seconds: 12),
          duration: Duration(seconds: 180),
          bufferedEnd: Duration(seconds: 40),
          isPlaying: true,
          isBuffering: true,
          isCompleted: true,
          width: 1280,
          height: 720,
          hasError: true,
          errorDescription:
              'ExoPlaybackException https://cdn.example.com/seg.ts?token=supersecret',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(positions, contains(const Duration(seconds: 12)));
      expect(durations, contains(const Duration(seconds: 180)));
      expect(buffers, contains(const Duration(seconds: 40)));
      expect(playing, contains(true));
      expect(buffering, contains(true));
      expect(completed, contains(true));
      expect(sizes, contains(const PlayerVideoSize(width: 1280, height: 720)));
      expect(errors, hasLength(1));
      expect(
        logs.any(
          (l) =>
              l.$2 == 'SystemPlayer' &&
              l.$3.contains('ExoPlaybackException') &&
              !l.$3.contains('supersecret'),
        ),
        isTrue,
      );
    });
  });

  group('PlaybackSourceCoordinator system engine proxy routing', () {
    test('forces LocalStreamProxy with system_engine_proxy on Android system engine and skips on Windows', () async {
      final proxy = LocalStreamProxy(allowLoopbackForTest: true);
      final dio = Dio();
      final router = CdnSmartRouter(speedTester: CdnSpeedTester(dio: dio));
      final emptyDownloads = CompletedDownloadsIndex(const {});
      addTearDown(() async {
        dio.close(force: true);
        await proxy.dispose();
      });

      const hlsVideo = VideoItem(
        id: 'v_sys_hls',
        title: 'HLS Test',
        subtitle: 'Lab',
        duration: '03:00',
        publishDate: '2026-12-21',
        posterSeed: 1,
        lines: [VideoStreamLine(name: '线路 1', url: 'https://cdn.example.com/stream/index.m3u8')],);

      final androidCoordinator = PlaybackSourceCoordinator(
        readCompletedDownloads: () => emptyDownloads,
        readSettings: () => const AppSettingsState(
          defaultEngine: kSystemPlayerEngine,
          autoCdnRoute: false,
        ),
        readCdnRouter: () => router,
        readStreamProxy: () => proxy,
        readSupportedEngines: () => kAndroidPlayerEngines,
      );
      final androidResolved = await androidCoordinator.resolve(
        videoId: hlsVideo.id,
        forceOnline: true,
        video: hlsVideo,
      );
      expect(androidResolved, isNotNull);
      expect(androidResolved!.usesProxy, isTrue);
      expect(androidResolved.proxyReason, 'system_engine_proxy');
      expect(androidResolved.uriOrPath, startsWith('http://127.0.0.1:'));

      final windowsCoordinator = PlaybackSourceCoordinator(
        readCompletedDownloads: () => emptyDownloads,
        readSettings: () => const AppSettingsState(
          defaultEngine: kSystemPlayerEngine,
          autoCdnRoute: false,
        ),
        readCdnRouter: () => router,
        readStreamProxy: () => proxy,
        readSupportedEngines: () => kWindowsPlayerEngines,
      );
      final windowsResolved = await windowsCoordinator.resolve(
        videoId: hlsVideo.id,
        forceOnline: true,
        video: hlsVideo,
      );
      expect(windowsResolved, isNotNull);
      expect(windowsResolved!.usesProxy, isFalse);
      expect(windowsResolved.proxyReason, 'libmpv_direct');
      expect(
        windowsResolved.uriOrPath,
        'https://cdn.example.com/stream/index.m3u8',
      );
    });
  });

  group('surface gate and hwdec degradation (206 crash regression)', () {
    test('cold start without a surface never opens', () {
      expect(
        resolvePlayerOpenGate(surfaceReady: false, disposed: false),
        PlayerOpenGate.waitForSurface,
      );
      expect(
        resolvePlayerOpenGate(surfaceReady: true, disposed: false),
        PlayerOpenGate.openNow,
      );
      expect(
        resolvePlayerOpenGate(surfaceReady: true, disposed: true),
        PlayerOpenGate.blockedDisposed,
      );
      expect(
        resolvePlayerOpenGate(surfaceReady: false, disposed: true),
        PlayerOpenGate.blockedDisposed,
      );
    });

    test('android auto-safe uses copy-back, never direct surface decode', () {
      expect(
        resolveSafeHwDecMode(
          requestedMode: 'auto-safe',
          surfaceReady: true,
          hwDecFailedBefore: false,
          isAndroid: true,
        ),
        'mediacodec-copy',
      );
      expect(
        resolveSafeHwDecMode(
          requestedMode: 'mediacodec',
          surfaceReady: true,
          hwDecFailedBefore: false,
          isAndroid: true,
        ),
        'mediacodec',
      );
      expect(
        resolveSafeHwDecMode(
          requestedMode: 'auto-safe',
          surfaceReady: true,
          hwDecFailedBefore: false,
          isAndroid: false,
        ),
        'auto-safe',
      );
    });

    test('missing surface or prior hwdec failure degrades to software', () {
      expect(
        resolveSafeHwDecMode(
          requestedMode: 'mediacodec',
          surfaceReady: false,
          hwDecFailedBefore: false,
          isAndroid: true,
        ),
        'no',
      );
      expect(
        resolveSafeHwDecMode(
          requestedMode: 'mediacodec',
          surfaceReady: true,
          hwDecFailedBefore: true,
          isAndroid: true,
        ),
        'no',
      );
      expect(isHwDecFailureError('ff_mediacodec_surface_ref failed'), isTrue);
      expect(isHwDecFailureError('mediacodec dec_init error'), isTrue);
      expect(isHwDecFailureError('HTTP 403 forbidden'), isFalse);
    });
  });
}
