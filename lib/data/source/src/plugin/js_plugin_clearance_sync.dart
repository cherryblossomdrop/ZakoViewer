import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';

import 'js_plugin_models.dart';

/// Keeps manual WebView challenge clearance in sync between persistent
/// settings and the sandbox runtime's per-plugin cookie jar / UA.
///
/// The manager owns lifecycle ordering (initialization, mounted checks,
/// operation queue); this helper only performs the paired writes so the
/// two stores can never drift apart at a single call site.
class JsPluginClearanceSync {
  JsPluginClearanceSync({required this.ref, required this.runtime});

  final Ref ref;
  final JsSandboxRuntime runtime;

  /// Persists [result] for [pluginId] and applies it to the runtime jar,
  /// scoped to the challenge target host plus the plugin's allowed domains.
  void applyResult(
    String pluginId,
    WebChallengeResult result, {
    JsPluginRecord? record,
    String? targetUrl,
  }) {
    ref.read(settingsProvider.notifier).saveSourceClearance(
      sourceId: pluginId,
      cookie: result.cookie,
      userAgent: result.userAgent,
      clientHints: result.clientHints,
    );
    final targetHost = targetUrl == null
        ? ''
        : (Uri.tryParse(targetUrl.trim())?.host ?? '');
    final domains = <String>{
      if (targetHost.isNotEmpty) targetHost,
      if (record != null) ...record.manifest.allowedDomains,
    };
    runtime.applyPluginClearance(
      pluginId,
      cookie: result.cookie,
      userAgent: result.userAgent,
      clientHints: result.clientHints,
      domains: domains,
    );
  }

  /// Clears clearance from both the runtime jar and persistent settings.
  void clear(String pluginId) {
    runtime.clearPluginClearance(pluginId);
    ref.read(settingsProvider.notifier).clearSourceClearance(pluginId);
  }

  /// Re-applies persisted clearance (if any) after a plugin cold load.
  void applyPersisted(String pluginId, JsPluginManifest manifest) {
    final settings = ref.read(settingsProvider);
    final cookie = settings.sourceCookies[pluginId] ?? '';
    final ua = settings.sourceUserAgents[pluginId] ?? '';
    final clientHints = settings.sourceClientHints[pluginId] ?? const {};
    if (cookie.trim().isEmpty && ua.trim().isEmpty && clientHints.isEmpty) {
      return;
    }
    runtime.applyPluginClearance(
      pluginId,
      cookie: cookie,
      userAgent: ua,
      clientHints: clientHints,
      domains: manifest.allowedDomains,
    );
  }
}
