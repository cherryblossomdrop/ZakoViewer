import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/home/home_api.dart';

Uint8List _buildPluginBytes({
  required String id,
  required String version,
  String contentType = 'video',
  List<String> allowedDomains = const ['api.example.com'],
  List<String> permissions = const ['network'],
  String name = 'HotReload Test',
  required String body,
}) {
      final manifest = jsonEncode({
    'id': id, 'name': name, 'version': version, 'author': 'tester',
    'description': 'Hot reload test plugin v$version', 'contentType': contentType,
    'apiVersion': 2, 'allowedDomains': allowedDomains, 'permissions': permissions,
  });
  return Uint8List.fromList(utf8.encode('/* @zako-manifest $manifest */\n$body\n'));
}

AppStoragePaths _tempStoragePaths(Directory dir) => AppStoragePaths(
  rootDir: dir.path,
  dbDir: '${dir.path}/db',
  cacheDir: '${dir.path}/cache',
  logsDir: '${dir.path}/logs',
  configDir: '${dir.path}/config',
  pluginsDir: '${dir.path}/plugins',
);

class _FakeExecutor implements JsEngineExecutor {
  _FakeExecutor({required this.id, required this.onInvoke});

  final int id;
  final Future<String> Function(String source, String method, String argsJson)
  onInvoke;
  String _source = '';
  bool disposed = false;

  @override
  Future<void> initialize({
    required String pluginId,
    required String bootstrapScript,
    required String pluginSource,
    required JsSandboxPolicy policy,
    required JsHostRequestDispatcher onHostRequest,
  }) async {
    _source = pluginSource;
  }

