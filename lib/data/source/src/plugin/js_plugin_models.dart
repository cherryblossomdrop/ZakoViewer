import 'package:flutter/foundation.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';

import '../msn/msn_news_models.dart';

/// Persisted lifecycle record of an installed JS plugin.
@immutable
class JsPluginRecord {
  const JsPluginRecord({
    required this.manifest,
    required this.filePath,
    required this.sha256,
    required this.enabled,
    required this.isBundledDefault,
    required this.installedAtMs,
    required this.updatedAtMs,
    this.lastError,
    this.quarantined = false,
    this.supportsHomeSections = false,
    this.supportsPaginatedComments = false,
  });

  final JsPluginManifest manifest;
  final String filePath;
  final String sha256;
  final bool enabled;
  final bool isBundledDefault;
  final int installedAtMs;
  final int updatedAtMs;
  final String? lastError;
  final bool quarantined;
  final bool supportsHomeSections;
  final bool supportsPaginatedComments;

  String get id => manifest.id;

  bool get isNsfw => manifest.contentRating.isNsfw;

  JsPluginRecord copyWith({
    JsPluginManifest? manifest,
    String? filePath,
    String? sha256,
    bool? enabled,
    bool? isBundledDefault,
    int? installedAtMs,
    int? updatedAtMs,
    String? lastError,
    bool clearLastError = false,
    bool? quarantined,
    bool? supportsHomeSections,
    bool? supportsPaginatedComments,
  }) {
    return JsPluginRecord(
      manifest: manifest ?? this.manifest,
      filePath: filePath ?? this.filePath,
      sha256: sha256 ?? this.sha256,
      enabled: enabled ?? this.enabled,
      isBundledDefault: isBundledDefault ?? this.isBundledDefault,
      installedAtMs: installedAtMs ?? this.installedAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
      quarantined: quarantined ?? this.quarantined,
      supportsHomeSections:
          supportsHomeSections ?? this.supportsHomeSections,
      supportsPaginatedComments:
          supportsPaginatedComments ?? this.supportsPaginatedComments,
    );
  }

  Map<String, Object?> toJson() => {
    'manifest': {
      'id': manifest.id,
      'name': manifest.name,
      'version': manifest.version,
      'author': manifest.author,
      'description': manifest.description,
      'contentType': manifest.contentType.wireValue,
      'contentRating': manifest.contentRating.wireValue,
      'apiVersion': manifest.apiVersion,
      if (manifest.videoIdPattern != null)
        'videoIdPattern': manifest.videoIdPattern,
      if (manifest.minHostVersion != null)
        'minHostVersion': manifest.minHostVersion,
      'allowedDomains': manifest.allowedDomains.toList()..sort(),
      'permissions': manifest.permissions.map((p) => p.wireValue).toList()
        ..sort(),
      'sha256': manifest.sha256,
    },
    'filePath': filePath,
    'sha256': sha256,
    'enabled': enabled,
    'isBundledDefault': isBundledDefault,
    'installedAtMs': installedAtMs,
    'updatedAtMs': updatedAtMs,
    if (lastError != null) 'lastError': lastError,
    'quarantined': quarantined,
    if (supportsHomeSections) 'supportsHomeSections': true,
    if (supportsPaginatedComments) 'supportsPaginatedComments': true,
  };

