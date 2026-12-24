import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';

import '../source_filter_catalog.dart';
import '../video_data_source.dart';
import 'file_js_plugin_kv_store.dart';
import 'js_plugin_models.dart';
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

/// Manages JS plugin lifecycle: bundled default seeding (respecting removal),
/// zero-execution pre-flight & diff preview, atomic commit + rollback on failed
/// cold-start health check, enable/disable, reload, and clean uninstall.
class JsPluginManager extends Notifier<JsPluginManagerState> {
  Future<void>? _initFuture;
  Future<void> _opChain = Future<void>.value();
  final Map<String, Uint8List> _inMemorySources = {};

  String get _pluginsDir => ref.read(storagePathsProvider).pluginsDir.trim();
  JsSandboxRuntime get _runtime => ref.read(jsPluginRuntimeProvider);
  FileJsPluginKvStore get _kvStore => ref.read(jsPluginKvStoreProvider);

  @override
  JsPluginManagerState build() {
    ref.watch(storagePathsProvider.select((p) => p.pluginsDir));
    _initFuture = null;
    _inMemorySources.clear();
    Future.microtask(() {
      if (ref.mounted) unawaited(ensureInitialized());
    });
    return const JsPluginManagerState();
  }

  /// Lazily initializes persisted plugin state and releases bundled
  /// `msn_news.js` once if neither installed nor previously deleted by user.
  Future<void> ensureInitialized() => _initFuture ??= _runInitialize();

  Future<void> _runInitialize() async {
    if (!ref.mounted) return;
    final loaded = await readPluginManagerState(_pluginsDir);
    if (!ref.mounted) return;

    var nextState = loaded;
    final existingBundled = loaded.findById(kBundledMsnPluginId);
    final hasBundled = existingBundled != null;
    final wasRemoved = loaded.removedBundledIds.contains(kBundledMsnPluginId);

    if (!hasBundled && !wasRemoved) {
      final bundledBytes = await ref
          .read(jsPluginBundledAssetLoaderProvider)(kBundledMsnAssetPath);
      if (!ref.mounted) return;
      if (bundledBytes != null && bundledBytes.isNotEmpty) {
        final record = await stageBundledPluginRecord(
          pluginsDir: _pluginsDir,
          rawBytes: bundledBytes,
          policy: _runtime.policy,
          onInMemory: (id, bytes) => _inMemorySources[id] = bytes,
        );
        if (!ref.mounted) return;
        if (record != null) {
          nextState = nextState.copyWith(
            records: List<JsPluginRecord>.unmodifiable([
              ...nextState.records,
              record,
            ]),
          );
          await writePluginManagerStateAtomic(_pluginsDir, nextState);
        }
      }
    } else if (hasBundled && !wasRemoved) {
      final bundledBytes = await ref
          .read(jsPluginBundledAssetLoaderProvider)(kBundledMsnAssetPath);
      if (!ref.mounted) return;
      if (bundledBytes != null && bundledBytes.isNotEmpty) {
        final upgraded = await upgradeBundledPluginRecordIfNeeded(
          existing: existingBundled,
          pluginsDir: _pluginsDir,
          rawBytes: bundledBytes,
          policy: _runtime.policy,
          onInMemory: (id, bytes) => _inMemorySources[id] = bytes,
        );
        if (!ref.mounted) return;
        if (upgraded != null) {
          final updatedRecords = [
            for (final rec in nextState.records)
              if (rec.id == upgraded.id) upgraded else rec,
          ];
          nextState = nextState.copyWith(
            records: List<JsPluginRecord>.unmodifiable(updatedRecords),
          );
          await writePluginManagerStateAtomic(_pluginsDir, nextState);
          _log(
            ZakoLogLevel.info,
            'Bundled plugin upgraded in-place: ${formatLogFields({'pluginId': upgraded.id, 'from': existingBundled.manifest.version, 'to': upgraded.manifest.version, 'rating': upgraded.manifest.contentRating.wireValue, 'enabled': upgraded.enabled})}',
          );
        }
      }
    }

    if (!ref.mounted) return;
    state = nextState.copyWith(
      initialized: true,
      revision: nextState.revision + 1,
    );
  }

