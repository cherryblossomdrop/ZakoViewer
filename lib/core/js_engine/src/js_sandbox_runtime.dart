import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';

import 'js_bootstrap_lockdown.dart';
import 'js_host_bridge.dart';
import 'js_network_guard.dart';
import 'js_output_sanitizer.dart';
import 'js_plugin_manifest.dart';
import 'js_static_auditor.dart';
import 'js_webview_transport.dart';

/// Host callback invoked by [JsEngineExecutor] when sandboxed JS calls `host.*`.
typedef JsHostRequestDispatcher =
    Future<String> Function(String op, String payloadJson);

/// Injectable low-level JS execution engine contract (isolated per plugin).
abstract interface class JsEngineExecutor {
  Future<void> initialize({
    required String pluginId,
    required String bootstrapScript,
    required String pluginSource,
    required JsSandboxPolicy policy,
    required JsHostRequestDispatcher onHostRequest,
  });

  Future<String> invokeMethod({
    required String methodName,
    required String argsJson,
    required Duration timeout,
  });

  Future<void> dispose();
}

/// Factory creating an isolated [JsEngineExecutor] instance for a single plugin.
typedef JsEngineExecutorFactory = JsEngineExecutor Function();

/// Isolated multi-plugin zero-trust sandbox runtime with static pre-flight
/// audit, per-plugin context isolation, JSON output sanitization, and 3-strike
/// circuit breaking.
class JsSandboxRuntime {
  JsSandboxRuntime({
    required this._executorFactory,
    JsNetworkGuard? networkGuard,
    JsPluginKvStore? kvStore,
    JsWebViewTransport? webViewTransport,
    JsPluginLogCallback? onLog,
    this.policy = const JsSandboxPolicy(),
  }) : _onAlertLog = onLog,
       _webViewTransport = webViewTransport,
       _bridge = JsHostBridge(
         networkGuard: networkGuard ?? JsNetworkGuard(policy: policy),
         kvStore: kvStore ?? InMemoryJsPluginKvStore(policy: policy),
         onLog: onLog,
         webViewTransport: webViewTransport,
         policy: policy,
       );

  final JsEngineExecutorFactory _executorFactory;
  final JsPluginLogCallback? _onAlertLog;
  final JsWebViewTransport? _webViewTransport;
  final JsHostBridge _bridge;
  final JsSandboxPolicy policy;

  final Map<String, _PluginSlot> _slots = {};
  final Map<String, _CircuitState> _circuits = {};
  final Map<String, _PluginClearance> _clearances = {};

  /// Audits and loads a plugin strictly in order:
  /// static manifest parse -> source audit -> isolated runtime lockdown.
  Future<JsPluginManifest> loadPlugin(
    Uint8List rawBytes, {
    String? expectedSha256,
  }) async {
    final report = auditPluginSource(
      rawBytes,
      expectedSha256: expectedSha256,
      policy: policy,
    );
    final manifest = report.manifest;
    if (!report.passed || manifest == null) {
      final firstCritical = report.criticalFindings.firstOrNull;
      final code = firstCritical?.code ?? 'STATIC_AUDIT_FAILED';
      final message = firstCritical?.message ?? '插件静态安全体检未通过';
      _bridgeLogWarning(
        manifest?.id ?? 'unknown',
        'Load rejected ($code): $message',
      );
      throw JsSecurityViolationException(
        message,
        code: code,
        pluginId: manifest?.id,
      );
    }

    final circuit = _circuits.putIfAbsent(manifest.id, _CircuitState.new);
    if (circuit.isOpen) {
      _bridgeLogWarning(
        manifest.id,
        'PLUGIN_QUARANTINED: 插件已处于熔断隔离状态，拒绝加载',
      );
      throw JsPluginCircuitOpenException(
        pluginId: manifest.id,
        failureCount: circuit.consecutiveFailures,
      );
    }

    await disposePlugin(manifest.id);
    final source = utf8.decode(rawBytes);
    final bootstrap = buildJsBootstrapLockdownScript(
      pluginId: manifest.id,
      permissions: manifest.permissions,
      policy: policy,
      supportsWebViewTransport: _webViewTransport != null,
    );

    final cookieJar = JsMemoryCookieJar();
    _pruneClearanceDomains(manifest.id, manifest.allowedDomains);
    _restoreClearanceIntoJar(manifest.id, manifest.allowedDomains, cookieJar);
    final slot = _PluginSlot(
      manifest: manifest,
      cookieJar: cookieJar,
      quotaSession: _bridge.startPooledSession(
        manifest: manifest,
        cookieJar: cookieJar,
      ),
      bootstrapScript: bootstrap,
      pluginSource: source,
      executor: _executorFactory(),
    );
    _slots[manifest.id] = slot;

    try {
      await _initializeSlotExecutor(slot);
      return manifest;
    } catch (e) {
      _slots.remove(manifest.id);
      await slot.executor.dispose();
      _recordFaultIfEligible(manifest.id, e);
      rethrow;
    }
  }