  static JsPluginRecord? fromJson(Map<String, Object?> json) {
    final rawManifest = json['manifest'];
    if (rawManifest is! Map) return null;

    final mMap = Map<String, Object?>.from(rawManifest);
    final id = (mMap['id'] ?? '').toString().trim();
    final name = (mMap['name'] ?? '').toString().trim();
    final version = (mMap['version'] ?? '').toString().trim();
    final author = (mMap['author'] ?? '').toString().trim();
    final description = (mMap['description'] ?? '').toString().trim();
    final contentType = JsPluginContentType.tryParse(mMap['contentType']);
    final apiVersion = mMap['apiVersion'];
    final sha = (json['sha256'] ?? mMap['sha256'] ?? '').toString().trim();
    if (id.isEmpty ||
        name.isEmpty ||
        version.isEmpty ||
        contentType == null ||
        apiVersion is! int ||
        sha.isEmpty) {
      return null;
    }

    final domains = <String>{
      if (mMap['allowedDomains'] is List)
        for (final d in mMap['allowedDomains']! as List)
          if (d is String && d.trim().isNotEmpty) d.trim().toLowerCase(),
    };
    if (domains.isEmpty) return null;

    final perms = <JsPluginPermission>{
      if (mMap['permissions'] is List)
        for (final p in mMap['permissions']! as List)
          if (JsPluginPermission.tryParse(p) != null)
            JsPluginPermission.tryParse(p)!,
    };

    final rawPattern = mMap['videoIdPattern'];
    String? videoIdPattern;
    if (rawPattern is String && rawPattern.trim().isNotEmpty) {
      try {
        validateSafeRegexPattern(rawPattern.trim(), pluginId: id);
        videoIdPattern = rawPattern.trim();
      } on JsManifestException {
        return null;
      }
    }

    final rawMinHost = mMap['minHostVersion'];
    String? minHostVersion;
    if (rawMinHost is String && rawMinHost.trim().isNotEmpty) {
      final trimmed = rawMinHost.trim();
      minHostVersion = (trimmed.startsWith('v') || trimmed.startsWith('V'))
          ? trimmed.substring(1)
          : trimmed;
    }

    return JsPluginRecord(
      manifest: JsPluginManifest(
        id: id,
        name: name,
        version: version,
        author: author,
        description: description,
        contentType: contentType,
        contentRating: JsPluginContentRating.parseFailClosed(
          mMap['contentRating'],
        ),
        apiVersion: apiVersion,
        videoIdPattern: videoIdPattern,
        minHostVersion: minHostVersion,
        allowedDomains: Set<String>.unmodifiable(domains),
        permissions: Set<JsPluginPermission>.unmodifiable(perms),
        sha256: sha.toLowerCase(),
      ),
      filePath: (json['filePath'] ?? '').toString(),
      sha256: sha.toLowerCase(),
      enabled: json['enabled'] != false,
      isBundledDefault: json['isBundledDefault'] == true,
      installedAtMs: (json['installedAtMs'] as num?)?.toInt() ?? 0,
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      lastError: json['lastError']?.toString(),
      quarantined: json['quarantined'] == true,
      supportsHomeSections: json['supportsHomeSections'] == true,
      supportsPaginatedComments: json['supportsPaginatedComments'] == true,
    );
  }
}

/// Permission, domain, version, and hash diff computed before committing a
/// plugin install or update.
@immutable
class JsPluginDiffReport {
  const JsPluginDiffReport({
    required this.isUpdate,
    required this.previousVersion,
    required this.nextVersion,
    required this.isDowngrade,
    required this.addedDomains,
    required this.removedDomains,
    required this.addedPermissions,
    required this.removedPermissions,
    required this.previousSha256,
    required this.nextSha256,
    required this.hasPrivilegeEscalation,
  });

  final bool isUpdate;
  final String? previousVersion;
  final String nextVersion;
  final bool isDowngrade;
  final Set<String> addedDomains;
  final Set<String> removedDomains;
  final Set<JsPluginPermission> addedPermissions;
  final Set<JsPluginPermission> removedPermissions;
  final String? previousSha256;
  final String nextSha256;
  final bool hasPrivilegeEscalation;
}

/// Zero-execution preview returned by `prepareInstall` before disk commit.
@immutable
class JsPluginInstallPreview {
  const JsPluginInstallPreview({
    required this.manifest,
    required this.auditReport,
    required this.diffReport,
    required this.rawBytes,
    this.isBundledDefault = false,
  });

  final JsPluginManifest manifest;
  final JsPluginAuditReport auditReport;
  final JsPluginDiffReport diffReport;
  final Uint8List rawBytes;
  final bool isBundledDefault;
}

