import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_windows/webview_windows.dart' as win_webview;

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import 'zako_adaptive_overlay.dart';
import 'zako_button.dart';
import 'zako_controls.dart';
import 'zako_text_field.dart';

/// Opens a visible in-app WebView dialog (or test override) for manual human
/// verification and persists any captured Cookie / User-Agent credentials.
Future<WebChallengeResult?> showWebChallengeDialog({
  required BuildContext context,
  required WidgetRef ref,
  required String sourceId,
  required String initialUrl,
  List<String> allowedDomains = const [],
}) async {
  final logs = ref.read(logsProvider.notifier);
  final navGuard = WebChallengeNavGuard(initialUrl: initialUrl, allowedDomains: allowedDomains);
  logs.info('WebChallenge', 'Opened: ${formatLogFields({'sourceId': sourceId, 'host': Uri.tryParse(initialUrl)?.host ?? ''})}');
  final override = ref.read(webChallengeOverrideProvider);
  if (override != null) {
    final rawResult = await override(context, sourceId, initialUrl);
    if (rawResult == null) {
      logs.info('WebChallenge', 'Cancelled (override): sourceId=$sourceId');
      return null;
    }
    final result = _sanitizeChallengeResult(navGuard, rawResult);
    ref.read(settingsProvider.notifier).saveSourceClearance(
      sourceId: sourceId,
      cookie: result.cookie,
      userAgent: result.userAgent,
      clientHints: result.clientHints,
    );
    logs.info('WebChallenge', 'Completed (override): ${formatLogFields({'sourceId': sourceId, 'cookieLen': result.cookie.length, 'hasUa': result.userAgent.isNotEmpty, 'hints': result.clientHints.length})}');
    return result;
  }

  final result = await showDialog<WebChallengeResult>(
    context: context,
    barrierDismissible: false,
    barrierColor: AppTokens.of(context).overlayScrimColor,
    builder: (dialogContext) => _WebChallengeDialog(sourceId: sourceId, initialUrl: initialUrl, allowedDomains: allowedDomains),
  );
  logs.info(
    'WebChallenge',
    result != null
        ? 'outcome=solved: ${formatLogFields({'sourceId': sourceId, 'cookieLen': result.cookie.length, 'hasUa': result.userAgent.isNotEmpty})}'
        : 'outcome=cancelled: sourceId=$sourceId',
  );
  return result;
}

WebChallengeResult _sanitizeChallengeResult(WebChallengeNavGuard navGuard, WebChallengeResult raw) {
  var safeCookie = navGuard.filterAndSanitizeCookieString(raw.cookie);
  var safeUa = navGuard.sanitizeUserAgent(raw.userAgent);
  final safeHints = WebChallengeNavGuard.sanitizeClientHints(raw.clientHints);
  try {
    if (safeCookie.isNotEmpty) safeCookie = sanitizeHttpHeaders({'Cookie': safeCookie})['Cookie'] ?? '';
    if (safeUa.isNotEmpty) safeUa = sanitizeHttpHeaders({'User-Agent': safeUa})['User-Agent'] ?? '';
  } on JsSecurityViolationException {
    safeCookie = '';
    safeUa = '';
  }
  return WebChallengeResult(
    cookie: safeCookie,
    userAgent: safeUa,
    clientHints: safeHints,
  );
}

class _WebChallengeDialog extends ConsumerStatefulWidget {
  const _WebChallengeDialog({
    required this.sourceId,
    required this.initialUrl,
    this.allowedDomains = const [],
  });

  final String sourceId;
  final String initialUrl;
  final List<String> allowedDomains;

  @override
  ConsumerState<_WebChallengeDialog> createState() =>
      _WebChallengeDialogState();
}

class _WebChallengeDialogState extends ConsumerState<_WebChallengeDialog> {
  final TextEditingController _cookieController = TextEditingController();
  late final WebChallengeNavGuard _navGuard = WebChallengeNavGuard(
    initialUrl: widget.initialUrl,
    allowedDomains: widget.allowedDomains,
  );
  late String _currentUrl = widget.initialUrl;
  late String _lastAllowedUrl = widget.initialUrl;

  WebViewController? _androidController;
  win_webview.WebviewController? _windowsController;
  StreamSubscription<String>? _windowsUrlSub;
  StreamSubscription<win_webview.LoadingState>? _windowsLoadingSub;

  bool _windowsInitializeStarted = false;
  bool _windowsReady = false;
  bool _loading = false;
  bool _submitting = false;
  bool _showManualInput = false;
  String? _errorMessage;

  bool get _liveMode => ref.read(liveNetworkModeProvider);
  bool get _useAndroidWebView =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android && _liveMode;
  bool get _useWindowsWebView =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows && _liveMode;

