import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart';
import 'package:zako_viewer/shared/widgets/app_update_dialog.dart';
import 'package:zako_viewer/shared/widgets/zako_card.dart';
import 'package:zako_viewer/shared/widgets/zako_controls.dart';
import 'package:zako_viewer/shared/widgets/zako_profile_widgets.dart';
import 'package:zako_viewer/shared/widgets/zako_toast.dart';

class _FakeKeepAliveBridge implements DownloadKeepAliveBridge {
  _FakeKeepAliveBridge({
    this.permissionResult = true,
    this.throwOnPermission = false,
    this.throwOnUpdate = false,
    this.throwOnStop = false,
  });

  final bool permissionResult;
  final bool throwOnPermission;
  final bool throwOnUpdate;
  final bool throwOnStop;

  int permissionRequests = 0;
  int stopCount = 0;
  final List<DownloadNotificationPayload> updates = [];

  @override
  bool get isSupported => true;

  @override
  Future<bool> requestNotificationPermissionIfNeeded() async {
    permissionRequests++;
    if (throwOnPermission) {
      throw StateError('permission denied boom');
    }
    return permissionResult;
  }

  @override
  Future<bool> startOrUpdate(DownloadNotificationPayload payload) async {
    if (throwOnUpdate) {
      throw StateError('fgs start not allowed');
    }
    updates.add(payload);
    return true;
  }

  @override
  Future<void> stop() async {
    stopCount++;
    if (throwOnStop) {
      throw StateError('stop failed');
    }
  }

  @override
  Future<String?> consumeInitialRoute() async => null;

  @override
  void setEventHandlers({
    void Function(String route)? onNavigateRoute,
    void Function(int fgsType)? onServiceTimeout,
  }) {}

  @override
  void dispose() {}
}

class _MockHttpAdapter implements HttpClientAdapter {
  _MockHttpAdapter(this._handler);

