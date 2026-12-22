import 'dart:math' as math;

import 'package:zako_viewer/core/network/network_api.dart';

import 'js_plugin_manifest.dart';

class _RefCountedQuota {
  int used = 0;
  int allowed = 0;

  void enter(int perCallLimit) => allowed += perCallLimit;

  void consume({
    required String code,
    required String message,
    required String pluginId,
  }) {
    if (used >= allowed) {
      throw JsSecurityViolationException(
        message,
        code: code,
        pluginId: pluginId,
      );
    }
    used++;
  }

  void exit(int inFlightAfterExit, int perCallLimit) {
    if (inFlightAfterExit <= 0) {
      used = 0;
      allowed = 0;
      return;
    }
    final tightened = used + inFlightAfterExit * perCallLimit;
    if (tightened < allowed) {
      allowed = tightened;
    }
  }

  void reset() {
    used = 0;
    allowed = 0;
  }
}

class _InvocationEntry {
  _InvocationEntry({
    required this.cancelToken,
    required this.clearanceUserAgent,
    required this.clearanceClientHints,
    required this.clearanceDomains,
  });

  final RequestCancelToken? cancelToken;
  final String clearanceUserAgent;
  final Map<String, String> clearanceClientHints;
  final Set<String> clearanceDomains;
}

/// Concurrency-safe reference-counted quota pool for a sandboxed JS plugin.
///
/// When `pooled == false`, initializes with one active invocation slot matching
/// single-invocation session semantics. When `pooled == true`, each entering
/// invocation increments `inFlight` and expands every quota cap by its
/// per-call limit; on exit, unused allowance is immediately tightened so
/// finished calls never leak quota to still-running invocations.
class JsHostQuotaPool {
  JsHostQuotaPool({
    required this.pluginId,
    required this.policy,
    required bool pooled,
    this.singleCancelToken,
    String singleClearanceUserAgent = '',
    this._singleClearanceClientHints = const {},
    this.singleClearanceDomains = const {},
  }) : _pooled = pooled,
       _singleClearanceUa = singleClearanceUserAgent {
    if (!pooled) {
      _inFlight = 1;
      _enterAllQuotas();
    }
  }

  final String pluginId;
  final JsSandboxPolicy policy;
  final bool _pooled;
  final RequestCancelToken? singleCancelToken;
  final String _singleClearanceUa;
  final Map<String, String> _singleClearanceClientHints;
  final Set<String> singleClearanceDomains;

  int _inFlight = 0;
  final Map<Object, _InvocationEntry> _activeInvocations = {};
  final _RefCountedQuota _httpQuota = _RefCountedQuota();
  final _RefCountedQuota _htmlQuota = _RefCountedQuota();
  final _RefCountedQuota _cryptoQuota = _RefCountedQuota();
  final _RefCountedQuota _codecQuota = _RefCountedQuota();
  final _RefCountedQuota _hlsQuota = _RefCountedQuota();
  final _RefCountedQuota _logQuota = _RefCountedQuota();
  String _pooledClearanceUa = '';
  Map<String, String> _pooledClearanceClientHints = const {};
  Set<String> _pooledClearanceDomains = const {};

  int get inFlightCount => _inFlight;

  String get effectiveClearanceUa =>
      _pooled ? _pooledClearanceUa : _singleClearanceUa;

  Map<String, String> get effectiveClearanceClientHints =>
      _pooled ? _pooledClearanceClientHints : _singleClearanceClientHints;

  Set<String> get effectiveClearanceDomains =>
      _pooled ? _pooledClearanceDomains : singleClearanceDomains;

  void _enterAllQuotas() {
    _httpQuota.enter(policy.maxHttpRequestsPerCall);
    _htmlQuota.enter(policy.maxHtmlCallsPerInvoke);
    _cryptoQuota.enter(policy.maxCryptoCallsPerInvoke);
    _codecQuota.enter(policy.maxCodecCallsPerInvoke);
    _hlsQuota.enter(policy.maxHlsCallsPerInvoke);
    _logQuota.enter(policy.maxLogCallsPerInvoke);
  }