  /// Fetches an HTTPS plugin URL under [JsNetworkGuard] (SSRF + 512 KiB cap)
  /// and runs zero-execution pre-flight [prepareInstall].
  Future<JsPluginInstallPreview> fetchAndPrepareFromUrl(
    String url, {
    bool allowDowngrade = false,
    RequestCancelToken? cancelToken,
  }) async {
    final uri = JsNetworkGuard.normalizeAndValidateUrl(url);
    if (uri.scheme != 'https') {
      throw const JsSecurityViolationException(
        '仅允许通过 HTTPS 协议拉取插件源码',
        code: 'PLUGIN_URL_REQUIRES_HTTPS',
      );
    }
    final response = await ref.read(jsPluginNetworkGuardProvider).send(
      JsGuardHttpRequest(url: uri.toString(), method: 'GET'),
      maxResponseBytes: _runtime.policy.maxSourceBytes,
      cancelToken: cancelToken,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw DataSourceException(
        response.statusCode,
        '拉取插件失败（HTTP ${response.statusCode}）',
      );
    }
    return prepareInstall(
      response.bodyBytes,
      allowDowngrade: allowDowngrade,
    );
  }

  /// Reads a local `.js` file and runs zero-execution pre-flight [prepareInstall].
  Future<JsPluginInstallPreview> prepareInstallFromFile(
    String filePath, {
    bool allowDowngrade = false,
  }) async {
    final bytes = await readLocalPluginFileBytes(filePath, maxBytes: _runtime.policy.maxSourceBytes);
    return prepareInstall(bytes, allowDowngrade: allowDowngrade);
  }

  /// Writes clipboard JS source to a temporary `.js` file, invokes
  /// [onTempFileReady] so callers reuse the local import pipeline, and deletes
  /// the temp file in `finally`.
  Future<T> runWithClipboardPluginFile<T>(
    Future<T> Function(String tempFilePath) onTempFileReady, {
    PluginClipboardTextReader? readClipboard,
    String? tempDirOverride,
  }) {
    final cacheDir = ref.read(storagePathsProvider).cacheDir;
    return runWithClipboardPluginTempFile<T>(
      readClipboard:
          readClipboard ?? ref.read(jsPluginClipboardTextReaderProvider),
      maxBytes: _runtime.policy.maxSourceBytes,
      cacheDir: cacheDir,
      tempDirOverride: tempDirOverride,
      onTempFileReady: onTempFileReady,
    );
  }

  /// Zero-execution pre-flight audit and diff preview. Never spawns QuickJS.
  Future<JsPluginInstallPreview> prepareInstall(
    Uint8List rawBytes, {
    bool allowDowngrade = false,
    bool isBundledDefault = false,
  }) async {
    await ensureInitialized();
    final report = auditPluginSource(rawBytes, policy: _runtime.policy);
    final manifest = report.manifest;
    if (!report.passed || manifest == null) {
      final first = report.criticalFindings.firstOrNull;
      final code = first?.code ?? 'STATIC_AUDIT_FAILED';
      final msg = first?.message ?? '插件静态安全体检未通过';
      _log(ZakoLogLevel.warn, 'Static audit rejected: ${formatLogFields({'pluginId': manifest?.id ?? 'unknown', 'code': code, 'reason': msg})}');
      throw JsSecurityViolationException(msg, code: code, pluginId: manifest?.id);
    }

    try {
      assertPluginHostVersionCompatible(manifest);
    } on JsSecurityViolationException {
      _log(ZakoLogLevel.warn, 'Host version rejected: ${formatLogFields({'pluginId': manifest.id, 'minHostVersion': manifest.minHostVersion ?? '', 'hostVersion': kAppVersionName})}');
      rethrow;
    }

    final existing = state.findById(manifest.id);
    final diff = computePluginDiffReport(manifest, existing);
    if (diff.isDowngrade && !allowDowngrade) {
      _log(ZakoLogLevel.warn, 'Downgrade blocked: ${formatLogFields({'pluginId': manifest.id, 'prevVersion': diff.previousVersion, 'nextVersion': diff.nextVersion})}');
      throw JsSecurityViolationException(
        '检测到版本降级 (${diff.previousVersion} -> ${diff.nextVersion})，默认拦截以防回滚攻击',
        code: 'VERSION_DOWNGRADE_BLOCKED',
        pluginId: manifest.id,
      );
    }

    return JsPluginInstallPreview(
      manifest: manifest,
      auditReport: report,
      diffReport: diff,
      rawBytes: Uint8List.fromList(rawBytes),
      isBundledDefault:
          isBundledDefault || (existing?.isBundledDefault ?? false),
    );
  }

