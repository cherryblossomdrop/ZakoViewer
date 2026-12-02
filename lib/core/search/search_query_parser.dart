import 'package:flutter/foundation.dart';

import '../config/app_version.dart';

/// Structured representation of a user search query with boolean modifiers.
@immutable
class ParsedSearchQuery {
  const ParsedSearchQuery({
    required this.rawQuery,
    required this.mainKeyword,
    required this.andTerms,
    required this.notTerms,
    required this.orTerms,
  });

  final String rawQuery;
  final String mainKeyword;
  final List<String> andTerms;
  final List<String> notTerms;
  final List<String> orTerms;

  /// Whether the query uses compound boolean modifiers or multiple OR clauses.
  bool get isCompound =>
      andTerms.isNotEmpty || notTerms.isNotEmpty || orTerms.length > 1;

  /// Matches [searchableText] case-insensitively against AND, NOT, and OR terms.
  bool matchesText(String searchableText) {
    if (andTerms.isEmpty && notTerms.isEmpty && orTerms.isEmpty) {
      return true;
    }
    final normalized = searchableText.toLowerCase();
    for (final term in notTerms) {
      if (normalized.contains(term)) return false;
    }
    for (final term in andTerms) {
      if (!normalized.contains(term)) return false;
    }
    if (orTerms.isNotEmpty && !orTerms.any(normalized.contains)) {
      return false;
    }
    return true;
  }

  /// Matches a collection of searchable metadata [fields] against this query.
  bool matchesFields(Iterable<String> fields) {
    if (andTerms.isEmpty && notTerms.isEmpty && orTerms.isEmpty) {
      return true;
    }
    return matchesText(fields.join(' '));
  }
}

/// Parses search queries supporting `+term` (AND), `-term` (NOT), and bare `term` (OR).
abstract final class SearchQueryParser {
  static final RegExp _whitespacePattern = RegExp(r'\s+');

  /// Parses [query] into normalized lowercase boolean term buckets.
  static ParsedSearchQuery parse(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const ParsedSearchQuery(
        rawQuery: '',
        mainKeyword: '',
        andTerms: [],
        notTerms: [],
        orTerms: [],
      );
    }

    final andTerms = <String>[];
    final notTerms = <String>[];
    final orTerms = <String>[];

    for (final token in trimmed.split(_whitespacePattern)) {
      if (token.isEmpty) continue;
      if (token.startsWith('+') && token.length > 1) {
        andTerms.add(token.substring(1).toLowerCase());
      } else if (token.startsWith('-') && token.length > 1) {
        notTerms.add(token.substring(1).toLowerCase());
      } else if (token != '+' && token != '-') {
        orTerms.add(token.toLowerCase());
      }
    }

    final mainKeyword = orTerms.isNotEmpty
        ? orTerms.first
        : (andTerms.isNotEmpty ? andTerms.first : '');

    return ParsedSearchQuery(
      rawQuery: trimmed,
      mainKeyword: mainKeyword,
      andTerms: List<String>.unmodifiable(andTerms),
      notTerms: List<String>.unmodifiable(notTerms),
      orTerms: List<String>.unmodifiable(orTerms),
    );
  }

  /// Checks whether [raw] matches the current or legacy data-source unlock cipher.
  static bool isDataSourceUnlockCipher(String raw) {
    return isVersionUnlockCipher(raw);
  }
}
