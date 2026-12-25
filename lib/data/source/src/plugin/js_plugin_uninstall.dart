import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';

import 'file_js_plugin_kv_store.dart';
import 'js_plugin_models.dart';
import 'js_plugin_providers.dart';
import 'js_plugin_storage_helper.dart';

/// Runs the full uninstall cleanup for [pluginId] and reports it honestly.
///
/// Clears the runtime jar/circuit, derived caches, script files, isolated
/// KV, per-source settings (clearance, CDN node, download threads, active
/// source reset) and native WebView cookies for domains no other installed
/// plugin declares. Favorites, watch-later, history, downloads and cover
/// files are long-lived user data keyed by video id and are never touched.
/// Every step is attempted even when an earlier one fails.
Future<JsPluginUninstallResult> runPluginUninstall({
  required Ref ref,
  required String pluginId,
  required JsPluginManagerState state,
  required String pluginsDir,
  required JsSandboxRuntime runtime,
  required FileJsPluginKvStore kvStore,
  required void Function(String pluginId) invalidateCaches,
  required void Function() removeInMemorySource,
  required void Function(JsPluginManagerState next) applyState,
  required void Function(ZakoLogLevel level, String message) log,
}) async {
  final existing = state.findById(pluginId);
  final remaining = [for (final r in state.records) if (r.id != pluginId) r];
  final domains = partitionPluginDomains(
    ownDomains: existing?.manifest.allowedDomains ?? const <String>{},
    otherDomains: [for (final r in remaining) r.manifest.allowedDomains],
  );
  final cleared = <String>[];
  final failed = <String>[];
  Future<void> step(String label, Future<void> Function() action) async {
    try {
      await action();
      cleared.add(label);
    } catch (e) {
      failed.add(label);
      log(
        ZakoLogLevel.warn,
        'Uninstall cleanup failed: ${formatLogFields({'pluginId': pluginId, 'item': label, 'error': e})}',
      );
    }
  }

  await step('运行时凭证', () async => runtime.clearPluginClearance(pluginId));
  await step('运行时隔离', () async {
    await runtime.disposePlugin(pluginId);
    runtime.resetPluginCircuit(pluginId);
  });
  await step('派生缓存', () async => invalidateCaches(pluginId));
  await step(
    '脚本文件',
    () => deletePluginFiles(
      (existing?.filePath.isNotEmpty ?? false)
          ? existing!.filePath
          : (pluginsDir.isEmpty
                ? ''
                : resolvePluginScriptPath(pluginsDir, pluginId)),
    ),
  );
  removeInMemorySource();
  await step('插件数据', () => kvStore.clearPlugin(pluginId));
  await step(
    '源站配置',
    () => ref
        .read(settingsProvider.notifier)
        .clearSourceDataOnUninstall(
          pluginId,
          remainingEnabledSourceIds: [
            for (final r in remaining)
              if (r.enabled && !r.quarantined) r.id,
          ],
        ),
  );
  if (domains.clearable.isNotEmpty) {
    await step('网页登录状态', () async {
      final ok = await ref
          .read(platformCapabilitiesBridgeProvider)
          .clearWebViewCookies(
            domains.clearable,
            userDataPath: WindowsWebViewEnvironmentManager.activeUserDataPath,
            additionalArguments:
                WindowsWebViewEnvironmentManager.activeAdditionalArguments,
          );
      if (!ok) throw StateError('native cookie clear refused');
    });
  }
  final nextRemoved = Set<String>.of(state.removedBundledIds);
  if ((existing?.isBundledDefault ?? false) ||
      pluginId == kBundledMsnPluginId) {
    nextRemoved.add(pluginId);
  }
  final nextState = state.copyWith(
    records: List<JsPluginRecord>.unmodifiable(remaining),
    removedBundledIds: Set<String>.unmodifiable(nextRemoved),
    revision: state.revision + 1,
    lastInvalidatedPluginId: pluginId,
  );
  await step(
    '插件记录',
    () => writePluginManagerStateAtomic(pluginsDir, nextState),
  );
  applyState(nextState);
  final result = JsPluginUninstallResult(
    pluginId: pluginId,
    clearedItems: List<String>.unmodifiable(cleared),
    failedItems: List<String>.unmodifiable(failed),
    sharedDomains: List<String>.unmodifiable(domains.shared),
  );
  log(
    result.isClean ? ZakoLogLevel.info : ZakoLogLevel.warn,
    'Uninstalled plugin: ${formatLogFields({'pluginId': pluginId, 'prevVersion': existing?.manifest.version ?? '', 'cleared': cleared.join(','), 'failed': failed.join(','), 'sharedDomainsRetained': domains.shared.join(','), 'longLivedDataRetained': 'favorites,watchLater,history,downloads,covers'})}',
  );
  return result;
}
