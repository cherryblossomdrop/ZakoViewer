import 'dart:io';
import 'dart:math' as math;

/// Parsed import/export directive with 1-based line number.
class ParsedDirective {
  const ParsedDirective({
    required this.kind,
    required this.uri,
    required this.tail,
    required this.line,
  });

  final String kind;
  final String uri;
  final String tail;
  final int line;
}

/// Per-file parsed metadata shared across boundary and architectural gates.
class ScannedLibFile {
  const ScannedLibFile({
    required this.relPath,
    required this.moduleId,
    required this.isApiFile,
    required this.commentStripped,
    required this.codeOnly,
    required this.directives,
  });

  final String relPath;
  final String? moduleId;
  final bool isApiFile;
  final String commentStripped;
  final String codeOnly;
  final List<ParsedDirective> directives;
}

/// Directed cross-module dependency edge recorded in `lib/`.
class ModuleEdgeSite {
  const ModuleEdgeSite({
    required this.fromModule,
    required this.toModule,
    required this.filePath,
    required this.line,
  });

  final String fromModule;
  final String toModule;
  final String filePath;
  final int line;
}

/// Counts per architectural hard-gate category for concise reporting.
class ArchGateReport {
  const ArchGateReport({
    required this.violations,
    required this.cycleCount,
    required this.layerCount,
    required this.leakCount,
    required this.sourceLeakCount,
    required this.deadExportCount,
  });

  final List<String> violations;
  final int cycleCount;
  final int layerCount;
  final int leakCount;
  final int sourceLeakCount;
  final int deadExportCount;
}

const Set<String> _kAllowedFeatureEdges = {
  'features/home->features/news',
  'features/favorites->features/news',
  'features/history->features/news',
  'features/detail->features/player',
  'features/settings->features/downloads',
};

const Set<String> _kRatchetCoreToDataEdges = {
  'core/cdn->data/models',
  'core/download->data/local',
  'core/download->data/models',
  'core/duration->data/local',
  'core/player->data/models',
  'core/player->data/repositories',
  'core/player->data/source',
};

const Set<String> _kSharedAllowedDartIoFiles = {
  'lib/shared/widgets/zako_file_browser_dialog.dart',
  'lib/shared/widgets/zako_file_browser_widgets.dart',
  'lib/shared/widgets/zako_video_cover.dart',
};

const List<String> _kForbiddenPackagePrefixes = [
  'package:dio/',
  'package:drift/',
  'package:sqlite3/',
  'package:media_kit',
];

final RegExp _kWordRegex = RegExp(r'\b[A-Za-z_][A-Za-z0-9_]*\b');
final RegExp _kPlatformCallRegex = RegExp(r'\bPlatform\.');
final RegExp _kShowClauseRegex = RegExp(r'\bshow\b([\s\S]*)');

/// Runs all 5 architectural hard gates: Tarjan 0-cycle, layer direction +
/// `core->data` ratchet, low-level leak guard, concrete source test-only
/// isolation, and repo-wide 0 dead facade exports.
ArchGateReport runArchitecturalGates({
  required List<ScannedLibFile> libFiles,
  required List<String> testFiles,
  required Set<String> allModuleNodes,
  required List<ModuleEdgeSite> edgeSites,
}) {
  final violations = <String>[];
  final cycleErrors = _checkModuleCycles(allModuleNodes, edgeSites);
  final layerErrors = _checkLayerDirections(edgeSites);
  final leakErrors = _checkLowLevelLeaks(libFiles);
  final sourceLeakErrors = _checkSourceTestOnlyLeaks(libFiles);
  final deadExportErrors = _checkDeadExports(libFiles, testFiles);

  violations
    ..addAll(cycleErrors)
    ..addAll(layerErrors)
    ..addAll(leakErrors)
    ..addAll(sourceLeakErrors)
    ..addAll(deadExportErrors);

  return ArchGateReport(
    violations: violations,
    cycleCount: cycleErrors.length,
    layerCount: layerErrors.length,
    leakCount: leakErrors.length,
    sourceLeakCount: sourceLeakErrors.length,
    deadExportCount: deadExportErrors.length,
  );
}

