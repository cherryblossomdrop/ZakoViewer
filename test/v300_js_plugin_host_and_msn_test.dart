import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/app.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/router/router_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/news/news_api.dart';

Uint8List _buildPluginBytes({
  required String id,
  required String body,
  String version = '1.0.0',
  String contentType = 'video',
  List<String> allowedDomains = const ['example.com'],
  List<String> permissions = const ['network'],
  String? videoIdPattern = r'^dy_[a-z0-9]{2,16}$',
}) {
  final manifest = <String, Object?>{
    'id': id,
    'name': 'Plugin $id',
    'version': version,
    'author': 'ZakoTest',
    'description': 'Test plugin $id v$version',
    'contentType': contentType,
    'apiVersion': 1,
    'videoIdPattern': ?videoIdPattern,
    'allowedDomains': allowedDomains,
    'permissions': permissions,
  };
  return Uint8List.fromList(
    utf8.encode('/* @zako-manifest ${jsonEncode(manifest)} */\n$body'),
  );
}

class _FakeHostJsExecutor implements JsEngineExecutor {
  _FakeHostJsExecutor({
    required this.exports,
  });

  final List<String> exports;

  @override
  Future<void> initialize({
    required String pluginId,
    required String bootstrapScript,
    required String pluginSource,
    required JsSandboxPolicy policy,
    required JsHostRequestDispatcher onHostRequest,
  }) async {}

  @override
  Future<String> invokeMethod({
    required String methodName,
    required String argsJson,
    required Duration timeout,
  }) {
    if (methodName == '__zakoInspectExports') {
      return Future<String>.value(jsonEncode(exports));
    }
    return Future<String>.value('[]');
  }

  @override
  Future<void> dispose() async {}
}

AppStoragePaths _tempStoragePaths(Directory tempDir) => AppStoragePaths(
  rootDir: tempDir.path,
  dbDir: path.join(tempDir.path, 'db'),
  cacheDir: path.join(tempDir.path, 'cache'),
  logsDir: path.join(tempDir.path, 'logs'),
  configDir: path.join(tempDir.path, 'config'),
  pluginsDir: path.join(tempDir.path, 'plugins'),
);