/// Article channel/category metadata exposed by an [ArticleDataSource].
@immutable
class ArticleCategory {
  const ArticleCategory({
    required this.id,
    required this.label,
  });

  final String id;
  final String label;
}

/// Normalized, sanitized article payload decoupled from any specific site client.
@immutable
class ArticleItem {
  const ArticleItem({
    required this.id,
    required this.title,
    required this.summary,
    required this.providerName,
    required this.publishDate,
    required this.readTimeMin,
    required this.category,
    this.imageUrl = '',
    this.sourceUrl = '',
    this.paragraphs = const [],
    this.imageUrls = const [],
    this.posterSeed = 0,
    this.sourceId = 'msn_news',
  });

  factory ArticleItem.fromMsnNewsArticle(
    MsnNewsArticle article, {
    String sourceId = 'msn_news',
  }) {
    return ArticleItem(
      id: article.id,
      title: article.title,
      summary: article.summary,
      providerName: article.providerName,
      publishDate: article.publishDate,
      readTimeMin: article.readTimeMin,
      category: article.category,
      imageUrl: article.imageUrl,
      sourceUrl: article.sourceUrl,
      paragraphs: article.paragraphs,
      posterSeed: article.posterSeed,
      sourceId: sourceId,
    );
  }

  final String id;
  final String title;
  final String summary;
  final String providerName;
  final String publishDate;
  final int readTimeMin;
  final String category;
  final String imageUrl;
  final String sourceUrl;
  final List<String> paragraphs;
  final List<String> imageUrls;
  final int posterSeed;
  final String sourceId;

  List<String> get searchableFields => [
    title,
    summary,
    providerName,
    category,
  ];

  String get shortDate {
    final parts = publishDate.split('-');
    if (parts.length == 3) {
      return '${parts[1]}-${parts[2]}';
    }
    return publishDate;
  }

  MsnNewsArticle toMsnNewsArticle() => MsnNewsArticle(
    id: id,
    title: title,
    summary: summary,
    providerName: providerName,
    publishDate: publishDate,
    readTimeMin: readTimeMin,
    category: category,
    imageUrl: imageUrl,
    sourceUrl: sourceUrl,
    paragraphs: paragraphs,
    posterSeed: posterSeed,
  );

  ArticleItem copyWith({
    String? id,
    String? title,
    String? summary,
    String? providerName,
    String? publishDate,
    int? readTimeMin,
    String? category,
    String? imageUrl,
    String? sourceUrl,
    List<String>? paragraphs,
    List<String>? imageUrls,
    int? posterSeed,
    String? sourceId,
  }) {
    return ArticleItem(
      id: id ?? this.id,
      title: title ?? this.title,
      summary: summary ?? this.summary,
      providerName: providerName ?? this.providerName,
      publishDate: publishDate ?? this.publishDate,
      readTimeMin: readTimeMin ?? this.readTimeMin,
      category: category ?? this.category,
      imageUrl: imageUrl ?? this.imageUrl,
      sourceUrl: sourceUrl ?? this.sourceUrl,
      paragraphs: paragraphs ?? this.paragraphs,
      imageUrls: imageUrls ?? this.imageUrls,
      posterSeed: posterSeed ?? this.posterSeed,
      sourceId: sourceId ?? this.sourceId,
    );
  }
}

/// Generic article-feed contract consumed by `features/news` via plugin host.
abstract interface class ArticleDataSource {
  String get id;

  String get displayName;

  Future<List<ArticleCategory>> getCategories({
    RequestCancelToken? cancelToken,
  });

  Future<List<ArticleItem>> getArticles({
    String category = '',
    int page = 1,
    bool liveMode = true,
    RequestCancelToken? cancelToken,
  });

  Future<ArticleItem?> getArticleDetail(
    ArticleItem article, {
    bool liveMode = true,
    RequestCancelToken? cancelToken,
  });
}