  final Future<ResponseBody> Function(RequestOptions options) _handler;
  int requestCount = 0;
  RequestOptions? lastRequest;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requestCount++;
    lastRequest = options;
    return _handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonBody(Map<String, Object?> data, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(data),
    statusCode,
    headers: const {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

DownloadTask _makeTask({
  required String id,
  String title = '测试视频',
  DownloadTaskPhase phase = DownloadTaskPhase.downloading,
  int downloadedBytes = 0,
  int totalBytes = 0,
  double progress = 0.0,
  int speedBytesPerSec = 0,
  String speedLabel = '',
  bool isCompleted = false,
  bool isPaused = false,
  String status = 'DOWNLOADING',
  String errorMessage = '',
}) {
  return DownloadTask(
    videoId: id,
    title: title,
    duration: '01:00',
    sizeLabel: '',
    savePath: './data/cache/downloads/$id.mp4.part',
    resolution: '1080P',
    progress: progress,
    speedLabel: speedLabel,
    isCompleted: isCompleted,
    isPaused: isPaused,
    posterSeed: 1,
    downloadedBytes: downloadedBytes,
    totalBytes: totalBytes,
    speedBytesPerSec: speedBytesPerSec,
    phase: phase,
    status: status,
    errorMessage: errorMessage,
  );
}

Widget _wrapThemed({
  required ProviderContainer container,
  required Widget child,
  Size viewportSize = const Size(412, 915),
}) {
  final scheme = AppThemeBuilder.resolveColorScheme(
    brightness: Brightness.light,
    dynamicScheme: null,
    useDynamicColor: false,
    customSeedColor: null,
    visualStyle: AppVisualStyle.material3,
    allowColorCustomization: true,
  );
  final theme = AppThemeBuilder.buildMaterialTheme(
    colorScheme: scheme,
    visualStyle: AppVisualStyle.material3,
    supportsNativeWindowEffects: false,
    density: AppDensitySpec.resolve(
      viewportSize: viewportSize,
      isDesktopPointer: false,
    ),
  );
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: theme,
      home: child,
    ),
  );
}

void main() {
  group('DownloadKeepAliveCoordinator', () {
    test('requests permission once, throttles frequent updates, and stops on idle', () async {
      final bridge = _FakeKeepAliveBridge(permissionResult: false);
      var now = DateTime(2026, 12, 21, 12, 0, 0);
      final coordinator = DownloadKeepAliveCoordinator(
        bridge: bridge,
        clock: () => now,
      );
      addTearDown(coordinator.dispose);

      // Start task -> permission requested once + initial notification.
      coordinator.syncTasks([
        _makeTask(
          id: 'v1',
          title: '样本 A',
          downloadedBytes: 100,
          totalBytes: 1000,
          speedBytesPerSec: 1024 * 1024,
        ),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.permissionRequests, 1);
      expect(bridge.updates.length, 1);
      expect(bridge.updates.last.title, '样本 A');
      expect(bridge.updates.last.indeterminate, isFalse);
      expect(bridge.updates.last.progress, 10);
      expect(bridge.updates.last.subtitle, contains('10%'));
      expect(bridge.updates.last.subtitle, contains('1.0 MB/s'));

      // Within 800ms and same integer % -> throttled!
      now = now.add(const Duration(milliseconds: 200));
      coordinator.syncTasks([
        _makeTask(
          id: 'v1',
          title: '样本 A',
          downloadedBytes: 104,
          totalBytes: 1000,
          speedBytesPerSec: 1024 * 1024,
        ),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.updates.length, 1);

      // Integer % jump >= 1% -> triggers update immediately.
      now = now.add(const Duration(milliseconds: 100));
      coordinator.syncTasks([
        _makeTask(
          id: 'v1',
          title: '样本 A',
          downloadedBytes: 115,
          totalBytes: 1000,
          speedBytesPerSec: 2 * 1024 * 1024,
        ),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.permissionRequests, 1);
      expect(bridge.updates.length, 2);
      expect(bridge.updates.last.progress, 12);

      // Same % after >= 800ms -> triggers refresh.
      now = now.add(const Duration(milliseconds: 850));
      coordinator.syncTasks([
        _makeTask(
          id: 'v1',
          title: '样本 A',
          downloadedBytes: 116,
          totalBytes: 1000,
          speedBytesPerSec: 3 * 1024 * 1024,
        ),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.updates.length, 3);

      // All tasks paused/completed/failed -> immediately stop foreground service.
      coordinator.syncTasks([
        _makeTask(
          id: 'v1',
          title: '样本 A',
          phase: DownloadTaskPhase.paused,
          isPaused: true,
          status: 'PAUSED',
        ),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.stopCount, 1);
      expect(coordinator.isServiceRunning, isFalse);
    });

    test('formats indeterminate single task and aggregated multi-task payloads', () {
      final unknownSize = buildDownloadNotificationPayload([
        _makeTask(
          id: 'u1',
          title: '未知大小视频',
          downloadedBytes: 2 * 1024 * 1024,
          totalBytes: 0,
          speedBytesPerSec: 512 * 1024,
        ),
      ]);
      expect(unknownSize.title, '未知大小视频');
      expect(unknownSize.indeterminate, isTrue);
      expect(unknownSize.subtitle, '2.0 MB · 512.0 KB/s');

      final multi = buildDownloadNotificationPayload([
        _makeTask(
          id: 'm1',
          title: '任务 1',
          downloadedBytes: 500,
          totalBytes: 1000,
          speedBytesPerSec: 1024 * 1024,
        ),
        _makeTask(
          id: 'm2',
          title: '任务 2',
          downloadedBytes: 250,
          totalBytes: 1000,
          speedBytesPerSec: 2 * 1024 * 1024,
        ),
      ]);
      expect(multi.title, '正在下载 2 个视频');
      expect(multi.indeterminate, isFalse);
      expect(multi.progress, 38);
      expect(multi.subtitle, '3.0 MB/s · 38%');
    });

    test('swallows native bridge errors and resets cleanly on Android 15+ timeout', () async {
      final bridge = _FakeKeepAliveBridge(
        throwOnPermission: true,
        throwOnUpdate: true,
        throwOnStop: true,
      );
      final logs = <String>[];
      final coordinator = DownloadKeepAliveCoordinator(
        bridge: bridge,
        onLog: (_, tag, msg) => logs.add('$tag:$msg'),
      );
      addTearDown(coordinator.dispose);

      coordinator.syncTasks([
        _makeTask(id: 'v1', phase: DownloadTaskPhase.resolving),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(coordinator.isServiceRunning, isTrue);

      coordinator.handleServiceTimeout(1);
      expect(coordinator.isServiceRunning, isFalse);
      expect(logs.any((l) => l.contains('timed out')), isTrue);

      // Next task can cleanly re-enter running state after timeout.
      coordinator.syncTasks([
        _makeTask(id: 'v2', phase: DownloadTaskPhase.connecting),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(coordinator.isServiceRunning, isTrue);

      coordinator.syncTasks(const []);
      await Future<void>.delayed(Duration.zero);
      expect(coordinator.isServiceRunning, isFalse);
    });
  });

  group('AppUpdateService & Preferences', () {
    test('compareSemVer handles prefixes, build metadata, and prereleases', () {
      expect(compareSemVer('v3.0.1', '3.0.0'), greaterThan(0));
      expect(compareSemVer('3.1.0', '3.0.9'), greaterThan(0));
      expect(compareSemVer('3.0.1', 'v3.0.1+101'), 0);
      expect(compareSemVer('3.0.1+105', '3.0.1+101'), 0);
      expect(compareSemVer('3.0.1-rc.1', '3.0.1'), lessThan(0));
      expect(compareSemVer('3.0.0', '3.0.1'), lessThan(0));
    });

    test('skips draft/prerelease and matches platform assets with htmlUrl fallback', () async {
      final draftAdapter = _MockHttpAdapter(
        (_) async => _jsonBody({
          'tag_name': 'v3.1.0',
          'draft': true,
          'prerelease': false,
          'html_url': 'https://github.com/cherryblossomdrop/ZakoViewer/releases/tag/v3.1.0',
        }),
      );
      final draftDio = Dio()..httpClientAdapter = draftAdapter;
      final draftService = AppUpdateService(
        dio: draftDio,
        targetPlatform: TargetPlatform.android,
      );
      final draftResult = await draftService.checkForUpdate(currentVersion: '3.0.1');
      expect(draftResult.status, AppUpdateCheckStatus.upToDate);

      final preAdapter = _MockHttpAdapter(
        (_) async => _jsonBody({
          'tag_name': 'v3.1.0-beta.1',
          'draft': false,
          'prerelease': true,
          'html_url': 'https://github.com/cherryblossomdrop/ZakoViewer/releases/tag/v3.1.0-beta.1',
        }),
      );
      final preDio = Dio()..httpClientAdapter = preAdapter;
      final preService = AppUpdateService(
        dio: preDio,
        targetPlatform: TargetPlatform.android,
      );
      final preResult = await preService.checkForUpdate(currentVersion: '3.0.1');
      expect(preResult.status, AppUpdateCheckStatus.upToDate);

      final releasePayload = {
        'tag_name': 'v3.2.0',
        'draft': false,
        'prerelease': false,
        'body': '新增特性与性能优化',
        'html_url': 'https://github.com/cherryblossomdrop/ZakoViewer/releases/tag/v3.2.0',
        'assets': [
          {
            'name': 'ZakoViewer-3.2.0-arm64-v8a-release.apk',
            'browser_download_url':
                'https://github.com/cherryblossomdrop/ZakoViewer/releases/download/v3.2.0/ZakoViewer-3.2.0-arm64-v8a-release.apk',
          },
          {
            'name': 'ZakoViewer-3.2.0-windows-x86_64-release-portable.zip',
            'browser_download_url':
                'https://github.com/cherryblossomdrop/ZakoViewer/releases/download/v3.2.0/ZakoViewer-3.2.0-windows-x86_64-release-portable.zip',
          },
        ],
      };

      final androidAdapter = _MockHttpAdapter((_) async => _jsonBody(releasePayload));
      final androidService = AppUpdateService(
        dio: Dio()..httpClientAdapter = androidAdapter,
        targetPlatform: TargetPlatform.android,
      );
      final androidRes = await androidService.checkForUpdate(currentVersion: '3.0.1');
      expect(androidRes.status, AppUpdateCheckStatus.updateAvailable);
      expect(androidRes.updateInfo!.downloadUrl, endsWith('arm64-v8a-release.apk'));
      expect(androidAdapter.lastRequest!.headers['Accept'], 'application/vnd.github+json');

      final winAdapter = _MockHttpAdapter((_) async => _jsonBody(releasePayload));
      final winService = AppUpdateService(
        dio: Dio()..httpClientAdapter = winAdapter,
        targetPlatform: TargetPlatform.windows,
      );
      final winRes = await winService.checkForUpdate(currentVersion: '3.0.1');
      expect(winRes.updateInfo!.downloadUrl, endsWith('windows-x86_64-release-portable.zip'));

      final fallbackAdapter = _MockHttpAdapter(
        (_) async => _jsonBody({
          'tag_name': 'v3.2.0',
          'draft': false,
          'prerelease': false,
          'html_url': 'https://github.com/cherryblossomdrop/ZakoViewer/releases/tag/v3.2.0',
          'assets': const <Object>[],
        }),
      );
      final fallbackService = AppUpdateService(
        dio: Dio()..httpClientAdapter = fallbackAdapter,
        targetPlatform: TargetPlatform.android,
      );
      final fallbackRes = await fallbackService.checkForUpdate(currentVersion: '3.0.1');
      expect(
        fallbackRes.updateInfo!.downloadUrl,
        'https://github.com/cherryblossomdrop/ZakoViewer/releases/tag/v3.2.0',
      );
    });

    test('opt-in startup check sends 0 requests when disabled, respects ignored, and stays silent on 403/timeout', () async {
      final adapter = _MockHttpAdapter(
        (_) async => _jsonBody({
          'tag_name': 'v3.2.0',
          'draft': false,
          'prerelease': false,
          'body': 'notes',
          'html_url': 'https://github.com/cherryblossomdrop/ZakoViewer/releases/tag/v3.2.0',
        }),
      );
      final service = AppUpdateService(
        dio: Dio()..httpClientAdapter = adapter,
        targetPlatform: TargetPlatform.android,
      );

      // Default disabled -> zero HTTP calls.
      final disabledInfo = await service.checkOnStartup(
        autoCheckEnabled: false,
        currentVersion: '3.0.1',
        delay: Duration.zero,
      );
      expect(disabledInfo, isNull);
      expect(adapter.requestCount, 0);

      // Enabled but ignored -> returns null silently.
      final ignoredInfo = await service.checkOnStartup(
        autoCheckEnabled: true,
        currentVersion: '3.0.1',
        ignoredVersion: 'v3.2.0',
        delay: Duration.zero,
      );
      expect(ignoredInfo, isNull);
      expect(adapter.requestCount, 1);

      // Manual check ignores ignoredVersion -> returns updateAvailable.
      final manualRes = await service.checkForUpdate(
        currentVersion: '3.0.1',
        ignoredVersion: 'v3.2.0',
        respectIgnored: false,
      );
      expect(manualRes.status, AppUpdateCheckStatus.updateAvailable);

      // HTTP 403 rate limit -> silent returns null without throwing.
      final rateLimitAdapter = _MockHttpAdapter(
        (_) async => _jsonBody({'message': 'rate limit'}, statusCode: 403),
      );
      final rateLimitService = AppUpdateService(
        dio: Dio()..httpClientAdapter = rateLimitAdapter,
      );
      expect(
        await rateLimitService.checkOnStartup(
          autoCheckEnabled: true,
          currentVersion: '3.0.1',
          delay: Duration.zero,
        ),
        isNull,
      );

      // Network timeout -> silent returns null without throwing.
      final timeoutAdapter = _MockHttpAdapter(
        (options) async => throw DioException.connectionTimeout(
          timeout: const Duration(seconds: 8),
          requestOptions: options,
        ),
      );
      final timeoutService = AppUpdateService(
        dio: Dio()..httpClientAdapter = timeoutAdapter,
      );
      expect(
        await timeoutService.checkOnStartup(
          autoCheckEnabled: true,
          currentVersion: '3.0.1',
          delay: Duration.zero,
        ),
        isNull,
      );
    });

    test('AppPreferencesSnapshot defaults and round-trip remain backward compatible', () {
      final legacy = AppPreferencesSnapshot.fromJson(const {
        'visualStyle': 'material3',
        'themeMode': 'system',
        'settings': {'coverBlurEnabled': true},
      });
      expect(legacy.settings.autoCheckUpdateOnStartup, isFalse);
      expect(legacy.settings.ignoredUpdateVersion, isNull);

      final saved = AppPreferencesSnapshot(
        settings: legacy.settings.copyWith(
          autoCheckUpdateOnStartup: true,
          ignoredUpdateVersion: '3.2.0',
        ),
      ).toJson();
      final restored = AppPreferencesSnapshot.fromJson(saved);
      expect(restored.settings.autoCheckUpdateOnStartup, isTrue);
      expect(restored.settings.ignoredUpdateVersion, '3.2.0');
    });
  });

  group('Update Dialog & AboutPage Widgets', () {
    testWidgets('showAppUpdateDialog renders scrollable notes cleanly on 844x390 landscape', (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer();
      addTearDown(container.dispose);

      AppUpdateDialogAction? picked;
      final longNotes = List.generate(24, (i) => '更新条目 ${i + 1}：优化性能与稳定性。').join('\n');
      final info = AppUpdateInfo(
        version: '3.2.0',
        releaseNotes: longNotes,
        htmlUrl: 'https://github.com/cherryblossomdrop/ZakoViewer/releases/tag/v3.2.0',
      );

      await tester.pumpWidget(
        _wrapThemed(
          container: container,
          viewportSize: const Size(844, 390),
          child: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  picked = await showAppUpdateDialog(context: context, info: info);
                },
                child: const Text('OPEN'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('发现新版本 v3.2.0'), findsOneWidget);
      expect(find.text('忽略此版本'), findsOneWidget);
      expect(find.text('稍后再说'), findsOneWidget);
      expect(find.text('前往下载'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('忽略此版本'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(picked, AppUpdateDialogAction.ignore);
    });

    testWidgets('AboutPage switch defaults off, toggles setting, and manual check ignores ignore-list', (tester) async {
      final prefsStore = InMemoryAppPreferencesStore(
        const AppPreferencesSnapshot(
          settings: AppSettingsState(ignoredUpdateVersion: '4.5.0'),
        ),
      );
      final adapter = _MockHttpAdapter(
        (_) async => _jsonBody({
          'tag_name': 'v4.5.0',
          'draft': false,
          'prerelease': false,
          'body': '重要更新内容',
          'html_url': 'https://github.com/cherryblossomdrop/ZakoViewer/releases/tag/v4.5.0',
        }),
      );
      final container = ProviderContainer(
        overrides: [
          appPreferencesStoreProvider.overrideWithValue(prefsStore),
          appUpdateServiceProvider.overrideWithValue(
            AppUpdateService(dio: Dio()..httpClientAdapter = adapter),
          ),
        ],
      );
      addTearDown(container.dispose);
      addTearDown(ZakoToast.dismiss);

      await tester.pumpWidget(
        _wrapThemed(container: container, child: const AboutPage()),
      );
      await tester.pump();

      expect(container.read(settingsProvider).autoCheckUpdateOnStartup, isFalse);
      expect(find.text('版本更新'), findsOneWidget);
      expect(find.text('检查更新'), findsOneWidget);
      expect(find.text('自动更新'), findsOneWidget);

      await tester.tap(find.text('自动更新'));
      await tester.pump();
      expect(container.read(settingsProvider).autoCheckUpdateOnStartup, isTrue);

      await tester.tap(find.text('检查更新'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('发现新版本 v4.5.0'), findsOneWidget);
      await tester.tap(find.text('稍后再说'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
    });

    testWidgets('AboutPage groups share one single-card structure with identical hairline dividers', (tester) async {
      tester.view.physicalSize = const Size(412, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final prefsStore = InMemoryAppPreferencesStore(
        const AppPreferencesSnapshot(settings: AppSettingsState()),
      );
      final adapter = _MockHttpAdapter(
        (_) async => _jsonBody({
          'tag_name': 'v4.5.0',
          'draft': false,
          'prerelease': false,
          'body': '重要更新内容',
          'html_url': 'https://example.com/releases/v4.5.0',
          'assets': const <Object>[],
        }),
      );
      final container = ProviderContainer(
        overrides: [
          appPreferencesStoreProvider.overrideWithValue(prefsStore),
          appUpdateServiceProvider.overrideWithValue(
            AppUpdateService(dio: Dio()..httpClientAdapter = adapter),
          ),
        ],
      );
      addTearDown(container.dispose);
      addTearDown(ZakoToast.dismiss);

      await tester.pumpWidget(
        _wrapThemed(
          container: container,
          viewportSize: const Size(412, 1600),
          child: const AboutPage(),
        ),
      );
      await tester.pump();

      // All three groups use the same single-card group component; the only
      // remaining segmented card is the brand hero, not a per-row card.
      final groups = tester
          .widgetList<ZakoSettingsGroup>(find.byType(ZakoSettingsGroup))
          .toList();
      expect(groups.map((g) => g.title), ['版本更新', '项目信息', '诊断与排错']);
      expect(groups.map((g) => g.items.length), [2, 2, 2]);
      expect(find.byType(SettingsSegmentedCard), findsOneWidget);

      final groupCards = <ZakoCard>[];
      final groupDividers = <Divider>[];
      for (final title in const ['版本更新', '项目信息', '诊断与排错']) {
        final groupFinder = find.ancestor(
          of: find.text(title),
          matching: find.byType(ZakoSettingsGroup),
        );
        expect(groupFinder, findsOneWidget);
        final cards = tester
            .widgetList<ZakoCard>(
              find.descendant(
                of: groupFinder,
                matching: find.byType(ZakoCard),
              ),
            )
            .toList();
        expect(cards, hasLength(1), reason: '$title must be a single card');
        groupCards.add(cards.single);
        final dividers = tester
            .widgetList<Divider>(
              find.descendant(
                of: groupFinder,
                matching: find.byType(Divider),
              ),
            )
            .toList();
        expect(
          dividers,
          hasLength(1),
          reason: '$title must have exactly one hairline divider',
        );
        groupDividers.add(dividers.single);
      }
      for (var i = 1; i < groupCards.length; i++) {
        expect(groupCards[i].borderRadius, groupCards.first.borderRadius);
        expect(groupCards[i].padding, groupCards.first.padding);
        expect(
          groupCards[i].backgroundColor,
          groupCards.first.backgroundColor,
        );
        expect(groupCards[i].borderColor, groupCards.first.borderColor);
        expect(groupCards[i].borderWidth, groupCards.first.borderWidth);
        expect(groupDividers[i].height, groupDividers.first.height);
        expect(groupDividers[i].thickness, groupDividers.first.thickness);
        expect(groupDividers[i].indent, groupDividers.first.indent);
        expect(groupDividers[i].endIndent, groupDividers.first.endIndent);
        expect(groupDividers[i].color, groupDividers.first.color);
      }

      // The auto-update switch toggles via the switch itself and via its row.
      expect(find.byType(ZakoSwitch), findsOneWidget);
      expect(container.read(settingsProvider).autoCheckUpdateOnStartup, isFalse);
      await tester.tap(find.byType(ZakoSwitch));
      await tester.pump();
      expect(container.read(settingsProvider).autoCheckUpdateOnStartup, isTrue);
      expect(
        tester.widget<ZakoSwitch>(find.byType(ZakoSwitch)).value,
        isTrue,
      );
      await tester.tap(find.text('自动更新'));
      await tester.pump();
      expect(container.read(settingsProvider).autoCheckUpdateOnStartup, isFalse);

      // Manual check row remains tappable and reaches the update service.
      await tester.tap(find.text('检查更新'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(adapter.requestCount, 1);
      expect(find.text('发现新版本 v4.5.0'), findsOneWidget);
      await tester.tap(find.text('稍后再说'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.takeException(), isNull);
    });
  });
}
