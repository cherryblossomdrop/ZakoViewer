import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';

Uint8List _makePlugin(
  String body, {
  String id = 'video.alpha',
  List<String> allowedDomains = const ['example.com'],
  List<String> permissions = const ['network', 'kvStorage', 'webviewChallenge'],
}) {
  final manifest = {
    'id': id,
    'name': 'Demo $id',
    'version': '1.0.0',
    'author': 'Zako',
    'description': 'Hotfix test plugin',
    'contentType': 'video',
    'apiVersion': 1,
    'videoIdPattern': r'^hf_[0-9]+$',
    'allowedDomains': allowedDomains,
    'permissions': permissions,
  };
  return Uint8List.fromList(
    utf8.encode('/* @zako-manifest ${jsonEncode(manifest)} */\n$body'),
  );
}

AppStoragePaths _testPaths(Directory dir) => AppStoragePaths(
  rootDir: dir.path,
  dbDir: path.join(dir.path, 'db'),
  cacheDir: path.join(dir.path, 'cache'),
  logsDir: path.join(dir.path, 'logs'),
  configDir: path.join(dir.path, 'config'),
  defaultDownloadsDir: path.join(dir.path, 'downloads'),
  pluginsDir: path.join(dir.path, 'plugins'),
);

VideoItem _makeVideo(String id, {String sourceId = 'video.alpha'}) => VideoItem(
  id: id,
  title: 'Hotfix Video $id',
  barcode: id,
  author: 'Tester',
  viewsCount: 10,
  viewsLabel: '10',
  publishDate: '2026-12-15',
  timestampDaysAgo: 0,
  duration: '01:00',
  sizeLabel: '10 MB',
  resolution: '1080P',
  category: '推荐',
  tags: const [],
  company: 'Studio',
  series: '',
  isVip: false,
  posterSeed: 1,
  namedLines: const [
    VideoStreamLine(
      name: 'LINE 1',
      url: 'https://example.com/embed/1',
      isEmbed: true,
    ),
  ],
  sourceId: sourceId,
);

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 8),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  throw TimeoutException('Condition not met within $timeout');
}

class _CallbackResolver implements StreamLineResolver {
  _CallbackResolver(this._onResolve);

  final Future<ResolvedStreamResult?> Function(
    VideoStreamLine line,
    CancelToken? cancelToken,
    bool forceRefresh,
  ) _onResolve;

  @override
  double? lookupCachedDurationSeconds(String rawLineUrl) => null;

  @override
  Future<ResolvedStreamResult?> resolve(
    VideoStreamLine line, {
    CancelToken? cancelToken,
    bool forceRefresh = false,
    int? durationSeconds,
  }) => _onResolve(line, cancelToken, forceRefresh);
}

class _StubVideoSource extends VideoDataSource {
  _StubVideoSource(this._id, this._resolver);

  final String _id;
  final StreamLineResolver _resolver;

  @override
  String get id => _id;

  @override
  String get displayName => 'Stub $_id';

  @override
  bool ownsVideoId(String videoId) => videoId.startsWith('hf_');

  @override
  StreamLineResolver? get streamResolver => _resolver;

  @override
  Future<List<VideoItem>> getRecommend({CancelToken? cancelToken}) async =>
      const [];

  @override
  Future<VideoPageResult> getVideoLists({
    int page = 1,
    String order = '',
    String keyword = '',
    String channel = '',
    String tags = '',
    int limit = 20,
    CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);

  @override
  Future<VideoItem?> getVideoDetail(
    String id, {
    CancelToken? cancelToken,
  }) async => null;

  @override
  Future<VideoPageResult> searchVideos(
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) async => const VideoPageResult(items: [], totalCount: 0, page: 1);
}

class _MockExecutor implements JsEngineExecutor {
  _MockExecutor(this._handler);

  final Future<String> Function(
    String method,
    String argsJson,
    JsHostRequestDispatcher onHost,
  ) _handler;
  late JsHostRequestDispatcher _onHost;

