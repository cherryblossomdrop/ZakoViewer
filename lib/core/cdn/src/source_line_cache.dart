import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/data/models/models_api.dart';
import 'cdn_smart_router.dart';

/// Resolves the canonical data source ID for [video] or falls back to [fallbackActiveSourceId].
String resolveVideoSourceId(
  VideoItem? video, {
  String? videoId,
  required String fallbackActiveSourceId,
}) {
  final explicit = video?.sourceId.trim() ?? '';
  if (explicit.isNotEmpty) return explicit;
  return fallbackActiveSourceId.trim();
}

/// Collects unique valid HTTP stream URLs prioritizing `videoLines`, falling
/// back to `mp4Lines` only when `videoLines` is empty.
List<String> collectCandidateStreamUrls(
  VideoItem? video, {
  bool allowLoopbackForTest = false,
}) {
  if (video == null) return const [];
  final sourceLines = video.videoLines.isNotEmpty
      ? video.videoLines
      : video.mp4Lines;
  final seen = <String>{};
  final result = <String>[];
  for (final raw in sourceLines) {
    if (result.length >= CdnSmartRouter.maxCandidateNodes) break;
    final trimmed = raw.trim();
    try {
      final safeUri = JsNetworkGuard.validateDownstreamUrl(
        trimmed,
        allowLoopbackForTest: allowLoopbackForTest,
      ).toString();
      if (seen.add(safeUri)) result.add(safeUri);
    } on JsSecurityViolationException {
      // Drop unsafe/private URLs at collector boundary.
    }
  }
  return result;
}

/// Collects unique named stream lines preserving `VideoStreamLine` metadata.
List<VideoStreamLine> collectCandidateStreamLines(
  VideoItem? video, {
  bool allowLoopbackForTest = false,
}) {
  if (video == null) return const [];
  if (video.namedLines.isNotEmpty) {
    final seen = <String>{};
    final lines = <VideoStreamLine>[];
    for (final line in video.namedLines) {
      if (lines.length >= CdnSmartRouter.maxCandidateNodes) break;
      final trimmedUrl = line.url.trim();
      try {
        final safeUri = JsNetworkGuard.validateDownstreamUrl(
          trimmedUrl,
          allowLoopbackForTest: allowLoopbackForTest,
        ).toString();
        if (seen.add(safeUri)) {
          final cleanName = line.name.trim().isNotEmpty
              ? line.name.trim()
              : '线路 ${lines.length + 1}';
          Map<String, String> cleanHeaders = const {};
          if (line.headers.isNotEmpty) {
            try {
              cleanHeaders = sanitizeHttpHeaders(line.headers);
            } on JsSecurityViolationException {
              cleanHeaders = const {};
            }
          }
          lines.add(VideoStreamLine(
            name: cleanName,
            url: safeUri,
            headers: cleanHeaders,
            isEmbed: line.isEmbed,
          ));
        }
      } on JsSecurityViolationException {
        // Drop unsafe/private URLs at collector boundary.
      }
    }
    if (lines.isNotEmpty) return lines;
  }

  final urls = collectCandidateStreamUrls(
    video,
    allowLoopbackForTest: allowLoopbackForTest,
  );
  return [
    for (var i = 0; i < urls.length; i++)
      VideoStreamLine(
        name: '线路 ${i + 1}',
        url: urls[i],
      ),
  ];
}

/// Persistence contract for per-source CDN stream line lists.
abstract interface class SourceLineCacheStore {
  Map<String, List<String>> get current;

  Future<Map<String, List<String>>> load();

  Future<void> save(Map<String, List<String>> linesBySource);

  Future<void> clear();
}

/// Ephemeral in-memory store used as the default test-safe provider value.
class InMemorySourceLineCacheStore implements SourceLineCacheStore {
  InMemorySourceLineCacheStore([
    Map<String, List<String>> initial = const {},
  ]) : _current = _freezeMap(initial);

  Map<String, List<String>> _current;

  @override
  Map<String, List<String>> get current => _current;

  @override
  Future<Map<String, List<String>>> load() async => _current;

  @override
  Future<void> save(Map<String, List<String>> linesBySource) async {
    _current = _freezeMap(linesBySource);
  }

  @override
  Future<void> clear() async {
    _current = const {};
  }
}

