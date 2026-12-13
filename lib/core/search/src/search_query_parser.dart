import 'package:flutter/foundation.dart';

import 'package:zako_viewer/core/config/config_api.dart';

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

/// Parses search queries supporting `+term` / `A+B` (AND), `-term` / `A-B` (NOT),
/// and space-separated `term` (OR), while preserving ASCII hyphenated codes (`IPX-456`).
abstract final class SearchQueryParser {
  static final RegExp _whitespacePattern = RegExp(r'\s+');

  static bool _isAsciiAlnum(int codeUnit) =>
      (codeUnit >= 0x30 && codeUnit <= 0x39) ||
      (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
      (codeUnit >= 0x61 && codeUnit <= 0x7A);

  static void _parseToken(
    String token,
    List<String> andTerms,
    List<String> notTerms,
    List<String> orTerms,
  ) {
    if (token.isEmpty || token == '+' || token == '-') return;

    final segments = <({String op, String text})>[];
    var currentOp = '';
    final buf = StringBuffer();

    for (var i = 0; i < token.length; i++) {
      final ch = token[i];
      if (ch == '+') {
        if (i == 0) {
          currentOp = '+';
        } else {
          segments.add((op: currentOp, text: buf.toString()));
          buf.clear();
          currentOp = '+';
        }
        continue;
      }
      if (ch == '-') {
        if (i == 0) {
          currentOp = '-';
          continue;
        }
        final isLiteralHyphen =
            i + 1 < token.length &&
            _isAsciiAlnum(token.codeUnitAt(i - 1)) &&
            _isAsciiAlnum(token.codeUnitAt(i + 1));
        if (!isLiteralHyphen) {
          segments.add((op: currentOp, text: buf.toString()));
          buf.clear();
          currentOp = '-';
          continue;
        }
      }
      buf.write(ch);
    }
    segments.add((op: currentOp, text: buf.toString()));

    final nonEmpty = [
      for (final seg in segments)
        if (seg.text.trim().isNotEmpty)
          (op: seg.op, text: seg.text.trim().toLowerCase()),
    ];
    if (nonEmpty.isEmpty) return;

    final hasInlineOperators = segments.length > 1;
    for (final seg in nonEmpty) {
      if (seg.op == '+') {
        andTerms.add(seg.text);
      } else if (seg.op == '-') {
        notTerms.add(seg.text);
      } else if (hasInlineOperators) {
        andTerms.add(seg.text);
      } else {
        orTerms.add(seg.text);
      }
    }
  }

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
      _parseToken(token, andTerms, notTerms, orTerms);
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