  @override
  Future<void> initialize({
    required String pluginId,
    required String bootstrapScript,
    required String pluginSource,
    required JsSandboxPolicy policy,
    required JsHostRequestDispatcher onHostRequest,
  }) async {
    _onHost = onHostRequest;
  }

  @override
  Future<String> invokeMethod({
    required String methodName,
    required String argsJson,
    required Duration timeout,
  }) => _handler(methodName, argsJson, _onHost);

  @override
  Future<void> dispose() async {}
}

void main() {
  group('1. Circuit breaker boundary & followRedirects=false & plugin clearance isolation', () {
    test('does not quarantine on 5x network/cancel/challenge/domain errors, trips on 3x timeout', () async {
      final logs = <String>[];
      var callMode = 'ok';
      final runtime = JsSandboxRuntime(
        policy: const JsSandboxPolicy(circuitBreakerThreshold: 3),
        onLog: (_, tag, msg) => logs.add('$tag:$msg'),
        executorFactory: () => _MockExecutor((method, _, onHost) async {
          switch (callMode) {
            case 'cancel':
              throw createRequestCancelledError(path: 'https://example.com/a');
            case 'timeout_net':
              throw createNetworkTimeoutError(
                path: 'https://example.com/a',
                timeout: const Duration(seconds: 2),
              );
            case 'socket':
              throw const SocketException('dns temporary failure');
            case 'cf':
              await onHost(
                'challenge.throw',
                jsonEncode({'url': 'https://example.com/cf'}),
              );
            case 'domain':
              throw const JsSecurityViolationException(
                '域名不在白名单',
                code: 'DOMAIN_NOT_ALLOWED',
              );
            case 'js_timeout':
              throw const JsExecutionTimeoutException(Duration(milliseconds: 50));
          }
          return jsonEncode({'method': method, 'ok': true});
        }),
      );
      addTearDown(runtime.disposeAll);

      await runtime.loadPlugin(_makePlugin('// mock'));
      for (final mode in ['cancel', 'timeout_net', 'socket', 'cf', 'domain']) {
        callMode = mode;
        for (var i = 0; i < 5; i++) {
          await expectLater(runtime.invoke('video.alpha', 'getRecommend'), throwsA(anything));
        }
      }
      expect(runtime.isCircuitOpen('video.alpha'), isFalse);
      expect(runtime.consecutiveFailures('video.alpha'), 0);

      callMode = 'ok';
      expect(await runtime.invoke('video.alpha', 'getRecommend'), {
        'method': 'getRecommend',
        'ok': true,
      });

      callMode = 'js_timeout';
      for (var i = 0; i < 3; i++) {
        await expectLater(
          runtime.invoke('video.alpha', 'getRecommend'),
          throwsA(isA<JsExecutionTimeoutException>()),
        );
      }
      expect(runtime.isCircuitOpen('video.alpha'), isTrue);
      await expectLater(
        runtime.invoke('video.alpha', 'getRecommend'),
        throwsA(
          isA<JsPluginCircuitOpenException>().having(
            (e) => e.message,
            'message',
            contains('PLUGIN_QUARANTINED'),
          ),
        ),
      );
      expect(logs.any((l) => l.contains('PLUGIN_QUARANTINED')), isTrue);
    });

    test('host.http.request supports followRedirects=false and JsPluginManager isolates clearance per plugin', () async {
      final dir = await Directory.systemTemp.createTemp('zako_hf_clearance_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final observedHeaders = <Map<String, String>>[];
      server.listen((req) async {
        observedHeaders.add({
          'path': req.uri.path,
          'cookie': req.headers.value(HttpHeaders.cookieHeader) ?? '',
          'ua': req.headers.value(HttpHeaders.userAgentHeader) ?? '',
        });
        if (req.uri.path == '/redirect') {
          req.response
            ..statusCode = 302
            ..headers.set('location', 'https://example.com:${server.port}/landed');
          await req.response.close();
          return;
        }
        req.response
          ..statusCode = 200
          ..write('ok');
        await req.response.close();
      });

      final netGuard = JsNetworkGuard(
        dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
        socketConnector: (_, _, _, _) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, server.port),
      );
      final runtime = JsSandboxRuntime(
        networkGuard: netGuard,
        executorFactory: () => _MockExecutor((method, _, onHost) async {
          if (method == '__zakoInspectExports') {
            return jsonEncode([
              'getRecommend',
              'getVideoLists',
              'getVideoDetail',
              'searchVideos',
            ]);
          }
          if (method == 'redirectNoFollow') {
            return onHost(
              'http.request',
              jsonEncode({
                'url': 'http://example.com:${server.port}/redirect',
                'followRedirects': false,
              }),
            );
          }
          return onHost(
            'http.request',
            jsonEncode({'url': 'http://example.com:${server.port}/check'}),
          );
        }),
      );

      final container = ProviderContainer(
        overrides: [
          storagePathsProvider.overrideWithValue(_testPaths(dir)),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(const AppPreferencesSnapshot()),
          ),
          jsPluginNetworkGuardProvider.overrideWithValue(netGuard),
          jsPluginRuntimeProvider.overrideWithValue(runtime),
          jsPluginBundledAssetLoaderProvider.overrideWithValue((_) async => null),
        ],
      );
      addTearDown(container.dispose);

      final manager = container.read(jsPluginManagerProvider.notifier);
      final pAlpha = _makePlugin('// alpha', id: 'plugin.alpha', allowedDomains: const ['example.com']);
      final pBeta = _makePlugin('// beta', id: 'plugin.beta', allowedDomains: const ['example.com']);
      await manager.commitInstall(await manager.prepareInstall(pAlpha));
      await manager.commitInstall(await manager.prepareInstall(pBeta));
      await manager.ensurePluginLoaded('plugin.alpha');
      await manager.ensurePluginLoaded('plugin.beta');

      await manager.applyWebChallengeResult(
        'plugin.alpha',
        const WebChallengeResult(
          cookie: 'cf_clearance=alpha_tok_123',
          userAgent: 'ZakoChallengeUA/1.0',
        ),
        targetUrl: 'https://sub.example.com/cf',
      );

      final settings = container.read(settingsProvider);
      expect(settings.sourceCookies['plugin.alpha'], 'cf_clearance=alpha_tok_123');
      expect(settings.sourceUserAgents['plugin.alpha'], 'ZakoChallengeUA/1.0');
      expect(runtime.cookieHeaderForPluginHost('plugin.alpha', 'cdn.example.com'), contains('cf_clearance=alpha_tok_123'));
      expect(runtime.cookieHeaderForPluginHost('plugin.beta', 'cdn.example.com'), isEmpty);

      final redirectRes = await runtime.invoke('plugin.alpha', 'redirectNoFollow') as Map<String, Object?>;
      expect(redirectRes['status'], 302);
      expect((redirectRes['headers'] as Map)['location'], 'https://example.com:${server.port}/landed');

      await runtime.invoke('plugin.alpha', 'check');
      await runtime.invoke('plugin.beta', 'check');
      final alphaCall = observedHeaders.lastWhere(
        (h) => h['path'] == '/check' && (h['cookie'] ?? '').isNotEmpty,
      );
      expect(alphaCall['cookie'], contains('cf_clearance=alpha_tok_123'));
      expect(alphaCall['ua'], 'ZakoChallengeUA/1.0');
      final betaCall = observedHeaders.last;
      expect(betaCall['cookie'], isEmpty);
      expect(betaCall['ua'], isNot('ZakoChallengeUA/1.0'));
    });
  });