/// Honest per-item outcome of a plugin uninstall cleanup.
///
/// Every cleanup step is attempted even when an earlier one fails; labels of
/// steps that succeeded land in [clearedItems], labels that threw or were
/// refused by the platform land in [failedItems]. Domains also declared by
/// another installed plugin are never cleared natively and are reported in
/// [sharedDomains] instead. Long-lived user data (favorites, watch-later,
/// history, downloads and cover files keyed by video id) is never touched.
@immutable
class JsPluginUninstallResult {
  const JsPluginUninstallResult({
    required this.pluginId,
    this.clearedItems = const [],
    this.failedItems = const [],
    this.sharedDomains = const [],
  });

  final String pluginId;
  final List<String> clearedItems;
  final List<String> failedItems;
  final List<String> sharedDomains;

  bool get isClean => failedItems.isEmpty;
  String get failureSummary => failedItems.join('、');
}

String _normalizePluginDomain(String raw) {
  var domain = raw.trim().toLowerCase();
  if (domain.startsWith('*.')) domain = domain.substring(2);
  if (domain.startsWith('.')) domain = domain.substring(1);
  if (domain.endsWith('.')) domain = domain.substring(0, domain.length - 1);
  return domain;
}

bool _pluginDomainsOverlap(String a, String b) =>
    a == b || a.endsWith('.$b') || b.endsWith('.$a');

/// Splits [ownDomains] into domains safe to clear natively ([clearable]) and
/// domains that overlap another installed plugin's allowed domains
/// ([shared], retained so uninstalling one source cannot log out another).
({List<String> clearable, List<String> shared}) partitionPluginDomains({
  required Iterable<String> ownDomains,
  required Iterable<Iterable<String>> otherDomains,
}) {
  final others = [
    for (final group in otherDomains)
      for (final domain in group)
        if (_normalizePluginDomain(domain).isNotEmpty)
          _normalizePluginDomain(domain),
  ];
  final clearable = <String>[];
  final shared = <String>[];
  for (final raw in ownDomains) {
    final domain = _normalizePluginDomain(raw);
    if (domain.isEmpty || clearable.contains(domain) || shared.contains(domain)) {
      continue;
    }
    (others.any((other) => _pluginDomainsOverlap(domain, other))
            ? shared
            : clearable)
        .add(domain);
  }
  return (clearable: clearable, shared: shared);
}

/// Immutable state snapshot exposed by [JsPluginManager].
@immutable
class JsPluginManagerState {
  const JsPluginManagerState({
    this.initialized = false,
    this.records = const [],
    this.removedBundledIds = const {},
    this.revision = 0,
    this.lastInvalidatedPluginId,
  });

  final bool initialized;
  final List<JsPluginRecord> records;
  final Set<String> removedBundledIds;
  final int revision;
  final String? lastInvalidatedPluginId;

  JsPluginRecord? findById(String id) {
    for (final record in records) {
      if (record.id == id) return record;
    }
    return null;
  }

  List<JsPluginRecord> get enabledVideoRecords => List.unmodifiable([
    for (final r in records)
      if (r.enabled &&
          !r.quarantined &&
          r.manifest.contentType == JsPluginContentType.video)
        r,
  ]);

  List<JsPluginRecord> get enabledArticleRecords => List.unmodifiable([
    for (final r in records)
      if (r.enabled &&
          !r.quarantined &&
          r.manifest.contentType == JsPluginContentType.article)
        r,
  ]);

  JsPluginManagerState copyWith({
    bool? initialized,
    List<JsPluginRecord>? records,
    Set<String>? removedBundledIds,
    int? revision,
    String? lastInvalidatedPluginId,
    bool clearLastInvalidatedPluginId = false,
  }) {
    return JsPluginManagerState(
      initialized: initialized ?? this.initialized,
      records: records ?? this.records,
      removedBundledIds: removedBundledIds ?? this.removedBundledIds,
      revision: revision ?? this.revision,
      lastInvalidatedPluginId: clearLastInvalidatedPluginId
          ? null
          : (lastInvalidatedPluginId ?? this.lastInvalidatedPluginId),
    );
  }
}
