import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/repositories/src/download_resolve_diagnostics.dart'
    show StreamResolveFailureCategory;
import 'package:zako_viewer/data/repositories/src/download_runtime_helpers.dart'
    show resolveStreamLineFastWin;
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/player/src/presentation/cdn_node_selector_dialog.dart'
    show showCdnNodeSelectorDialog;
import 'package:zako_viewer/features/player/src/presentation/player_dialogs.dart'
    show showPlaybackSpeedDialog;

Uint8List _pluginBytes(String body, {String id = 'quota.test'}) =>
    Uint8List.fromList(utf8.encode('/* @zako-manifest ${jsonEncode({
      'id': id, 'name': 'Quota Test', 'version': '1.0.0', 'author': 'Zako',
      'description': 'Concurrent quota regression plugin', 'contentType': 'video',
      'apiVersion': 1, 'videoIdPattern': r'^qt_[a-z0-9_]+$',
      'allowedDomains': ['example.com'], 'permissions': ['network'],
    })} */\n$body'));

class _StubNetworkGuard extends JsNetworkGuard {
  _StubNetworkGuard({this.delay = Duration.zero});
  final Duration delay;
  int sentCount = 0;

  @override
  Future<JsGuardHttpResponse> send(
    JsGuardHttpRequest request, {
    Set<String>? allowedDomains,
    JsMemoryCookieJar? cookieJar,
    RequestCancelToken? cancelToken,
    int? maxRedirects,
    int? maxResponseBytes,
  }) async {
    sentCount++;
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    return JsGuardHttpResponse(
      statusCode: 200,
      finalUrl: Uri.parse(request.url),
      headers: const {'content-type': 'text/plain'},
      bodyBytes: Uint8List.fromList(utf8.encode('ok')),
    );
  }
}

typedef _InvokeFn = Future<String> Function(
  String method, String argsJson, JsHostRequestDispatcher onHost);

class _FakeExecutor implements JsEngineExecutor {
  _FakeExecutor(this.handler);
  final _InvokeFn handler;
  late JsHostRequestDispatcher _onHost;

  @override
  Future<void> initialize({
    required String pluginId, required String bootstrapScript,
    required String pluginSource, required JsSandboxPolicy policy,
    required JsHostRequestDispatcher onHostRequest,
  }) async => _onHost = onHostRequest;

  @override
  Future<String> invokeMethod({
    required String methodName, required String argsJson,
    required Duration timeout,
  }) => handler(methodName, argsJson, _onHost);

  @override
  Future<void> dispose() async {}
}

class _CallbackResolver implements StreamLineResolver {
  _CallbackResolver(this._onResolve);
  final Future<ResolvedStreamResult?> Function(VideoStreamLine, CancelToken?) _onResolve;

  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => null;

  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {CancelToken? cancelToken, bool forceRefresh = false, int? durationSeconds}
  ) => _onResolve(line, cancelToken);
}

class _QuarantineVideoSource extends VideoDataSource {
  _QuarantineVideoSource({required this.resolver});
  final StreamLineResolver resolver;
  int detailCallCount = 0;

  @override
  StreamLineResolver? get streamResolver => resolver;
  @override
  String get id => 'video.quarantine';
  @override
  String get displayName => 'Quarantine Source';
  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('qt_');
  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async => const [];
  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1, String order = '', String keyword = '',
    String channel = '', String tags = '', int limit = 20, CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);
  @override
  Future<VideoItem?> getVideoDetail(String id, {CancelToken? cancelToken}) async {
    detailCallCount++;
    return null;
  }
  @override
  Future<VideoPageResult> searchVideos(String keyword, {int page = 1, CancelToken? cancelToken}) async =>
      const VideoPageResult(items: [], totalCount: 0, page: 1);
}

class _NoopDownloader extends MultiNodeDownloader {
  _NoopDownloader() : super(downloadDio: Dio());
  @override
  void pauseDownload(String videoId) {}
}