List<String> _checkModuleCycles(
  Set<String> allModuleNodes,
  List<ModuleEdgeSite> edgeSites,
) {
  final adj = <String, Set<String>>{
    for (final node in allModuleNodes) node: <String>{},
  };
  for (final e in edgeSites) {
    if (allModuleNodes.contains(e.fromModule) &&
        allModuleNodes.contains(e.toModule) &&
        e.fromModule != e.toModule) {
      adj[e.fromModule]!.add(e.toModule);
    }
  }

  final sortedNodes = adj.keys.toList()..sort();
  var index = 0;
  final indices = <String, int>{};
  final lowlink = <String, int>{};
  final stack = <String>[];
  final onStack = <String>{};
  final cycles = <List<String>>[];

  void strongConnect(String v) {
    indices[v] = index;
    lowlink[v] = index;
    index++;
    stack.add(v);
    onStack.add(v);

    final neighbors = adj[v]!.toList()..sort();
    for (final w in neighbors) {
      if (!indices.containsKey(w)) {
        strongConnect(w);
        lowlink[v] = math.min(lowlink[v]!, lowlink[w]!);
      } else if (onStack.contains(w)) {
        lowlink[v] = math.min(lowlink[v]!, indices[w]!);
      }
    }

    if (lowlink[v] == indices[v]) {
      final scc = <String>[];
      while (true) {
        final w = stack.removeLast();
        onStack.remove(w);
        scc.add(w);
        if (w == v) break;
      }
      if (scc.length >= 2) {
        scc.sort();
        cycles.add(scc);
      }
    }
  }

  for (final node in sortedNodes) {
    if (!indices.containsKey(node)) {
      strongConnect(node);
    }
  }

  return [
    for (final scc in cycles)
      'module-graph -> [MODULE_CYCLE] 检测到 ${scc.length} 个模块的强连通循环依赖: '
          '${scc.join(' <-> ')}（须通过事件回调或下沉抽象破环）。',
  ];
}

List<String> _checkLayerDirections(List<ModuleEdgeSite> edgeSites) {
  final errors = <String>[];
  for (final e in edgeSites) {
    final reason = _validateEdgeDirection(e.fromModule, e.toModule);
    if (reason != null) {
      errors.add(
        '${e.filePath}:${e.line} -> [LAYER_VIOLATION] '
        '禁止跨层依赖 ${e.fromModule} -> ${e.toModule}：$reason',
      );
    }
  }
  return errors;
}

String? _validateEdgeDirection(String from, String to) {
  if (from == 'shared') {
    if (to.startsWith('features/')) return 'shared 公共组件层严禁依赖 features/*';
    if (to.startsWith('data/') && to != 'data/models') {
      return 'shared 仅允许依赖 data/models，禁止依赖 $to';
    }
    return null;
  }

  if (from.startsWith('core/')) {
    if (to == 'shared') return 'core/* 严禁反向依赖 shared/';
    if (to.startsWith('features/')) {
      return from == 'core/router' ? null : '仅 core/router 允许依赖 features/*';
    }
    if (to.startsWith('data/')) {
      return _kRatchetCoreToDataEdges.contains('$from->$to')
          ? null
          : 'core -> data 棘轮锁定：禁止新增 $from -> $to 依赖边';
    }
    return null;
  }

  if (from.startsWith('data/')) {
    if (to.startsWith('features/') || to == 'shared') {
      return 'data/* 严禁反向依赖 $to';
    }
    return null;
  }

  if (from.startsWith('features/')) {
    if (to.startsWith('features/') &&
        !_kAllowedFeatureEdges.contains('$from->$to')) {
      return '未在白名单的跨业务横向依赖（仅放行 home/favorites/history->news, detail->player, settings->downloads）';
    }
    return null;
  }

  return null;
}

