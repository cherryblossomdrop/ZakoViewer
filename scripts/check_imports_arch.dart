import 'dart:convert';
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
    required this.forbiddenTermCount,
    required this.deadExportCount,
  });

  final List<String> violations;
  final int cycleCount;
  final int layerCount;
  final int leakCount;
  final int forbiddenTermCount;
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
  'lib/shared/widgets/zako_video_cover.dart',
};

const List<String> _kForbiddenPackagePrefixes = [
  'package:dio/',
  'package:drift/',
  'package:sqlite3/',
  'package:media_kit',
  'package:file_picker/',
];

final RegExp _kWordRegex = RegExp(r'\b[A-Za-z_][A-Za-z0-9_]*\b');
final RegExp _kPlatformCallRegex = RegExp(r'\bPlatform\.');
final RegExp _kShowClauseRegex = RegExp(r'\bshow\b([\s\S]*)');

const Set<String> _kBinaryExtensions = {
  '.png', '.ico', '.jpg', '.jpeg', '.webp', '.gif', '.bmp',
  '.ttf', '.otf', '.woff', '.woff2', '.eot',
  '.zip', '.tar', '.gz', '.7z', '.rar',
  '.apk', '.aab', '.jar', '.aar', '.so', '.dll', '.exe', '.pdb', '.lib', '.exp',
  '.pdf', '.mp4', '.mp3', '.mkv', '.webm', '.db', '.sqlite', '.sqlite3',
  '.keystore', '.jks', '.lock',
};

/// Runs all 5 architectural hard gates: Tarjan 0-cycle, layer direction +
/// `core->data` ratchet, low-level leak guard, repo-wide forbidden-term scan,
/// and repo-wide 0 dead facade exports.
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
  final forbiddenTermErrors = _checkForbiddenTerms();
  final deadExportErrors = _checkDeadExports(libFiles, testFiles);

  violations
    ..addAll(cycleErrors)
    ..addAll(layerErrors)
    ..addAll(leakErrors)
    ..addAll(forbiddenTermErrors)
    ..addAll(deadExportErrors);

  return ArchGateReport(
    violations: violations,
    cycleCount: cycleErrors.length,
    layerCount: layerErrors.length,
    leakCount: leakErrors.length,
    forbiddenTermCount: forbiddenTermErrors.length,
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
    final isJsEngineInternal = file.relPath.startsWith('lib/core/js_engine/src/');
    for (final d in file.directives) {
      if ((d.uri.startsWith('package:quickjs_engine/') ||
              d.uri == 'package:quickjs_engine') &&
          !isJsEngineInternal) {
        errors.add(
          '${file.relPath}:${d.line} -> [LEAK_FORBIDDEN_PKG] '
          '严禁在 lib/core/js_engine/src/ 外部直接引入 "${d.uri}"，请通过 core/js_engine/js_engine_api.dart 门面调用。',
        );
      }
    }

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

List<String> _checkForbiddenTerms() {
  const encodedTerms = <List<int>>[
    [99, 111, 115, 97, 118],
    [99, 111, 115, 95, 97, 118],
    [99, 111, 115, 46, 97, 118],
    [99, 111, 115, 45, 100, 107, 111, 112],
    [99, 111, 115, 115, 118, 114],
    [99, 111, 115, 95, 97, 112, 105],
    [99, 111, 115, 95, 99, 114, 121, 112, 116, 111],
    [99, 111, 115, 95, 109, 111, 100, 101, 108, 115],
    [99, 111, 115, 95, 106, 115, 111, 110],
    [99, 111, 115, 97, 112, 105],
    [99, 111, 115, 99, 114, 121, 112, 116, 111],
    [99, 111, 115, 97, 112, 112, 109, 97, 107, 101, 98, 105, 103, 109, 111, 110, 101, 121],
    [100, 105, 52, 110, 51, 45, 99, 48, 49],
    [106, 97, 118, 103, 117, 114, 117],
    [106, 97, 118, 95, 103, 117, 114, 117],
    [106, 97, 118, 46, 103, 117, 114, 117],
    [104, 97, 110, 105, 109, 101, 49],
    [104, 97, 110, 105, 109, 101, 95, 49],
    [104, 97, 110, 105, 109, 101, 45, 49],
    [104, 97, 110, 105, 109, 101, 49, 46, 109, 101],
    [104, 97, 110, 105, 109, 101, 49, 46, 99, 111, 109],
    [109, 105, 115, 115, 97, 118],
    [109, 105, 115, 115, 95, 97, 118],
    [109, 105, 115, 115, 46, 97, 118],
    [109, 105, 115, 115, 45, 97, 118],
    [109, 105, 115, 115, 97, 118, 46, 99, 111, 109],
    [109, 105, 115, 115, 97, 118, 46, 119, 115],
    [109, 105, 115, 115, 97, 118, 46, 97, 105],
    [106, 103, 95, 98, 54, 52, 95],
    [112, 111, 114, 110, 104, 117, 98],
    [112, 111, 114, 110, 95, 104, 117, 98],
    [112, 111, 114, 110, 46, 104, 117, 98],
    [112, 111, 114, 110, 45, 104, 117, 98],
    [112, 111, 114, 110, 104, 117, 98, 46, 99, 111, 109],
    [112, 104, 110, 99, 100, 110],
    [104, 101, 109, 98, 101, 100],
    [115, 117, 114, 114, 105, 116],
    [106, 97, 118, 108, 101, 115, 98, 105, 97, 110, 115],
    [97, 108, 108, 105, 115, 111, 110, 97, 114, 103, 117, 101, 119, 111, 114, 107, 101, 114],
    [100, 105, 52, 110, 51, 45, 99, 48, 49],
    [112, 111, 114, 110],
    [104, 101, 110, 116, 97, 105],
    [99, 111, 115, 112, 108, 97, 121],
    [0x756A, 0x53F7],
    [0x5973, 0x4F18],
    [0x7247, 0x5546],
    [0x91CC, 0x756A],
    [0x65E0, 0x7801],
    [0x6709, 0x7801],
    [0x8272, 0x60C5],
    [0x60C5, 0x8272],
    [0x64E6, 0x8FB9],
    [0x5DE8, 0x4E73],
    [0x4EBA, 0x59BB],
    [0x767D, 0x4E1D],
    [0x6210, 0x4EBA],
    [0x6F14, 0x5458],
    [0x51FA, 0x6F14, 0x8005],
    [0x4E3B, 0x6F14],
    [0x5382, 0x724C],
  ];
  final escapedTerms = [
    for (final codes in encodedTerms) RegExp.escape(String.fromCharCodes(codes)),
  ];
  final prefixToken = RegExp.escape(String.fromCharCodes(const [106, 103, 95]));
  final pattern = RegExp(
    '(?:${escapedTerms.join('|')}|(?<![A-Za-z0-9])$prefixToken)',
    caseSensitive: false,
  );

  final candidatePaths = _collectRepoTextCandidates();
  final errors = <String>[];
  for (final relPath in candidatePaths) {
    final file = File(relPath);
    if (!file.existsSync()) continue;
    if (pattern.hasMatch(relPath)) {
      errors.add(
        '$relPath:0 -> [FORBIDDEN_TERM] 文件路径命中已禁用历史内置源标识。',
      );
    }
    final bytes = file.readAsBytesSync();
    if (_looksBinary(bytes)) continue;
    final lines = utf8.decode(bytes, allowMalformed: true).split('\n');
    for (var i = 0; i < lines.length; i++) {
      final match = pattern.firstMatch(lines[i]);
      if (match != null) {
        errors.add(
          '$relPath:${i + 1} -> [FORBIDDEN_TERM] 命中已禁用历史内置源标识 (col=${match.start + 1}, len=${match.end - match.start})。',
        );
      }
    }
  }
  errors.addAll(_checkPendingCommitMessages(pattern));
  return errors;
}

/// Scans commit messages in the pending-push range only, so already
/// published history is never re-litigated. Degrades to a printed skip
/// (not a failure) when git or the upstream ref is unavailable.
List<String> _checkPendingCommitMessages(RegExp pattern) {
  final ProcessResult res;
  try {
    res = Process.runSync('git', [
      'log',
      'origin/main..HEAD',
      '--format=%H%x00%B%x1e',
    ]);
  } on ProcessException {
    stdout.writeln(
      '[check_imports] commit-message scan skipped: git unavailable.',
    );
    return const [];
  }
  if (res.exitCode != 0) {
    stdout.writeln(
      '[check_imports] commit-message scan skipped: no origin/main range.',
    );
    return const [];
  }
  final errors = <String>[];
  final out = res.stdout?.toString() ?? '';
  for (final record in out.split('\u001e')) {
    final sep = record.indexOf('\u0000');
    if (sep <= 0) continue;
    final hash = record.substring(0, sep).trim();
    final message = record.substring(sep + 1);
    final lines = message.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final match = pattern.firstMatch(lines[i]);
      if (match != null) {
        errors.add(
          '$hash -> [FORBIDDEN_TERM] 待推送提交信息命中已禁用历史内置源标识 '
          '(line=${i + 1}, col=${match.start + 1}, '
          'len=${match.end - match.start})。',
        );
      }
    }
  }
  return errors;
}