  Future<void> _initializeSlotExecutor(_PluginSlot slot) async {
    slot.initialized = false;
    await slot.executor.initialize(
      pluginId: slot.manifest.id,
      bootstrapScript: slot.bootstrapScript,
      pluginSource: slot.pluginSource,
      policy: policy,
      onHostRequest: (op, payloadJson) {
        if (!slot.initialized || slot.quotaSession.inFlightCount == 0) {
          return Future<String>.error(
            JsSecurityViolationException(
              '禁止在未授权顶层初始化阶段调用宿主接口 "$op"',
              code: 'HOST_CALL_DURING_INIT',
              pluginId: slot.manifest.id,
            ),
          );
        }
        return slot.quotaSession.dispatch(op, payloadJson);
      },
    );
    slot.initialized = true;
    slot.needsRespawn = false;
  }

  /// Invokes [methodName] on loaded plugin [pluginId] with timeout, host
  /// anti-amplification quotas, fault accounting, and output sanitization.
  Future<Object?> invoke(
    String pluginId,
    String methodName, {
    Object? args,
    RequestCancelToken? cancelToken,
  }) async {
    final circuit = _circuits[pluginId];
    if (circuit != null && circuit.isOpen) {
      _bridgeLogWarning(
        pluginId,
        'PLUGIN_QUARANTINED: 插件已处于熔断隔离状态，拒绝调用 $methodName',
      );
      throw JsPluginCircuitOpenException(
        pluginId: pluginId,
        failureCount: circuit.consecutiveFailures,
      );
    }
    final slot = _slots[pluginId];
    if (slot == null) {
      throw JsSandboxException(
        code: 'PLUGIN_NOT_LOADED',
        pluginId: pluginId,
        message: '插件 "$pluginId" 尚未加载或已被隔离释放',
      );
    }
    if (slot.respawnInFlight != null) {
      await slot.respawnInFlight;
    } else if (slot.needsRespawn) {
      await _respawnSlotExecutor(slot);
    }

    final argsJson = jsonEncode(args);
    final clearance = _clearances[pluginId];
    final activeExecutor = slot.executor;
    final invHandle = slot.quotaSession.beginInvocation(
      cancelToken: cancelToken,
      clearanceUserAgent: clearance?.userAgent ?? '',
      clearanceClientHints: clearance?.clientHints ?? const {},
      clearanceDomains: clearance?.domains ?? const <String>{},
    );

    try {
      final rawResultJson = await activeExecutor.invokeMethod(
        methodName: methodName,
        argsJson: argsJson,
        timeout: policy.callTimeout,
      );
      final cleanOutput = JsOutputSanitizer.sanitizeJsonPayload(
        rawResultJson,
        maxBytes: policy.maxJsonPayloadBytes,
        maxDepth: policy.maxJsonDepth,
      );
      _resetCircuit(pluginId);
      return cleanOutput;
    } on CloudflareChallengeException {
      _resetCircuit(pluginId);
      rethrow;
    } catch (e) {
      final tripped = _recordFaultIfEligible(pluginId, e);
      if (tripped) {
        await disposePlugin(pluginId);
      } else if (_requiresExecutorRespawn(e) &&
          identical(slot.executor, activeExecutor)) {
        slot.needsRespawn = true;
        slot.initialized = false;
        await activeExecutor.dispose();
      }
      rethrow;
    } finally {
      slot.quotaSession.endInvocation(invHandle);
    }
  }

  Future<void> _respawnSlotExecutor(_PluginSlot slot) {
    final existing = slot.respawnInFlight;
    if (existing != null) return existing;
    final future = () async {
      final next = _executorFactory();
      slot.executor = next;
      try {
        await _initializeSlotExecutor(slot);
      } catch (e) {
        if (identical(slot.executor, next)) {
          slot.initialized = false;
          slot.needsRespawn = true;
        }
        await next.dispose();
        rethrow;
      } finally {
        slot.respawnInFlight = null;
      }
    }();
    slot.respawnInFlight = future;
    return future;
  }

