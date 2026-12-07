import 'dart:io';

const int kSoftDartLoc = 600;
const int kHardDartLoc = 700;

void main(List<String> args) {
  final checkLoc = args.contains('--check-loc');
  final showProgress = args.contains('--progress');
  final packageName = _readPackageName();
  final libDir = Directory('lib');
  if (!libDir.existsSync()) {
    stderr.writeln('[ERROR] 未找到 lib/ 目录，请在项目根目录运行本脚本。');
    exit(2);
  }

  final libFiles = _collectDartFiles(libDir);
  final allModules = <String>{};
  final encapsulatedModules = <String>{};

  // 1. 识别全部独立模块与已完成接口封口的模块（模块根目录下存在 *_api.dart）
  for (final relPath in libFiles) {
    final moduleId = _getModuleId(relPath);
    if (!_isIndependentModule(moduleId)) {
      continue;
    }
    allModules.add(moduleId!);
    if (_isModuleApiFile(relPath, moduleId)) {
      encapsulatedModules.add(moduleId);
    }
  }

  final sortedAllModules = allModules.toList()..sort();
  final sortedEncapsulated = encapsulatedModules.toList()..sort();
  final remainingModules = sortedAllModules
      .where((m) => !encapsulatedModules.contains(m))
      .toList();

  final violations = <String>[];
  final directiveRegex = RegExp(
    r'''\b(import|export)\s+['"]([^'"]+)['"]([^;]*);''',
    multiLine: true,
  );
  final showKeywordRegex = RegExp(r'\bshow\b');

  // 2. 扫描 lib/ 下所有文件（天然豁免 test/）
  for (final relPath in libFiles) {
    final sourceModule = _getModuleId(relPath);
    final raw = File(relPath).readAsStringSync();
    final stripped = _stripCommentsPreserveNewlines(raw);
    final isApiFile =
        sourceModule != null && _isModuleApiFile(relPath, sourceModule);

    for (final match in directiveRegex.allMatches(stripped)) {
      final directive = match.group(1)!;
      final uri = match.group(2)!;
      final tail = match.group(3) ?? '';
      final lineNum =
          '\n'.allMatches(stripped.substring(0, match.start)).length + 1;

      // 规则 A：*_api.dart 严禁裸 export，必须使用 show 白名单显式暴露
      if (isApiFile &&
          directive == 'export' &&
          !showKeywordRegex.hasMatch(tail)) {
        violations.add(
          '$relPath:$lineNum -> [API_BARE_EXPORT] '
          '*_api.dart 严禁裸 export "$uri"，必须使用 `show` 白名单显式导出对外契约。',
        );
      }

      // 解析目标路径（仅校验项目内部 lib/ 路径）
      final targetPath = _resolveTargetLibPath(relPath, uri, packageName);
      if (targetPath == null) continue;

      final targetModule = _getModuleId(targetPath);
      if (targetModule == null) continue;

      // 豁免规则：lib/shared/ 作为公共原子组件层允许跨模块直接引用
      if (targetModule == 'shared') continue;

      // 同模块内部引用放行
      if (sourceModule == targetModule) continue;

      // 跨模块引用校验
      final modulePrefix = 'lib/$targetModule/';
      if (!targetPath.startsWith(modulePrefix)) continue;
      final innerPath = targetPath.substring(modulePrefix.length);

      // 规则 B（硬红线）：任何跨模块代码严禁穿透引用其他模块的 src/
      if (innerPath.startsWith('src/')) {
        violations.add(
          '$relPath:$lineNum -> [CROSS_MODULE_SRC] '
          '严禁跨模块引用 "$targetModule" 内部目录 src/（目标: $targetPath），请改用其 *_api.dart。',
        );
        continue;
      }

      // 规则 C（棘轮门禁）：目标模块已封口（存在 *_api.dart）时，外部只准引其 *_api.dart
      if (encapsulatedModules.contains(targetModule) &&
          !_isModuleApiFile(targetPath, targetModule)) {
        violations.add(
          '$relPath:$lineNum -> [ENCAPSULATED_BYPASS] '
          '模块 "$targetModule" 已封口，严禁跨模块绕过 API 引用 "$targetPath"，请改用其 *_api.dart。',
        );
      }
    }
  }

  // 3. 可选：双档行数检查（600 行软提醒不阻断，700 行硬上限直接报错拦截）
  final locWarnings = <String>[];
  final locViolations = <String>[];
  if (checkLoc) {
    final allDart = <String>[
      ...libFiles,
      if (Directory('test').existsSync()) ..._collectDartFiles(Directory('test')),
    ];
    for (final relPath in allDart) {
      final loc = _countLines(File(relPath).readAsStringSync());
      if (loc > kHardDartLoc) {
        locViolations.add(
          '$relPath -> $loc 行（超出硬上限 $kHardDartLoc 行，须精简或按单一职责拆分）',
        );
      } else if (loc > kSoftDartLoc) {
        locWarnings.add(
          '$relPath -> $loc 行（略超软目标 $kSoftDartLoc 行，未超硬上限 $kHardDartLoc 行，请关注是否臃肿）',
        );
      }
    }
  }

  stdout.writeln(
    '[check_imports] package=$packageName | scanned_lib=${libFiles.length} | '
    'encapsulated_modules=${encapsulatedModules.length}',
  );
  final progressPct = sortedAllModules.isEmpty
      ? '0.0'
      : (sortedEncapsulated.length * 100.0 / sortedAllModules.length)
          .toStringAsFixed(1);
  stdout.writeln(
    '[check_imports] decoupling_progress=${sortedEncapsulated.length}/'
    '${sortedAllModules.length} ($progressPct%) | '
    'remaining=${remainingModules.length}',
  );
  if (showProgress) {
    _printDecouplingProgress(
      sortedAllModules: sortedAllModules,
      sortedEncapsulated: sortedEncapsulated,
      remainingModules: remainingModules,
    );
  }

  for (final w in locWarnings) {
    stdout.writeln('[WARN][LOC] $w');
  }

  if (violations.isNotEmpty || locViolations.isNotEmpty) {
    for (final v in violations) {
      stderr.writeln('[FAIL] $v');
    }
    for (final v in locViolations) {
      stderr.writeln('[FAIL][LOC] $v');
    }
    stderr.writeln(
      '[check_imports] 检查未通过：import 违规 ${violations.length} 处，'
      '超过 700 行硬上限 ${locViolations.length} 处，600-700 行软提醒 ${locWarnings.length} 处。',
    );
    exit(1);
  }

  stdout.writeln(
    '[check_imports] PASS（0 违规，600-700 行软提醒 ${locWarnings.length} 处）',
  );
}