void main() {
  group('1. Storage pluginsDir & FileJsPluginKvStore Isolation', () {
    test('creates pluginsDir in Windows portable & Android storage bridges', () async {
      final tempRoot = await Directory.systemTemp.createTemp('zako_pdir_');
      addTearDown(() => tempRoot.delete(recursive: true));

      final fakeExe = path.join(tempRoot.path, 'ZakoViewer.exe');
      final winPaths = await WindowsPortableStorageBridge(
        executablePathOverride: fakeExe,
      ).initialize();
      expect(
        path.normalize(winPaths.pluginsDir),
        path.normalize(path.join(tempRoot.path, 'data', 'plugins')),
      );
      expect(Directory(winPaths.pluginsDir).existsSync(), isTrue);

      final androidRoot = path.join(tempRoot.path, 'android_private');
      final androidPaths = await AndroidStorageBridge(
        appStorageDirOverride: androidRoot,
      ).initialize();
      expect(
        path.normalize(androidPaths.pluginsDir),
        path.normalize(path.join(androidRoot, 'plugins')),
      );
      expect(Directory(androidPaths.pluginsDir).existsSync(), isTrue);
    });

    test('enforces plugin isolation, traversal guard, 256 KiB quota, and cleanup', () async {
      final tempDir = await Directory.systemTemp.createTemp('zako_kv_');
      addTearDown(() => tempDir.delete(recursive: true));
      final kv = FileJsPluginKvStore(pluginsDir: tempDir.path);

      kv.set('alpha.src', 'token', 'a_secret');
      kv.set('beta.src', 'token', 'b_secret');
      expect(kv.get('alpha.src', 'token'), 'a_secret');
      expect(kv.get('beta.src', 'token'), 'b_secret');

      final kvReloaded = FileJsPluginKvStore(pluginsDir: tempDir.path);
      expect(kvReloaded.get('alpha.src', 'token'), 'a_secret');
      final expectedPath = kv.resolveKvFilePath('alpha.src');
      expect(File(expectedPath).existsSync(), isTrue);
      expect(File('$expectedPath.tmp').existsSync(), isFalse);

      final traversalPath = kv.resolveKvFilePath('../../escape');
      expect(
        path.isWithin(path.join(tempDir.path, 'kv'), traversalPath),
        isTrue,
      );
      for (final badId in ['..', 'CON', 'nul', '///', '']) {
        expect(
          () => kv.resolveKvFilePath(badId),
          throwsA(isA<JsSecurityViolationException>()),
        );
      }

      final chunk = 'x' * (30 * 1024);
      for (var i = 0; i < 8; i++) {
        kv.set('alpha.src', 'k$i', chunk);
      }
      expect(
        () => kv.set('alpha.src', 'overflow', chunk),
        throwsA(isA<JsSecurityViolationException>()),
      );

      await kv.clearPlugin('alpha.src');
      expect(File(expectedPath).existsSync(), isFalse);
      expect(kvReloaded.get('beta.src', 'token'), 'b_secret');
    });
  });

  group('2. Bundled msn_news.js Release & Respect Deletion', () {
    test('releases bundled msn_news.js once and never revives after uninstall across cold restarts', () async {
      final tempDir = await Directory.systemTemp.createTemp('zako_mgr_msn_');
      addTearDown(() => tempDir.delete(recursive: true));
      final paths = _tempStoragePaths(tempDir);
      final msnBytes = Uint8List.fromList(
        await File(kBundledMsnAssetPath).readAsBytes(),
      );

      var executorSpawnCount = 0;
      final container1 = ProviderContainer(
        overrides: [
          storagePathsProvider.overrideWithValue(paths),
          jsPluginBundledAssetLoaderProvider.overrideWithValue(
            (assetPath) async =>
                assetPath == kBundledMsnAssetPath ? msnBytes : null,
          ),
          jsPluginExecutorFactoryProvider.overrideWithValue(() {
            executorSpawnCount++;
            return _FakeHostJsExecutor(exports: const []);
          }),
        ],
      );
      addTearDown(container1.dispose);

      final JsPluginManager mgr1 = container1.read(jsPluginManagerProvider.notifier);
      await mgr1.ensureInitialized();
      expect(executorSpawnCount, 0);

      final JsPluginManagerState state1 = container1.read(jsPluginManagerProvider);
      final JsPluginRecord? installed = state1.findById(kBundledMsnPluginId);
      expect(installed, isNotNull);
      expect(installed!.isBundledDefault, isTrue);
      expect(installed.enabled, isTrue);
      expect(File(installed.filePath).existsSync(), isTrue);

      container1.read(jsPluginKvStoreProvider).set(kBundledMsnPluginId, 'k', 'v');
      await mgr1.uninstallPlugin(kBundledMsnPluginId);
      expect(File(installed.filePath).existsSync(), isFalse);
      expect(
        File(
          container1
              .read(jsPluginKvStoreProvider)
              .resolveKvFilePath(kBundledMsnPluginId),
        ).existsSync(),
        isFalse,
      );
      expect(
        container1.read(jsPluginManagerProvider).removedBundledIds,
        contains(kBundledMsnPluginId),
      );
      expect(container1.read(activeArticleDataSourceProvider), isNull);

      final container2 = ProviderContainer(
        overrides: [
          storagePathsProvider.overrideWithValue(paths),
          jsPluginBundledAssetLoaderProvider.overrideWithValue(
            (_) async => msnBytes,
          ),
          jsPluginExecutorFactoryProvider.overrideWithValue(
            () => _FakeHostJsExecutor(exports: const []),
          ),
        ],
      );
      addTearDown(container2.dispose);

      final mgr2 = container2.read(jsPluginManagerProvider.notifier);
      await mgr2.ensureInitialized();
      expect(
        container2.read(jsPluginManagerProvider).findById(kBundledMsnPluginId),
        isNull,
      );
      expect(container2.read(activeArticleDataSourceProvider), isNull);

      final restored = await mgr2.restoreBundledDefaultNewsPlugin();
      expect(restored, isNotNull);
      expect(
        container2.read(jsPluginManagerProvider).findById(kBundledMsnPluginId),
        isNotNull,
      );
      expect(container2.read(activeArticleDataSourceProvider), isNotNull);
    });
  });

  group('3. Safe Update Diff, Anti-Downgrade, Rollback, Tamper & HTTPS Fetch', () {
    test('zero-execution preview, privilege escalation diff, downgrade block, rollback on health fail, tamper guard', () async {
      final tempDir = await Directory.systemTemp.createTemp('zako_upd_');
      addTearDown(() => tempDir.delete(recursive: true));
      final paths = _tempStoragePaths(tempDir);

      var spawnCount = 0;
      List<String> nextExports = const [
        'getRecommend',
        'getVideoLists',
        'getVideoDetail',
        'searchVideos',
      ];

      final container = ProviderContainer(
        overrides: [
          storagePathsProvider.overrideWithValue(paths),
          jsPluginBundledAssetLoaderProvider.overrideWithValue((_) async => null),
          jsPluginExecutorFactoryProvider.overrideWithValue(() {
            spawnCount++;
            return _FakeHostJsExecutor(exports: nextExports);
          }),
        ],
      );
      addTearDown(container.dispose);

      final mgr = container.read(jsPluginManagerProvider.notifier);
      await mgr.ensureInitialized();
      expect(container.read(jsPluginRuntimeProvider), isA<JsSandboxRuntime>());

      final v100 = _buildPluginBytes(
        id: 'dy.src',
        version: '1.0.0',
        allowedDomains: const ['api.example.com'],
        permissions: const ['network'],
        body: 'globalThis.plugin = { v: 1 };',
      );
      final JsPluginInstallPreview p1 = await mgr.prepareInstall(v100);
      expect(spawnCount, 0);
      expect(p1.diffReport.isUpdate, isFalse);

      final JsPluginRecord rec1 = await mgr.commitInstall(p1);
      expect(spawnCount, 1);
      expect(rec1.manifest.version, '1.0.0');

      final v110 = _buildPluginBytes(
        id: 'dy.src',
        version: '1.1.0',
        allowedDomains: const ['api.example.com', 'cdn.example.com'],
        permissions: const ['network', 'kvStorage', 'webviewChallenge'],
        body: 'globalThis.plugin = { v: 2 };',
      );
      final JsPluginInstallPreview p2 = await mgr.prepareInstall(v110);
      final JsPluginDiffReport diff2 = p2.diffReport;
      expect(spawnCount, 1);
      expect(diff2.isUpdate, isTrue);
      expect(diff2.isDowngrade, isFalse);
      expect(diff2.hasPrivilegeEscalation, isTrue);
      expect(diff2.addedDomains, {'cdn.example.com'});
      expect(diff2.addedPermissions, {
        JsPluginPermission.kvStorage,
        JsPluginPermission.webviewChallenge,
      });

      final rec2 = await mgr.commitInstall(p2);
      expect(rec2.manifest.version, '1.1.0');
      expect(File('${rec2.filePath}.bak').existsSync(), isFalse);

      await expectLater(
        mgr.prepareInstall(v100),
        throwsA(
          isA<JsSecurityViolationException>().having(
            (e) => e.code,
            'code',
            'VERSION_DOWNGRADE_BLOCKED',
          ),
        ),
      );

      final v120 = _buildPluginBytes(
        id: 'dy.src',
        version: '1.2.0',
        allowedDomains: const ['api.example.com'],
        permissions: const ['network'],
        body: 'globalThis.plugin = { broken: true };',
      );
      final p3 = await mgr.prepareInstall(v120);
      nextExports = const ['getRecommend'];
      await expectLater(
        mgr.commitInstall(p3),
        throwsA(
          isA<JsSandboxException>().having(
            (e) => e.code,
            'code',
            'PLUGIN_HEALTH_CHECK_FAILED',
          ),
        ),
      );

      final afterRollback =
          container.read(jsPluginManagerProvider).findById('dy.src')!;
      expect(afterRollback.manifest.version, '1.1.0');
      expect(afterRollback.sha256, sha256.convert(v110).toString());
      expect(File(afterRollback.filePath).readAsBytesSync(), v110);

      await File(afterRollback.filePath).writeAsString('// tampered');
      final spawnsBeforeTamper = spawnCount;
      await expectLater(
        mgr.reloadPlugin('dy.src'),
        throwsA(
          isA<JsSecurityViolationException>().having(
            (e) => e.code,
            'code',
            'SHA256_MISMATCH',
          ),
        ),
      );
      expect(spawnCount, spawnsBeforeTamper);
      expect(
        container.read(jsPluginManagerProvider).findById('dy.src')!.lastError,
        isNotNull,
      );
    });

    test('fetchAndPrepareFromUrl enforces HTTPS, SSRF block, and 512 KiB cap', () async {
      final tempDir = await Directory.systemTemp.createTemp('zako_fetch_');
      addTearDown(() => tempDir.delete(recursive: true));
      final paths = _tempStoragePaths(tempDir);

      final validBytes = _buildPluginBytes(
        id: 'remote.src',
        version: '1.0.0',
        body: 'globalThis.plugin = {};',
      );
      final guard = _StubMsnNetworkGuard(
        onRequest: (req, maxBytes) {
          final uri = JsNetworkGuard.normalizeAndValidateUrl(req.url);
          if (uri.path == '/oversize.js') {
            final limit = maxBytes ?? 512 * 1024;
            if (600 * 1024 > limit) {
              throw JsSecurityViolationException(
                '响应体积超出上限 $limit 字节',
                code: 'RESPONSE_TOO_LARGE',
              );
            }
          }
          return JsGuardHttpResponse(
            statusCode: 200,
            finalUrl: uri,
            headers: const {'content-type': 'application/javascript'},
            bodyBytes: validBytes,
          );
        },
      );

      var spawnCount = 0;
      final container = ProviderContainer(
        overrides: [
          storagePathsProvider.overrideWithValue(paths),
          jsPluginNetworkGuardProvider.overrideWithValue(guard),
          jsPluginBundledAssetLoaderProvider.overrideWithValue((_) async => null),
          jsPluginExecutorFactoryProvider.overrideWithValue(() {
            spawnCount++;
            return _FakeHostJsExecutor(exports: const []);
          }),
        ],
      );
      addTearDown(container.dispose);
      final mgr = container.read(jsPluginManagerProvider.notifier);

      await expectLater(
        mgr.fetchAndPrepareFromUrl('http://example.com/ok.js'),
        throwsA(
          isA<JsSecurityViolationException>().having(
            (e) => e.code,
            'code',
            'PLUGIN_URL_REQUIRES_HTTPS',
          ),
        ),
      );
      await expectLater(
        mgr.fetchAndPrepareFromUrl('https://127.0.0.1/ok.js'),
        throwsA(isA<JsSecurityViolationException>()),
      );
      await expectLater(
        mgr.fetchAndPrepareFromUrl('https://example.com/oversize.js'),
        throwsA(
          isA<JsSecurityViolationException>().having(
            (e) => e.code,
            'code',
            'RESPONSE_TOO_LARGE',
          ),
        ),
      );

      final preview = await mgr.fetchAndPrepareFromUrl('https://example.com/ok.js');
      expect(preview.manifest.id, 'remote.src');
      expect(spawnCount, 0);
    });
  });

  group('4. News UI Graceful Empty State When Uninstalled', () {
    testWidgets('shows empty prompt when all article plugins are uninstalled or disabled', (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(420, 860);

      final tempDir = Directory.systemTemp.createTempSync('zako_news_ui_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final paths = _tempStoragePaths(tempDir);
      final msnBytes = Uint8List.fromList(
        File(kBundledMsnAssetPath).readAsBytesSync(),
      );

      final container = ProviderContainer(
        overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(paths),
          jsPluginBundledAssetLoaderProvider.overrideWithValue(
            (_) async => msnBytes,
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.runAsync(
        () => container.read(jsPluginManagerProvider.notifier).ensureInitialized(),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const ZakoViewerApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(kSeedMsnNewsArticles.first.title), findsOneWidget);

      await tester.runAsync(
        () => container
            .read(jsPluginManagerProvider.notifier)
            .uninstallPlugin(kBundledMsnPluginId),
      );
      await tester.pumpAndSettle();

      expect(find.text('当前未启用数据源插件'), findsOneWidget);
      final newsState = container.read(msnNewsProvider);
      expect(newsState.hasActivePlugin, isFalse);
      expect(newsState.articles, isEmpty);

      container.read(appRouterProvider).go('/news/msn_seed_01');
      await tester.pumpAndSettle();
      expect(find.byType(MsnNewsDetailPage), findsOneWidget);
      expect(find.text('当前未启用资讯插件'), findsOneWidget);
    });
  });

  final realDllPath = Platform.environment['LIBQUICKJSC_TEST_PATH'] ?? '';
  group('5. Real QuickJS-NG DLL Live Verification of assets/plugins/msn_news.js',
      skip: realDllPath.isEmpty, () {
    test('audits and executes real msn_news.js inside QuickJS-NG with mock MSN host.http response', () async {
      final msnBytes = Uint8List.fromList(
        await File(kBundledMsnAssetPath).readAsBytes(),
      );
      final audit = auditPluginSource(msnBytes);
      expect(audit.passed, isTrue);
      expect(audit.criticalFindings, isEmpty);
      expect(audit.manifest!.id, 'msn_news');
      expect(audit.manifest!.contentType, JsPluginContentType.article);
      expect(audit.manifest!.permissions, {JsPluginPermission.network});
      expect(audit.manifest!.allowedDomains, {
        'assets.msn.com',
        'assets.msn.cn',
        'api.msn.com',
        'img-s-msn-com.akamaized.net',
      });

      final liveGuard = _StubMsnNetworkGuard(
        onRequest: (req, _) {
          final uri = JsNetworkGuard.normalizeAndValidateUrl(
            req.url,
            allowedDomains: audit.manifest!.allowedDomains,
          );
          if (uri.path.contains('weblayout')) {
            return JsGuardHttpResponse(
              statusCode: 200,
              finalUrl: uri,
              headers: const {'content-type': 'application/json'},
              bodyBytes: Uint8List.fromList(
                utf8.encode(
                  jsonEncode({
                    'sections': [
                      {
                        'cards': [
                          {
                            'type': 'article',
                            'id': 'live_msn_1',
                            'title': 'QuickJS 真机实跑资讯标题',
                            'abstract': '真机摘要',
                            'provider': {'name': '测试媒体'},
                            'url': 'https://assets.msn.cn/tech/live_msn_1',
                            'publishedDateTime': '2026-12-14T10:00:00Z',
                            'readTimeMin': 4,
                            'images': [
                              {'url': 'https://img-s-msn-com.akamaized.net/hero.jpg'},
                            ],
                          },
                        ],
                      },
                    ],
                  }),
                ),
              ),
            );
          }
          return JsGuardHttpResponse(
            statusCode: 200,
            finalUrl: uri,
            headers: const {'content-type': 'application/json'},
            bodyBytes: Uint8List.fromList(
              utf8.encode(
                jsonEncode({
                  'body':
                      '<p>第一段真机解析正文。</p><p>第二段正文<script>evil()</script></p>'
                      '<img src="https://img-s-msn-com.akamaized.net/body.jpg" />',
                }),
              ),
            ),
          );
        },
      );
      final liveRuntime = JsSandboxRuntime(
        networkGuard: liveGuard,
        executorFactory: QuickJsIsolateExecutor.new,
      );
      addTearDown(liveRuntime.disposeAll);
      await liveRuntime.loadPlugin(msnBytes, expectedSha256: audit.sha256);

      final exports =
          await liveRuntime.invoke('msn_news', '__zakoInspectExports') as List<dynamic>;
      expect(exports, containsAll(['getCategories', 'getArticles', 'getArticleDetail']));

      final liveSource = JsArticleDataSource(
        manifest: audit.manifest!,
        runtime: liveRuntime,
        ensureLoaded: () async {},
      );
      final cats = await liveSource.getCategories();
      expect(cats.map((c) => c.label).toList(), kMsnCategories);

      final seedArticles = await liveSource.getArticles(liveMode: false);
      expect(seedArticles.length, 12);

      final liveArticles = await liveSource.getArticles(liveMode: true);
      expect(liveArticles.length, 1);
      expect(liveArticles.single.id, 'live_msn_1');
      expect(liveArticles.single.category, '科技');
      expect(
        liveArticles.single.imageUrl,
        'https://img-s-msn-com.akamaized.net/hero.jpg',
      );

      final detail = await liveSource.getArticleDetail(
        liveArticles.single,
        liveMode: true,
      );
      expect(detail, isNotNull);
      expect(detail!.paragraphs, ['第一段真机解析正文。', '第二段正文']);
      expect(detail.imageUrls, ['https://img-s-msn-com.akamaized.net/body.jpg']);
      expect(audit.manifest!.version, '1.0.1');
      expect(audit.manifest!.contentRating, JsPluginContentRating.sfw);
    });

    test('bundled msn_news upgrades legacy v1.0.0 in-place preserving enabled state and respecting removal', () async {
      final bundledBytes = await File('assets/plugins/msn_news.js').readAsBytes();
      final legacyBytes = _buildPluginBytes(
        id: kBundledMsnPluginId,
        version: '1.0.0',
        contentType: 'article',
        allowedDomains: const ['assets.msn.com'],
        permissions: const ['network'],
        videoIdPattern: null,
        body: 'globalThis.plugin = { getCategories: function(){return [];}, getArticles: function(){return [];}, getArticleDetail: function(){return null;} };',
      );
      final legacyManifest = JsPluginManifestParser.parseFromBytes(legacyBytes);
      expect(legacyManifest.contentRating, JsPluginContentRating.nsfw);

      // Case 1: legacy msn_news@1.0.0 with enabled=false upgrades to 1.0.1 SFW while keeping enabled=false.
      final dir1 = Directory.systemTemp.createTempSync('zako_msn_upgrade_1_');
      addTearDown(() => dir1.existsSync() ? dir1.deleteSync(recursive: true) : null);
      final pluginsDir1 = Directory(path.join(dir1.path, 'plugins'))..createSync(recursive: true);
      final scriptPath1 = path.join(pluginsDir1.path, '$kBundledMsnPluginId.js');
      File(scriptPath1).writeAsBytesSync(legacyBytes);
      final legacyRecord = JsPluginRecord(
        manifest: legacyManifest,
        filePath: scriptPath1,
        sha256: legacyManifest.sha256,
        enabled: false,
        isBundledDefault: true,
        installedAtMs: 1000,
        updatedAtMs: 1000,
      );
      File(path.join(pluginsDir1.path, 'plugins_state.json')).writeAsStringSync(
        jsonEncode({
          'records': [legacyRecord.toJson()],
          'removedBundledIds': <String>[],
        }),
      );

      final container1 = ProviderContainer(
        overrides: [
          storagePathsProvider.overrideWithValue(
            AppStoragePaths(
              rootDir: dir1.path,
              dbDir: dir1.path,
              cacheDir: dir1.path,
              logsDir: dir1.path,
              configDir: dir1.path,
              pluginsDir: pluginsDir1.path,
            ),
          ),
          jsPluginBundledAssetLoaderProvider.overrideWithValue(
            (assetPath) async => bundledBytes,
          ),
        ],
      );
      addTearDown(container1.dispose);

      await container1.read(jsPluginManagerProvider.notifier).ensureInitialized();
      final upgraded = container1.read(jsPluginManagerProvider).findById(kBundledMsnPluginId);
      expect(upgraded, isNotNull);
      expect(upgraded!.manifest.version, '1.0.1');
      expect(upgraded.manifest.contentRating, JsPluginContentRating.sfw);
      expect(upgraded.isNsfw, isFalse);
      expect(upgraded.enabled, isFalse);

      // Case 2: manually removed msn_news is NOT resurrected.
      final dir2 = Directory.systemTemp.createTempSync('zako_msn_upgrade_2_');
      addTearDown(() => dir2.existsSync() ? dir2.deleteSync(recursive: true) : null);
      final pluginsDir2 = Directory(path.join(dir2.path, 'plugins'))..createSync(recursive: true);
      File(path.join(pluginsDir2.path, 'plugins_state.json')).writeAsStringSync(
        jsonEncode({
          'records': <Object>[],
          'removedBundledIds': <String>[kBundledMsnPluginId],
        }),
      );

      final container2 = ProviderContainer(
        overrides: [
          storagePathsProvider.overrideWithValue(
            AppStoragePaths(
              rootDir: dir2.path,
              dbDir: dir2.path,
              cacheDir: dir2.path,
              logsDir: dir2.path,
              configDir: dir2.path,
              pluginsDir: pluginsDir2.path,
            ),
          ),
          jsPluginBundledAssetLoaderProvider.overrideWithValue(
            (assetPath) async => bundledBytes,
          ),
        ],
      );
      addTearDown(container2.dispose);

      await container2.read(jsPluginManagerProvider.notifier).ensureInitialized();
      expect(container2.read(jsPluginManagerProvider).findById(kBundledMsnPluginId), isNull);
    });
  });
}

class _StubMsnNetworkGuard extends JsNetworkGuard {
  _StubMsnNetworkGuard({required this.onRequest});

  final JsGuardHttpResponse Function(
    JsGuardHttpRequest request,
    int? maxResponseBytes,
  ) onRequest;

  @override
  Future<JsGuardHttpResponse> send(
    JsGuardHttpRequest request, {
    Set<String>? allowedDomains,
    JsMemoryCookieJar? cookieJar,
    RequestCancelToken? cancelToken,
    int? maxRedirects,
    int? maxResponseBytes,
  }) async {
    return onRequest(request, maxResponseBytes);
  }
}