AppStoragePaths _testPaths(Directory dir) => AppStoragePaths(
  rootDir: dir.path, dbDir: path.join(dir.path, 'db'),
  cacheDir: path.join(dir.path, 'cache'), logsDir: path.join(dir.path, 'logs'),
  configDir: path.join(dir.path, 'config'),
  defaultDownloadsDir: path.join(dir.path, 'downloads'),
  pluginsDir: path.join(dir.path, 'plugins'),
);

Future<void> _waitUntil(bool Function() predicate) async {
  final deadline = DateTime.now().add(const Duration(seconds: 4));
  while (DateTime.now().isBefore(deadline)) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw TimeoutException('Condition not met within 4s');
}

Widget _wrapTestApp({required AppVisualStyle style, required Widget child}) =>
    ProviderScope(
      overrides: [
        liveNetworkModeProvider.overrideWithValue(false),
        appPreferencesStoreProvider.overrideWithValue(
          InMemoryAppPreferencesStore(const AppPreferencesSnapshot()),
        ),
      ],
      child: MaterialApp(
        theme: AppThemeBuilder.buildMaterialTheme(
          colorScheme: AppThemeBuilder.resolveColorScheme(
            visualStyle: style, brightness: Brightness.dark),
          visualStyle: style, supportsNativeWindowEffects: false),
        home: Scaffold(body: child),
      ),
    );

Matcher _throwsViolation(String code) => throwsA(
  isA<JsSecurityViolationException>().having((e) => e.code, 'code', code));

