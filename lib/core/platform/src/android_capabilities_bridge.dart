part of 'platform_capabilities_bridge.dart';

/// Android native bridge communicating via `moe.zako.viewer/platform_capabilities`
/// and `permission_handler`.
class AndroidCapabilitiesBridge implements PlatformCapabilitiesBridge {
  AndroidCapabilitiesBridge({this.onDiagnostic});

  static const String _tag = 'AndroidCapabilities';
  static const MethodChannel _channel = MethodChannel(
    'moe.zako.viewer/platform_capabilities',
  );

  final PlatformDiagnosticLogger? onDiagnostic;

  @override
  bool get supportsThemeColorCustomization => true;
  @override
  bool get supportsDynamicLauncherIcon => true;
  @override
  List<String> get supportedHwDecModes => kAndroidHwDecModes;
  @override
  List<String> get supportedPlayerEngines => kAndroidPlayerEngines;
  @override
  bool get usesDesktopMouseWheelControls => false;
  @override
  bool get supportsSystemShareSheet => true;

  @override
  List<String> candidateDownloadDirectories(AppStoragePaths paths) =>
      _dedupeCleanPaths([
        if (paths.defaultDownloadsDir.isNotEmpty) paths.defaultDownloadsDir,
        if (paths.cacheDir.isNotEmpty) '${paths.cacheDir}/downloads',
        if (paths.rootDir.isNotEmpty) '${paths.rootDir}/downloads',
        '/storage/emulated/0/Download/ZakoViewer',
      ], posix: true);

  @override
  Future<List<String>> listBrowsableRoots(AppStoragePaths paths) async =>
      _dedupeCleanPaths([
        '/storage/emulated/0',
        '/storage/emulated/0/Download',
        if (paths.defaultDownloadsDir.isNotEmpty) paths.defaultDownloadsDir,
      ], posix: true);

  void _log(PlatformDiagnosticLevel level, String msg) =>
      onDiagnostic?.call(level, _tag, msg);

