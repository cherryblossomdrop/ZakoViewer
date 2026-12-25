import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';

import '../video_data_source.dart';
import 'file_js_plugin_kv_store.dart';
import 'js_plugin_storage_helper.dart';

/// Bundled default MSN news plugin identifier (removable by user).
const String kBundledMsnPluginId = 'msn_news';

/// Flutter asset path for the bundled default MSN news JS plugin.
const String kBundledMsnAssetPath = 'assets/plugins/msn_news.js';

final jsPluginNetworkGuardProvider = Provider<JsNetworkGuard>(
  (ref) => JsNetworkGuard(),
);

final jsPluginExecutorFactoryProvider = Provider<JsEngineExecutorFactory>(
  (ref) => QuickJsIsolateExecutor.new,
);

final jsPluginBundledAssetLoaderProvider = Provider<JsBundledAssetLoader>(
  (ref) => defaultBundledPluginAssetLoader,
);

final jsPluginClipboardTextReaderProvider = Provider<PluginClipboardTextReader>(
  (ref) => defaultPluginClipboardTextReader,
);

final jsPluginKvStoreProvider = Provider<FileJsPluginKvStore>((ref) {
  final pluginsDir = ref.watch(storagePathsProvider.select((p) => p.pluginsDir));
  return FileJsPluginKvStore(pluginsDir: pluginsDir);
});

final jsPluginWebViewTransportProvider = Provider<JsWebViewTransport?>((ref) {
  if (!ref.watch(liveNetworkModeProvider)) return null;
  final transport = PlatformJsWebViewTransport(
    storagePaths: ref.watch(storagePathsProvider),
    capabilitiesBridge: ref.watch(platformCapabilitiesBridgeProvider),
  );
  ref.onDispose(() => unawaited(transport.dispose()));
  return transport;
});

final jsPluginRuntimeProvider = Provider<JsSandboxRuntime>((ref) {
  final runtime = JsSandboxRuntime(
    executorFactory: ref.watch(jsPluginExecutorFactoryProvider),
    networkGuard: ref.watch(jsPluginNetworkGuardProvider),
    kvStore: ref.watch(jsPluginKvStoreProvider),
    webViewTransport: ref.watch(jsPluginWebViewTransportProvider),
    onLog: createSourceLogForwarder(ref),
  );
  ref.onDispose(() => unawaited(runtime.disposeAll()));
  return runtime;
});