  /// Atomically commits a verified [preview], backs up any existing version,
  /// runs a sandbox cold-start export contract check, and rolls back on failure.
  Future<JsPluginRecord> commitInstall(JsPluginInstallPreview preview) {
    return _enqueue(() async {
      await ensureInitialized();
      final recheck = auditPluginSource(
        preview.rawBytes,
        expectedSha256: preview.manifest.sha256,
        policy: _runtime.policy,
      );
      if (!recheck.passed || recheck.manifest == null) {
        final code = recheck.criticalFindings.firstOrNull?.code ?? 'STATIC_AUDIT_FAILED';
        final msg = recheck.criticalFindings.firstOrNull?.message ?? '插件校验失败';
        _log(ZakoLogLevel.warn, 'Commit integrity rejected: ${formatLogFields({'pluginId': preview.manifest.id, 'code': code, 'reason': msg})}');
        throw JsSecurityViolationException(msg, code: code, pluginId: preview.manifest.id);
      }

      final manifest = preview.manifest;
      assertPluginHostVersionCompatible(recheck.manifest!);
      final previousState = state;
      final existing = previousState.findById(manifest.id);
      final targetPath = resolvePluginScriptPath(_pluginsDir, manifest.id);
      final prevInMemory = _inMemorySources[manifest.id];
      final prevCircuit = _runtime.snapshotPluginCircuit(manifest.id);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final newRecord = JsPluginRecord(
        manifest: manifest,
        filePath: targetPath,
        sha256: manifest.sha256,
        enabled: existing?.enabled ?? true,
        isBundledDefault:
            preview.isBundledDefault || (existing?.isBundledDefault ?? false),
        installedAtMs: existing?.installedAtMs ?? nowMs,
        updatedAtMs: nowMs,
      );
      final hadExistingFile =
          targetPath.isNotEmpty && await backupPluginFile(targetPath);

      try {
        if (targetPath.isNotEmpty) {
          await writeBytesAtomic(targetPath, preview.rawBytes);
        } else {
          _inMemorySources[manifest.id] = Uint8List.fromList(preview.rawBytes);
        }
        await _runtime.disposePlugin(manifest.id);
        _runtime.resetPluginCircuit(manifest.id);
        final health = await _verifyColdStartHealth(manifest, preview.rawBytes);
        final verifiedRecord = newRecord.copyWith(
          supportsHomeSections: health.supportsHomeSections,
          supportsPaginatedComments: health.supportsPaginatedComments,
        );
        final nextRecords = [
          for (final r in previousState.records)
            if (r.id != manifest.id) r,
          verifiedRecord,
        ];
        final nextRemoved = Set<String>.of(previousState.removedBundledIds)
          ..remove(manifest.id);
        final committedState = previousState.copyWith(
          records: List<JsPluginRecord>.unmodifiable(nextRecords),
          removedBundledIds: Set<String>.unmodifiable(nextRemoved),
          revision: previousState.revision + 1,
          lastInvalidatedPluginId: manifest.id,
        );
        await writePluginManagerStateAtomic(_pluginsDir, committedState);
        if (verifiedRecord.enabled) {
          _applyPersistedClearance(manifest.id, manifest);
        } else {
          await _runtime.disposePlugin(manifest.id);
        }
        if (targetPath.isNotEmpty) await cleanupPluginBackup(targetPath);
        _invalidatePluginDerivedCaches(manifest.id);
        state = committedState;
        _log(ZakoLogLevel.info, existing == null
            ? 'Installed plugin: ${formatLogFields({'pluginId': manifest.id, 'version': manifest.version, 'sha8': shortPluginSha(manifest.sha256)})}'
            : 'Updated plugin: ${formatLogFields({'pluginId': manifest.id, 'version': '${existing.manifest.version}->${manifest.version}', 'sha8': '${shortPluginSha(existing.sha256)}->${shortPluginSha(manifest.sha256)}'})}');
        return verifiedRecord;
      } catch (e) {
        _log(ZakoLogLevel.error, 'Plugin commit rolled back: ${formatLogFields({'pluginId': manifest.id, 'errorType': e.runtimeType, 'error': e})}');
        await _runtime.disposePlugin(manifest.id);
        _runtime.restorePluginCircuit(manifest.id, prevCircuit);
        if (targetPath.isNotEmpty) {
          await restorePluginBackup(targetPath, hadExisting: hadExistingFile);
        } else if (prevInMemory != null) {
          _inMemorySources[manifest.id] = prevInMemory;
        } else {
          _inMemorySources.remove(manifest.id);
        }
        await writePluginManagerStateAtomic(_pluginsDir, previousState);
        state = previousState;
        final detail = e is JsSandboxException ? e.message : '$e';
        throw JsSandboxException(
          code: 'PLUGIN_HEALTH_CHECK_FAILED',
          pluginId: manifest.id,
          message: '新版插件冷启自检失败，已自动回滚至旧版本: $detail',
        );
      }
    });
  }