  group('2. DownloadsStore stream resolve diagnostics & challenge exposure', () {
    test('logs exact errorType/error/category, writes task errorMessage, and surfaces pendingChallenge', () async {
      final dir = await Directory.systemTemp.createTemp('zako_hf_dl_diag_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });

      Object? nextError;
      final resolver = _CallbackResolver((_, _, _) async {
        if (nextError != null) throw nextError;
        return null;
      });
      final registry = DataSourceRegistry([_StubVideoSource('video.alpha', resolver)]);

      final container = ProviderContainer(
        overrides: [
          downloadsRepositoryProvider.overrideWithValue(InMemoryDownloadsRepository()),
          liveNetworkModeProvider.overrideWithValue(true),
          storagePathsProvider.overrideWithValue(_testPaths(dir)),
          dataSourceRegistryProvider.overrideWithValue(registry),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(const AppPreferencesSnapshot()),
          ),
        ],
      );
      addTearDown(container.dispose);

      final cases = <({String id, Object? err, String errorType, String category, String msg})>[
        (id: 'hf_1', err: null, errorType: 'EmptyResolveResult', category: '全部候选返回空', msg: '解析失败（无可用线路）'),
        (
          id: 'hf_2',
          err: const JsPluginCircuitOpenException(pluginId: 'video.alpha', failureCount: 3),
          errorType: 'JsPluginCircuitOpenException',
          category: '插件被熔断',
          msg: '插件已熔断',
        ),
        (
          id: 'hf_3',
          err: const JsSecurityViolationException('blocked', code: 'DOMAIN_NOT_ALLOWED'),
          errorType: 'JsSecurityViolationException',
          category: '域名不在白名单',
          msg: '解析失败（域名未授权）',
        ),
        (
          id: 'hf_4',
          err: createNetworkTimeoutError(path: 'https://example.com', timeout: const Duration(seconds: 2)),
          errorType: 'DioException',
          category: '网络异常',
          msg: '解析失败（网络超时）',
        ),
        (
          id: 'hf_5',
          err: const CloudflareChallengeException(
            sourceId: 'video.alpha',
            targetUrl: 'https://example.com/cf',
            allowedDomains: ['example.com'],
          ),
          errorType: 'CloudflareChallengeException',
          category: '需要人机验证',
          msg: '需人机验证',
        ),
      ];

      final store = container.read(downloadsStoreProvider.notifier);
      for (final c in cases) {
        nextError = c.err;
        store.addDownload(_makeVideo(c.id));
        await _waitUntil(() {
          final task = container.read(downloadsStoreProvider).tasks.where((t) => t.videoId == c.id).firstOrNull;
          return task != null && task.isError;
        });
        final task = container.read(downloadsStoreProvider).tasks.firstWhere((t) => t.videoId == c.id);
        expect(task.errorMessage, c.msg);
        final warnLogs = container
            .read(logsProvider)
            .where((r) => r.tag == 'DownloadsStore' && r.message.contains('videoId=${c.id}'))
            .map((r) => r.message)
            .join('\n');
        expect(warnLogs, contains('errorType=${c.errorType}'));
        expect(warnLogs, contains('category=${c.category}'));
        expect(warnLogs, contains('error='));
      }

      final pending = container.read(downloadsStoreProvider).pendingChallenge;
      expect(pending, isNotNull);
      expect(pending!.videoId, 'hf_5');
      expect(pending.sourceId, 'video.alpha');
      expect(pending.targetUrl, 'https://example.com/cf');
    });
  });