List<String> _collectRepoTextCandidates() {
  final paths = <String>{};
  bool collectGit(List<String> gitArgs) {
    try {
      final res = Process.runSync('git', gitArgs);
      if (res.exitCode != 0) return false;
      final out = res.stdout?.toString() ?? '';
      for (final raw in out.split('\u0000')) {
        final p = raw.trim().replaceAll('\\', '/');
        if (p.isNotEmpty && !_isBinaryExtension(p)) {
          paths.add(p);
        }
      }
      return true;
    } on ProcessException {
      return false;
    }
  }

  final gitOk = collectGit(['ls-files', '-z']) &&
      collectGit(['ls-files', '--others', '--exclude-standard', '-z']);
  if (!gitOk) {
    const skippedDirs = {
      '.git', '.dart_tool', 'build', 'dist', '.gradle', '.idea', 'ephemeral',
    };
    void walk(Directory dir) {
      for (final entity in dir.listSync(followLinks: false)) {
        final normalized = entity.path.replaceAll('\\', '/').replaceFirst('./', '');
        final name = normalized.split('/').last;
        if (entity is Directory) {
          if (!skippedDirs.contains(name)) walk(entity);
        } else if (entity is File && !_isBinaryExtension(normalized)) {
          paths.add(normalized);
        }
      }
    }
    walk(Directory('.'));
  }
  final sorted = paths.toList()..sort();
  return sorted;
}

bool _isBinaryExtension(String path) {
  final lower = path.toLowerCase();
  final dot = lower.lastIndexOf('.');
  if (dot == -1) return false;
  return _kBinaryExtensions.contains(lower.substring(dot));
}

bool _looksBinary(List<int> bytes) {
  final limit = math.min(bytes.length, 4096);
  for (var i = 0; i < limit; i++) {
    if (bytes[i] == 0) return true;
  }
  return false;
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