  Future<({bool supportsHomeSections, bool supportsPaginatedComments})>
  _verifyColdStartHealth(
    JsPluginManifest manifest,
    Uint8List rawBytes,
  ) async {
    await _runtime.loadPlugin(rawBytes, expectedSha256: manifest.sha256);
    final rawExports = await _runtime.invoke(manifest.id, '__zakoInspectExports');
    validatePluginExports(rawExports, manifest);
    final hasHomeSections =
        rawExports is List &&
        rawExports.any((e) => e?.toString() == 'getHomeSections');
    final hasComments =
        rawExports is List &&
        rawExports.any((e) => e?.toString() == 'getComments');
    return (
      supportsHomeSections: hasHomeSections,
      supportsPaginatedComments: hasComments,
    );
  }

  /// Lazily loads [pluginId] into [JsSandboxRuntime] verifying SHA-256 first.
  Future<void> ensurePluginLoaded(String pluginId) {
    return _enqueue(() async {
      await ensureInitialized();
      final record = state.findById(pluginId);
      if (record == null) {
        throw JsSandboxException(code: 'PLUGIN_NOT_INSTALLED', pluginId: pluginId, message: '插件 "$pluginId" 未安装');
      }
      if (!record.enabled) {
        throw JsSandboxException(code: 'PLUGIN_DISABLED', pluginId: pluginId, message: '插件 "$pluginId" 已禁用');
      }
      if (record.quarantined) {
        throw JsSandboxException(code: 'PLUGIN_QUARANTINED', pluginId: pluginId, message: '插件 "$pluginId" 已被安全隔离');
      }
      if (record.manifest.apiVersion !=
          JsPluginManifestParser.kSupportedApiVersion) {
        const msg = '该插件为旧版 v1 契约，请升级至适配 ZakoViewer v4 的 apiVersion: 2 插件';
        await _updateRecord(
          record.copyWith(lastError: msg),
          bumpRevision: true,
        );
        throw JsSandboxException(
          code: 'UNSUPPORTED_API_VERSION',
          pluginId: pluginId,
          message: msg,
        );
      }
      final loaded = _runtime.loadedManifest(pluginId);
      if (loaded != null && loaded.sha256 == record.sha256) {
        return;
      }

      try {
        final bytes = await _readPluginBytes(record);
        await _runtime.loadPlugin(bytes, expectedSha256: record.sha256);
        _applyPersistedClearance(record.id, record.manifest);
        var detectedHomeSections = record.supportsHomeSections;
        var detectedPaginatedComments = record.supportsPaginatedComments;
        try {
          final rawExports = await _runtime.invoke(
            record.id,
            '__zakoInspectExports',
          );
          if (rawExports is List) {
            detectedHomeSections = rawExports.any(
              (e) => e?.toString() == 'getHomeSections',
            );
            detectedPaginatedComments = rawExports.any(
              (e) => e?.toString() == 'getComments',
            );
          }
        } catch (_) {
          // Optional export inspection on cold load; keep persisted capability flag.
        }
        final capsChanged =
            detectedHomeSections != record.supportsHomeSections ||
            detectedPaginatedComments != record.supportsPaginatedComments;
        if (record.lastError != null || capsChanged) {
          await _updateRecord(
            record.copyWith(
              clearLastError: true,
              supportsHomeSections: detectedHomeSections,
              supportsPaginatedComments: detectedPaginatedComments,
            ),
            bumpRevision: capsChanged,
          );
        }
      } catch (e) {
        await _updateRecord(
          record.copyWith(lastError: e.toString()),
          bumpRevision: true,
        );
        rethrow;
      }
    });
  }

