import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:zako_viewer/app.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/source/source_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/shared/widgets/zako_button.dart';
import 'package:zako_viewer/shared/widgets/zako_profile_widgets.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';

Uint8List _buildPluginBytes({
  required String id,
  required String name,
  String version = '1.0.0',
  String contentType = 'video',
  List<String> allowedDomains = const ['example.com'],
  List<String> permissions = const ['network'],
  String body = 'function getRecommend() { return []; }',
}) {
  final manifest = <String, Object?>{
    'id': id,
    'name': name,
    'version': version,
    'author': 'ZakoTest',
    'description': 'Plugin $id v$version',
    'contentType': contentType,
    'apiVersion': 1,
    'videoIdPattern': contentType == 'video' ? r'^pl_[a-z0-9]{2,12}$' : null,
    'allowedDomains': allowedDomains,
    'permissions': permissions,
  };
  return Uint8List.fromList(
    utf8.encode('/* @zako-manifest ${jsonEncode(manifest)} */\n$body'),
  );
}

class _FakePluginExecutor implements JsEngineExecutor {
  _FakePluginExecutor({required this.exportsByPlugin});

  final List<String> Function(String pluginId, String source) exportsByPlugin;
  String _pluginId = '';
  String _source = '';

  @override
  Future<void> initialize({
    required String pluginId,
    required String bootstrapScript,
    required String pluginSource,
    required JsSandboxPolicy policy,
    required JsHostRequestDispatcher onHostRequest,
  }) async {
    _pluginId = pluginId;
    _source = pluginSource;
  }

  @override
  Future<String> invokeMethod({
    required String methodName,
    required String argsJson,
    required Duration timeout,
  }) async {
    if (methodName == '__zakoInspectExports') {
      return jsonEncode(exportsByPlugin(_pluginId, _source));
    }
    return '[]';
  }

  @override
  Future<void> dispose() async {}
}

AppStoragePaths _tempPaths(Directory dir) => AppStoragePaths(
  rootDir: dir.path,
  dbDir: path.join(dir.path, 'db'),
  cacheDir: path.join(dir.path, 'cache'),
  logsDir: path.join(dir.path, 'logs'),
  configDir: path.join(dir.path, 'config'),
  pluginsDir: path.join(dir.path, 'plugins'),
);

Widget _wrapThemed({
  required ProviderContainer container,
  required Widget child,
}) {
  final scheme = AppThemeBuilder.resolveColorScheme(
    brightness: Brightness.light,
  );
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: AppThemeBuilder.buildMaterialTheme(
        colorScheme: scheme,
        visualStyle: AppVisualStyle.material3,
        supportsNativeWindowEffects: false,
      ),
      home: child,
    ),
  );
}

Future<void> _pumpFrames(
  WidgetTester tester, {
  Duration duration = const Duration(milliseconds: 350),
}) async {
  await tester.pump();
  await tester.pump(duration);
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxAttempts = 80,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    await tester.pump();
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
  }
  await tester.pump();
}