  final realDllPath = Platform.environment['LIBQUICKJSC_TEST_PATH'] ?? '';
  group('3. Real QuickJS-NG DLL: Structured CloudflareChallenge & 3-Strike Quarantine', skip: realDllPath.isEmpty, () {
    test('forwards CloudflareChallengeException across Isolate without tripping circuit, and trips on 3x spinLoop timeout', () async {
      final logs = <String>[];
      final runtime = JsSandboxRuntime(
        policy: const JsSandboxPolicy(
          callTimeout: Duration(milliseconds: 220),
          circuitBreakerThreshold: 3,
        ),
        onLog: (_, tag, msg) => logs.add('$tag:$msg'),
        executorFactory: QuickJsIsolateExecutor.new,
      );
      addTearDown(runtime.disposeAll);

      final script = _makePlugin('''
        globalThis.plugin = {
          async triggerCf() {
            await host.throwChallenge("https://example.com/cf-check");
            return { ok: true };
          },
          ping() { return { ok: true }; },
          spinLoop() {
            const end = Date.now() + 700;
            while (Date.now() < end) {}
            return "never";
          }
        };
      ''', id: 'real.hf');

      await runtime.loadPlugin(script);
      for (var i = 0; i < 4; i++) {
        await expectLater(
          runtime.invoke('real.hf', 'triggerCf'),
          throwsA(
            isA<CloudflareChallengeException>()
                .having((e) => e.sourceId, 'sourceId', 'real.hf')
                .having((e) => e.targetUrl, 'targetUrl', 'https://example.com/cf-check'),
          ),
        );
      }
      expect(runtime.isCircuitOpen('real.hf'), isFalse);
      expect(await runtime.invoke('real.hf', 'ping'), {'ok': true});

      for (var i = 0; i < 3; i++) {
        await expectLater(
          runtime.invoke('real.hf', 'spinLoop'),
          throwsA(isA<JsExecutionTimeoutException>()),
        );
      }
      expect(runtime.isCircuitOpen('real.hf'), isTrue);
      await expectLater(
        runtime.invoke('real.hf', 'ping'),
        throwsA(isA<JsPluginCircuitOpenException>().having((e) => e.code, 'code', 'PLUGIN_QUARANTINED')),
      );
      expect(logs.any((l) => l.contains('PLUGIN_QUARANTINED')), isTrue);
    });
  });