  Future<Uint8List> _readPluginBytes(JsPluginRecord record) async {
    if (record.filePath.isNotEmpty) {
      final file = File(record.filePath);
      if (!await file.exists()) {
        throw JsSandboxException(
          code: 'PLUGIN_FILE_MISSING',
          pluginId: record.id,
          message: '插件脚本文件不存在: ${record.filePath}',
        );
      }
      return file.readAsBytes();
    }
    final mem = _inMemorySources[record.id];
    if (mem != null) return mem;
    if (record.id == kBundledMsnPluginId) {
      final bundled = await ref
          .read(jsPluginBundledAssetLoaderProvider)(kBundledMsnAssetPath);
      if (bundled != null) return bundled;
    }
    throw JsSandboxException(
      code: 'PLUGIN_FILE_MISSING',
      pluginId: record.id,
      message: '未找到插件源码字节',
    );
  }

  Future<void> setEnabled(String pluginId, bool enabled) {
    return _enqueue(() async {
      await ensureInitialized();
      final record = state.findById(pluginId);
      if (record == null || record.enabled == enabled) return;
      await _runtime.disposePlugin(pluginId);
      _invalidatePluginDerivedCaches(pluginId);
      await _updateRecord(
        record.copyWith(enabled: enabled, clearLastError: enabled),
        bumpRevision: true,
        invalidatedPluginId: pluginId,
      );
    });
  }

  Future<void> reloadPlugin(String pluginId) async {
    await _enqueue(() async {
      await ensureInitialized();
      await _runtime.disposePlugin(pluginId);
      _runtime.resetPluginCircuit(pluginId);
      _invalidatePluginDerivedCaches(pluginId);
    });
    await ensurePluginLoaded(pluginId);
    await _enqueue(() async {
      if (!ref.mounted) return;
      state = state.copyWith(
        revision: state.revision + 1,
        lastInvalidatedPluginId: pluginId,
      );
    });
  }