/// JSON file-backed per-source CDN line cache stored under `<configDir>/source_lines.json`
/// (with one-time migration from legacy `<legacyCacheDir>/source_lines.json`).
class FileSourceLineCacheStore implements SourceLineCacheStore {
  FileSourceLineCacheStore({
    String? configDir,
    String cacheDir = '',
    this.legacyCacheDir = '',
    this.fileName = 'source_lines.json',
    this.onDiagnostic,
  }) : storageDir = (configDir != null && configDir.trim().isNotEmpty)
           ? configDir
           : cacheDir;

  final String storageDir;
  final String legacyCacheDir;
  final String fileName;
  final void Function(ZakoLogLevel level, String tag, String message)?
      onDiagnostic;

  Map<String, List<String>> _current = const {};
  Future<void> _writeChain = Future<void>.value();

  String get filePath => path.join(storageDir, fileName);

  @override
  Map<String, List<String>> get current => _current;

  @override
  Future<Map<String, List<String>>> load() async {
    if (storageDir.trim().isEmpty) return _current;
    final primaryFile = File(filePath);
    final hasPrimary = await primaryFile.exists();
    File? sourceFile = hasPrimary ? primaryFile : null;
    var migratedFromLegacy = false;

    if (sourceFile == null &&
        legacyCacheDir.trim().isNotEmpty &&
        legacyCacheDir != storageDir) {
      final legacyFile = File(path.join(legacyCacheDir, fileName));
      if (await legacyFile.exists()) {
        sourceFile = legacyFile;
        migratedFromLegacy = true;
      }
    }
    if (sourceFile == null) return _current;

    try {
      final raw = await sourceFile.readAsString();
      if (raw.trim().isEmpty) return _current;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return _current;
      final parsed = <String, List<String>>{};
      for (final entry in decoded.entries) {
        if (entry.key is! String || entry.value is! List) continue;
        final sourceId = (entry.key as String).trim();
        if (sourceId.isEmpty) continue;
        final lines = _cleanLineNames(
          (entry.value as List).whereType<String>(),
          sourceId: sourceId,
        );
        if (lines.isNotEmpty) {
          parsed[sourceId] = lines;
        }
      }
      _current = Map.unmodifiable(parsed);
      if (migratedFromLegacy && _current.isNotEmpty) {
        await _writeToDisk(_current);
        try {
          await sourceFile.delete();
        } on IOException {
          // Ignore legacy cleanup errors.
        }
      }
    } on IOException catch (e) {
      onDiagnostic?.call(
        ZakoLogLevel.warn,
        'SourceLineCache',
        'Failed loading source lines cache: $e',
      );
    } on FormatException catch (e) {
      onDiagnostic?.call(
        ZakoLogLevel.warn,
        'SourceLineCache',
        'Corrupted source lines cache ignored: $e',
      );
    }
    return _current;
  }

  @override
  Future<void> save(Map<String, List<String>> linesBySource) {
    _current = _freezeMap(linesBySource);
    return _enqueue(() => _writeToDisk(_current));
  }

  @override
  Future<void> clear() {
    _current = const {};
    return _enqueue(_deleteOnDisk);
  }

  Future<void> _enqueue(Future<void> Function() task) {
    _writeChain = _writeChain.then((_) => task());
    return _writeChain;
  }

  Future<void> _writeToDisk(Map<String, List<String>> snapshot) async {
    if (storageDir.trim().isEmpty) return;
    final dir = Directory(storageDir);
    final target = File(filePath);
    final tmp = File('$filePath.tmp');
    final encoded = const JsonEncoder.withIndent('  ').convert(snapshot);
    try {
      if (!await dir.exists()) await dir.create(recursive: true);
      await tmp.writeAsString(encoded, flush: true);
      try {
        await tmp.rename(target.path);
      } on FileSystemException {
        await target.writeAsString(encoded, flush: true);
        if (await tmp.exists()) await tmp.delete();
      }
    } on IOException catch (e) {
      onDiagnostic?.call(
        ZakoLogLevel.warn,
        'SourceLineCache',
        'Failed persisting source lines cache: $e',
      );
    }
  }

  Future<void> _deleteOnDisk() async {
    if (storageDir.trim().isEmpty) return;
    try {
      final target = File(filePath);
      if (await target.exists()) await target.delete();
      final tmp = File('$filePath.tmp');
      if (await tmp.exists()) await tmp.delete();
    } on IOException {
      // Ignore cleanup errors.
    }
  }
}

final sourceLineCacheStoreProvider = Provider<SourceLineCacheStore>(
  (ref) => InMemorySourceLineCacheStore(),
);