  /// Registers a concurrent invocation and expands quota caps by one call.
  Object beginInvocation({
    RequestCancelToken? cancelToken,
    String clearanceUserAgent = '',
    Map<String, String> clearanceClientHints = const {},
    Set<String> clearanceDomains = const {},
  }) {
    final handle = Object();
    _activeInvocations[handle] = _InvocationEntry(
      cancelToken: cancelToken,
      clearanceUserAgent: clearanceUserAgent,
      clearanceClientHints: clearanceClientHints,
      clearanceDomains: clearanceDomains,
    );
    _inFlight++;
    _enterAllQuotas();
    _pooledClearanceUa = clearanceUserAgent;
    _pooledClearanceClientHints = clearanceClientHints;
    _pooledClearanceDomains = clearanceDomains;
    return handle;
  }

  /// Completes a concurrent invocation and tightens remaining quota caps.
  void endInvocation(Object handle) {
    if (_activeInvocations.remove(handle) == null) return;
    _inFlight = math.max(0, _inFlight - 1);
    _httpQuota.exit(_inFlight, policy.maxHttpRequestsPerCall);
    _htmlQuota.exit(_inFlight, policy.maxHtmlCallsPerInvoke);
    _cryptoQuota.exit(_inFlight, policy.maxCryptoCallsPerInvoke);
    _codecQuota.exit(_inFlight, policy.maxCodecCallsPerInvoke);
    _hlsQuota.exit(_inFlight, policy.maxHlsCallsPerInvoke);
    _logQuota.exit(_inFlight, policy.maxLogCallsPerInvoke);
    if (_inFlight == 0) {
      _pooledClearanceUa = '';
      _pooledClearanceClientHints = const {};
      _pooledClearanceDomains = const {};
    } else {
      final last = _activeInvocations.values.last;
      _pooledClearanceUa = last.clearanceUserAgent;
      _pooledClearanceClientHints = last.clearanceClientHints;
      _pooledClearanceDomains = last.clearanceDomains;
    }
  }

  /// Clears all active invocations and resets every quota counter.
  void resetAll() {
    _activeInvocations.clear();
    _inFlight = 0;
    _httpQuota.reset();
    _htmlQuota.reset();
    _cryptoQuota.reset();
    _codecQuota.reset();
    _hlsQuota.reset();
    _logQuota.reset();
    _pooledClearanceUa = '';
    _pooledClearanceClientHints = const {};
    _pooledClearanceDomains = const {};
  }

  void consumeHttp() => _httpQuota.consume(
    code: 'HTTP_QUOTA_EXCEEDED',
    message: '单次调用 HTTP 请求数超过上限 ${policy.maxHttpRequestsPerCall}',
    pluginId: pluginId,
  );

  void consumeHtml() => _htmlQuota.consume(
    code: 'HTML_QUOTA_EXCEEDED',
    message: '单次调用 HTML 选择器次数超过上限 ${policy.maxHtmlCallsPerInvoke}',
    pluginId: pluginId,
  );

  void consumeCrypto() => _cryptoQuota.consume(
    code: 'CRYPTO_QUOTA_EXCEEDED',
    message: '单次调用加解密次数超过上限 ${policy.maxCryptoCallsPerInvoke}',
    pluginId: pluginId,
  );

  void consumeCodec() => _codecQuota.consume(
    code: 'CODEC_QUOTA_EXCEEDED',
    message: '单次调用编解码工具次数超过上限 ${policy.maxCodecCallsPerInvoke}',
    pluginId: pluginId,
  );

  void consumeHls() => _hlsQuota.consume(
    code: 'HLS_QUOTA_EXCEEDED',
    message: '单次调用 HLS 解析次数超过上限 ${policy.maxHlsCallsPerInvoke}',
    pluginId: pluginId,
  );

  void consumeLog() => _logQuota.consume(
    code: 'LOG_QUOTA_EXCEEDED',
    message: '单次调用日志输出超过上限 ${policy.maxLogCallsPerInvoke}',
    pluginId: pluginId,
  );

  /// Returns an active cancel token without allowing one cancelled concurrent
  /// call to abort unrelated in-flight HTTP requests of other calls.
  RequestCancelToken? effectiveCancelToken() {
    if (!_pooled) return singleCancelToken;
    if (_activeInvocations.length == 1) {
      return _activeInvocations.values.first.cancelToken;
    }
    RequestCancelToken? firstCancelled;
    for (final entry in _activeInvocations.values) {
      final token = entry.cancelToken;
      if (token == null || !token.isCancelled) return null;
      firstCancelled ??= token;
    }
    return firstCancelled;
  }
}