String _readPackageName() {
  final pubspec = File('pubspec.yaml');
  if (!pubspec.existsSync()) return 'zako_viewer';
  final content = pubspec.readAsStringSync();
  final match =
      RegExp(r'^name:\s*([a-zA-Z0-9_]+)', multiLine: true).firstMatch(content);
  return match?.group(1) ?? 'zako_viewer';
}

List<String> _collectDartFiles(Directory root) {
  final files = <String>[];
  for (final entity in root.listSync(recursive: true, followLinks: false)) {
    if (entity is File && entity.path.endsWith('.dart')) {
      final normalized = entity.path.replaceAll('\\', '/').replaceFirst('./', '');
      files.add(normalized);
    }
  }
  files.sort();
  return files;
}

/// 模块粒度定义：
/// - `lib/main.dart`, `lib/app.dart` -> `__root__`
/// - `lib/shared/**` -> `shared`（公共原子组件层，豁免跨模块 API 封装限制）
/// - `lib/{core,data,features}/<module>/**` -> `{core,data,features}/<module>`
String? _getModuleId(String relPath) {
  if (!relPath.startsWith('lib/')) return null;
  final parts = relPath.split('/');
  if (parts.length == 2) return '__root__';
  final layer = parts[1];
  if (layer == 'shared') return 'shared';
  if ((layer == 'core' || layer == 'data' || layer == 'features') &&
      parts.length >= 4) {
    return '$layer/${parts[2]}';
  }
  return layer;
}