  /// Applies a manual WebView [result] to [pluginId]'s isolated cookie jar & UA,
  /// and persists it for future cold starts.
  Future<void> applyWebChallengeResult(
    String pluginId,
    WebChallengeResult result, {
    String? targetUrl,
  }) async {
    final trimmedId = pluginId.trim();
    if (trimmedId.isEmpty || !result.hasClearance) return;
    await ensureInitialized();
    if (!ref.mounted) return;
    ref.read(settingsProvider.notifier).saveSourceClearance(
      sourceId: trimmedId,
      cookie: result.cookie,
      userAgent: result.userAgent,
      clientHints: result.clientHints,
    );
    final record = state.findById(trimmedId);
    final targetHost = targetUrl == null
        ? ''
        : (Uri.tryParse(targetUrl.trim())?.host ?? '');
    final domains = <String>{
      if (targetHost.isNotEmpty) targetHost,
      if (record != null) ...record.manifest.allowedDomains,
    };
    _runtime.applyPluginClearance(
      trimmedId,
      cookie: result.cookie,
      userAgent: result.userAgent,
      clientHints: result.clientHints,
      domains: domains,
    );
  }

  /// Clears stored challenge clearance from both runtime jar and persistent settings.
  void clearWebChallengeResult(String pluginId) {
    final trimmedId = pluginId.trim();
    if (trimmedId.isEmpty) return;
    _runtime.clearPluginClearance(trimmedId);
    ref.read(settingsProvider.notifier).clearSourceClearance(trimmedId);
  }

  void _applyPersistedClearance(String pluginId, JsPluginManifest manifest) {
    final settings = ref.read(settingsProvider);
    final cookie = settings.sourceCookies[pluginId] ?? '';
    final ua = settings.sourceUserAgents[pluginId] ?? '';
    final clientHints = settings.sourceClientHints[pluginId] ?? const {};
    if (cookie.trim().isEmpty && ua.trim().isEmpty && clientHints.isEmpty) return;
    _runtime.applyPluginClearance(
      pluginId,
      cookie: cookie,
      userAgent: ua,
      clientHints: clientHints,
      domains: manifest.allowedDomains,
    );
  }

  Future<void> uninstallPlugin(String pluginId) {
    return _enqueue(() async {
      await ensureInitialized();
      final existing = state.findById(pluginId);
      _runtime.clearPluginClearance(pluginId);
      ref.read(settingsProvider.notifier).clearSourceClearance(pluginId);
      await _runtime.disposePlugin(pluginId);
      _runtime.resetPluginCircuit(pluginId);
      _invalidatePluginDerivedCaches(pluginId);
      if (existing != null && existing.filePath.isNotEmpty) {
        await deletePluginFiles(existing.filePath);
      } else if (_pluginsDir.isNotEmpty) {
        final candidatePath = resolvePluginScriptPath(_pluginsDir, pluginId);
        await deletePluginFiles(candidatePath);
      }
      _inMemorySources.remove(pluginId);
      await _kvStore.clearPlugin(pluginId);
      final nextRemoved = Set<String>.of(state.removedBundledIds);
      if ((existing?.isBundledDefault ?? false) ||
          pluginId == kBundledMsnPluginId) {
        nextRemoved.add(pluginId);
      }
      final nextRecords = [
        for (final r in state.records)
          if (r.id != pluginId) r,
      ];
      final nextState = state.copyWith(
        records: List<JsPluginRecord>.unmodifiable(nextRecords),
        removedBundledIds: Set<String>.unmodifiable(nextRemoved),
        revision: state.revision + 1,
        lastInvalidatedPluginId: pluginId,
      );
      await writePluginManagerStateAtomic(_pluginsDir, nextState);
      state = nextState;
      _log(ZakoLogLevel.info, 'Uninstalled plugin: ${formatLogFields({'pluginId': pluginId, 'prevVersion': existing?.manifest.version ?? '', 'prevSha8': existing != null ? shortPluginSha(existing.sha256) : ''})}');
    });
  }