  @override
  void initState() {
    super.initState();
    final initialDecision = _navGuard.evaluateInitialUrl(widget.initialUrl);
    if (!initialDecision.allowed) {
      _showManualInput = true;
      _errorMessage = initialDecision.reason;
      ref.read(logsProvider.notifier).warn(
        'WebChallenge',
        sanitizeLogText('Blocked initial URL: ${initialDecision.reason}'),
      );
      return;
    }
    if (_useAndroidWebView) {
      _initAndroidWebView();
    } else if (_useWindowsWebView) {
      unawaited(_initWindowsWebView());
    } else {
      _showManualInput = true;
    }
  }

  void _initAndroidWebView() {
    _loading = true;
    final proxyConfig = ref.read(settingsProvider).networkProxyConfig;
    unawaited(
      ref.read(platformCapabilitiesBridgeProvider).syncWebViewProxy(
        mode: proxyConfig.mode.name,
        proxyUrl: proxyConfig.httpProxyUrl,
      ),
    );
    _androidController = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            final WebChallengeNavDecision decision = _navGuard.evaluateNavigation(request.url);
            if (!decision.allowed) {
              _recordBlockedNavigation(decision.reason);
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
          onPageStarted: (url) {
            if (!mounted) return;
            final WebChallengeNavDecision decision = _navGuard.evaluateNavigation(url);
            if (!decision.allowed) {
              _recordBlockedNavigation(decision.reason);
              return;
            }
            setState(() {
              if (url.isNotEmpty) { _currentUrl = url; _lastAllowedUrl = url; }
              _loading = true;
            });
          },
          onPageFinished: (url) {
            if (!mounted) return;
            unawaited(
              _androidController
                  ?.runJavaScript(kWebChallengePrefetchClientHintsScript)
                  .catchError((_) {}),
            );
            setState(() {
              if (url.isNotEmpty && _navGuard.isNavigationAllowed(url)) {
                _currentUrl = url; _lastAllowedUrl = url;
              }
              _loading = false;
            });
          },
          onWebResourceError: (error) {
            if (!mounted || error.isForMainFrame != true) return;
            final desc = error.description;
            final isTimeout = desc.toLowerCase().contains('timed out') || desc.toLowerCase().contains('timeout');
            ref.read(logsProvider.notifier).warn(
              'WebChallenge',
              '${isTimeout ? 'outcome=timeout' : 'pageError'}: ${formatLogFields({'sourceId': widget.sourceId, 'error': desc})}',
            );
            setState(() {
              _loading = false;
              _errorMessage = desc;
            });
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.initialUrl));
  }

  void _recordBlockedNavigation(String reason) {
    ref.read(logsProvider.notifier).warn(
      'WebChallenge',
      sanitizeLogText('Navigation blocked (${widget.sourceId}): $reason'),
    );
    if (mounted) {
      setState(() {
        _loading = false;
        _errorMessage = reason;
      });
    }
  }

  Future<void> _ensureWindowsEnvironment() async {
    final portableWebViewDir = await ensureAppCacheSubDir(
      ref.read(storagePathsProvider),
      'webview',
    );
    await WindowsWebViewEnvironmentManager.ensureInitialized(
      userDataPath: portableWebViewDir,
      proxyConfig: ref.read(settingsProvider).networkProxyConfig,
    );
  }

