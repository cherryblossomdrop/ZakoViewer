part of 'web_challenge_dialog.dart';

/// WebView viewport body, placeholder rendering, and native-cookie
/// retry for `_WebChallengeDialogState`; navigation guarding and the
/// clearance collection flow stay in the dialog state itself.
extension _WebChallengeViewportBody on _WebChallengeDialogState {
  /// Reads native WebView cookies, retrying briefly while no
  /// `cf_clearance` has landed yet: the native cookie store can lag
  /// behind the page finishing verification. Bounded (2 extra reads,
  /// ~350ms apart) and abandoned as soon as the dialog is gone, so
  /// cancelling is never blocked by the wait.
  Future<({String cookie, String userAgent})> _readNativeClearanceWithRetry(
    Future<({String cookie, String userAgent})> Function() read,
  ) async {
    var best = await read();
    for (var attempt = 0;
        attempt < 2 &&
            mounted &&
            !challengeCookieHasClearance(best.cookie);
        attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 350));
      if (!mounted) break;
      final next = await read();
      best = (
        cookie: mergeChallengeCookies([best.cookie, next.cookie]),
        userAgent: next.userAgent.isNotEmpty ? next.userAgent : best.userAgent,
      );
    }
    return best;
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