List<String> _checkLowLevelLeaks(List<ScannedLibFile> libFiles) {
  final errors = <String>[];
  for (final file in libFiles) {
    final isFeatures = file.relPath.startsWith('lib/features/');
    final isShared = file.relPath.startsWith('lib/shared/');
    if (!isFeatures && !isShared) continue;

    for (final d in file.directives) {
      for (final prefix in _kForbiddenPackagePrefixes) {
        if (d.uri.startsWith(prefix)) {
          errors.add(
            '${file.relPath}:${d.line} -> [LEAK_FORBIDDEN_PKG] '
            '严禁在业务/共享层直接引入底层库 "${d.uri}"，请通过对应 core/* 门面封装。',
          );
        }
      }
      if (d.uri == 'dart:io') {
        final allowed =
            isShared && _kSharedAllowedDartIoFiles.contains(file.relPath);
        if (!allowed) {
          errors.add(
            '${file.relPath}:${d.line} -> [LEAK_DART_IO] '
            '严禁在 ${isFeatures ? 'lib/features/' : '非白名单 lib/shared/'} 中直接导入 dart:io，请通过 core/platform 抽象。',
          );
        }
      }
    }

    for (final match in _kPlatformCallRegex.allMatches(file.codeOnly)) {
      final line = _lineAt(file.codeOnly, match.start);
      errors.add(
        '${file.relPath}:$line -> [LEAK_PLATFORM_CALL] '
        '严禁在业务/共享层直接调用 Platform.*，请改用 core/platform 能力或 defaultTargetPlatform。',
      );
    }
  }
  return errors;
}

List<String> _checkSourceTestOnlyLeaks(List<ScannedLibFile> libFiles) {
  const apiPath = 'lib/data/source/source_api.dart';
  final sourceApiFile = libFiles.where((f) => f.relPath == apiPath).firstOrNull;
  if (sourceApiFile == null) {
    return ['$apiPath -> [SOURCE_TEST_ONLY_LEAK] 未找到 source_api.dart 门面文件。'];
  }

  final raw = File(apiPath).readAsStringSync();
  final markerIndex = raw.indexOf('// Test-only exports');
  if (markerIndex == -1) {
    return [
      '$apiPath -> [SOURCE_TEST_ONLY_LEAK] 缺少 "// Test-only exports" 分区标记，无法校验具体源站隔离。',
    ];
  }

  final testOnlySection =
      stripDartCommentsAndStrings(raw.substring(markerIndex), stripStrings: false);
  final testOnlySymbols = <String>{};
  for (final match in _kShowClauseRegex.allMatches(testOnlySection)) {
    final body = _extractShowBody(match.group(1) ?? '');
    for (final token in _kWordRegex.allMatches(body)) {
      testOnlySymbols.add(token.group(0)!);
    }
  }
  if (testOnlySymbols.isEmpty) {
    return [
      '$apiPath -> [SOURCE_TEST_ONLY_LEAK] "// Test-only exports" 分区未解析到任何符号。',
    ];
  }

  final sortedSyms = testOnlySymbols.toList()..sort();
  final symRegex = RegExp('\\b(${sortedSyms.map(RegExp.escape).join('|')})\\b');
  final errors = <String>[];
  for (final file in libFiles) {
    if (file.relPath.startsWith('lib/data/source/')) continue;
    for (final match in symRegex.allMatches(file.codeOnly)) {
      final line = _lineAt(file.codeOnly, match.start);
      errors.add(
        '${file.relPath}:$line -> [SOURCE_TEST_ONLY_LEAK] '
        '禁止在 lib/data/source/ 外部引用仅测试用具体源站符号 "${match.group(0)}"。',
      );
    }
  }
  return errors;
}

