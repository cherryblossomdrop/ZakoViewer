import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../../data/models/video_models.dart';
import '../logger/zako_logger.dart';

/// Resolves the canonical data source ID (`cosav` / `javguru`) for a video.
String resolveVideoSourceId(
  VideoItem? video, {
  String? videoId,
  required String fallbackActiveSourceId,
}) {
  final explicit = video?.sourceId.trim() ?? '';
  if (explicit.isNotEmpty) return explicit;
  final effectiveId = (video?.id ?? videoId ?? '').trim();
  if (effectiveId.startsWith('jg_')) return 'javguru';
  if (video != null) return 'cosav';
  final fallback = fallbackActiveSourceId.trim();
  return fallback.isNotEmpty ? fallback : 'cosav';
}

/// Returns whether [raw] is a legacy hardcoded region node name that must be filtered.
bool isLegacyRegionCdnName(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return true;
  final upper = trimmed.toUpperCase();
  return const {'HK', 'JP', 'SG', 'US', 'AUTO'}.contains(upper) ||
      RegExp(r'\b(HK|JP|SG|US)-\d+').hasMatch(upper) ||
      trimmed.contains('节点');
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

/// JSON file-backed per-source CDN line cache stored under `<cacheDir>/source_lines.json`.
class FileSourceLineCacheStore implements SourceLineCacheStore {
  FileSourceLineCacheStore({
    required this.cacheDir,
    this.fileName = 'source_lines.json',
    this.onDiagnostic,
  });

  final String cacheDir;
  final String fileName;
  final void Function(ZakoLogLevel level, String tag, String message)?
      onDiagnostic;

  Map<String, List<String>> _current = const {};
  Future<void> _writeChain = Future<void>.value();

  String get filePath => path.join(cacheDir, fileName);

  @override
  Map<String, List<String>> get current => _current;

  @override
  Future<Map<String, List<String>>> load() async {
    if (cacheDir.trim().isEmpty) return _current;
    final file = File(filePath);
    try {
      if (!await file.exists()) return _current;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return _current;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return _current;
      final parsed = <String, List<String>>{};
      for (final entry in decoded.entries) {
        if (entry.key is! String || entry.value is! List) continue;
        final sourceId = (entry.key as String).trim();
        if (sourceId.isEmpty) continue;
        final lines = _cleanLineNames((entry.value as List).whereType<String>());
        if (lines.isNotEmpty) {
          parsed[sourceId] = lines;
        }
      }
      _current = Map.unmodifiable(parsed);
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
    if (cacheDir.trim().isEmpty) return;
    final dir = Directory(cacheDir);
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
    if (cacheDir.trim().isEmpty) return;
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

  List<String> linesFor(String sourceId) {
    final normalized = sourceId.trim();
    if (normalized.isEmpty) return const [];
    return state[normalized] ?? const [];
  }

  void recordLines(String sourceId, Iterable<String> rawNames) {
    final normalizedId = sourceId.trim();
    if (normalizedId.isEmpty) return;
    final incoming = _cleanLineNames(rawNames);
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

List<String> _cleanLineNames(Iterable<String> rawNames) {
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
    final lines = _cleanLineNames(entry.value);
    if (lines.isNotEmpty) {
      result[key] = lines;
    }
  }
  return Map.unmodifiable(result);
}
