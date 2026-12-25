part of 'web_challenge_dialog.dart';

/// WebView viewport body and placeholder rendering for
/// `_WebChallengeDialogState`; navigation guarding and clearance
/// collection stay in the dialog state itself.
extension _WebChallengeViewportBody on _WebChallengeDialogState {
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
