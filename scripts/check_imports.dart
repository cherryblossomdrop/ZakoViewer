import 'dart:io';

import 'check_imports_arch.dart';

const int kLibSoftDartLoc = 600;
const int kLibHardDartLoc = 800;
const int kTestHardDartLoc = 1000;

void main(List<String> args) {
  final checkLoc = args.contains('--check-loc');
  final showProgress = args.contains('--progress');
  final packageName = _readPackageName();
  final libDir = Directory('lib');
  if (!libDir.existsSync()) {
    stderr.writeln('[ERROR] 未找到 lib/ 目录，请在项目根目录运行本脚本。');
    exit(2);
  }

  final libPaths = _collectDartFiles(libDir);
  final testPaths = Directory('test').existsSync()
      ? _collectDartFiles(Directory('test'))
      : const <String>[];

  final allModules = <String>{};
  final encapsulatedModules = <String>{};
  for (final relPath in libPaths) {
    final moduleId = _getModuleId(relPath);
    if (!_isIndependentModule(moduleId)) continue;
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

  final directiveRegex = RegExp(
    r'''\b(import|export)\s+['"]([^'"]+)['"]([^;]*);''',
    multiLine: true,
  );
  final showKeywordRegex = RegExp(r'\bshow\b');

  final scannedLibFiles = <ScannedLibFile>[];
  final boundaryViolations = <String>[];
  final edgeSites = <ModuleEdgeSite>[];

  for (final relPath in libPaths) {
    final sourceModule = _getModuleId(relPath);
    final raw = File(relPath).readAsStringSync();
    final commentStripped =
        stripDartCommentsAndStrings(raw, stripStrings: false);
    final codeOnly = stripDartCommentsAndStrings(raw, stripStrings: true);
    final isApiFile =
        sourceModule != null && _isModuleApiFile(relPath, sourceModule);

    final directives = <ParsedDirective>[];
    for (final match in directiveRegex.allMatches(commentStripped)) {
      final kind = match.group(1)!;
      final uri = match.group(2)!;
      final tail = match.group(3) ?? '';
      final lineNum =
          '\n'.allMatches(commentStripped.substring(0, match.start)).length + 1;

      directives.add(
        ParsedDirective(kind: kind, uri: uri, tail: tail, line: lineNum),
      );

      if (isApiFile &&
          kind == 'export' &&
          !showKeywordRegex.hasMatch(tail)) {
        boundaryViolations.add(
          '$relPath:$lineNum -> [API_BARE_EXPORT] '
          '*_api.dart 严禁裸 export "$uri"，必须使用 `show` 白名单显式导出对外契约。',
        );
      }

      final targetPath = _resolveTargetLibPath(relPath, uri, packageName);
      if (targetPath == null) continue;

      final targetModule = _getModuleId(targetPath);
      if (targetModule == null) continue;

      if (sourceModule != null &&
          targetModule != sourceModule &&
          sourceModule != '__root__' &&
          targetModule != '__root__') {
        edgeSites.add(
          ModuleEdgeSite(
            fromModule: sourceModule,
            toModule: targetModule,
            filePath: relPath,
            line: lineNum,
          ),
        );
      }

      if (targetModule == 'shared' || sourceModule == targetModule) continue;

      final modulePrefix = 'lib/$targetModule/';
      if (!targetPath.startsWith(modulePrefix)) continue;
      final innerPath = targetPath.substring(modulePrefix.length);

      if (innerPath.startsWith('src/')) {
        boundaryViolations.add(
          '$relPath:$lineNum -> [CROSS_MODULE_SRC] '
          '严禁跨模块引用 "$targetModule" 内部目录 src/（目标: $targetPath），请改用其 *_api.dart。',
        );
        continue;
      }

      if (encapsulatedModules.contains(targetModule) &&
          !_isModuleApiFile(targetPath, targetModule)) {
        boundaryViolations.add(
          '$relPath:$lineNum -> [ENCAPSULATED_BYPASS] '
          '模块 "$targetModule" 已封口，严禁跨模块绕过 API 引用 "$targetPath"，请改用其 *_api.dart。',
        );
      }
    }

    scannedLibFiles.add(
      ScannedLibFile(
        relPath: relPath,
        moduleId: sourceModule,
        isApiFile: isApiFile,
        commentStripped: commentStripped,
        codeOnly: codeOnly,
        directives: directives,
      ),
    );
  }

  final archReport = runArchitecturalGates(
    libFiles: scannedLibFiles,
    testFiles: testPaths,
    allModuleNodes: {...sortedAllModules, 'shared'},
    edgeSites: edgeSites,
  );

  final locWarnings = <String>[];
  final locViolations = <String>[];
  var maxLibLoc = 0;
  var maxLibPath = '';
  var maxTestLoc = 0;
  var maxTestPath = '';
  if (checkLoc) {
    for (final relPath in libPaths) {
      final loc = _countLines(File(relPath).readAsStringSync());
      if (loc > maxLibLoc) {
        maxLibLoc = loc;
        maxLibPath = relPath;
      }
      if (loc > kLibHardDartLoc) {
        locViolations.add(
          '$relPath -> $loc 行（超出 lib/ 硬上限 $kLibHardDartLoc 行，须精简或按单一职责拆分）',
        );
      } else if (loc > kLibSoftDartLoc) {
        locWarnings.add(
          '$relPath -> $loc 行（略超 lib/ 软目标 $kLibSoftDartLoc 行，未超硬上限 $kLibHardDartLoc 行，请关注是否臃肿）',
        );
      }
    }
    for (final relPath in testPaths) {
      final loc = _countLines(File(relPath).readAsStringSync());
      if (loc > maxTestLoc) {
        maxTestLoc = loc;
        maxTestPath = relPath;
      }
      if (loc > kTestHardDartLoc) {
        locViolations.add(
          '$relPath -> $loc 行（超出 test/ 硬上限 $kTestHardDartLoc 行，须拆分）',
        );
      }
    }
  }

  stdout.writeln(
    '[check_imports] package=$packageName | scanned_lib=${libPaths.length} | '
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
  stdout.writeln(
    '[check_imports] gates: boundary=${boundaryViolations.length} | '
    'cycles=${archReport.cycleCount} | layer=${archReport.layerCount} | '
    'leaks=${archReport.leakCount} | forbidden_terms=${archReport.forbiddenTermCount} | '
    'dead_exports=${archReport.deadExportCount}',
  );
  if (checkLoc) {
    stdout.writeln(
      '[check_imports] loc: lib_max=$maxLibLoc/$kLibHardDartLoc ($maxLibPath, soft=$kLibSoftDartLoc, warn=${locWarnings.length}) | '
      'test_max=$maxTestLoc/$kTestHardDartLoc ($maxTestPath) | '
      'violations=${locViolations.length}',
    );
  }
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

  final allViolations = [...boundaryViolations, ...archReport.violations];
  if (allViolations.isNotEmpty || locViolations.isNotEmpty) {
    for (final v in allViolations) {
      stderr.writeln('[FAIL] $v');
    }
    for (final v in locViolations) {
      stderr.writeln('[FAIL][LOC] $v');
    }
    stderr.writeln(
      '[check_imports] 检查未通过：架构门禁违规 ${allViolations.length} 处，'
      '超出硬上限(lib>$kLibHardDartLoc / test>$kTestHardDartLoc) ${locViolations.length} 处，'
      'lib/ 601-$kLibHardDartLoc 行软提醒 ${locWarnings.length} 处。',
    );
    exit(1);
  }

  stdout.writeln(
    '[check_imports] PASS（0 边界违规，0 模块环，0 层级违规，0 底层库渗漏，0 禁词违规，0 死导出，'
    'lib/ 601-$kLibHardDartLoc 行软提醒 ${locWarnings.length} 处）',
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
      files.add(entity.path.replaceAll('\\', '/').replaceFirst('./', ''));
    }
  }
  files.sort();
  return files;
}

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

bool _isIndependentModule(String? moduleId) =>
    moduleId != null &&
    (moduleId.startsWith('core/') ||
        moduleId.startsWith('data/') ||
        moduleId.startsWith('features/'));

void _printDecouplingProgress({
  required List<String> sortedAllModules,
  required List<String> sortedEncapsulated,
  required List<String> remainingModules,
}) {
  const layers = <String>['core', 'data', 'features'];
  stdout.writeln('[check_imports] 已封口模块列表 (${sortedEncapsulated.length}):');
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
  stdout.writeln('[check_imports] 待封口模块列表 (${remainingModules.length}):');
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
