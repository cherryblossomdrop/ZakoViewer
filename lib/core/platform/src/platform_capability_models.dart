import 'package:flutter/foundation.dart';

/// Lightweight diagnostic severity emitted by platform bridges without
/// depending on upper logging modules.
enum PlatformDiagnosticLevel {
  debug('DEBUG'),
  info('INFO'),
  warn('WARN'),
  error('ERROR');

  const PlatformDiagnosticLevel(this.label);

  final String label;
}

typedef PlatformDiagnosticLogger =
    void Function(PlatformDiagnosticLevel level, String tag, String message);

const List<String> kAndroidHwDecModes = <String>[
  'auto-safe',
  'mediacodec',
  'mediacodec-copy',
  'no (软解)',
];

const List<String> kWindowsHwDecModes = <String>[
  'auto-safe',
  'd3d11va',
  'd3d11va-copy',
  'no (软解)',
];

/// Normalizes [mode] to an entry in [supported], falling back safely.
String normalizeHwDecForPlatform(String mode, List<String> supported) =>
    supported.contains(mode)
    ? mode
    : (supported.isNotEmpty ? supported.first : 'auto-safe');

const String kLibmpvPlayerEngine = 'libmpv (推荐)';
const String kSystemPlayerEngine = '系统内核 (省电)';

const List<String> kAndroidPlayerEngines = <String>[
  kLibmpvPlayerEngine,
  kSystemPlayerEngine,
];

const List<String> kWindowsPlayerEngines = <String>[
  kLibmpvPlayerEngine,
];

/// Returns `true` when [engine] refers to the platform system playback kernel.
bool isSystemPlayerEngine(String engine) {
  final trimmed = engine.trim();
  return trimmed == kSystemPlayerEngine ||
      trimmed == '系统播放器' ||
      trimmed.contains('系统内核');
}

/// Normalizes [engine] to an entry in [supported], falling back safely.
String normalizePlayerEngineForPlatform(String engine, List<String> supported) {
  if (supported.contains(engine)) return engine;
  if (isSystemPlayerEngine(engine) && supported.contains(kSystemPlayerEngine)) {
    return kSystemPlayerEngine;
  }
  return supported.isNotEmpty ? supported.first : kLibmpvPlayerEngine;
}

/// Installed or preset external video player descriptor.
@immutable
class ExternalPlayerApp {
  const ExternalPlayerApp({required this.name, required this.id});

  final String name;
  final String id;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ExternalPlayerApp && name == other.name && id == other.id;

  @override
  int get hashCode => Object.hash(name, id);
}

const List<ExternalPlayerApp> kPresetExternalPlayers = [
  ExternalPlayerApp(name: '系统默认', id: 'system_default'),
  ExternalPlayerApp(name: 'MPV-Android', id: 'is.xyz.mpv'),
  ExternalPlayerApp(name: 'VLC', id: 'org.videolan.vlc'),
  ExternalPlayerApp(name: 'MX Player', id: 'com.mxtech.videoplayer.ad'),
];

/// Result of exporting a file to user-accessible public or portable directory.
@immutable
class PublicExportResult {
  const PublicExportResult({
    required this.displayPath,
    required this.shareTarget,
    required this.fileName,
  });

  /// Human-readable file path (never a raw `content://` URI).
  final String displayPath;

  /// Shareable URI (`content://` on Android) or absolute file path on desktop.
  final String shareTarget;

  final String fileName;
}