  @override
  Future<List<ExternalPlayerApp>> queryExternalPlayers() async {
    final players = <ExternalPlayerApp>[kPresetExternalPlayers.first];
    try {
      final raw = await _channel.invokeListMethod<dynamic>('getVideoPlayers');
      if (raw != null) {
        final seen = <String>{'system_default'};
        for (final item in raw) {
          if (item is Map) {
            final name = (item['name'] ?? '').toString().trim();
            final id = (item['id'] ?? '').toString().trim();
            if (name.isNotEmpty && id.isNotEmpty && seen.add(id)) {
              players.add(ExternalPlayerApp(name: name, id: id));
            }
          }
        }
      }
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'getVideoPlayers failed: ${e.message}');
    } on MissingPluginException {
      return kPresetExternalPlayers;
    }
    return players;
  }

  @override
  Future<bool> launchExternalPlayer({
    required String urlOrPath,
    String? playerId,
    String? title,
    Map<String, String> headers = const {},
  }) async {
    final target = urlOrPath.trim();
    if (target.isEmpty) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('openExternalPlayer', {
        'url': target,
        'packageName':
            (playerId == null || playerId == 'system_default') ? null : playerId,
        'title': title,
        'headers': headers,
      });
      return ok ?? false;
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'openExternalPlayer failed: ${e.message}');
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> syncLauncherIcon({
    String iconStyle = 'color',
    required bool followTheme,
    required int? seedColorArgb,
  }) async {
    final preset =
        resolveLauncherIconPreset(followTheme, seedColorArgb, iconStyle: iconStyle);
    try {
      await _channel.invokeMethod<void>('applyLauncherIcon', {'preset': preset});
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'applyLauncherIcon failed: ${e.message}');
    } on MissingPluginException {
      // Ignore in test environments.
    }
  }

  @override
  Future<PublicExportResult?> exportPublicFileDetailed({
    required String fileName,
    String? sourcePath,
    List<int>? bytes,
    String subDir = 'ZakoViewer',
    String mimeType = 'application/octet-stream',
  }) async {
    final normalizedSub = subDir.trim().toLowerCase() == 'logs'
        ? 'ZakoViewer/Logs'
        : (subDir.trim().startsWith('ZakoViewer')
            ? subDir.trim()
            : 'ZakoViewer/${subDir.trim()}');
    final safeName = path.basename(fileName);
    try {
      final raw = await _channel.invokeMethod<dynamic>('exportPublicFile', {
        'fileName': safeName,
        'sourcePath': sourcePath,
        'bytes': bytes != null ? Uint8List.fromList(bytes) : null,
        'subDir': normalizedSub,
        'mimeType': mimeType,
      });
      if (raw is Map) {
        final displayPath = (raw['displayPath'] ?? '').toString().trim();
        final shareUri = (raw['shareUri'] ?? '').toString().trim();
        final name = (raw['fileName'] ?? safeName).toString().trim();
        if (displayPath.isNotEmpty || shareUri.isNotEmpty) {
          return PublicExportResult(
            displayPath: displayPath.isNotEmpty ? displayPath : shareUri,
            shareTarget: shareUri.isNotEmpty ? shareUri : displayPath,
            fileName: name.isNotEmpty ? name : safeName,
          );
        }
      } else if (raw is String && raw.trim().isNotEmpty) {
        final trimmed = raw.trim();
        final fallbackDisplay = trimmed.startsWith('content://')
            ? '/storage/emulated/0/Download/$normalizedSub/$safeName'
            : trimmed;
        return PublicExportResult(
          displayPath: fallbackDisplay,
          shareTarget: trimmed,
          fileName: safeName,
        );
      }
      return null;
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'exportPublicFile failed: ${e.message}');
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<String?> exportPublicFile({
    required String fileName,
    String? sourcePath,
    List<int>? bytes,
    String subDir = 'ZakoViewer',
    String mimeType = 'application/octet-stream',
  }) async =>
      (await exportPublicFileDetailed(
        fileName: fileName,
        sourcePath: sourcePath,
        bytes: bytes,
        subDir: subDir,
        mimeType: mimeType,
      ))
          ?.displayPath;

  @override
  Future<bool> shareExportedFile({
    required String shareTarget,
    required String mimeType,
    required String title,
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>('shareExportedFile', {
        'shareTarget': shareTarget,
        'mimeType': mimeType,
        'title': title,
      });
      return ok ?? false;
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'shareExportedFile failed: ${e.message}');
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> setKeepScreenOn(bool enabled) async {
    try {
      await _channel.invokeMethod<bool>('setKeepScreenOn', {
        'enabled': enabled,
      });
    } on PlatformException {
      // Ignore on unsupported devices.
    } on MissingPluginException {
      // Ignore in test environments.
    }
  }

  @override
  Future<bool> checkStoragePermission() async {
    try {
      final nativeGranted =
          await _channel.invokeMethod<bool>('hasStoragePermission');
      if (nativeGranted != null) return nativeGranted;
    } on PlatformException {
      // Fallback to permission_handler below.
    } on MissingPluginException {
      return true;
    }
    return await Permission.storage.isGranted ||
        await Permission.manageExternalStorage.isGranted;
  }

  @override
  Future<bool> requestStoragePermission() async {
    if (await checkStoragePermission()) return true;
    try {
      final storageStatus = await Permission.storage.request();
      if (storageStatus.isGranted) return true;
      final manageStatus = await Permission.manageExternalStorage.request();
      if (manageStatus.isGranted) return true;
      if (manageStatus.isPermanentlyDenied || manageStatus.isDenied) {
        await _channel.invokeMethod<void>('openManageStorageSettings');
      }
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'requestStoragePermission failed: ${e.message}');
    } on MissingPluginException {
      return false;
    }
    return checkStoragePermission();
  }

  @override
  Future<({String cookie, String userAgent})> readWebViewClearance(
    String url, {
    String? userDataPath,
    String? additionalArguments,
  }) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return (cookie: '', userAgent: '');
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'getWebViewClearance',
        {'url': trimmed},
      );
      final cookie = (raw?['cookie'] ?? '').toString().trim();
      final userAgent = (raw?['userAgent'] ?? '').toString().trim();
      return (cookie: cookie, userAgent: userAgent);
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'getWebViewClearance failed: ${e.message}');
      return (cookie: '', userAgent: '');
    } on MissingPluginException {
      return (cookie: '', userAgent: '');
    }
  }

  @override
  Future<bool> clearWebViewCookies(
    List<String> domains, {
    String? userDataPath,
    String? additionalArguments,
  }) async {
    final cleaned = [
      for (final domain in domains)
        if (domain.trim().isNotEmpty) domain.trim().toLowerCase(),
    ];
    if (cleaned.isEmpty) return true;
    try {
      final ok = await _channel.invokeMethod<bool>('clearWebViewCookies', {
        'domains': cleaned,
      });
      return ok ?? false;
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'clearWebViewCookies failed: ${e.message}');
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<String> resolveSystemHttpProxy() async {
    try {
      final raw = await _channel.invokeMethod<String>('getSystemHttpProxy');
      return raw?.trim() ?? '';
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'getSystemHttpProxy failed: ${e.message}');
      return '';
    } on MissingPluginException {
      return '';
    }
  }

  @override
  Future<bool> syncWebViewProxy({
    required String mode,
    String proxyUrl = '',
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'syncWebViewProxy',
        {'mode': mode, 'proxyUrl': proxyUrl},
      );
      return raw?['applied'] == true;
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'syncWebViewProxy failed: ${e.message}');
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> openExternalUrl(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return false;
    }
    try {
      final ok = await _channel.invokeMethod<bool>('openExternalUrl', {
        'url': uri.toString(),
      });
      return ok ?? false;
    } on PlatformException catch (e) {
      _log(PlatformDiagnosticLevel.warn, 'openExternalUrl failed: ${e.message}');
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @visibleForTesting
  static String resolveLauncherIconPreset(
    bool followTheme,
    int? seedColorArgb, {
    String? iconStyle,
  }) {
    if (iconStyle != null && iconStyle != 'monet_line') return 'default';
    if (iconStyle == null && !followTheme) return 'default';
    if (!followTheme) return 'monet';
    if (seedColorArgb == null) return 'monet';
    final hsv = HSVColor.fromColor(Color(seedColorArgb));
    if (hsv.saturation < 0.12) return 'monet';
    final hue = hsv.hue;
    if (hue < 20.0 || hue >= 352.0) return 'red';
    if (hue < 94.0) return 'yellow';
    if (hue < 169.0) return 'green';
    if (hue < 198.0) return 'teal';
    if (hue < 239.0) return 'blue';
    if (hue < 304.0) return 'purple';
    return 'pink';
  }
}