void main() {
  group('1. Concurrent Sandbox Quota Isolation & Respawn Dedup', () {
    test('6 concurrent invokes issuing 7 HTTP calls each succeed with zero quarantine', () async {
      final guard = _StubNetworkGuard(delay: const Duration(milliseconds: 5));
      final runtime = JsSandboxRuntime(
        networkGuard: guard,
        executorFactory: () => _FakeExecutor((method, argsJson, onHost) async {
          final count = (jsonDecode(argsJson) as int?) ?? 7;
          for (var i = 0; i < count; i++) {
            await onHost('http.request', jsonEncode({'url': 'https://example.com/api/$method/$i'}));
          }
          return jsonEncode(count);
        }),
      );
      addTearDown(runtime.disposeAll);

      await runtime.loadPlugin(_pluginBytes('globalThis.plugin = {};'));
      final results = await Future.wait([
        for (var c = 0; c < 6; c++) runtime.invoke('quota.test', 'line_$c', args: 7),
      ]);
      expect(results, everyElement(7));
      expect(guard.sentCount, 42);
      expect(runtime.isCircuitOpen('quota.test'), isFalse);
      expect(runtime.consecutiveFailures('quota.test'), 0);
    });

    test('single invoke still strictly blocks 13th HTTP, 31st HTML/Crypto, and 21st Log', () async {
      final runtime = JsSandboxRuntime(
        networkGuard: _StubNetworkGuard(),
        executorFactory: () => _FakeExecutor((method, argsJson, onHost) async {
          final count = jsonDecode(argsJson) as int;
          for (var i = 0; i < count; i++) {
            switch (method) {
              case 'http':
                await onHost('http.request', jsonEncode({'url': 'https://example.com/h/$i'}));
              case 'html':
                await onHost('html.select', jsonEncode({'html': '<p>a</p>', 'css': 'p'}));
              case 'crypto':
                await onHost('crypto.md5', jsonEncode({'input': 'x'}));
              case 'log':
                await onHost('log', jsonEncode({'level': 'INFO', 'msg': 'm'}));
            }
          }
          return 'true';
        }),
      );
      addTearDown(runtime.disposeAll);

      await runtime.loadPlugin(_pluginBytes('globalThis.plugin = {};'));
      await expectLater(runtime.invoke('quota.test', 'http', args: 13), _throwsViolation('HTTP_QUOTA_EXCEEDED'));
      expect(await runtime.invoke('quota.test', 'http', args: 1), true);
      await expectLater(runtime.invoke('quota.test', 'html', args: 31), _throwsViolation('HTML_QUOTA_EXCEEDED'));
      expect(await runtime.invoke('quota.test', 'html', args: 1), true);
      await expectLater(runtime.invoke('quota.test', 'crypto', args: 31), _throwsViolation('CRYPTO_QUOTA_EXCEEDED'));
      expect(await runtime.invoke('quota.test', 'crypto', args: 1), true);
      await expectLater(runtime.invoke('quota.test', 'log', args: 21), _throwsViolation('LOG_QUOTA_EXCEEDED'));
      expect(runtime.isCircuitOpen('quota.test'), isFalse);
    });

    test('finished concurrent invocation never leaks unused HTTP quota to survivor', () async {
      final guard = _StubNetworkGuard();
      final releaseA = Completer<void>();
      final releaseB = Completer<void>();
      final startedB = Completer<void>();
      final doneA = Completer<void>();

      final runtime = JsSandboxRuntime(
        networkGuard: guard,
        executorFactory: () => _FakeExecutor((method, _, onHost) async {
          if (method == 'a') {
            for (var i = 0; i < 2; i++) {
              await onHost('http.request', jsonEncode({'url': 'https://example.com/a/$i'}));
            }
            await releaseA.future;
            return '"a"';
          }
          startedB.complete();
          await releaseB.future;
          for (var i = 0; i < 13; i++) {
            await onHost('http.request', jsonEncode({'url': 'https://example.com/b/$i'}));
          }
          return '"b"';
        }),
      );
      addTearDown(runtime.disposeAll);

      await runtime.loadPlugin(_pluginBytes('globalThis.plugin = {};'));
      final futureA = runtime.invoke('quota.test', 'a').then((_) => doneA.complete());
      final futureB = runtime.invoke('quota.test', 'b');
      await startedB.future;
      releaseA.complete();
      await doneA.future;
      await futureA;
      releaseB.complete();

      await expectLater(futureB, _throwsViolation('HTTP_QUOTA_EXCEEDED'));
      expect(guard.sentCount, 14);
    });

    test('concurrent respawn after timeout spawns only one new executor', () async {
      var created = 0;
      final runtime = JsSandboxRuntime(
        executorFactory: () {
          final id = ++created;
          return _FakeExecutor((method, _, _) async {
            if (method == 'boom') {
              throw const JsExecutionTimeoutException(Duration(seconds: 1), pluginId: 'quota.test');
            }
            await Future<void>.delayed(const Duration(milliseconds: 20));
            return jsonEncode(id);
          });
        },
      );
      addTearDown(runtime.disposeAll);

      await runtime.loadPlugin(_pluginBytes('globalThis.plugin = {};'));
      await expectLater(runtime.invoke('quota.test', 'boom'), throwsA(isA<JsExecutionTimeoutException>()));
      final out = await Future.wait([
        runtime.invoke('quota.test', 'ok1'),
        runtime.invoke('quota.test', 'ok2'),
        runtime.invoke('quota.test', 'ok3'),
      ]);
      expect(created, 2);
      expect(out, [2, 2, 2]);
    });
  });

  group('2. EXECUTOR_QUARANTINED Short-Circuit & Skip Detail Fallback', () {
    test('resolveStreamLineFastWin short-circuits wave 2 on EXECUTOR_QUARANTINED', () async {
      final called = <String>[];
      final lines = [
        for (var i = 1; i <= 6; i++)
          VideoStreamLine(name: '线路 $i', url: 'https://example.com/embed/$i', isEmbed: true),
      ];
      final resolver = _CallbackResolver((line, _) async {
        called.add(line.name);
        if (line.name == '线路 1') {
          throw const JsSandboxException(
            code: 'EXECUTOR_QUARANTINED', pluginId: 'video.quarantine', message: '沙箱 Isolate 已熔断销毁');
        }
        await Future<void>.delayed(const Duration(milliseconds: 80));
        return null;
      });

      final outcome = await resolveStreamLineFastWin(
        lines: lines, resolver: resolver, waveSize: 3, waveStagger: const Duration(milliseconds: 300));
      expect(outcome.stream, isNull);
      expect(outcome.failure?.category, StreamResolveFailureCategory.pluginQuarantined);
      expect(outcome.failure?.userMessage, '插件已熔断');
      expect(called.any((n) => n == '线路 4' || n == '线路 5' || n == '线路 6'), isFalse);
      expect(formatDownloadErrorReason(const JsSandboxException(code: 'EXECUTOR_QUARANTINED', message: 'killed')), '插件已熔断');
    });

    test('DownloadsStore skips getVideoDetail and JsVideoDataSource rethrows EXECUTOR_QUARANTINED', () async {
      final dir = Directory.systemTemp.createTempSync('zako_exec_q_');
      addTearDown(() { if (dir.existsSync()) dir.deleteSync(recursive: true); });

      const execQuarantined = JsSandboxException(
        code: 'EXECUTOR_QUARANTINED', pluginId: 'video.quarantine', message: '沙箱 Isolate 已熔断销毁');
      final repo = InMemoryDownloadsRepository(seedTasks: [
        DownloadTask(
          videoId: 'qt_1', title: 'Quarantine Test', duration: '01:00', sizeLabel: '0 B',
          savePath: path.join(dir.path, 'downloads', 'qt_1.mp4.part'), resolution: '1080P',
          progress: 0.0, speedLabel: '已暂停', isCompleted: false, isPaused: true,
          posterSeed: 1, status: 'PAUSED', cdnUrls: const ['https://example.com/embed/1'],
          sourceId: 'video.quarantine', phase: DownloadTaskPhase.paused),
      ]);
      final source = _QuarantineVideoSource(
        resolver: _CallbackResolver((_, _) async => throw execQuarantined));
      final container = ProviderContainer(overrides: [
        downloadsRepositoryProvider.overrideWithValue(repo),
        liveNetworkModeProvider.overrideWithValue(true),
        storagePathsProvider.overrideWithValue(_testPaths(dir)),
        dataSourceRegistryProvider.overrideWithValue(DataSourceRegistry([source])),
        multiNodeDownloaderProvider.overrideWithValue(_NoopDownloader()),
        appPreferencesStoreProvider.overrideWithValue(InMemoryAppPreferencesStore(const AppPreferencesSnapshot())),
      ]);
      addTearDown(container.dispose);

      container.read(downloadsStoreProvider.notifier).togglePause('qt_1');
      await _waitUntil(() => container.read(downloadsStoreProvider).tasks.single.isError);
      expect(source.detailCallCount, 0);
      expect(container.read(downloadsStoreProvider).tasks.single.errorMessage, '插件已熔断');

      final runtime = JsSandboxRuntime(
        executorFactory: () => _FakeExecutor((_, _, _) async => throw execQuarantined));
      addTearDown(runtime.disposeAll);
      final bytes = _pluginBytes('globalThis.plugin = {};', id: 'video.quarantine');
      await runtime.loadPlugin(bytes);
      final ds = JsVideoDataSource(
        manifest: JsPluginManifestParser.parseFromBytes(bytes),
        runtime: runtime, ensureLoaded: () async {});
      await expectLater(
        ds.getVideoDetail('qt_1'),
        throwsA(isA<JsSandboxException>().having((e) => e.code, 'code', 'EXECUTOR_QUARANTINED')),
      );
    });
  });

  final realDllPath = Platform.environment['LIBQUICKJSC_TEST_PATH'] ?? '';
  group('3. Real QuickJS-NG DLL Concurrent Quota Check', skip: realDllPath.isEmpty, () {
    test('6 concurrent real QuickJS invocations each issuing 7 HTTP calls pass', () async {
      final guard = _StubNetworkGuard(delay: const Duration(milliseconds: 5));
      final runtime = JsSandboxRuntime(
        networkGuard: guard, executorFactory: QuickJsIsolateExecutor.new);
      addTearDown(runtime.disposeAll);

      await runtime.loadPlugin(_pluginBytes('''
        globalThis.plugin = {
          async burst(n) {
            for (let i = 0; i < n; i++) {
              await host.http.request({ url: "https://example.com/qjs/" + i });
            }
            return n;
          }
        };
      '''));
      final out = await Future.wait([
        for (var i = 0; i < 6; i++) runtime.invoke('quota.test', 'burst', args: [7]),
      ]);
      expect(out, everyElement(7));
      expect(guard.sentCount, 42);
      expect(runtime.isCircuitOpen('quota.test'), isFalse);
      await expectLater(runtime.invoke('quota.test', 'burst', args: [13]), _throwsViolation('HTTP_QUOTA_EXCEEDED'));
    });
  });

  group('4. Landscape 844x390 Scrollable Dialog Regressions', () {
    void setLandscapeViewport(WidgetTester tester) {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
    }

    for (final style in [AppVisualStyle.material3, AppVisualStyle.fluentAcrylic]) {
      testWidgets('CDN node dialog scrolls to 线路 8 without overlapping close button ($style)', (tester) async {
        setLandscapeViewport(tester);
        final lines = [
          for (var i = 1; i <= 8; i++)
            VideoStreamLine(name: '线路 $i', url: 'https://cdn$i.example.com/video.m3u8'),
        ];
        String? picked;
        await tester.pumpWidget(_wrapTestApp(
          style: style,
          child: Consumer(builder: (context, ref, _) => Center(
            child: ElevatedButton(
              onPressed: () async {
                picked = await showCdnNodeSelectorDialog(
                  context: context, ref: ref, isLocalPlayback: true,
                  candidateLines: lines, sourceId: 'quota.test');
              },
              child: const Text('OPEN_CDN'),
            ),
          )),
        ));
        await tester.tap(find.text('OPEN_CDN'));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 300));

        expect(tester.takeException(), isNull);
        final listRect = tester.getRect(find.byType(ListView));
        final closeRect = tester.getRect(find.text('关闭弹窗'));
        expect(listRect.bottom, lessThanOrEqualTo(closeRect.top));
        expect(closeRect.bottom, lessThanOrEqualTo(390.0));

        await tester.drag(find.byType(ListView), const Offset(0, -500));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.drag(find.byType(ListView), const Offset(0, -500));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('线路 8'), findsOneWidget);
        await tester.tap(find.text('线路 8'));
        await tester.pump(const Duration(milliseconds: 250));
        expect(picked, '线路 8');
      });
    }

    testWidgets('speed dialog scrolls to 3.0x on 844x390 landscape viewport', (tester) async {
      setLandscapeViewport(tester);
      double? picked;
      await tester.pumpWidget(_wrapTestApp(
        style: AppVisualStyle.material3,
        child: Builder(builder: (context) => Center(
          child: ElevatedButton(
            onPressed: () async => picked = await showPlaybackSpeedDialog(context: context, currentSpeed: 1.0),
            child: const Text('OPEN_SPEED'),
          ),
        )),
      ));
      await tester.tap(find.text('OPEN_SPEED'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 300));

      expect(tester.takeException(), isNull);
      final listRect = tester.getRect(find.byType(ListView));
      final closeRect = tester.getRect(find.text('关闭弹窗'));
      expect(listRect.bottom, lessThanOrEqualTo(closeRect.top));
      expect(closeRect.bottom, lessThanOrEqualTo(390.0));

      await tester.drag(find.byType(ListView), const Offset(0, -500));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('3.0x'), findsOneWidget);
      await tester.tap(find.text('3.0x'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(picked, 3.0);
    });
  });
}
