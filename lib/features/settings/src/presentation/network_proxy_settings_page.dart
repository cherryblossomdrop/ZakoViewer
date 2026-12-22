import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/platform/platform_api.dart';
import 'package:zako_viewer/core/theme/theme_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';
import '../../../../shared/widgets/zako_button.dart';
import '../../../../shared/widgets/zako_text_field.dart';
import '../../../../shared/widgets/zako_toast.dart';
import 'settings_tile_widgets.dart';

/// Unified outbound HTTP/HTTPS proxy configuration page shared across plugin
/// network requests, cover cache, downloads, stream proxy, `libmpv`, and WebView.
class NetworkProxySettingsPage extends ConsumerStatefulWidget {
  const NetworkProxySettingsPage({super.key});

  @override
  ConsumerState<NetworkProxySettingsPage> createState() =>
      _NetworkProxySettingsPageState();
}

class _NetworkProxySettingsPageState
    extends ConsumerState<NetworkProxySettingsPage> {
  late final TextEditingController _addressController;
  late final TextEditingController _usernameController;
  late final TextEditingController _passwordController;

  late NetworkProxyMode _selectedMode;
  String? _validationError;
  String _detectedSystemProxy = '';
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final initial = ref.read(settingsProvider).networkProxyConfig;
    _selectedMode = initial.mode;
    _addressController = TextEditingController(text: initial.hostPort);
    _usernameController = TextEditingController(text: initial.username);
    _passwordController = TextEditingController(text: initial.password);
    unawaited(_refreshSystemProxyHint());
  }

  @override
  void dispose() {
    _addressController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _refreshSystemProxyHint() async {
    final detected = await ref
        .read(platformCapabilitiesBridgeProvider)
        .resolveSystemHttpProxy();
    if (!mounted) return;
    if (detected.isNotEmpty) {
      NetworkProxyRuntime.setPlatformSystemProxy(detected);
    }
    setState(() => _detectedSystemProxy = detected);
  }

  Future<void> _applyMode(NetworkProxyMode mode) async {
    setState(() {
      _selectedMode = mode;
      _validationError = null;
    });
    if (mode == NetworkProxyMode.direct || mode == NetworkProxyMode.system) {
      final next = mode == NetworkProxyMode.direct
          ? const NetworkProxyConfig.direct()
          : const NetworkProxyConfig.system();
      await _persistConfig(next);
      if (mode == NetworkProxyMode.system) {
        await _refreshSystemProxyHint();
      }
    }
  }

  Future<void> _handleSaveCustom() async {
    final parsed = NetworkProxyConfig.parseCustomProxyAddress(
      _addressController.text,
      username: _usernameController.text,
      password: _passwordController.text,
    );
    if (parsed.config == null) {
      setState(() => _validationError = parsed.error);
      return;
    }
    setState(() => _validationError = null);
    final saved = parsed.config!;
    await _persistConfig(saved);
    if (!mounted) return;
    _addressController.text = saved.hostPort;
    _usernameController.text = saved.username;
    _passwordController.text = saved.password;
  }

  Future<void> _handleResetDirect() async {
    setState(() {
      _selectedMode = NetworkProxyMode.direct;
      _validationError = null;
    });
    await _persistConfig(const NetworkProxyConfig.direct());
  }

  Future<void> _persistConfig(NetworkProxyConfig config) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref.read(settingsProvider.notifier).setNetworkProxyConfig(config);
      if (!mounted) return;
      final needRestart =
          defaultTargetPlatform == TargetPlatform.windows &&
          WindowsWebViewEnvironmentManager.requiresRestartForProxy(config);
      ZakoToast.show(
        context,
        needRestart
            ? '代理已生效；内置浏览器重启后同步'
            : '已切换为：${config.redactedSummary}',
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final icons = AppIcons.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final activeConfig = ref.watch(
      settingsProvider.select((s) => s.networkProxyConfig),
    );
    final showRestartBanner =
        defaultTargetPlatform == TargetPlatform.windows &&
        WindowsWebViewEnvironmentManager.requiresRestartForProxy(activeConfig);

    final modeOptions = [
      for (final mode in NetworkProxyMode.values)
        SettingsChoiceOption<NetworkProxyMode>(
          value: mode,
          label: mode.displayName,
          buttonLabel: mode.pillLabel,
          subtitle: switch (mode) {
            NetworkProxyMode.direct => '直接连接网络，兼容 TUN 虚拟网卡',
            NetworkProxyMode.system =>
              _detectedSystemProxy.isNotEmpty
                  ? '当前检测到：$_detectedSystemProxy'
                  : '自动读取环境变量或系统 HTTP 代理',
            NetworkProxyMode.custom => '统一转发插件、封面、下载、播放与 WebView',
          },
        ),
    ];

    final customCount = _selectedMode == NetworkProxyMode.custom ? 2 : 1;

    return SettingsPageScaffold(
      title: '网络代理',
      children: [
        SettingsGroupColumn(
          title: '路由模式',
          children: [
            SettingsOptionSelectorTile<NetworkProxyMode>(
              title: '代理模式',
              subtitle: '当前生效：${activeConfig.redactedSummary}（回环流量始终直连）',
              borderRadius: segmentedSettingsRadius(tokens, 0, customCount),
              selectedValue: _selectedMode,
              options: modeOptions,
              onSelected: (mode) => unawaited(_applyMode(mode)),
            ),
            if (_selectedMode == NetworkProxyMode.custom)
              SettingsSegmentedCard(
                borderRadius: segmentedSettingsRadius(tokens, 1, customCount),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ZakoTextField(
                      controller: _addressController,
                      labelText: 'HTTP / HTTPS 代理地址',
                      hintText: '127.0.0.1:7890 或 http://host:port',
                      textInputAction: TextInputAction.next,
                      onChanged: (_) {
                        if (_validationError != null) {
                          setState(() => _validationError = null);
                        }
                      },
                    ),
                    SizedBox(height: tokens.sm),
                    Row(
                      children: [
                        Expanded(
                          child: ZakoTextField(
                            controller: _usernameController,
                            labelText: '用户名（可选）',
                            hintText: '留空表示无认证',
                            textInputAction: TextInputAction.next,
                          ),
                        ),
                        SizedBox(width: tokens.sm),
                        Expanded(
                          child: ZakoTextField(
                            controller: _passwordController,
                            labelText: '密码（可选）',
                            hintText: '仅本地安全保存',
                            obscureText: true,
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) => unawaited(_handleSaveCustom()),
                          ),
                        ),
                      ],
                    ),
                    if (_validationError != null) ...[
                      SizedBox(height: tokens.xs),
                      Text(
                        _validationError!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: tokens.dangerColor,
                        ),
                      ),
                    ],
                    SizedBox(height: tokens.md),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        ZakoButton(
                          label: '恢复直连',
                          variant: ZakoButtonVariant.outlined,
                          compact: true,
                          onPressed: _saving
                              ? null
                              : () => unawaited(_handleResetDirect()),
                        ),
                        SizedBox(width: tokens.sm),
                        ZakoButton(
                          label: '保存配置',
                          icon: icons.check,
                          variant: ZakoButtonVariant.filled,
                          compact: true,
                          onPressed: _saving
                              ? null
                              : () => unawaited(_handleSaveCustom()),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
        SettingsGroupColumn(
          title: '路由说明',
          children: [
            SettingsSegmentedCard(
              borderRadius: segmentedSettingsRadius(tokens, 0, 1),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    showRestartBanner ? icons.warning : icons.info,
                    size: tokens.iconMd,
                    color: showRestartBanner
                        ? tokens.logWarnColor
                        : colorScheme.primary,
                  ),
                  SizedBox(width: tokens.md),
                  Expanded(
                    child: Text(
                      showRestartBanner
                          ? 'HTTP、下载、封面缓存与播放器已立即应用新代理；Windows 内置浏览器环境已创建，重启应用后将同步新代理参数。'
                          : '统一路由覆盖插件请求、封面缓存、多线程下载、流媒体代理、播放器直连与内置浏览器；本机回环流量始终直连，目标地址仍强制校验 SSRF 防线。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}