bool _isIndependentModule(String? moduleId) {
  if (moduleId == null) return false;
  return moduleId.startsWith('core/') ||
      moduleId.startsWith('data/') ||
      moduleId.startsWith('features/');
}

void _printDecouplingProgress({
  required List<String> sortedAllModules,
  required List<String> sortedEncapsulated,
  required List<String> remainingModules,
}) {
  const layers = <String>['core', 'data', 'features'];
  stdout.writeln(
    '[check_imports] 已封口模块列表 (${sortedEncapsulated.length}):',
  );
  for (final layer in layers) {
    final prefix = '$layer/';
    final totalInLayer =
        sortedAllModules.where((m) => m.startsWith(prefix)).length;
    final list = sortedEncapsulated
        .where((m) => m.startsWith(prefix))
        .map((m) => m.substring(prefix.length))
        .toList();
    final joined = list.isEmpty ? 'none' : list.join(', ');
    stdout.writeln('  - $layer (${list.length}/$totalInLayer): $joined');
  }
  stdout.writeln(
    '[check_imports] 待封口模块列表 (${remainingModules.length}):',
  );
  for (final layer in layers) {
    final prefix = '$layer/';
    final totalInLayer =
        sortedAllModules.where((m) => m.startsWith(prefix)).length;
    final list = remainingModules
        .where((m) => m.startsWith(prefix))
        .map((m) => m.substring(prefix.length))
        .toList();
    final joined = list.isEmpty ? 'none' : list.join(', ');
    stdout.writeln('  - $layer (${list.length}/$totalInLayer): $joined');
  }
}

bool _isModuleApiFile(String relPath, String moduleId) {
  final prefix = 'lib/$moduleId/';
  if (!relPath.startsWith(prefix)) return false;
  final inner = relPath.substring(prefix.length);
  return !inner.contains('/') && inner.endsWith('_api.dart');
}

String? _resolveTargetLibPath(
  String sourceRelPath,
  String uri,
  String packageName,
) {
  if (uri.startsWith('dart:')) return null;
  if (uri.startsWith('package:')) {
    final localPrefix = 'package:$packageName/';
    if (!uri.startsWith(localPrefix)) return null;
    return _normalizePath('lib/${uri.substring(localPrefix.length)}');
  }
  final lastSlash = sourceRelPath.lastIndexOf('/');
  final sourceDir = lastSlash == -1 ? '' : sourceRelPath.substring(0, lastSlash);
  final combined = sourceDir.isEmpty ? uri : '$sourceDir/$uri';
  final normalized = _normalizePath(combined);
  return normalized.startsWith('lib/') ? normalized : null;
}

String _normalizePath(String path) {
  final segments = <String>[];
  for (final seg in path.replaceAll('\\', '/').split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (segments.isNotEmpty) segments.removeLast();
    } else {
      segments.add(seg);
    }
  }
  return segments.join('/');
}

int _countLines(String content) {
  if (content.isEmpty) return 0;
  final newlines = '\n'.allMatches(content).length;
  return content.endsWith('\n') ? newlines : newlines + 1;
}

/// 去除 // 与 /* */ 注释但保留换行符以维持精确行号，同时避开字符串字面量
String _stripCommentsPreserveNewlines(String input) {
  final buf = StringBuffer();
  var i = 0;
  final n = input.length;
  while (i < n) {
    final c = input[i];
    final next = i + 1 < n ? input[i + 1] : '';

    if (c == '\'' || c == '"') {
      final quote = c;
      buf.write(c);
      i++;
      while (i < n) {
        final sc = input[i];
        buf.write(sc);
        i++;
        if (sc == '\\' && i < n) {
          buf.write(input[i]);
          i++;
          continue;
        }
        if (sc == quote) break;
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
