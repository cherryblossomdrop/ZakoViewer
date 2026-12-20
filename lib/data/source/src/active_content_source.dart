import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zako_viewer/core/config/config_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';

import 'plugin/js_article_data_source.dart';
import 'plugin/js_plugin_manager.dart';
import 'plugin/js_plugin_models.dart';
import 'video_data_source.dart' show createSourceLogForwarder;

/// Content model exposed by the currently active data source or JS plugin.
enum ActiveContentSourceKind { article, video, none }

/// Selectable enabled content source item for the source switcher dropdown.
@immutable
class SelectableContentSourceOption {
  const SelectableContentSourceOption({
    required this.id,
    required this.displayName,
    required this.kind,
    required this.isJsPlugin,
  });

  final String id;
  final String displayName;
  final ActiveContentSourceKind kind;
  final bool isJsPlugin;
}

/// Resolved active content source driving Home, Favorites, and History views.
@immutable
class ActiveContentSource {
  const ActiveContentSource({
    required this.kind,
    required this.sourceId,
    required this.displayName,
    required this.isJsPlugin,
  });

  const ActiveContentSource.none()
    : kind = ActiveContentSourceKind.none,
      sourceId = null,
      displayName = '',
      isJsPlugin = false;

  final ActiveContentSourceKind kind;
  final String? sourceId;
  final String displayName;
  final bool isJsPlugin;

  bool get isArticle => kind == ActiveContentSourceKind.article;
  bool get isVideo => kind == ActiveContentSourceKind.video;
  bool get isNone => kind == ActiveContentSourceKind.none;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ActiveContentSource &&
          other.kind == kind &&
          other.sourceId == sourceId &&
          other.displayName == displayName &&
          other.isJsPlugin == isJsPlugin);

  @override
  int get hashCode => Object.hash(kind, sourceId, displayName, isJsPlugin);
}

/// All currently enabled, non-quarantined article & video JS plugins.
final enabledContentSourcesProvider =
    Provider<List<SelectableContentSourceOption>>((ref) {
      final pluginRecords = ref.watch(
        jsPluginManagerProvider.select(
          (s) => (records: s.records, revision: s.revision),
        ),
      );

      final options = <SelectableContentSourceOption>[];
      final seenIds = <String>{};

      for (final record in pluginRecords.records) {
        if (!record.enabled || record.quarantined) continue;
        if (seenIds.add(record.id)) {
          options.add(
            SelectableContentSourceOption(
              id: record.id,
              displayName: record.manifest.name,
              kind: record.manifest.contentType == JsPluginContentType.video
                  ? ActiveContentSourceKind.video
                  : ActiveContentSourceKind.article,
              isJsPlugin: true,
            ),
          );
        }
      }

      return List<SelectableContentSourceOption>.unmodifiable(options);
    });

/// Resolves the currently active content source directly from enabled plugins.
final activeContentSourceProvider = Provider<ActiveContentSource>((ref) {
  final activeId = ref.watch(
    settingsProvider.select((s) => s.activeSourceId.trim()),
  );
  final pluginInitialized = ref.watch(
    jsPluginManagerProvider.select((s) => s.initialized),
  );
  final enabledSources = ref.watch(enabledContentSourcesProvider);

  for (final option in enabledSources) {
    if (option.id == activeId) {
      return ActiveContentSource(
        kind: option.kind,
        sourceId: option.id,
        displayName: option.displayName,
        isJsPlugin: option.isJsPlugin,
      );
    }
  }

  if (enabledSources.isNotEmpty) {
    final fallback = enabledSources.firstWhere(
      (o) => o.id == kBundledMsnPluginId,
      orElse: () => enabledSources.first,
    );
    return ActiveContentSource(
      kind: fallback.kind,
      sourceId: fallback.id,
      displayName: fallback.displayName,
      isJsPlugin: fallback.isJsPlugin,
    );
  }

  if (!pluginInitialized && activeId == kBundledMsnPluginId) {
    return const ActiveContentSource(
      kind: ActiveContentSourceKind.article,
      sourceId: kBundledMsnPluginId,
      displayName: 'MSN 资讯',
      isJsPlugin: true,
    );
  }

  return const ActiveContentSource.none();
});

/// Reactive content kind (`article`, `video`, or `none`) driving main views.
final activeContentSourceKindProvider = Provider<ActiveContentSourceKind>(
  (ref) => ref.watch(activeContentSourceProvider.select((s) => s.kind)),
);

/// Active [ArticleDataSource] resolved from enabled article JS plugins
/// (prefers [AppSettingsState.activeSourceId], then `msn_news`, or `null`).
final activeArticleDataSourceProvider =
    Provider.autoDispose<ArticleDataSource?>((ref) {
      final activeSourceId = ref.watch(
        settingsProvider.select((s) => s.activeSourceId.trim()),
      );
      final pluginState = ref.watch(jsPluginManagerProvider);
      final enabled = pluginState.enabledArticleRecords;
      if (enabled.isEmpty) return null;

      var chosen = enabled.first;
      for (final rec in enabled) {
        if (rec.id == activeSourceId) {
          chosen = rec;
          break;
        }
      }
      if (chosen.id != activeSourceId) {
        for (final rec in enabled) {
          if (rec.id == kBundledMsnPluginId) {
            chosen = rec;
            break;
          }
        }
      }

      final manager = ref.read(jsPluginManagerProvider.notifier);
      final runtime = ref.watch(jsPluginRuntimeProvider);
      return JsArticleDataSource(
        manifest: chosen.manifest,
        runtime: runtime,
        ensureLoaded: () => manager.ensurePluginLoaded(chosen.id),
        onLog: createSourceLogForwarder(ref),
      );
    });