void main() {
  testWidgets(
    '1. Locked state renders installed plugin controls but hides external install buttons',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(800, 860);

      final tempDir = Directory.systemTemp.createTempSync('zako_ui_lock_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final msnBytes = Uint8List.fromList(
        File(kBundledMsnAssetPath).readAsBytesSync(),
      );

      final container = ProviderContainer(
        overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(_tempPaths(tempDir)),
          jsPluginBundledAssetLoaderProvider.overrideWithValue(
            (_) async => msnBytes,
          ),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(
                settings: AppSettingsState(externalPluginsUnlocked: false),
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.runAsync(
        () =>
            container.read(jsPluginManagerProvider.notifier).ensureInitialized(),
      );

      await tester.pumpWidget(
        _wrapThemed(container: container, child: const DataSourceSettingsPage()),
      );
      await _pumpFrames(tester);

      expect(container.read(externalPluginsUnlockedProvider), isFalse);
      expect(find.text('已安装插件'), findsOneWidget);
      expect(find.text('MSN 资讯'), findsWidgets);
      expect(find.text('资讯'), findsOneWidget);
      expect(find.textContaining('个域名'), findsOneWidget);
      expect(find.text('已启用'), findsNothing);
      expect(find.text('已停用'), findsNothing);
      expect(find.textContaining('指纹 '), findsNothing);
      expect(find.text('重载插件'), findsNothing);
      expect(find.text('卸载插件'), findsNothing);
      expect(find.byTooltip('安装插件'), findsNothing);
      expect(find.text('外部插件安装'), findsNothing);
      expect(find.text('本地导入'), findsNothing);
      expect(find.text('剪贴板导入'), findsNothing);
      expect(find.text('链接安装'), findsNothing);

      // Opening the detail overlay reveals technical metadata & maintenance actions.
      await tester.tap(find.byTooltip('插件详情'));
      await _pumpFrames(tester);
      expect(find.text('重载插件'), findsOneWidget);
      expect(find.text('卸载插件'), findsOneWidget);
      expect(find.text('SHA-256 指纹'), findsOneWidget);
      expect(find.textContaining('插件 ID：'), findsOneWidget);
      expect(
        tester
            .widget<ZakoButton>(find.widgetWithText(ZakoButton, '卸载插件'))
            .variant,
        ZakoButtonVariant.danger,
      );
      await tester.tap(find.byTooltip('关闭'));
      await _pumpFrames(tester);

      // Disable msn_news plugin cleanly even while externalPluginsUnlocked == false.
      await tester.tap(find.byType(Switch).first);
      await _pumpUntil(tester, () {
        final rec = container
            .read(jsPluginManagerProvider)
            .findById(kBundledMsnPluginId);
        return rec != null && !rec.enabled;
      });
      await _pumpFrames(tester);
      expect(
        container
            .read(jsPluginManagerProvider)
            .findById(kBundledMsnPluginId)!
            .enabled,
        isFalse,
      );
    },
  );

  testWidgets(
    '2. AboutPage 5-tap version gesture unlocks external plugin UI and persists across restarts',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(520, 960);

      final tempDir = Directory.systemTemp.createTempSync('zako_ui_5tap_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final paths = _tempPaths(tempDir);
      final store1 = FileAppPreferencesStore(configDir: paths.configDir);
      await tester.runAsync(store1.load);

      final container1 = ProviderContainer(
        overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(paths),
          appPreferencesStoreProvider.overrideWithValue(store1),
          jsPluginBundledAssetLoaderProvider.overrideWithValue((_) async => null),
        ],
      );
      addTearDown(container1.dispose);

      await tester.pumpWidget(
        _wrapThemed(container: container1, child: const AboutPage()),
      );
      await _pumpFrames(tester);

      expect(container1.read(externalPluginsUnlockedProvider), isFalse);
      for (var i = 0; i < 5; i++) {
        await tester.tap(find.text(kAppDisplayVersion));
        await tester.pump(const Duration(milliseconds: 60));
      }
      await tester.pump();

      expect(container1.read(externalPluginsUnlockedProvider), isTrue);
      expect(find.text('已开启外部插件安装权限'), findsOneWidget);
      ZakoToast.dismiss();

      await tester.tap(find.text(kAppDisplayVersion));
      await tester.pump();
      expect(find.text('外部插件安装权限已开启'), findsOneWidget);
      ZakoToast.dismiss();

      final prefsFile = File(path.join(paths.configDir, 'preferences.json'));
      await _pumpUntil(
        tester,
        () =>
            prefsFile.existsSync() &&
            prefsFile.readAsStringSync().contains(
                  '"externalPluginsUnlocked": true',
                ),
      );

      final msnBytes = Uint8List.fromList(
        File(kBundledMsnAssetPath).readAsBytesSync(),
      );
      final store2 = FileAppPreferencesStore(configDir: paths.configDir);
      await tester.runAsync(store2.load);
      var clipboardReads = 0;
      final container2 = ProviderContainer(
        overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(paths),
          appPreferencesStoreProvider.overrideWithValue(store2),
          jsPluginBundledAssetLoaderProvider.overrideWithValue(
            (_) async => msnBytes,
          ),
          jsPluginClipboardTextReaderProvider.overrideWithValue(() async {
            clipboardReads++;
            return null;
          }),
        ],
      );
      addTearDown(container2.dispose);
      expect(container2.read(externalPluginsUnlockedProvider), isTrue);
      await tester.runAsync(
        () =>
            container2.read(jsPluginManagerProvider.notifier).ensureInitialized(),
      );

      await tester.pumpWidget(
        _wrapThemed(container: container2, child: const DataSourceSettingsPage()),
      );
      await _pumpFrames(tester);

      expect(find.text('外部插件安装'), findsNothing);
      expect(find.text('卸载插件'), findsNothing);
      expect(find.byTooltip('安装插件'), findsOneWidget);
      expect(clipboardReads, 0);

      final pageContext = tester.element(find.byType(DataSourceSettingsPage));
      final dangerColor = AppTokens.of(pageContext).dangerColor;

      await tester.tap(find.byTooltip('安装插件'));
      await _pumpFrames(tester);
      expect(clipboardReads, 0);
      expect(find.text('本地导入'), findsOneWidget);
      expect(find.text('剪贴板导入'), findsOneWidget);
      expect(find.text('从剪贴板粘贴 .js 插件源码并执行安全体检'), findsOneWidget);
      expect(find.byIcon(AppIcons.of(pageContext).paste), findsOneWidget);
      expect(find.text('链接安装'), findsOneWidget);

      final urlTitle = tester.widget<Text>(find.text('链接安装'));
      final urlIcon = tester.widget<Icon>(
        find.byIcon(AppIcons.of(pageContext).globe),
      );
      expect(urlTitle.style?.color, dangerColor);
      expect(urlIcon.color, dangerColor);

      // Landscape 844x390 renders the 3-option install menu without overflow.
      tester.view.physicalSize = const Size(844, 390);
      await _pumpFrames(tester);
      expect(tester.takeException(), isNull);
      tester.view.physicalSize = const Size(520, 960);
      await _pumpFrames(tester);

      // Clipboard is read only on explicit tap.
      await tester.tap(find.text('剪贴板导入'));
      await _pumpUntil(tester, () => clipboardReads == 1);
      await _pumpFrames(tester);
      expect(clipboardReads, 1);
      expect(find.text('剪贴板中没有可导入的文本内容'), findsOneWidget);
      ZakoToast.dismiss();

      await tester.tap(find.byTooltip('插件详情'));
      await _pumpFrames(tester);
      final uninstallButton = tester.widget<ZakoButton>(
        find.widgetWithText(ZakoButton, '卸载插件'),
      );
      expect(uninstallButton.variant, ZakoButtonVariant.danger);
    },
  );

  testWidgets(
    '3. Plugin delete requires confirm dialog, HomePage shows empty state with button, and Restore works',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(520, 960);

      final tempDir = Directory.systemTemp.createTempSync('zako_ui_del_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final msnBytes = Uint8List.fromList(
        File(kBundledMsnAssetPath).readAsBytesSync(),
      );

      final container = ProviderContainer(
        overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(_tempPaths(tempDir)),
          jsPluginBundledAssetLoaderProvider.overrideWithValue(
            (_) async => msnBytes,
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.runAsync(
        () =>
            container.read(jsPluginManagerProvider.notifier).ensureInitialized(),
      );

      await tester.pumpWidget(
        _wrapThemed(container: container, child: const DataSourceSettingsPage()),
      );
      await _pumpFrames(tester);

      await tester.tap(find.byTooltip('插件详情'));
      await _pumpFrames(tester);
      await tester.tap(find.text('卸载插件'));
      await _pumpFrames(tester);
      expect(find.text('确认卸载插件'), findsOneWidget);
      expect(find.text('取消删除'), findsOneWidget);
      expect(find.text('确认删除'), findsOneWidget);

      await tester.tap(find.text('取消删除'));
      await _pumpFrames(tester);
      expect(
        container.read(jsPluginManagerProvider).findById(kBundledMsnPluginId),
        isNotNull,
      );

      await tester.tap(find.byTooltip('插件详情'));
      await _pumpFrames(tester);
      await tester.tap(find.text('卸载插件'));
      await _pumpFrames(tester);
      await tester.tap(find.text('确认删除'));
      await _pumpUntil(
        tester,
        () =>
            container
                .read(jsPluginManagerProvider)
                .findById(kBundledMsnPluginId) ==
            null,
      );
      await _pumpFrames(tester);
      ZakoToast.dismiss();

      expect(
        container.read(jsPluginManagerProvider).findById(kBundledMsnPluginId),
        isNull,
      );
      expect(find.text('恢复默认资讯'), findsOneWidget);

      // Verify HomePage empty state when all sources are disabled/removed.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const ZakoViewerApp(),
        ),
      );
      await _pumpFrames(tester);
      expect(find.text('当前未启用数据源插件'), findsOneWidget);
      expect(find.text('插件管理'), findsOneWidget);

      await tester.tap(find.text('插件管理'));
      await _pumpFrames(tester);
      expect(find.byType(DataSourceSettingsPage), findsOneWidget);

      await tester.tap(find.text('恢复默认资讯'));
      await _pumpUntil(
        tester,
        () =>
            container
                .read(jsPluginManagerProvider)
                .findById(kBundledMsnPluginId) !=
            null,
      );
      await _pumpFrames(tester);
      ZakoToast.dismiss();

      expect(
        container.read(jsPluginManagerProvider).findById(kBundledMsnPluginId),
        isNotNull,
      );
      expect(find.text('卸载插件'), findsNothing);
      expect(find.byTooltip('插件详情'), findsOneWidget);
    },
  );

  testWidgets(
    '4. Permission & Diff Review Dialog renders permissions, escalation diff, and handles cancel/commit/rollback',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(760, 920);

      final tempDir = Directory.systemTemp.createTempSync('zako_ui_rev_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final v1Bytes = _buildPluginBytes(
        id: 'acme.video',
        name: 'Acme 视频',
        version: '1.0.0',
        allowedDomains: const ['cdn.acme.example'],
        permissions: const ['network'],
        body: '''
function getRecommend() { return []; }
function getVideoLists() { return { items: [], totalCount: 0, page: 1 }; }
function getVideoDetail() { return null; }
function searchVideos() { return { items: [], totalCount: 0, page: 1 }; }
''',
      );

      final v2EscalatedBytes = _buildPluginBytes(
        id: 'acme.video',
        name: 'Acme 视频',
        version: '2.0.0',
        allowedDomains: const ['cdn.acme.example', 'extra.evil.example'],
        permissions: const ['network', 'webviewChallenge', 'kvStorage'],
        body: '''
function getRecommend() { return []; }
function getVideoLists() { return { items: [], totalCount: 0, page: 1 }; }
function getVideoDetail() { return null; }
function searchVideos() { return { items: [], totalCount: 0, page: 1 }; }
''',
      );

      final v3BrokenExportsBytes = _buildPluginBytes(
        id: 'acme.video',
        name: 'Acme 视频',
        version: '3.0.0',
        allowedDomains: const ['cdn.acme.example'],
        permissions: const ['network'],
        body: '// BROKEN_EXPORTS\nfunction brokenOnly() {}',
      );

      var executorSpawnCount = 0;
      final container = ProviderContainer(
        overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(_tempPaths(tempDir)),
          jsPluginBundledAssetLoaderProvider.overrideWithValue((_) async => null),
          jsPluginExecutorFactoryProvider.overrideWithValue(() {
            executorSpawnCount++;
            return _FakePluginExecutor(
              exportsByPlugin: (_, src) => src.contains('BROKEN_EXPORTS')
                  ? const ['brokenOnly']
                  : const [
                      'getRecommend',
                      'getVideoLists',
                      'getVideoDetail',
                      'searchVideos',
                    ],
            );
          }),
        ],
      );
      addTearDown(container.dispose);

      final manager = container.read(jsPluginManagerProvider.notifier);
      await tester.runAsync(manager.ensureInitialized);

      final preview1 = await tester.runAsync(
        () => manager.prepareInstall(v1Bytes),
      );
      expect(executorSpawnCount, 0);

      bool? result1;
      await tester.pumpWidget(
        _wrapThemed(
          container: container,
          child: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result1 = await showPluginInstallReviewDialog(
                    context: context,
                    preview: preview1!,
                  );
                },
                child: const Text('open_review_1'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open_review_1'));
      await _pumpFrames(tester);

      expect(find.text('插件权限审查'), findsOneWidget);
      expect(find.text('Acme 视频'), findsOneWidget);
      expect(find.text('• cdn.acme.example'), findsOneWidget);
      expect(find.text('• 网络访问'), findsOneWidget);
      expect(find.text(preview1!.manifest.sha256), findsOneWidget);
      expect(find.text('取消安装'), findsOneWidget);
      expect(find.text('确认安装'), findsOneWidget);

      await tester.tap(find.text('取消安装'));
      await _pumpFrames(tester);
      expect(result1, isFalse);
      expect(executorSpawnCount, 0);
      expect(container.read(jsPluginManagerProvider).findById('acme.video'), isNull);

      await tester.tap(find.text('open_review_1'));
      await _pumpFrames(tester);
      await tester.tap(find.text('确认安装'));
      await _pumpFrames(tester);
      expect(result1, isTrue);

      await tester.runAsync(() => manager.commitInstall(preview1));
      expect(
        container
            .read(jsPluginManagerProvider)
            .findById('acme.video')!
            .manifest
            .version,
        '1.0.0',
      );

      // Update with privilege escalation (new domain + new permissions).
      final preview2 = await tester.runAsync(
        () => manager.prepareInstall(v2EscalatedBytes),
      );
      expect(preview2!.diffReport.hasPrivilegeEscalation, isTrue);

      bool? result2;
      await tester.pumpWidget(
        _wrapThemed(
          container: container,
          child: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result2 = await showPluginInstallReviewDialog(
                    context: context,
                    preview: preview2,
                  );
                },
                child: const Text('open_review_2'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open_review_2'));
      await _pumpFrames(tester);

      expect(find.text('插件更新审查'), findsOneWidget);
      expect(find.text('检测到权限或域名升级，请谨慎确认'), findsOneWidget);
      expect(find.text('新增域名：extra.evil.example'), findsOneWidget);
      expect(find.text('新增权限：本地隔离存储、人机验证网页'), findsOneWidget);
      expect(find.text('取消更新'), findsOneWidget);
      expect(find.text('确认更新'), findsOneWidget);

      await tester.tap(find.text('确认更新'));
      await _pumpFrames(tester);
      expect(result2, isTrue);
      await tester.runAsync(() => manager.commitInstall(preview2));
      expect(
        container
            .read(jsPluginManagerProvider)
            .findById('acme.video')!
            .manifest
            .version,
        '2.0.0',
      );

      // Broken cold-start update rolls back cleanly to 2.0.0 and surfaces error.
      final preview3 = await tester.runAsync(
        () => manager.prepareInstall(v3BrokenExportsBytes),
      );
      Object? rollbackErr;
      await tester.runAsync(() async {
        try {
          await manager.commitInstall(preview3!);
        } catch (e) {
          rollbackErr = e;
        }
      });
      expect(rollbackErr, isA<JsSandboxException>());
      expect(rollbackErr.toString(), contains('已自动回滚至旧版本'));
      expect(
        container
            .read(jsPluginManagerProvider)
            .findById('acme.video')!
            .manifest
            .version,
        '2.0.0',
      );
    },
  );

  testWidgets(
    '5. ProfilePage Scheme A verifies real icon asset, locked gate, dynamic/empty source card, and async cache clear',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view
        ..devicePixelRatio = 1.0
        ..physicalSize = const Size(420, 860);

      final tempDir = Directory.systemTemp.createTempSync('zako_prof_cache_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final alphaBytes = _buildPluginBytes(
        id: 'demo.alpha',
        name: 'Alpha 视频',
        contentType: 'video',
        body: '''
function getRecommend() { return []; }
function getVideoLists() { return { items: [], totalCount: 0, page: 1 }; }
function getVideoDetail() { return null; }
function searchVideos() { return { items: [], totalCount: 0, page: 1 }; }
''',
      );
      final betaBytes = _buildPluginBytes(
        id: 'demo.beta',
        name: 'Beta 资讯',
        contentType: 'article',
        body: '''
function getCategories() { return []; }
function getArticles() { return []; }
function getArticleDetail() { return null; }
''',
      );
      final paths = _tempPaths(tempDir);
      final cacheFile = File(path.join(paths.cacheDir, 'covers', 'sample.bin'));
      cacheFile.parent.createSync(recursive: true);
      cacheFile.writeAsBytesSync(Uint8List(2048));

      final container = ProviderContainer(
        overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(paths),
          jsPluginExecutorFactoryProvider.overrideWithValue(
            () => _FakePluginExecutor(
              exportsByPlugin: (id, _) => id == 'demo.beta'
                  ? const ['getCategories', 'getArticles', 'getArticleDetail']
                  : const [
                      'getRecommend',
                      'getVideoLists',
                      'getVideoDetail',
                      'searchVideos',
                    ],
            ),
          ),
          jsPluginBundledAssetLoaderProvider.overrideWithValue(
            (_) async => null,
          ),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(
                settings: AppSettingsState(
                  activeSourceId: 'demo.alpha',
                  externalPluginsUnlocked: false,
                ),
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.runAsync(() async {
        final manager = container.read(jsPluginManagerProvider.notifier);
        await manager.ensureInitialized();
        await manager.commitInstall(await manager.prepareInstall(alphaBytes));
        await manager.commitInstall(await manager.prepareInstall(betaBytes));
      });

      await tester.pumpWidget(
        _wrapThemed(container: container, child: const ProfilePage()),
      );
      await _pumpUntil(
        tester,
        () => find.textContaining('已缓存 ').evaluate().isNotEmpty,
      );
      await _pumpFrames(tester);

      // Real logo.png asset rendered in brand header.
      final logoImage = tester.widget<Image>(find.byType(Image).first);
      expect(logoImage.image, isA<AssetImage>());
      expect((logoImage.image as AssetImage).assetName, 'logo.png');

      // Locked gate hides source status card & plugin manager button.
      expect(
        find.descendant(
          of: find.byType(ZakoProfileBrandHeader),
          matching: find.byType(ClipOval),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(ZakoProfileBrandHeader),
          matching: find.text('v$kAppVersionName'),
        ),
        findsOneWidget,
      );
      expect(find.text('ZakoViewer'), findsOneWidget);
      expect(find.text('轻量化媒体播放器 · 本地与在线媒体库'), findsOneWidget);
      expect(find.text('片库概览'), findsOneWidget);
      expect(find.text('当前数据源 · Alpha 视频'), findsNothing);
      expect(find.text('插件管理'), findsNothing);

      // Single-line ZakoSettingsItem row height stays generous (>= 56dp).
      final appearanceRow = tester.getSize(
        find.ancestor(
          of: find.text('外观风格'),
          matching: find.byType(InkWell),
        ).first,
      );
      expect(appearanceRow.height, greaterThanOrEqualTo(56.0));

      // Async cache size measured from temp file & displayed on 清理缓存 row.
      await tester.scrollUntilVisible(find.text('清理缓存'), 200);
      expect(find.text('已缓存 2.0 KB'), findsOneWidget);

      // Unlocking exposes active source card with dynamic name and plugin count.
      container.read(settingsProvider.notifier).unlockExternalPlugins();
      await _pumpFrames(tester);
      expect(find.text('当前数据源 · Alpha 视频'), findsOneWidget);
      expect(find.text('已启用 2 个插件'), findsOneWidget);
      expect(find.text('插件管理'), findsOneWidget);

      // Clearing cache shows confirmation dialog and refreshes label to 0 B.
      await tester.scrollUntilVisible(find.text('清理缓存'), 200);
      await tester.tap(find.text('清理缓存'));
      await _pumpFrames(tester);
      expect(find.text('清理应用缓存'), findsOneWidget);
      await tester.tap(find.text('确认清理'));
      await _pumpUntil(
        tester,
        () => find.text('已缓存 0 B').evaluate().isNotEmpty,
      );
      await _pumpFrames(tester);
      expect(find.text('已缓存 0 B'), findsOneWidget);
      ZakoToast.dismiss();

      // Empty / no-plugin state renders safe fallback without throwing.
      final emptyContainer = ProviderContainer(
        overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(paths),
          activeContentSourceProvider.overrideWithValue(
            const ActiveContentSource.none(),
          ),
          enabledContentSourcesProvider.overrideWithValue(const []),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(
                settings: AppSettingsState(externalPluginsUnlocked: true),
              ),
            ),
          ),
        ],
      );
      addTearDown(emptyContainer.dispose);
      await tester.pumpWidget(
        _wrapThemed(container: emptyContainer, child: const ProfilePage()),
      );
      await _pumpFrames(tester);
      expect(find.text('当前数据源 · 未选择'), findsOneWidget);
      expect(find.text('已启用 0 个插件'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '6. ProfilePage Scheme A renders cleanly across 2x3 themes and responsive viewports',
    (tester) async {
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [
          windowBridgeProvider.overrideWithValue(NoopWindowBridge()),
          storageBridgeProvider.overrideWithValue(NoopStorageBridge()),
          storagePathsProvider.overrideWithValue(
            const AppStoragePaths(
              rootDir: './data',
              dbDir: './data/db',
              cacheDir: './data/cache',
              logsDir: './data/logs',
              configDir: './data/config',
            ),
          ),
          activeContentSourceProvider.overrideWithValue(
            const ActiveContentSource(
              kind: ActiveContentSourceKind.video,
              sourceId: 'demo.alpha',
              displayName: 'Alpha 视频',
              isJsPlugin: true,
            ),
          ),
          appPreferencesStoreProvider.overrideWithValue(
            InMemoryAppPreferencesStore(
              const AppPreferencesSnapshot(
                settings: AppSettingsState(externalPluginsUnlocked: true),
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      const sizes = [Size(360, 540), Size(844, 390), Size(1280, 800)];
      for (final style in AppVisualStyle.values) {
        for (final brightness in [Brightness.light, Brightness.dark]) {
          final scheme = AppThemeBuilder.resolveColorScheme(
            brightness: brightness,
          );
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: AppThemeBuilder.buildMaterialTheme(
                  colorScheme: scheme,
                  visualStyle: style,
                  supportsNativeWindowEffects: style != AppVisualStyle.material3,
                ),
                home: const ProfilePage(),
              ),
            ),
          );
          for (final size in sizes) {
            tester.view
              ..devicePixelRatio = 1.0
              ..physicalSize = size;
            await _pumpFrames(tester, duration: const Duration(milliseconds: 120));
            expect(find.byType(ProfilePage), findsOneWidget);
            expect(tester.takeException(), isNull);
          }
        }
      }
    },
  );
}