  /// Stores per-plugin WebView challenge Cookie, User-Agent, and Client Hints
  /// into this plugin's isolated [JsMemoryCookieJar] without leaking across plugins.
  void applyPluginClearance(
    String pluginId, {
    required String cookie,
    String userAgent = '',
    Map<String, String> clientHints = const {},
    Iterable<String> domains = const [],
  }) {
    final trimmedId = pluginId.trim();
    if (trimmedId.isEmpty) return;
    var safeCookie = cookie.trim();
    var safeUa = userAgent.trim();
    final safeHints = sanitizeClientHintHeaders(clientHints);
    try {
      if (safeCookie.isNotEmpty) {
        safeCookie =
            JsOutputSanitizer.sanitizeHttpHeaders({'Cookie': safeCookie})['Cookie'] ?? '';
      }
      if (safeUa.isNotEmpty) {
        safeUa =
            JsOutputSanitizer.sanitizeHttpHeaders({'User-Agent': safeUa})['User-Agent'] ?? '';
      }
    } on JsSecurityViolationException {
      return;
    }

    final slot = _slots[trimmedId];
    final effectiveDomains = <String>{
      for (final d in domains)
        if (normalizeHost(d).isNotEmpty) normalizeHost(d),
      if (slot != null)
        for (final d in slot.manifest.allowedDomains)
          if (normalizeHost(d).isNotEmpty) normalizeHost(d),
    };
    _clearances[trimmedId] = _PluginClearance(
      cookie: safeCookie,
      userAgent: safeUa,
      clientHints: safeHints,
      domains: Set<String>.unmodifiable(effectiveDomains),
    );
    if (slot != null && safeCookie.isNotEmpty) {
      slot.cookieJar.storeCookieHeaderForDomains(effectiveDomains, safeCookie);
    }
  }

  /// Clears stored challenge clearance and isolated cookies for [pluginId].
  void clearPluginClearance(String pluginId) {
    final trimmedId = pluginId.trim();
    _clearances.remove(trimmedId);
    _slots[trimmedId]?.cookieJar.clear();
  }

  /// Clears consecutive fault counters and quarantine state for [pluginId].
  void resetPluginCircuit(String pluginId) {
    final trimmedId = pluginId.trim();
    if (trimmedId.isEmpty) return;
    _circuits.remove(trimmedId);
  }

  /// Captures the current circuit breaker state for rollback across updates.
  ({int consecutiveFailures, bool isOpen})? snapshotPluginCircuit(
    String pluginId,
  ) {
    final state = _circuits[pluginId.trim()];
    if (state == null) return null;
    return (consecutiveFailures: state.consecutiveFailures, isOpen: state.isOpen);
  }

  /// Restores a previously captured circuit breaker [snapshot] on rollback.
  void restorePluginCircuit(
    String pluginId,
    ({int consecutiveFailures, bool isOpen})? snapshot,
  ) {
    final trimmedId = pluginId.trim();
    if (trimmedId.isEmpty) return;
    if (snapshot == null) {
      _circuits.remove(trimmedId);
      return;
    }
    _circuits[trimmedId] = _CircuitState()
      ..consecutiveFailures = snapshot.consecutiveFailures
      ..isOpen = snapshot.isOpen;
  }

  void _pruneClearanceDomains(String pluginId, Set<String> allowedDomains) {
    final clearance = _clearances[pluginId];
    if (clearance == null || clearance.domains.isEmpty) return;
    final normalizedAllowed = <String>{
      for (final d in allowedDomains)
        if (normalizeHost(d).isNotEmpty) normalizeHost(d),
    };
    final kept = <String>{
      for (final host in clearance.domains)
        if (normalizedAllowed.any(
          (target) => host == target || host.endsWith('.$target'),
        ))
          host,
    };
    if (kept.length == clearance.domains.length) return;
    if (kept.isEmpty) {
      _clearances.remove(pluginId);
      return;
    }
    _clearances[pluginId] = _PluginClearance(
      cookie: clearance.cookie,
      userAgent: clearance.userAgent,
      clientHints: clearance.clientHints,
      domains: Set<String>.unmodifiable(kept),
    );
  }

  /// Returns the cookie header currently scoped to [pluginId] and [host].
  String cookieHeaderForPluginHost(String pluginId, String host) =>
      _slots[pluginId]?.cookieJar.buildCookieHeader(host) ?? '';

  void _restoreClearanceIntoJar(
    String pluginId,
    Set<String> allowedDomains,
    JsMemoryCookieJar jar,
  ) {
    final clearance = _clearances[pluginId];
    if (clearance == null || clearance.cookie.isEmpty) return;
    final scope = clearance.domains.isNotEmpty ? clearance.domains : allowedDomains;
    jar.storeCookieHeaderForDomains(scope, clearance.cookie);
  }