/// Per-source cached CDN line names (`sourceId -> [lineNames]`), backed by [SourceLineCacheStore].
class SourceLineCacheNotifier extends Notifier<Map<String, List<String>>> {
  @override
  Map<String, List<String>> build() {
    return ref.watch(sourceLineCacheStoreProvider).current;
  }

  void recordLines(String sourceId, Iterable<String> rawNames) {
    final normalizedId = sourceId.trim();
    if (normalizedId.isEmpty) return;
    final incoming = _cleanLineNames(rawNames, sourceId: normalizedId);
    if (incoming.isEmpty) return;

    final existing = state[normalizedId] ?? const <String>[];
    final hasNonPlaceholderIncoming =
        incoming.any((n) => !RegExp(r'^线路\s*\d+$').hasMatch(n));
    final existingOnlyPlaceholder = existing.isNotEmpty &&
        existing.every((n) => RegExp(r'^线路\s*\d+$').hasMatch(n));

    final List<String> merged;
    if (existing.isEmpty ||
        (hasNonPlaceholderIncoming && existingOnlyPlaceholder)) {
      merged = incoming;
    } else {
      final seen = <String>{...existing};
      merged = List<String>.unmodifiable([
        ...existing,
        for (final name in incoming)
          if (seen.add(name)) name,
      ]);
    }

    if (listEquals(existing, merged)) return;
    final next = Map<String, List<String>>.from(state)
      ..[normalizedId] = merged;
    state = Map.unmodifiable(next);
    unawaited(ref.read(sourceLineCacheStoreProvider).save(state));
  }

  Future<void> clearSource(String sourceId) async {
    final normalizedId = sourceId.trim();
    if (normalizedId.isEmpty || !state.containsKey(normalizedId)) return;
    final next = Map<String, List<String>>.from(state)..remove(normalizedId);
    state = Map.unmodifiable(next);
    await ref.read(sourceLineCacheStoreProvider).save(state);
  }

  Future<void> clearAll() async {
    state = const {};
    await ref.read(sourceLineCacheStoreProvider).clear();
  }
}

final sourceLineCacheProvider =
    NotifierProvider<SourceLineCacheNotifier, Map<String, List<String>>>(
      SourceLineCacheNotifier.new,
    );

/// Tracks which `sourceId`s are currently fetching initial lines on cache miss.
class FetchingSourceLinesNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  void setFetching(String sourceId, bool active) {
    final normalized = sourceId.trim();
    if (normalized.isEmpty) return;
    final next = Set<String>.of(state);
    final changed = active ? next.add(normalized) : next.remove(normalized);
    if (changed) {
      state = Set<String>.unmodifiable(next);
    }
  }
}

final fetchingSourceLinesProvider =
    NotifierProvider<FetchingSourceLinesNotifier, Set<String>>(
      FetchingSourceLinesNotifier.new,
    );

/// Per-source CDN line dropdown labels resolved from cached lines for [sourceId].
final _sourceLinesForProvider = Provider.family<List<String>, String>((ref, sourceId) {
  final normalized = sourceId.trim();
  if (normalized.isEmpty) return const [];
  final cached = ref.watch(sourceLineCacheProvider.select((m) => m[normalized]));
  if (cached != null && cached.isNotEmpty) return cached;
  final preferred = ref.watch(
    settingsProvider.select((s) => s.preferredNodeForSource(normalized)),
  );
  if (preferred.isNotEmpty) {
    return List<String>.unmodifiable([preferred]);
  }
  return const [];
});

/// Dynamically builds CDN line dropdown labels for the currently active data source.
final dynamicCdnLineOptionsProvider = Provider<List<String>>((ref) {
  final activeSource = ref.watch(settingsProvider.select((s) => s.activeSourceId));
  return ref.watch(_sourceLinesForProvider(activeSource));
});

List<String> _cleanLineNames(
  Iterable<String> rawNames, {
  String sourceId = '',
}) {
  final seen = <String>{};
  final cleaned = <String>[];
  for (final raw in rawNames) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || isLegacyRegionCdnName(trimmed)) continue;
    if (seen.add(trimmed)) {
      cleaned.add(trimmed);
    }
  }
  return List<String>.unmodifiable(cleaned);
}

Map<String, List<String>> _freezeMap(Map<String, List<String>> raw) {
  final result = <String, List<String>>{};
  for (final entry in raw.entries) {
    final key = entry.key.trim();
    if (key.isEmpty) continue;
    final lines = _cleanLineNames(entry.value, sourceId: key);
    if (lines.isNotEmpty) {
      result[key] = lines;
    }
  }
  return Map.unmodifiable(result);
}