  @override
  Future<String> invokeMethod({
    required String methodName,
    required String argsJson,
    required Duration timeout,
  }) {
    if (disposed) {
      throw const JsSandboxException(
        code: 'EXECUTOR_DISPOSED',
        message: 'disposed',
      );
    }
    return onInvoke(_source, methodName, argsJson);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _StubNetworkGuard extends JsNetworkGuard {
  _StubNetworkGuard({required this.onSend});

  final Future<JsGuardHttpResponse> Function(JsGuardHttpRequest req) onSend;

  @override
  Future<JsGuardHttpResponse> send(
    JsGuardHttpRequest request, {
    Set<String>? allowedDomains,
    JsMemoryCookieJar? cookieJar,
    RequestCancelToken? cancelToken,
    int? maxRedirects,
    int? maxResponseBytes,
  }) {
    return onSend(request);
  }
}

class _FailingPrefsStore extends InMemoryAppPreferencesStore {
  bool failSaves = false;
  @override
  Future<void> saveSettings(AppSettingsState settings) async {
    if (failSaves) throw StateError('simulated disk failure');
    return super.saveSettings(settings);
  }
}

JsEngineExecutorFactory _simpleExecutorFactory() => () => _FakeExecutor(
  id: 0,
  onInvoke: (source, method, _) async {
    if (method == '__zakoInspectExports') {
      return jsonEncode(const [
        'getFeed', 'getDetail', 'getCategories',
        'getArticles', 'getArticleDetail',
      ]);
    }
    return jsonEncode([
      {'id': 'ok', 'title': 'OK'},
    ]);
  },
);

Future<void> _installBytes(ProviderContainer container, Uint8List bytes) async {
  final manager = container.read(jsPluginManagerProvider.notifier);
  await manager.commitInstall(await manager.prepareInstall(bytes));
}

ProviderContainer _createTestContainer({
  required Directory tempDir,
  required JsEngineExecutorFactory executorFactory,
  JsNetworkGuard? networkGuard,
  Uint8List? bundledAsset,
  bool liveMode = true,
  NoopCapabilitiesBridge? bridge,
  InMemoryAppPreferencesStore? prefsStore,
}) {
  final paths = _tempStoragePaths(tempDir);
  final container = ProviderContainer(
    overrides: [
      storagePathsProvider.overrideWithValue(paths),
      liveNetworkModeProvider.overrideWithValue(liveMode),
      appPreferencesStoreProvider.overrideWithValue(prefsStore ?? InMemoryAppPreferencesStore()),
      if (bridge != null) platformCapabilitiesBridgeProvider.overrideWithValue(bridge),
      sourceLineCacheStoreProvider.overrideWithValue(InMemorySourceLineCacheStore()),
      jsPluginExecutorFactoryProvider.overrideWithValue(executorFactory),
      if (networkGuard != null) jsPluginNetworkGuardProvider.overrideWithValue(networkGuard),
      jsPluginBundledAssetLoaderProvider.overrideWithValue((_) async => bundledAsset),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

Future<void> _pumpMicrotasks([int ticks = 8]) async {
  for (var i = 0; i < ticks; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('1. Local Overwrite Auto-Reload & Cache Invalidation', () {
    test(
      'quarantined v1 overwritten by local v2 disposes old isolate, resets circuit, clears caches, and serves v2 immediately without reload',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('zako_hot_local_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final executors = <_FakeExecutor>[];
        var nextId = 0;
        var faultOnV1Recommend = false;
        var exportOverride = const ['getFeed', 'getDetail', 'resolveStream'];

        final container = _createTestContainer(
          tempDir: tempDir,
          executorFactory: () {
            final exec = _FakeExecutor(
              id: ++nextId,
              onInvoke: (source, method, argsJson) async {
                if (method == '__zakoInspectExports') return jsonEncode(exportOverride);
                final isV2 = source.contains('PLUGIN_V2');
                if (!isV2 && faultOnV1Recommend && method == 'getFeed') {
                  throw const JsSandboxException(code: 'ISOLATE_CRASHED', message: 'simulated v1 isolate crash');
                }
                final ver = isV2 ? 'v2' : 'v1';
                final label = isV2 ? 'V2' : 'V1';
                if (method == 'getFeed') {
                  return jsonEncode({
                    'items': [
                      {
                        'id': 'vid_$ver', 'title': 'Video $label',
                        'lines': [{'name': '线路$label', 'url': 'https://api.example.com/$ver/play', 'isDirect': false}],
                      },
                    ],
                    'totalCount': 1, 'page': 1, 'pageSize': 20,
                  });
                }
                if (method == 'getDetail') {
                  return jsonEncode({
                    'id': 'vid_$ver',
                    'title': 'Video $label',
                    'lines': [
                      {'name': '线路$label', 'url': 'https://api.example.com/$ver/play', 'isDirect': false},
                    ],
                  });
                }
                if (method == 'resolveStream') {
                  return jsonEncode({'url': 'https://api.example.com/$ver/master.m3u8', 'durationSeconds': isV2 ? 222 : 111});
                }
                return 'null';
              },
            );
            executors.add(exec);
            return exec;
          },
        );

        const pluginId = 'hot.video';
        final v1File = File('${tempDir.path}/hot_v1.js')
          ..writeAsBytesSync(_buildPluginBytes(id: pluginId, version: '1.0.0', body: '// PLUGIN_V1\nglobalThis.plugin = {};'));
        final v2File = File('${tempDir.path}/hot_v2.js')
          ..writeAsBytesSync(_buildPluginBytes(id: pluginId, version: '2.0.0', body: '// PLUGIN_V2\nglobalThis.plugin = {};'));

        final manager = container.read(jsPluginManagerProvider.notifier);
        final runtime = container.read(jsPluginRuntimeProvider);
        await manager.ensureInitialized();
        await manager.commitInstall(await manager.prepareInstallFromFile(v1File.path));
        container.read(settingsProvider.notifier).setActiveSourceId(pluginId);

        final homeSub = container.listen(homeFeedProvider, (_, _) {});
        addTearDown(homeSub.close);
        final loader = container.read(sourceLineLoaderProvider);
        final remoteCache = container.read(remoteVideosCacheProvider.notifier);
        final filterStore = container.read(sourceFilterCatalogStoreProvider.notifier);

        final v1Source = container.read(activeDataSourceProvider)!;
        expect((await v1Source.getFeed()).items.single.title, 'Video V1');

        final v1Resolved = await v1Source.streamResolver!.resolve(
          const VideoStreamLine(name: '线路V1', url: 'https://api.example.com/v1/play', isDirect: false),
        );
        expect(v1Resolved?.url, 'https://api.example.com/v1/master.m3u8');
        expect(v1Source.streamResolver!.lookupCachedDurationSeconds('https://api.example.com/v1/play'), 111);

        expect(await loader.ensureLinesLoaded(pluginId), ['线路V1']);
        expect(container.read(sourceLineCacheProvider)[pluginId], ['线路V1']);
        expect(container.read(remoteVideosCacheProvider).containsKey('vid_v1'), isTrue);
        filterStore.registerPluginCatalog(const SourceFilterCatalog(
          sourceId: pluginId, categories: [SourceCategoryOption(label: 'V1分类')],
        ));
        expect(container.read(sourceFilterCatalogStoreProvider)[pluginId], isNotNull);

        faultOnV1Recommend = true;
        for (var i = 0; i < runtime.policy.circuitBreakerThreshold; i++) {
          await expectLater(v1Source.getFeed(), throwsA(isA<DataSourceException>()));
        }
        expect(runtime.isCircuitOpen(pluginId), isTrue);
        expect(runtime.consecutiveFailures(pluginId), runtime.policy.circuitBreakerThreshold);
        final v1Executor = executors.first;

        // Overwrite with local v2 without calling reloadPlugin().
        await manager.commitInstall(await manager.prepareInstallFromFile(v2File.path));
        await _pumpMicrotasks();

        expect(v1Executor.disposed, isTrue);
        final v2Source = container.read(activeDataSourceProvider)!;
        expect(identical(v1Source, v2Source), isFalse);
        expect(runtime.isCircuitOpen(pluginId), isFalse);
        expect(runtime.consecutiveFailures(pluginId), 0);
        expect(container.read(remoteVideosCacheProvider).containsKey('vid_v1'), isFalse);
        expect(container.read(sourceFilterCatalogStoreProvider)[pluginId], isNull);
        expect(v2Source.streamResolver!.lookupCachedDurationSeconds('https://api.example.com/v1/play'), isNull);

        expect((await v2Source.getFeed()).items.single.title, 'Video V2');
        final v2Resolved = await v2Source.streamResolver!.resolve(
          const VideoStreamLine(name: '线路V2', url: 'https://api.example.com/v2/play', isDirect: false),
        );
        expect(v2Resolved?.url, 'https://api.example.com/v2/master.m3u8');

        remoteCache.removeBySourceId(pluginId);
        await container.read(sourceLineCacheProvider.notifier).clearSource(pluginId);
        expect(await loader.ensureLinesLoaded(pluginId), ['线路V2']);

        await _pumpMicrotasks();
        expect(container.read(homeFeedProvider).remoteItems.any((v) => v.title == 'Video V2' || v.title == 'List V2'), isTrue);
      },
    );
  });

  group('2. Remote HTTPS Overwrite & Clearance Domain Pruning', () {
    test(
      'fetchAndPrepareFromUrl + commitInstall clears quarantine and prunes removed allowedDomains clearance',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('zako_hot_remote_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final v2Bytes = _buildPluginBytes(
          id: 'remote.hot', version: '2.0.0', allowedDomains: const ['api.example.com'],
          body: '// REMOTE_V2\nglobalThis.plugin = {};',
        );
        final guard = _StubNetworkGuard(
          onSend: (req) async => JsGuardHttpResponse(
            statusCode: 200, finalUrl: Uri.parse(req.url),
            headers: const {'content-type': 'application/javascript'}, bodyBytes: v2Bytes,
          ),
        );
        var crashV1 = false;
        final container = _createTestContainer(
          tempDir: tempDir, networkGuard: guard,
          executorFactory: () => _FakeExecutor(
            id: 1,
            onInvoke: (source, method, _) async {
              if (method == '__zakoInspectExports') return jsonEncode(['getFeed', 'getDetail']);
              if (source.contains('REMOTE_V1') && crashV1) throw const JsSandboxException(code: 'ISOLATE_CRASHED', message: 'boom');
              return jsonEncode({'items': [{'id': source.contains('REMOTE_V2') ? 'rv2' : 'rv1', 'title': source.contains('REMOTE_V2') ? 'Remote V2' : 'Remote V1'}], 'totalCount': 1, 'page': 1});
            },
          ),
        );

        final manager = container.read(jsPluginManagerProvider.notifier);
        final runtime = container.read(jsPluginRuntimeProvider);
        await manager.ensureInitialized();
        await manager.commitInstall(await manager.prepareInstall(_buildPluginBytes(
          id: 'remote.hot', version: '1.0.0', allowedDomains: const ['api.example.com', 'old-cdn.example.com'],
          body: '// REMOTE_V1\nglobalThis.plugin = {};',
        )));
        container.read(settingsProvider.notifier).setActiveSourceId('remote.hot');
        await manager.applyWebChallengeResult(
          'remote.hot', const WebChallengeResult(cookie: 'cf_clearance=abc', userAgent: 'TestUA/1.0'),
          targetUrl: 'https://old-cdn.example.com/challenge',
        );
        expect(runtime.cookieHeaderForPluginHost('remote.hot', 'old-cdn.example.com'), contains('cf_clearance=abc'));

        final src1 = container.read(activeDataSourceProvider)!;
        crashV1 = true;
        for (var i = 0; i < runtime.policy.circuitBreakerThreshold; i++) {
          await expectLater(src1.getFeed(), throwsA(isA<DataSourceException>()));
        }
        expect(runtime.isCircuitOpen('remote.hot'), isTrue);

        await manager.commitInstall(await manager.fetchAndPrepareFromUrl('https://api.example.com/plugins/remote_hot_v2.js'));
        expect(runtime.isCircuitOpen('remote.hot'), isFalse);
        expect(runtime.cookieHeaderForPluginHost('remote.hot', 'old-cdn.example.com'), isEmpty);
        expect(runtime.cookieHeaderForPluginHost('remote.hot', 'api.example.com'), contains('cf_clearance=abc'));
        expect((await container.read(activeDataSourceProvider)!.getFeed()).items.single.title, 'Remote V2');
      },
    );
  });

  group('3. Rollback Guard, Enable Toggle, Uninstall & Article Hot-Reload', () {
    test(
      'failed v2 rollback preserves v1 quarantine state; disable/uninstall clear runtime & circuit; article update refreshes activeArticleDataSourceProvider',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('zako_hot_edge_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final executors = <_FakeExecutor>[];
        var seq = 0;
        var exportsToReturn = const [
          'getFeed',
          'getDetail',
        ];
        var crashVideo = false;
        final bundledMsn = _buildPluginBytes(
          id: kBundledMsnPluginId,
          version: '1.0.0',
          contentType: 'article',
          name: 'MSN Test',
          body: '// MSN_V1\nglobalThis.plugin = {};',
        );

        final container = _createTestContainer(
          tempDir: tempDir,
          bundledAsset: bundledMsn,
          executorFactory: () {
            final exec = _FakeExecutor(
              id: ++seq,
              onInvoke: (source, method, _) async {
                if (method == '__zakoInspectExports') {
                  return jsonEncode(exportsToReturn);
                }
                if (crashVideo && source.contains('VIDEO_V1')) {
                  throw const JsSandboxException(
                    code: 'ISOLATE_CRASHED',
                    message: 'crash',
                  );
                }
                if (method == 'getCategories') {
                  return jsonEncode([
                    source.contains('MSN_V2') ? '资讯V2' : '资讯V1',
                  ]);
                }
                return jsonEncode([
                  {'id': 'ok', 'title': 'OK'},
                ]);
              },
            );
            executors.add(exec);
            return exec;
          },
        );

        final manager = container.read(jsPluginManagerProvider.notifier);
        final runtime = container.read(jsPluginRuntimeProvider);
        await manager.ensureInitialized();

        // Article plugin hot reload.
        exportsToReturn = const ['getCategories', 'getArticles', 'getArticleDetail'];
        final artV1 = container.read(activeArticleDataSourceProvider)!;
        expect((await artV1.getCategories()).single.label, '资讯V1');
        final msnV2 = _buildPluginBytes(
          id: kBundledMsnPluginId,
          version: '2.0.0',
          contentType: 'article',
          name: 'MSN Test',
          body: '// MSN_V2\nglobalThis.plugin = {};',
        );
        await manager.commitInstall(await manager.prepareInstall(msnV2));
        final artV2 = container.read(activeArticleDataSourceProvider)!;
        expect(identical(artV1, artV2), isFalse);
        expect((await artV2.getCategories()).single.label, '资讯V2');

        await manager.restoreBundledDefaultNewsPlugin();
        expect(runtime.loadedManifest(kBundledMsnPluginId), isNull);

        // Video plugin rollback preserves quarantine.
        exportsToReturn = const [
          'getFeed',
          'getDetail',
        ];
        final v1Bytes = _buildPluginBytes(
          id: 'rb.video',
          version: '1.0.0',
          body: '// VIDEO_V1\nglobalThis.plugin = {};',
        );
        await manager.commitInstall(await manager.prepareInstall(v1Bytes));
        container.read(settingsProvider.notifier).setActiveSourceId('rb.video');

        crashVideo = true;
        final src = container.read(activeDataSourceProvider)!;
        for (var i = 0; i < runtime.policy.circuitBreakerThreshold; i++) {
          await expectLater(src.getFeed(), throwsA(isA<DataSourceException>()));
        }
        expect(runtime.isCircuitOpen('rb.video'), isTrue);

        // Broken v2 missing exports triggers rollback and preserves quarantine.
        exportsToReturn = const ['getFeed'];
        final badV2 = _buildPluginBytes(
          id: 'rb.video',
          version: '2.0.0',
          body: '// BAD_V2\nglobalThis.plugin = {};',
        );
        await expectLater(
          manager.commitInstall(await manager.prepareInstall(badV2)),
          throwsA(
            isA<JsSandboxException>().having(
              (e) => e.code,
              'code',
              'PLUGIN_HEALTH_CHECK_FAILED',
            ),
          ),
        );
        expect(runtime.isCircuitOpen('rb.video'), isTrue);
        expect(
          container.read(jsPluginManagerProvider).findById('rb.video')!.manifest.version,
          '1.0.0',
        );

        // Disable disposes runtime slot; uninstall resets circuit for reinstall.
        await manager.setEnabled('rb.video', false);
        expect(runtime.loadedManifest('rb.video'), isNull);
        await manager.uninstallPlugin('rb.video');
        expect(runtime.isCircuitOpen('rb.video'), isFalse);

        crashVideo = false;
        exportsToReturn = const [
          'getFeed',
          'getDetail',
        ];
        await manager.commitInstall(await manager.prepareInstall(v1Bytes));
        final reinstalled = (await container.read(activeDataSourceProvider)!.getFeed()).items;
        expect(reinstalled.single.title, 'OK');
      },
    );
  });

  final realDllPath = Platform.environment['LIBQUICKJSC_TEST_PATH'] ?? '';
  group('4. Real QuickJS-NG DLL Hot-Reload & Quarantine Clear', skip: realDllPath.isEmpty, () {
    test(
      'overwriting quarantined v1 with v2 in real QuickJS-NG returns v2 immediately without reload',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('zako_hot_qjs_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final container = _createTestContainer(
          tempDir: tempDir,
          executorFactory: QuickJsIsolateExecutor.new,
        );
        final manager = container.read(jsPluginManagerProvider.notifier);
        final runtime = container.read(jsPluginRuntimeProvider);
        await manager.ensureInitialized();

        const pluginId = 'qjs.hot';
        final v1Bytes = _buildPluginBytes(
          id: pluginId,
          version: '1.0.0',
          body: '''
            globalThis.plugin = {
              async getFeed() {
                function boom() { return boom(); }
                return boom();
              },
              async getDetail() { return null; },
              async resolveStream() { return { url: "https://api.example.com/v1.m3u8" }; }
            };
          ''',
        );
        final v2Bytes = _buildPluginBytes(
          id: pluginId,
          version: '2.0.0',
          body: '''
            globalThis.plugin = {
              async getFeed() {
                return {
                  items: [{ id: "qjs_v2", title: "Real QJS V2", lines: [{ name: "线路Q2", url: "https://api.example.com/v2", isDirect: false }] }],
                  totalCount: 1,
                  page: 1
                };
              },
              async getDetail() { return null; },
              async resolveStream() { return { url: "https://api.example.com/v2.m3u8" }; }
            };
          ''',
        );

        await manager.commitInstall(await manager.prepareInstall(v1Bytes));
        container.read(settingsProvider.notifier).setActiveSourceId(pluginId);

        final v1Source = container.read(activeDataSourceProvider)!;
        for (var i = 0; i < runtime.policy.circuitBreakerThreshold; i++) {
          await expectLater(
            v1Source.getFeed(),
            throwsA(anything),
          );
        }
        expect(runtime.isCircuitOpen(pluginId), isTrue);

        await manager.commitInstall(await manager.prepareInstall(v2Bytes));
        expect(runtime.isCircuitOpen(pluginId), isFalse);
        expect(runtime.consecutiveFailures(pluginId), 0);

        final v2Source = container.read(activeDataSourceProvider)!;
        final rec = (await v2Source.getFeed()).items;
        expect(rec.single.title, 'Real QJS V2');
        final resolved = await v2Source.streamResolver!.resolve(
          const VideoStreamLine(
            name: '线路Q2',
            url: 'https://api.example.com/v2',
            isDirect: false,
          ),
        );
        expect(resolved?.url, 'https://api.example.com/v2.m3u8');
      },
    );
  });

  group('5. Clipboard Import Pipeline & Temp .js Cleanup', () {
    List<File> listJsFiles(Directory dir) {
      if (!dir.existsSync()) return const [];
      return dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.js'))
          .toList();
    }

    Future<String> createValidPluginSource({
      String id = 'clip.video',
      String version = '1.0.0',
      String? minHostVersion,
      String body = 'globalThis.plugin = {};',
    }) async {
      final manifest = <String, Object?>{
        'id': id,
        'name': 'Clipboard Test',
        'version': version,
        'author': 'tester',
        'description': 'Clipboard import test plugin',
        'contentType': 'video',
        'apiVersion': 2,
        'allowedDomains': ['api.example.com'],
        'permissions': ['network'],
        'minHostVersion': ?minHostVersion,
      };
      return '/* @zako-manifest ${jsonEncode(manifest)} */\n$body\n';
    }

    test('empty, null, and whitespace clipboard reject without creating temp file', () async {
      final tempDir = Directory.systemTemp.createTempSync('zako_clip_empty_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final clipDir = Directory('${tempDir.path}/clip');
      final container = _createTestContainer(
        tempDir: tempDir,
        executorFactory: () => _FakeExecutor(
          id: 1,
          onInvoke: (_, _, _) async => '[]',
        ),
      );
      final manager = container.read(jsPluginManagerProvider.notifier);
      await manager.ensureInitialized();

      for (final sample in <String?>[null, '', '  \n\t  ']) {
        var callbackCalled = false;
        await expectLater(
          manager.runWithClipboardPluginFile<void>(
            (_) async => callbackCalled = true,
            readClipboard: () async => sample,
            tempDirOverride: clipDir.path,
          ),
          throwsA(
            isA<JsSecurityViolationException>()
                .having((e) => e.code, 'code', 'CLIPBOARD_EMPTY')
                .having((e) => e.message, 'message', '剪贴板中没有可导入的文本内容'),
          ),
        );
        expect(callbackCalled, isFalse);
        expect(listJsFiles(clipDir), isEmpty);
        expect(clipDir.existsSync(), isFalse);
      }
    });

    test('PlatformException and generic errors from clipboard degrade cleanly without temp file', () async {
      final tempDir = Directory.systemTemp.createTempSync('zako_clip_err_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final clipDir = Directory('${tempDir.path}/clip');
      final container = _createTestContainer(
        tempDir: tempDir,
        executorFactory: () => _FakeExecutor(
          id: 1,
          onInvoke: (_, _, _) async => '[]',
        ),
      );
      final manager = container.read(jsPluginManagerProvider.notifier);
      await manager.ensureInitialized();

      for (final err in <Object>[
        PlatformException(code: 'CLIP_ERR', message: 'denied'),
        StateError('unexpected clipboard failure'),
      ]) {
        await expectLater(
          manager.runWithClipboardPluginFile<void>(
            (_) async => fail('should not create temp file'),
            readClipboard: () async => throw err,
            tempDirOverride: clipDir.path,
          ),
          throwsA(
            isA<JsSecurityViolationException>().having(
              (e) => e.code,
              'code',
              'CLIPBOARD_READ_FAILED',
            ),
          ),
        );
        expect(clipDir.existsSync(), isFalse);
      }
    });

    test('oversized ASCII and multi-byte UTF-8 clipboard text reject before disk write', () async {
      final tempDir = Directory.systemTemp.createTempSync('zako_clip_big_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final clipDir = Directory('${tempDir.path}/clip');
      final container = _createTestContainer(
        tempDir: tempDir,
        executorFactory: () => _FakeExecutor(
          id: 1,
          onInvoke: (_, _, _) async => '[]',
        ),
      );
      final manager = container.read(jsPluginManagerProvider.notifier);
      await manager.ensureInitialized();
      final maxBytes = const JsSandboxPolicy().maxSourceBytes;

      // ASCII text strictly larger than maxBytes.
      final bigAscii = 'a' * (maxBytes + 1);
      // Multi-byte UTF-8 text where code-unit length < maxBytes, but UTF-8 bytes > maxBytes.
      final bigUtf8 = '汉' * ((maxBytes ~/ 3) + 10);
      expect(bigUtf8.length, lessThanOrEqualTo(maxBytes));
      expect(utf8.encode(bigUtf8).length, greaterThan(maxBytes));

      for (final sample in [bigAscii, bigUtf8]) {
        await expectLater(
          manager.runWithClipboardPluginFile<void>(
            (_) async => fail('should reject oversized payload before write'),
            readClipboard: () async => sample,
            tempDirOverride: clipDir.path,
          ),
          throwsA(
            isA<JsSecurityViolationException>().having(
              (e) => e.code,
              'code',
              'PLUGIN_TOO_LARGE',
            ),
          ),
        );
        expect(clipDir.existsSync(), isFalse);
      }
    });

    test('valid plugin JS writes temp .js, passes local import & commit, and deletes temp file', () async {
      final tempDir = Directory.systemTemp.createTempSync('zako_clip_ok_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final clipDir = Directory('${tempDir.path}/clip');
      final container = _createTestContainer(
        tempDir: tempDir,
        executorFactory: () => _FakeExecutor(
          id: 1,
          onInvoke: (_, method, _) async {
            if (method == '__zakoInspectExports') {
              return jsonEncode(const [
                'getFeed',
                'getDetail',
              ]);
            }
            return '[]';
          },
        ),
      );
      final manager = container.read(jsPluginManagerProvider.notifier);
      await manager.ensureInitialized();
      final source = await createValidPluginSource(id: 'clip.install');

      String? capturedPath;
      String? capturedContent;
      await manager.runWithClipboardPluginFile<void>(
        (tempPath) async {
          capturedPath = tempPath;
          expect(tempPath.endsWith('.js'), isTrue);
          expect(tempPath, contains('zako_clipboard_import_'));
          capturedContent = await File(tempPath).readAsString(encoding: utf8);
          final preview = await manager.prepareInstallFromFile(tempPath);
          await manager.commitInstall(preview);
        },
        readClipboard: () async => source,
        tempDirOverride: clipDir.path,
      );

      expect(capturedContent, source);
      expect(File(capturedPath!).existsSync(), isFalse);
      expect(listJsFiles(clipDir), isEmpty);
      expect(container.read(jsPluginManagerProvider).findById('clip.install'), isNotNull);
    });

    test('user cancel, static audit block, and minHostVersion block all delete temp .js in finally', () async {
      final tempDir = Directory.systemTemp.createTempSync('zako_clip_cleanup_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final clipDir = Directory('${tempDir.path}/clip');
      final container = _createTestContainer(
        tempDir: tempDir,
        executorFactory: () => _FakeExecutor(
          id: 1,
          onInvoke: (_, _, _) async => '[]',
        ),
      );
      final manager = container.read(jsPluginManagerProvider.notifier);
      await manager.ensureInitialized();

      // 1) User cancel after preview.
      final validSource = await createValidPluginSource(id: 'clip.cancel');
      String? cancelTempPath;
      await manager.runWithClipboardPluginFile<void>(
        (tempPath) async {
          cancelTempPath = tempPath;
          final preview = await manager.prepareInstallFromFile(tempPath);
          expect(preview.manifest.id, 'clip.cancel');
        },
        readClipboard: () async => validSource,
        tempDirOverride: clipDir.path,
      );
      expect(File(cancelTempPath!).existsSync(), isFalse);
      expect(container.read(jsPluginManagerProvider).findById('clip.cancel'), isNull);

      // 2) Static audit block (forbidden eval).
      final evilSource = await createValidPluginSource(
        id: 'clip.evil',
        body: 'globalThis.plugin = { run() { return eval("1"); } };',
      );
      String? evilTempPath;
      await expectLater(
        manager.runWithClipboardPluginFile<void>(
          (tempPath) async {
            evilTempPath = tempPath;
            await manager.prepareInstallFromFile(tempPath);
          },
          readClipboard: () async => evilSource,
          tempDirOverride: clipDir.path,
        ),
        throwsA(isA<JsSecurityViolationException>()),
      );
      expect(File(evilTempPath!).existsSync(), isFalse);

      // 3) minHostVersion incompatible.
      final futureSource = await createValidPluginSource(
        id: 'clip.future',
        minHostVersion: '99.0.0',
      );
      String? futureTempPath;
      await expectLater(
        manager.runWithClipboardPluginFile<void>(
          (tempPath) async {
            futureTempPath = tempPath;
            await manager.prepareInstallFromFile(tempPath);
          },
          readClipboard: () async => futureSource,
          tempDirOverride: clipDir.path,
        ),
        throwsA(
          isA<JsSecurityViolationException>().having(
            (e) => e.code,
            'code',
            'HOST_VERSION_TOO_LOW',
          ),
        ),
      );
      expect(File(futureTempPath!).existsSync(), isFalse);
      expect(listJsFiles(clipDir), isEmpty);
    });
  });

  group('5. Uninstall Data Cleanup', () {
    test('clears owned settings/KV/script/native cookies, retains other sources and shared domains, resets active to msn, reinstall starts clean', () async {
      final tempDir = Directory.systemTemp.createTempSync('zako_uninstall_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final bridge = NoopCapabilitiesBridge();
      final container = _createTestContainer(
        tempDir: tempDir,
        bridge: bridge,
        executorFactory: _simpleExecutorFactory(),
        bundledAsset: _buildPluginBytes(
          id: kBundledMsnPluginId, version: '1.0.0', contentType: 'article',
          allowedDomains: const ['msn.example.com'],
          body: '// MSN\nglobalThis.plugin = {};',
        ),
      );
      final manager = container.read(jsPluginManagerProvider.notifier);
      await manager.ensureInitialized();
      final targetBytes = _buildPluginBytes(
        id: 'gone.video', version: '1.0.0',
        allowedDomains: const ['shared.example.com', 'only.example.com'],
        body: '// GONE\nglobalThis.plugin = {};',
      );
      await _installBytes(container, targetBytes);
      await _installBytes(container, _buildPluginBytes(
        id: 'keep.video', version: '1.0.0',
        allowedDomains: const ['shared.example.com', 'keep.example.com'],
        body: '// KEEP\nglobalThis.plugin = {};',
      ));
      final settings = container.read(settingsProvider.notifier);
      for (final id in ['gone.video', 'keep.video']) {
        settings.saveSourceClearance(sourceId: id, cookie: 'c-$id', userAgent: 'ua-$id', clientHints: const {'sec-ch-ua': 'x'});
        settings.setPreferredCdnNode('node-$id', sourceId: id);
        settings.recordOptimalDownloadThreads(id, 8);
      }
      settings.setActiveSourceId('gone.video');
      final kv = container.read(jsPluginKvStoreProvider);
      kv.set('gone.video', 'k', 'v-gone');
      kv.set('keep.video', 'k', 'v-keep');
      final scriptPath = container.read(jsPluginManagerProvider).findById('gone.video')!.filePath;
      expect(File(scriptPath).existsSync(), isTrue);

      final JsPluginUninstallResult result = await manager.uninstallPlugin('gone.video');

      expect(result.isClean, isTrue, reason: '${result.failedItems}');
      expect(result.clearedItems, containsAll(['脚本文件', '插件数据', '源站配置', '网页登录状态', '插件记录']));
      expect(result.sharedDomains, ['shared.example.com']);
      expect(bridge.lastClearedWebViewDomains, ['only.example.com']);
      final after = container.read(settingsProvider);
      expect(after.activeSourceId, kBundledMsnPluginId);
      expect(after.preferredCdnNode, '');
      for (final map in [after.sourceCookies, after.sourceUserAgents, after.sourceClientHints, after.preferredCdnNodeBySource, after.optimalDownloadThreadsBySource]) {
        expect(map.containsKey('gone.video'), isFalse);
        expect(map.containsKey('keep.video'), isTrue);
      }
      expect(kv.get('gone.video', 'k'), isNull);
      expect(kv.get('keep.video', 'k'), 'v-keep');
      expect(File(scriptPath).existsSync(), isFalse);
      expect(container.read(jsPluginManagerProvider).findById('gone.video'), isNull);
      expect(container.read(jsPluginManagerProvider).findById('keep.video'), isNotNull);

      await _installBytes(container, targetBytes);
      final reinstalled = container.read(settingsProvider);
      expect(reinstalled.sourceCookies.containsKey('gone.video'), isFalse);
      expect(reinstalled.preferredCdnNodeBySource.containsKey('gone.video'), isFalse);
      expect(reinstalled.optimalDownloadThreadsBySource.containsKey('gone.video'), isFalse);
      expect(kv.get('gone.video', 'k'), isNull);
    });

    test('active resets to remaining enabled source, pre-SFW memory cannot restore uninstalled source, sentinel when none remain', () async {
      final tempDir = Directory.systemTemp.createTempSync('zako_uninstall_active_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final container = _createTestContainer(
        tempDir: tempDir, bridge: NoopCapabilitiesBridge(),
        executorFactory: _simpleExecutorFactory(),
      );
      final manager = container.read(jsPluginManagerProvider.notifier);
      await manager.ensureInitialized();
      for (final id in ['gone.video', 'keep.video']) {
        await _installBytes(container, _buildPluginBytes(
          id: id, version: '1.0.0', allowedDomains: ['$id.example.com'],
          body: '// $id\nglobalThis.plugin = {};',
        ));
      }
      final settings = container.read(settingsProvider.notifier);
      settings.setActiveSourceId('gone.video');
      settings.setSfwOnly(true, currentSourceIsNsfw: true, fallbackSfwSourceId: 'keep.video');
      expect(container.read(settingsProvider).activeSourceId, 'keep.video');

      await manager.uninstallPlugin('gone.video');
      expect(container.read(settingsProvider).activeSourceId, 'keep.video');
      settings.setSfwOnly(false);
      expect(container.read(settingsProvider).activeSourceId, 'keep.video');

      await manager.uninstallPlugin('keep.video');
      expect(container.read(settingsProvider).activeSourceId, kBundledMsnPluginId);
    });

    test('settings persist and native cookie failures are reported without interrupting other cleanup', () async {
      final tempDir = Directory.systemTemp.createTempSync('zako_uninstall_fail_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final bridge = NoopCapabilitiesBridge()..clearWebViewCookiesResult = false;
      final store = _FailingPrefsStore();
      final container = _createTestContainer(
        tempDir: tempDir, bridge: bridge, prefsStore: store,
        executorFactory: _simpleExecutorFactory(),
      );
      final manager = container.read(jsPluginManagerProvider.notifier);
      await manager.ensureInitialized();
      await _installBytes(container, _buildPluginBytes(
        id: 'gone.video', version: '1.0.0',
        allowedDomains: const ['only.example.com'],
        body: '// GONE\nglobalThis.plugin = {};',
      ));
      final settings = container.read(settingsProvider.notifier);
      settings.saveSourceClearance(sourceId: 'gone.video', cookie: 'c', userAgent: 'ua');
      settings.setActiveSourceId('gone.video');
      final kv = container.read(jsPluginKvStoreProvider);
      kv.set('gone.video', 'k', 'v');
      final scriptPath = container.read(jsPluginManagerProvider).findById('gone.video')!.filePath;
      store.failSaves = true;

      final result = await manager.uninstallPlugin('gone.video');

      expect(result.isClean, isFalse);
      expect(result.failedItems, containsAll(['源站配置', '网页登录状态']));
      expect(result.clearedItems, containsAll(['脚本文件', '插件数据', '插件记录']));
      expect(result.failureSummary, contains('源站配置'));
      expect(container.read(jsPluginManagerProvider).findById('gone.video'), isNull);
      expect(kv.get('gone.video', 'k'), isNull);
      expect(File(scriptPath).existsSync(), isFalse);
      // Persisted snapshot honestly still holds the clearance: save failed.
      expect(store.current.settings.sourceCookies.containsKey('gone.video'), isTrue);
    });
  });
}