  Future<void> _initWindowsWebView() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _errorMessage = null;
    });
    try {
      await _ensureWindowsEnvironment();
      final controller = win_webview.WebviewController();
      _windowsController = controller;
      _windowsInitializeStarted = true;
      await controller.initialize();
      await controller.setPopupWindowPolicy(
        win_webview.WebviewPopupWindowPolicy.deny,
      );
      await controller.addScriptToExecuteOnDocumentCreated(
        _navGuard.buildWindowsNavGuardScript(),
      );
      if (!mounted) return;

      _windowsUrlSub = controller.url.listen((url) {
        final trimmed = url.trim();
        if (!mounted || trimmed.isEmpty) return;
        final decision = _navGuard.evaluateNavigation(trimmed);
        if (!decision.allowed) {
          _recordBlockedNavigation(decision.reason);
          unawaited(controller.stop());
          if (_navGuard.isNavigationAllowed(_lastAllowedUrl)) {
            unawaited(controller.loadUrl(_lastAllowedUrl));
          }
          return;
        }
        setState(() {
          _currentUrl = trimmed;
          _lastAllowedUrl = trimmed;
        });
      });
      _windowsLoadingSub = controller.loadingState.listen((state) {
        if (!mounted) return;
        if (state == win_webview.LoadingState.navigationCompleted) {
          unawaited(
            controller
                .executeScript(kWebChallengePrefetchClientHintsScript)
                .catchError((_) => null),
          );
        }
        setState(() => _loading = state == win_webview.LoadingState.loading);
      });

      await controller.loadUrl(widget.initialUrl);
      if (!mounted) return;
      setState(() {
        _windowsReady = true;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _windowsReady = false;
        _showManualInput = true;
        _errorMessage = '内置浏览器加载失败，可手动粘贴 Cookie 凭证：$e';
      });
    }
  }

  @override
  void dispose() {
    _cookieController.dispose();
    unawaited(_windowsUrlSub?.cancel());
    unawaited(_windowsLoadingSub?.cancel());
    if (_windowsInitializeStarted && _windowsController != null) {
      unawaited(_windowsController!.dispose());
    }
    super.dispose();
  }

  Future<void> _handleRefresh() async {
    if (_useAndroidWebView && _androidController != null) {
      setState(() => _loading = true);
      await _androidController!.reload();
    } else if (_useWindowsWebView &&
        _windowsController != null &&
        _windowsReady) {
      setState(() => _loading = true);
      await _windowsController!.reload();
    }
  }

  Future<void> _handleComplete() async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      final result = await _collectClearance();
      if (!mounted) return;
      ref.read(settingsProvider.notifier).saveSourceClearance(
        sourceId: widget.sourceId,
        cookie: result.cookie,
        userAgent: result.userAgent,
        clientHints: result.clientHints,
      );
      Navigator.of(context).pop(result);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<WebChallengeResult> _collectClearance() async {
    final manualCookie = _cookieController.text.trim();
    final cookies = <String>[];
    var resolvedUa = '';
    final clientHints = <String, String>{};
    final targetUrl =
        _currentUrl.trim().isNotEmpty ? _currentUrl.trim() : widget.initialUrl;
    final allowWebCookie = _navGuard.isCookieOriginAllowed(targetUrl);

    if (_useAndroidWebView && _androidController != null && allowWebCookie) {
      final bridge = ref.read(platformCapabilitiesBridgeProvider);
      final native = await bridge.readWebViewClearance(targetUrl);
      if (native.cookie.isNotEmpty) cookies.add(native.cookie);
      if (native.userAgent.isNotEmpty) resolvedUa = native.userAgent;

      try {
        await _androidController!.runJavaScript(kWebChallengePrefetchClientHintsScript);
        await Future<void>.delayed(const Duration(milliseconds: 60));
        final payload = decodeChallengeClearancePayload(
          await _androidController!.runJavaScriptReturningResult(
            kWebChallengeReadClearanceScript,
          ),
        );
        if (payload.cookie.isNotEmpty) cookies.add(payload.cookie);
        if (payload.userAgent.isNotEmpty) resolvedUa = payload.userAgent;
        clientHints.addAll(payload.clientHints);
      } catch (_) {}
    } else if (_useWindowsWebView &&
        _windowsController != null &&
        _windowsReady &&
        allowWebCookie) {
      final bridge = ref.read(platformCapabilitiesBridgeProvider);
      final native = await bridge.readWebViewClearance(
        targetUrl,
        userDataPath: WindowsWebViewEnvironmentManager.activeUserDataPath,
        additionalArguments:
            WindowsWebViewEnvironmentManager.activeAdditionalArguments,
      );
      if (native.cookie.isNotEmpty) cookies.add(native.cookie);
      if (native.userAgent.isNotEmpty) resolvedUa = native.userAgent;
      try {
        await _windowsController!.executeScript(kWebChallengePrefetchClientHintsScript);
        await Future<void>.delayed(const Duration(milliseconds: 60));
        final payload = decodeChallengeClearancePayload(
          await _windowsController!.executeScript(kWebChallengeReadClearanceScript),
        );
        if (payload.cookie.isNotEmpty) cookies.add(payload.cookie);
        if (payload.userAgent.isNotEmpty) resolvedUa = payload.userAgent;
        clientHints.addAll(payload.clientHints);
      } catch (_) {}
    }

    if (manualCookie.isNotEmpty) cookies.add(manualCookie);
    if (resolvedUa.isEmpty && manualCookie.isNotEmpty) {
      resolvedUa = kDefaultNetworkUserAgent;
    }
    return _sanitizeChallengeResult(
      _navGuard,
      WebChallengeResult(
        cookie: mergeChallengeCookies(cookies),
        userAgent: resolvedUa,
        clientHints: clientHints,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final size = MediaQuery.sizeOf(context);
    final availableHeight = math.max(
      260.0,
      size.height - MediaQuery.viewInsetsOf(context).bottom,
    );
    final isCompact = size.width < AppTokens.compactMaxWidth;
    final dialogWidth = isCompact
        ? math.max(240.0, size.width - tokens.lg * 2)
        : math.min(520.0, math.max(tokens.sheetMaxWidth, size.width * 0.68));
    final viewportHeight = isCompact
        ? (availableHeight * 0.34).clamp(180.0, 270.0)
        : (availableHeight * 0.46).clamp(240.0, 360.0);
    final canRefresh =
        !_submitting && (_useAndroidWebView || _useWindowsWebView);

    return ZakoDialogShell(
      title: '人机验证 · ${widget.sourceId}',
      maxWidth: dialogWidth,
      content: SizedBox(
        width: dialogWidth,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _currentUrl,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  SizedBox(width: tokens.xs),
                  ZakoIconButton(
                    icon: icons.refresh,
                    tooltip: '刷新页面',
                    tonal: true,
                    buttonSize: tokens.compactControlHeight,
                    iconSize: tokens.iconSm,
                    onPressed: canRefresh ? _handleRefresh : null,
                  ),
                  SizedBox(width: tokens.xs),
                  ZakoButton(
                    label: _showManualInput ? '网页视图' : '粘贴凭证',
                    icon: _showManualInput ? icons.globe : icons.edit,
                    variant: ZakoButtonVariant.tonal,
                    compact: true,
                    onPressed: () =>
                        setState(() => _showManualInput = !_showManualInput),
                  ),
                ],
              ),
              SizedBox(height: tokens.xs),
              if (_loading) ...[
                const ZakoProgressBar(),
                SizedBox(height: tokens.xs),
              ],
              if (_errorMessage != null && _errorMessage!.isNotEmpty) ...[
                Text(
                  _errorMessage!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.dangerColor,
                  ),
                ),
                SizedBox(height: tokens.xs),
              ],
              if (_showManualInput)
                Padding(
                  padding: EdgeInsets.only(bottom: tokens.sm),
                  child: ZakoTextField(
                    controller: _cookieController,
                    labelText: '会话 Cookie（可选手动粘贴）',
                    hintText: 'cf_clearance=...; __cf_bm=...',
                    textInputAction: TextInputAction.done,
                  ),
                ),
              ClipRRect(
                borderRadius: BorderRadius.circular(tokens.cardRadius),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: tokens.layer1SurfaceColor,
                    borderRadius: BorderRadius.circular(tokens.cardRadius),
                    border: Border.all(
                      color: tokens.borderColor,
                      width: tokens.borderWidth,
                    ),
                  ),
                  child: SizedBox(
                    height: viewportHeight,
                    child: _buildWebViewBody(tokens, icons, theme, colorScheme),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        ZakoButton(
          label: '取消验证',
          variant: ZakoButtonVariant.ghost,
          compact: true,
          onPressed: _submitting ? null : () => Navigator.of(context).pop(null),
        ),
        ZakoButton(
          label: '完成验证',
          icon: icons.check,
          variant: ZakoButtonVariant.filled,
          compact: true,
          onPressed: _submitting ? null : _handleComplete,
        ),
      ],
    );
  }

  Widget _buildWebViewBody(
    AppTokens tokens,
    AppIconSet icons,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    if (_useAndroidWebView && _androidController != null) {
      return WebViewWidget(controller: _androidController!);
    }
    if (_useWindowsWebView) {
      if (_windowsReady && _windowsController != null) {
        return win_webview.Webview(
          _windowsController!,
          permissionRequested: (_, _, _) =>
              win_webview.WebviewPermissionDecision.deny,
        );
      }
      return _buildPlaceholder(
        tokens,
        icons,
        theme,
        colorScheme,
        _errorMessage == null ? '正在准备内置浏览器…' : '内置浏览器不可用，请在上方粘贴凭证',
      );
    }
    return _buildPlaceholder(
      tokens,
      icons,
      theme,
      colorScheme,
      '当前处于离线/测试视图，可在上方手动粘贴 Cookie 后点击「完成验证」',
      subMessage: widget.initialUrl,
    );
  }

  Widget _buildPlaceholder(
    AppTokens tokens,
    AppIconSet icons,
    ThemeData theme,
    ColorScheme colorScheme,
    String message, {
    String? subMessage,
  }) {
    return Center(
      child: Padding(
        padding: EdgeInsets.all(tokens.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icons.globe,
              size: tokens.iconLargeAction,
              color: colorScheme.primary,
            ),
            SizedBox(height: tokens.sm),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            if (subMessage != null) ...[
              SizedBox(height: tokens.xs),
              Text(
                subMessage,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