  /// Explicitly restores the bundled default MSN news plugin upon user request.
  Future<JsPluginRecord?> restoreBundledDefaultNewsPlugin({
    bool runHealthCheck = false,
  }) async {
    await ensureInitialized();
    final bytes = await ref
        .read(jsPluginBundledAssetLoaderProvider)(kBundledMsnAssetPath);
    if (bytes == null || bytes.isEmpty) return null;

    if (runHealthCheck) {
      final preview = await prepareInstall(bytes, allowDowngrade: true, isBundledDefault: true);
      return commitInstall(preview);
    }

    return _enqueue(() async {
      final report = auditPluginSource(bytes, policy: _runtime.policy);
      final manifest = report.manifest;
      if (!report.passed || manifest == null) {
        throw JsSecurityViolationException(
          report.criticalFindings.firstOrNull?.message ?? '默认资讯插件静态校验失败',
          pluginId: kBundledMsnPluginId,
        );
      }
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final targetPath = resolvePluginScriptPath(_pluginsDir, manifest.id);
      if (targetPath.isNotEmpty) {
        await writeBytesAtomic(targetPath, bytes);
      } else {
        _inMemorySources[manifest.id] = Uint8List.fromList(bytes);
      }
      final record = JsPluginRecord(
        manifest: manifest,
        filePath: targetPath,
        sha256: manifest.sha256,
        enabled: true,
        isBundledDefault: true,
        installedAtMs: nowMs,
        updatedAtMs: nowMs,
      );
      final nextRecords = [
        for (final r in state.records)
          if (r.id != manifest.id) r,
        record,
      ];
      final nextRemoved = Set<String>.of(state.removedBundledIds)
        ..remove(manifest.id);
      await _runtime.disposePlugin(manifest.id);
      _runtime.resetPluginCircuit(manifest.id);
      _invalidatePluginDerivedCaches(manifest.id);
      final nextState = state.copyWith(
        records: List<JsPluginRecord>.unmodifiable(nextRecords),
        removedBundledIds: Set<String>.unmodifiable(nextRemoved),
        revision: state.revision + 1,
        lastInvalidatedPluginId: manifest.id,
      );
      await writePluginManagerStateAtomic(_pluginsDir, nextState);
      state = nextState;
      return record;
    });
  }

  void _log(ZakoLogLevel level, String message) {
    if (!ref.mounted) return;
    ref.read(logsProvider.notifier).appendLog(level.label, 'PluginManager', message);
  }

  void _invalidatePluginDerivedCaches(String pluginId) {
    final trimmed = pluginId.trim();
    if (trimmed.isEmpty || !ref.mounted) return;
    unawaited(ref.read(sourceLineCacheProvider.notifier).clearSource(trimmed));
    ref.read(sourceFilterCatalogStoreProvider.notifier).removePluginCatalog(trimmed);
    ref.read(sourceCoverHeadersProvider.notifier).removeSourceHeaders(trimmed);
    ref.read(cdnSmartRouterProvider).invalidateHostCache();
  }

  Future<void> _updateRecord(
    JsPluginRecord updated, {
    required bool bumpRevision,
    String? invalidatedPluginId,
  }) async {
    final nextRecords = [
      for (final r in state.records)
        if (r.id == updated.id) updated else r,
    ];
    final nextState = state.copyWith(
      records: List<JsPluginRecord>.unmodifiable(nextRecords),
      revision: bumpRevision ? state.revision + 1 : state.revision,
      lastInvalidatedPluginId: invalidatedPluginId,
    );
    await writePluginManagerStateAtomic(_pluginsDir, nextState);
    if (ref.mounted) state = nextState;
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _opChain = _opChain.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }
}

final jsPluginManagerProvider =
    NotifierProvider<JsPluginManager, JsPluginManagerState>(
      JsPluginManager.new,
    );