  bool isCircuitOpen(String pluginId) => _circuits[pluginId]?.isOpen ?? false;

  int consecutiveFailures(String pluginId) =>
      _circuits[pluginId]?.consecutiveFailures ?? 0;

  JsPluginManifest? loadedManifest(String pluginId) => _slots[pluginId]?.manifest;

  Future<void> disposePlugin(String pluginId) async {
    final slot = _slots.remove(pluginId);
    if (slot == null) return;
    slot.initialized = false;
    slot.respawnInFlight = null;
    slot.quotaSession.resetAll();
    slot.cookieJar.clear();
    await slot.executor.dispose();
  }

  Future<void> disposeAll() async {
    final ids = _slots.keys.toList(growable: false);
    for (final id in ids) {
      await disposePlugin(id);
    }
    await _webViewTransport?.dispose();
  }

  void _resetCircuit(String pluginId) {
    final state = _circuits[pluginId];
    if (state != null) {
      state.consecutiveFailures = 0;
      state.isOpen = false;
    }
  }

  bool _recordFaultIfEligible(String pluginId, Object error) {
    if (!_isFaultCountable(error)) return false;
    final state = _circuits.putIfAbsent(pluginId, _CircuitState.new);
    state.consecutiveFailures++;
    if (state.consecutiveFailures >= policy.circuitBreakerThreshold &&
        !state.isOpen) {
      state.isOpen = true;
      _bridgeLogWarning(
        pluginId,
        'PLUGIN_QUARANTINED: 连续触发 ${state.consecutiveFailures} 次严重沙箱故障 (${error.runtimeType})，已自动熔断隔离插件',
      );
      return true;
    }
    return false;
  }

  bool _requiresExecutorRespawn(Object error) {
    if (error is JsExecutionTimeoutException) return true;
    if (error is JsSandboxException &&
        (error.code == 'ISOLATE_CRASHED' ||
            error.code == 'EXECUTOR_QUARANTINED' ||
            error.code == 'EXECUTOR_DISPOSED')) {
      return true;
    }
    final text = error.toString().toLowerCase();
    return text.contains('out of memory') || text.contains('stack overflow');
  }

  bool _isFaultCountable(Object error) {
    // Business/network/challenge errors must NEVER trip the plugin circuit breaker.
    if (error is CloudflareChallengeException ||
        error is JsPluginCircuitOpenException ||
        error is TimeoutException ||
        error is SocketException ||
        error is HttpException ||
        error is TlsException ||
        error is HandshakeException ||
        isRequestCancelledError(error) ||
        isNetworkTimeoutError(error) ||
        isNetworkRequestError(error)) {
      return false;
    }
    if (error is JsExecutionTimeoutException) return true;
    if (error is JsSecurityViolationException) {
      return error.code != 'DNS_EMPTY' && error.code != 'DOMAIN_NOT_ALLOWED';
    }
    if (error is JsSandboxException) {
      if (error.code == 'ISOLATE_CRASHED' ||
          error.code == 'ENGINE_CRASH' ||
          error.code == 'EXECUTOR_QUARANTINED') {
        return true;
      }
      final msg = error.message.toLowerCase();
      return msg.contains('out of memory') ||
          msg.contains('stack overflow') ||
          msg.contains('maximum call stack') ||
          msg.contains('isolate died') ||
          msg.contains('isolate exited');
    }
    return false;
  }

  void _bridgeLogWarning(String pluginId, String message) {
    // Forward circuit-breaker alert through the configured logger callback.
    _onAlertLog?.call(
      ZakoLogLevel.warn,
      '[JsPlugin:$pluginId]',
      JsOutputSanitizer.sanitizeLogText(message),
    );
  }
}

class _PluginSlot {
  _PluginSlot({
    required this.manifest,
    required this.cookieJar,
    required this.quotaSession,
    required this.bootstrapScript,
    required this.pluginSource,
    required this.executor,
  });

  final JsPluginManifest manifest;
  final JsMemoryCookieJar cookieJar;
  final JsHostCallSession quotaSession;
  final String bootstrapScript;
  final String pluginSource;
  JsEngineExecutor executor;
  bool initialized = false;
  bool needsRespawn = false;
  Future<void>? respawnInFlight;
}

class _PluginClearance {
  const _PluginClearance({
    required this.cookie,
    required this.userAgent,
    this.clientHints = const {},
    required this.domains,
  });

  final String cookie;
  final String userAgent;
  final Map<String, String> clientHints;
  final Set<String> domains;
}

class _CircuitState {
  int consecutiveFailures = 0;
  bool isOpen = false;
}