List<String> _checkDeadExports(
  List<ScannedLibFile> libFiles,
  List<String> testFiles,
) {
  final wordOwners = <String, Set<String>>{};
  void indexWords(String text, String owner) {
    for (final match in _kWordRegex.allMatches(text)) {
      (wordOwners[match.group(0)!] ??= <String>{}).add(owner);
    }
  }

  for (final file in libFiles) {
    indexWords(file.commentStripped, file.moduleId ?? '__root__');
  }
  for (final testPath in testFiles) {
    final stripped = stripDartCommentsAndStrings(
      File(testPath).readAsStringSync(),
      stripStrings: false,
    );
    indexWords(stripped, '__test__');
  }

  final errors = <String>[];
  for (final file in libFiles) {
    if (!file.isApiFile || file.moduleId == null) continue;
    final moduleId = file.moduleId!;
    for (final d in file.directives) {
      if (d.kind != 'export') continue;
      final showMatch = _kShowClauseRegex.firstMatch(d.tail);
      if (showMatch == null) continue;
      final showBody = _extractShowBody(showMatch.group(1) ?? '');
      for (final word in _kWordRegex.allMatches(showBody)) {
        final sym = word.group(0)!;
        final owners = wordOwners[sym];
        final hasExternalRef =
            owners != null && owners.any((owner) => owner != moduleId);
        if (!hasExternalRef) {
          errors.add(
            '${file.relPath}:${d.line} -> [DEAD_EXPORT] '
            '门面导出符号 "$sym" 在模块 "$moduleId" 外部（lib/ 与 test/）无任何引用。',
          );
        }
      }
    }
  }
  return errors;
}

String _extractShowBody(String afterShow) {
  final stopMatch = RegExp(r'\bhide\b|;').firstMatch(afterShow);
  return stopMatch == null ? afterShow : afterShow.substring(0, stopMatch.start);
}

int _lineAt(String text, int offset) =>
    '\n'.allMatches(text.substring(0, offset)).length + 1;

/// Strips `//` and `/* */` comments while preserving newlines (and optionally
/// blanks string literal contents so code-only scans ignore UI copy).
String stripDartCommentsAndStrings(String input, {bool stripStrings = false}) {
  final buf = StringBuffer();
  var i = 0;
  final n = input.length;
  while (i < n) {
    final c = input[i];
    final next = i + 1 < n ? input[i + 1] : '';

    if (c == '\'' || c == '"') {
      final isTriple = i + 2 < n && input[i + 1] == c && input[i + 2] == c;
      final quoteLen = isTriple ? 3 : 1;
      buf.write(stripStrings ? ' ' * quoteLen : input.substring(i, i + quoteLen));
      i += quoteLen;
      while (i < n) {
        if (isTriple) {
          if (i + 2 < n &&
              input[i] == c &&
              input[i + 1] == c &&
              input[i + 2] == c) {
            buf.write(stripStrings ? '   ' : input.substring(i, i + 3));
            i += 3;
            break;
          }
          final sc = input[i];
          buf.write(stripStrings ? (sc == '\n' ? '\n' : ' ') : sc);
          i++;
        } else {
          final sc = input[i];
          if (sc == '\\' && i + 1 < n) {
            buf.write(stripStrings ? '  ' : input.substring(i, i + 2));
            i += 2;
            continue;
          }
          buf.write(stripStrings ? (sc == '\n' ? '\n' : ' ') : sc);
          i++;
          if (sc == c) break;
        }
      }
      continue;
    }

    if (c == '/' && next == '/') {
      i += 2;
      while (i < n && input[i] != '\n') {
        buf.write(' ');
        i++;
      }
      continue;
    }

    if (c == '/' && next == '*') {
      buf.write('  ');
      i += 2;
      while (i < n) {
        if (input[i] == '*' && i + 1 < n && input[i + 1] == '/') {
          buf.write('  ');
          i += 2;
          break;
        }
        buf.write(input[i] == '\n' ? '\n' : ' ');
        i++;
      }
      continue;
    }

    buf.write(c);
    i++;
  }
  return buf.toString();
}