  group('Client Hints & Sandboxed WebView HTTP Transport (v3.2.0-sdk.1)', () {
    test('sanitizes Client Hints allowlist, decodes double-encoded payload, and injects into host.http.request', () async {
      final rawHints = {
        'sec-ch-ua': '"Chromium";v="130"',
        'Sec-CH-UA-Platform': '"Windows"',
        'Sec-CH-UA-Mobile': '?0',
        'Sec-CH-UA-Model': 'bad\r\nInjected: 1',
        'Authorization': 'Bearer leaked',
        'X-Custom-Bad': 'nope',
      };
      final cleaned = WebChallengeNavGuard.sanitizeClientHints(rawHints);
      expect(cleaned, {
        'Sec-CH-UA': '"Chromium";v="130"',
        'Sec-CH-UA-Platform': '"Windows"',
        'Sec-CH-UA-Mobile': '?0',
      });

      final decoded = decodeChallengeClearancePayload(
        jsonEncode(jsonEncode({
          'cookie': 'cf_clearance=ok',
          'userAgent': 'Mozilla/5.0 Test',
          'clientHints': {'Sec-CH-UA-Platform': '"Android"'},
        })),
      );
      expect(decoded.cookie, 'cf_clearance=ok');
      expect(decoded.userAgent, 'Mozilla/5.0 Test');
      expect(decoded.clientHints['Sec-CH-UA-Platform'], '"Android"');
      expect(
        const WebChallengeResult(
          cookie: '',
          userAgent: '',
          clientHints: {'Sec-CH-UA-Mobile': '?0'},
        ).hasClearance,
        isTrue,
      );

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      Map<String, String> receivedHeaders = {};
      server.listen((req) async {
        receivedHeaders = {};
        req.headers.forEach((name, values) {
          receivedHeaders[name.toLowerCase()] = values.join(', ');
        });
        req.response.statusCode = HttpStatus.ok;
        req.response.write('hint-ok');
        await req.response.close();
      });

      final guard = JsNetworkGuard(
        dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
        socketConnector: (_, _, _, _) => Socket.startConnect(InternetAddress.loopbackIPv4, server.port),
      );
      final bridge = JsHostBridge(networkGuard: guard, kvStore: InMemoryJsPluginKvStore());
      final manifest = JsPluginManifestParser.parseFromBytes(
        _makePlugin('globalThis.plugin = {};', id: 'demo.ch', allowedDomains: ['example.com']),
      );
      final cookieJar = JsMemoryCookieJar()..storeCookieHeader('example.com', 'cf_clearance=ch123');
      final session = bridge.startCallSession(
        manifest: manifest,
        cookieJar: cookieJar,
        clearanceUserAgent: 'CustomUA/130',
        clearanceClientHints: rawHints,
        clearanceDomains: const {'example.com'},
      );
      final respJson = await session.dispatch(
        'http.request',
        jsonEncode({'url': 'http://example.com/check'}),
      );
      expect(jsonDecode(respJson)['body'], 'hint-ok');
      expect(receivedHeaders['cookie'], contains('cf_clearance=ch123'));
      expect(receivedHeaders['user-agent'], 'CustomUA/130');
      expect(receivedHeaders['sec-ch-ua'], '"Chromium";v="130"');
      expect(receivedHeaders['sec-ch-ua-platform'], '"Windows"');
      expect(receivedHeaders['sec-ch-ua-mobile'], '?0');
      expect(receivedHeaders['authorization'], isNull);
      expect(receivedHeaders['x-custom-bad'], isNull);
    });

    test('enforces webviewChallenge permission, HTTPS, domain allowlist, shared 12-request quota, body cap, and FIFO serialization', () async {
      final recorded = <String>[];
      var activeConcurrent = 0;
      var maxConcurrent = 0;
      final fakeTransport = SerializedJsWebViewTransport(
        _FakeWebViewTransport((req) async {
          activeConcurrent++;
          if (activeConcurrent > maxConcurrent) maxConcurrent = activeConcurrent;
          recorded.add(req.url.toString());
          await Future<void>.delayed(const Duration(milliseconds: 15));
          activeConcurrent--;
          if (req.url.path == '/redirect-evil') {
            return JsWebViewTransportResponse(
              statusCode: 200,
              finalUrl: Uri.parse('https://evil.invalid/steal'),
              headers: const {'content-type': 'text/html'},
              bodyBytes: Uint8List.fromList(utf8.encode('bad')),
            );
          }
          if (req.url.path == '/huge') {
            return JsWebViewTransportResponse(
              statusCode: 200,
              finalUrl: req.url,
              headers: const {'content-type': 'text/html'},
              bodyBytes: Uint8List(5 * 1024 * 1024),
            );
          }
          if (req.url.path == '/waf') {
            return JsWebViewTransportResponse(
              statusCode: 403,
              finalUrl: req.url,
              headers: const {'content-type': 'text/html'},
              bodyBytes: Uint8List.fromList(utf8.encode('<html>Just a moment... cf-turnstile</html>')),
              isChallenge: true,
            );
          }
          return JsWebViewTransportResponse(
            statusCode: 200,
            finalUrl: req.url,
            headers: const {'content-type': 'text/html'},
            bodyBytes: Uint8List.fromList(utf8.encode('wv-ok:${req.url.path}')),
          );
        }),
      );
      addTearDown(fakeTransport.dispose);

      final bridge = JsHostBridge(
        networkGuard: JsNetworkGuard(),
        kvStore: InMemoryJsPluginKvStore(),
        webViewTransport: fakeTransport,
      );

      // 1. Missing webviewChallenge permission -> PERMISSION_DENIED.
      final noChallengeManifest = JsPluginManifestParser.parseFromBytes(
        _makePlugin('globalThis.plugin = {};', id: 'no.wv', permissions: ['network']),
      );
      final noChallengeSession = bridge.startCallSession(
        manifest: noChallengeManifest,
        cookieJar: JsMemoryCookieJar(),
      );
      await expectLater(
        noChallengeSession.dispatch(
          'http.request',
          jsonEncode({'url': 'https://example.com/a', 'transport': 'webview'}),
        ),
        throwsA(isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'PERMISSION_DENIED')),
      );

      // 2. HTTPS, domain allowlist, redirect escape, oversized body, and WAF 403 pass-through.
      final okManifest = JsPluginManifestParser.parseFromBytes(
        _makePlugin('globalThis.plugin = {};', id: 'ok.wv', permissions: ['network', 'webviewChallenge']),
      );
      final s1 = bridge.startCallSession(manifest: okManifest, cookieJar: JsMemoryCookieJar());
      await expectLater(
        s1.dispatch('http.request', jsonEncode({'url': 'http://example.com/a', 'transport': 'webview'})),
        throwsA(isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'WEBVIEW_TRANSPORT_REQUIRES_HTTPS')),
      );
      await expectLater(
        s1.dispatch('http.request', jsonEncode({'url': 'https://other.invalid/a', 'transport': 'webview'})),
        throwsA(isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'DOMAIN_NOT_ALLOWED')),
      );
      await expectLater(
        s1.dispatch('http.request', jsonEncode({'url': 'https://example.com/redirect-evil', 'transport': 'webview'})),
        throwsA(isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'DOMAIN_NOT_ALLOWED')),
      );
      await expectLater(
        s1.dispatch('http.request', jsonEncode({'url': 'https://example.com/huge', 'transport': 'webview'})),
        throwsA(isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'RESPONSE_TOO_LARGE')),
      );
      final wafJson = jsonDecode(
        await s1.dispatch('http.request', jsonEncode({'url': 'https://example.com/waf', 'transport': 'webview'})),
      ) as Map<String, Object?>;
      expect(wafJson['status'], 403);
      expect(isLikelyWebChallengeResponse(403, wafJson['body'] as String), isTrue);

      // 3. Concurrent requests serialize FIFO (maxConcurrent == 1).
      final concurrent = await Future.wait([
        s1.dispatch('http.request', jsonEncode({'url': 'https://example.com/c1', 'transport': 'webview'})),
        s1.dispatch('http.request', jsonEncode({'url': 'https://example.com/c2', 'transport': 'webview'})),
      ]);
      expect(concurrent.map((raw) => (jsonDecode(raw) as Map)['body']).toList(), ['wv-ok:/c1', 'wv-ok:/c2']);
      expect(maxConcurrent, 1);

      // 4. Shared 12-request HTTP quota pool across http + webview (7 used above -> 5 left).
      for (var i = 0; i < 5; i++) {
        await s1.dispatch('http.request', jsonEncode({'url': 'https://example.com/q$i', 'transport': 'webview'}));
      }
      await expectLater(
        s1.dispatch('http.request', jsonEncode({'url': 'https://example.com/over', 'transport': 'webview'})),
        throwsA(isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'HTTP_QUOTA_EXCEEDED')),
      );
      expect(recorded, isNotEmpty);
    });

    test('real QuickJS-NG DLL end-to-end transport: "webview" and host.capabilities', () async {
      final dllPath = Platform.environment['LIBQUICKJSC_TEST_PATH'] ?? '';
      if (dllPath.isEmpty || !File(dllPath).existsSync()) {
        markTestSkipped('Set LIBQUICKJSC_TEST_PATH to run real QuickJS-NG DLL test.');
        return;
      }

      final fakeTransport = SerializedJsWebViewTransport(
        _FakeWebViewTransport((req) async => JsWebViewTransportResponse(
          statusCode: 200,
          finalUrl: req.url,
          headers: const {'content-type': 'text/plain'},
          bodyBytes: Uint8List.fromList(utf8.encode('dll-wv-body')),
        )),
      );
      final runtime = JsSandboxRuntime(
        webViewTransport: fakeTransport,
        executorFactory: QuickJsIsolateExecutor.new,
      );
      addTearDown(runtime.disposeAll);

      final allowedScript = _makePlugin('''
        globalThis.plugin = {
          async fetchViaWebView() {
            const caps = host.capabilities;
            const res = await host.http.request({
              url: "https://example.com/api/list",
              transport: "webview"
            });
            return { caps: caps, status: res.status, body: res.body, url: res.url };
          }
        };
      ''', id: 'real.wv.ok', permissions: ['network', 'webviewChallenge']);
      await runtime.loadPlugin(allowedScript);
      final okResult = await runtime.invoke('real.wv.ok', 'fetchViaWebView') as Map<String, Object?>;
      final caps = okResult['caps'] as Map<String, Object?>;
      expect(caps['sdkVersion'], '3.2.0-sdk.2');
      expect(caps['supportsWebViewTransport'], isTrue);
      expect(caps['supportsToggleFilterGroup'], isTrue);
      expect(caps['supportsVideoRatingMetrics'], isTrue);
      expect(okResult['status'], 200);
      expect(okResult['body'], 'dll-wv-body');
      expect(okResult['url'], 'https://example.com/api/list');

      final deniedScript = _makePlugin('''
        globalThis.plugin = {
          async fetchDenied() {
            return await host.http.request({
              url: "https://example.com/api/list",
              transport: "webview"
            });
          }
        };
      ''', id: 'real.wv.deny', permissions: ['network']);
      await runtime.loadPlugin(deniedScript);
      await expectLater(
        runtime.invoke('real.wv.deny', 'fetchDenied'),
        throwsA(isA<JsSecurityViolationException>().having((e) => e.code, 'code', 'PERMISSION_DENIED')),
      );
    });

    test('real QuickJS-NG DLL end-to-end v3.2.0-sdk.2 filterGroups (>8 groups, >40 options, toggle) and video rating metrics', () async {
      final dllPath = Platform.environment['LIBQUICKJSC_TEST_PATH'] ?? '';
      if (dllPath.isEmpty || !File(dllPath).existsSync()) {
        markTestSkipped('Set LIBQUICKJSC_TEST_PATH to run real QuickJS-NG DLL test.');
        return;
      }

      final runtime = JsSandboxRuntime(
        executorFactory: QuickJsIsolateExecutor.new,
      );
      addTearDown(runtime.disposeAll);

      final script = _makePlugin('''
        globalThis.plugin = {
          getCapabilitiesSnapshot() {
            return host.capabilities;
          },
          getFilterCatalog() {
            const groups = [];
            for (let g = 1; g <= 10; g++) {
              const opts = [];
              const count = g === 1 ? 55 : 5;
              for (let o = 1; o <= count; o++) {
                opts.push({ label: "Opt_" + g + "_" + o, value: "v_" + g + "_" + o });
              }
              groups.push({ id: "dim_" + g, label: "维度" + g, multiSelect: g === 1, options: opts });
            }
            groups.push({ id: "hd_only", label: "仅看高清", controlType: "toggle", onValue: "1", offValue: "" });
            return { categories: ["推荐"], filterGroups: groups };
          },
          getVideoDetail(id) {
            return {
              id: id,
              title: "Rated Video",
              viewsCount: 500,
              viewsLabel: "500",
              likesCount: 128,
              likeRatio: 0.94
            };
          }
        };
      ''', id: 'real.sdk2.e2e', permissions: ['network']);

      await runtime.loadPlugin(script);
      final caps = await runtime.invoke('real.sdk2.e2e', 'getCapabilitiesSnapshot') as Map<String, Object?>;
      expect(caps['sdkVersion'], '3.2.0-sdk.2');
      expect(caps['supportsToggleFilterGroup'], isTrue);
      expect(caps['supportsVideoRatingMetrics'], isTrue);

      final valve = JsPayloadValve();
      final rawCatalog = await runtime.invoke('real.sdk2.e2e', 'getFilterCatalog');
      final catalog = valve.sanitizeFilterCatalog(rawCatalog, sourceId: 'real.sdk2.e2e');
      expect(catalog.filterGroups, hasLength(11));
      expect(catalog.filterGroups.first.options, hasLength(55));
      expect(catalog.filterGroups.last.controlType, SourceFilterControlType.toggle);
      expect(catalog.filterGroups.last.effectiveOnValue, '1');

      final rawDetail = await runtime.invoke(
        'real.sdk2.e2e',
        'getVideoDetail',
        args: ['hf_99'],
      );
      final item = valve.sanitizeVideoItem(rawDetail, sourceId: 'real.sdk2.e2e')!;
      expect(item.likesCount, 128);
      expect(item.likeRatio, closeTo(0.94, 1e-9));
    });
  });
}

class _FakeWebViewTransport implements JsWebViewTransport {
  _FakeWebViewTransport(this._handler);

  final Future<JsWebViewTransportResponse> Function(JsWebViewTransportRequest req) _handler;

  @override
  Future<JsWebViewTransportResponse> execute(JsWebViewTransportRequest request) => _handler(request);

  @override
  Future<void> dispose() async {}
}
