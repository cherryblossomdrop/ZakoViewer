import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as path;

import 'package:zako_viewer/core/logger/logger_api.dart';
import 'backup_models.dart';

typedef _PackArgs = ({
  SendPort replyPort,
  String outputPath,
  String jsonString,
  List<(String, String)> covers,
  List<(String, String)> videos,
});

typedef _UnpackArgs = ({
  SendPort replyPort,
  String filePath,
  bool isZip,
  String coversDir,
  String primaryDownloadsDir,
  String fallbackDownloadsDir,
});

String _entryFileName(String entryName) {
  final normalized = entryName.replaceAll('\\', '/').trim();
  if (normalized.isEmpty) return '';
  final last = normalized.split('/').last.trim();
  if (last == '.' || last == '..') return '';
  return last;
}

Future<T> _spawnIsolateJob<T>({
  required String debugName,
  required Future<Isolate> Function(SendPort replyPort, SendPort errorPort, SendPort exitPort)
      spawner,
  void Function(BackupProgress progress)? onProgress,
  void Function(ZakoLogLevel level, String message)? onLog,
}) async {
  final replyPort = ReceivePort();
  final errorPort = ReceivePort();
  final exitPort = ReceivePort();
  final completer = Completer<T>();
  var completed = false;

  void finishError(Object error) {
    if (completed) return;
    completed = true;
    replyPort.close();
    errorPort.close();
    exitPort.close();
    completer.completeError(error);
  }

  void finishSuccess(T value) {
    if (completed) return;
    completed = true;
    replyPort.close();
    errorPort.close();
    exitPort.close();
    completer.complete(value);
  }

  replyPort.listen((message) {
    switch (message) {
      case (
          'progress',
          final String stage,
          final String detail,
          final int current,
          final int total,
          final double? percent,
        ):
        onProgress?.call(
          BackupProgress(
            stage: stage,
            detail: detail,
            current: current,
            total: total,
            percent: percent,
          ),
        );
      case ('log', final int levelIndex, final String text):
        final idx = levelIndex.clamp(0, ZakoLogLevel.values.length - 1);
        onLog?.call(ZakoLogLevel.values[idx], text);
      case ('done', final Object? rawResult):
        finishSuccess(rawResult as T);
      case ('error', final String errorMessage):
        finishError(Exception(errorMessage));
    }
  });

  errorPort.listen((err) {
    finishError(Exception('备份工作线程异常: $err'));
  });

  exitPort.listen((_) {
    if (!completed) {
      finishError(StateError('备份工作线程意外退出'));
    }
  });

  try {
    await spawner(replyPort.sendPort, errorPort.sendPort, exitPort.sendPort);
  } catch (e) {
    finishError(e);
  }
  return completer.future;
}

/// Streams `backup.json`, covers, and offline `.mp4` videos directly from disk
/// into [outputPath] using ZIP method 0 (`store`) without buffering files in RAM.
Future<void> runStreamingPackZipIsolate({
  required String outputPath,
  required String jsonString,
  required List<(String, String)> covers,
  required List<(String, String)> videos,
  void Function(BackupProgress progress)? onProgress,
  void Function(ZakoLogLevel level, String message)? onLog,
}) {
  return _spawnIsolateJob<void>(
    debugName: 'ZakoBackupPackWorker',
    onProgress: onProgress,
    onLog: onLog,
    spawner: (replyPort, errorPort, exitPort) => Isolate.spawn<_PackArgs>(
      _packZipWorker,
      (
        replyPort: replyPort,
        outputPath: outputPath,
        jsonString: jsonString,
        covers: covers,
        videos: videos,
      ),
      onError: errorPort,
      onExit: exitPort,
      debugName: 'ZakoBackupPackWorker',
    ),
  );
}

/// Streams and extracts a `.zip` (via [InputFileStream] + [OutputFileStream]) or
/// `.json` backup archive without loading multi-GB archives into memory.
Future<UnpackedBackupPayload> runStreamingUnpackArchiveIsolate({
  required String filePath,
  required bool isZip,
  required String coversDir,
  required String primaryDownloadsDir,
  required String fallbackDownloadsDir,
  void Function(BackupProgress progress)? onProgress,
  void Function(ZakoLogLevel level, String message)? onLog,
}) {
  return _spawnIsolateJob<UnpackedBackupPayload>(
    debugName: 'ZakoBackupUnpackWorker',
    onProgress: onProgress,
    onLog: onLog,
    spawner: (replyPort, errorPort, exitPort) => Isolate.spawn<_UnpackArgs>(
      _unpackArchiveWorker,
      (
        replyPort: replyPort,
        filePath: filePath,
        isZip: isZip,
        coversDir: coversDir,
        primaryDownloadsDir: primaryDownloadsDir,
        fallbackDownloadsDir: fallbackDownloadsDir,
      ),
      onError: errorPort,
      onExit: exitPort,
      debugName: 'ZakoBackupUnpackWorker',
    ),
  );
}

void _packZipWorker(_PackArgs args) {
  final reply = args.replyPort;
  var succeeded = false;
  final outFile = File(args.outputPath);
  try {
    outFile.parent.createSync(recursive: true);
    final entries = <(String, String)>[...args.covers, ...args.videos];
    final total = entries.length + 1;
    reply.send((
      'log',
      ZakoLogLevel.info.index,
      'Streaming ZIP pack started: entries=${entries.length}, output=${args.outputPath}',
    ));
    reply.send((
      'progress',
      '正在打包归档文件…',
      '1 / $total · backup.json',
      1,
      total,
      0.20,
    ));

    final encoder = ZipFileEncoder();
    encoder.create(args.outputPath, level: ZipFileEncoder.store);
    try {
      encoder.addArchiveFile(ArchiveFile.string('backup.json', args.jsonString));
      var index = 1;
      for (final (entryName, filePath) in entries) {
        index++;
        final file = File(filePath);
        if (!file.existsSync()) {
          reply.send((
            'log',
            ZakoLogLevel.warn.index,
            'Skipped missing asset during export: $filePath',
          ));
          continue;
        }
        final baseName = path.basename(filePath);
        final pct = 0.20 + 0.65 * (index / total);
        reply.send((
          'progress',
          '正在打包归档文件…',
          '$index / $total · $baseName',
          index,
          total,
          pct,
        ));
        encoder.addFileSync(file, entryName, ZipFileEncoder.store);
      }
      encoder.closeSync();
    } catch (_) {
      try {
        encoder.closeSync();
      } catch (_) {}
      rethrow;
    }

    succeeded = true;
    reply.send((
      'log',
      ZakoLogLevel.info.index,
      'Streaming ZIP pack finished: ${args.outputPath}',
    ));
    reply.send(('done', null));
  } catch (e, st) {
    reply.send(('log', ZakoLogLevel.error.index, 'Pack worker failed: $e\n$st'));
    reply.send(('error', '$e'));
  } finally {
    if (!succeeded) {
      try {
        if (outFile.existsSync()) outFile.deleteSync();
      } catch (_) {}
    }
  }
}

void _unpackArchiveWorker(_UnpackArgs args) {
  final reply = args.replyPort;
  try {
    if (!args.isZip) {
      reply.send((
        'progress',
        '正在解析 JSON 备份…',
        path.basename(args.filePath),
        0,
        1,
        0.35,
      ));
      final raw = File(args.filePath).readAsStringSync(encoding: utf8);
      final parsed = jsonDecode(raw);
      if (parsed is! Map<String, dynamic>) {
        throw const FormatException('备份 JSON 根结构无效');
      }
      reply.send((
        'log',
        ZakoLogLevel.info.index,
        'Parsed JSON backup successfully (${raw.length} chars)',
      ));
      reply.send((
        'done',
        UnpackedBackupPayload(
          jsonMap: parsed,
          restoredCoverCount: 0,
          restoredVideoPaths: const [],
        ),
      ));
      return;
    }

    reply.send((
      'log',
      ZakoLogLevel.info.index,
      'Opening ZIP archive stream: ${args.filePath}',
    ));
    final input = InputFileStream(args.filePath);
    try {
      final archive = ZipDecoder().decodeStream(input);
      ArchiveFile? jsonEntry;
      final coverEntries = <ArchiveFile>[];
      final videoEntries = <ArchiveFile>[];

      for (final entry in archive.files) {
        if (!entry.isFile) continue;
        final lower = entry.name.replaceAll('\\', '/').toLowerCase();
        if (lower == 'backup.json' || (jsonEntry == null && lower.endsWith('.json'))) {
          jsonEntry = entry;
        } else if ((lower.startsWith('covers/') || lower.contains('/covers/')) &&
            (lower.endsWith('.jpg') || lower.endsWith('.png'))) {
          coverEntries.add(entry);
        } else if (lower.endsWith('.mp4')) {
          videoEntries.add(entry);
        }
      }

      if (jsonEntry == null) {
        throw const FormatException('归档内未找到 backup.json 元数据');
      }

      reply.send((
        'log',
        ZakoLogLevel.info.index,
        'Parsed ZIP central directory: covers=${coverEntries.length}, videos=${videoEntries.length}',
      ));
      reply.send((
        'progress',
        '正在校验备份元数据…',
        '封面 ${coverEntries.length} 个 · 视频 ${videoEntries.length} 个',
        0,
        coverEntries.length + videoEntries.length,
        0.25,
      ));

      final jsonString = utf8.decode(jsonEntry.readBytes() ?? const <int>[]);
      jsonEntry.clear();
      final parsed = jsonDecode(jsonString);
      if (parsed is! Map<String, dynamic>) {
        throw const FormatException('backup.json 格式无效');
      }

      var coverCount = 0;
      if (coverEntries.isNotEmpty) {
        Directory(args.coversDir).createSync(recursive: true);
        for (var i = 0; i < coverEntries.length; i++) {
          final entry = coverEntries[i];
          final fileName = _entryFileName(entry.name);
          if (fileName.isEmpty) continue;
          _extractArchiveEntry(entry, path.join(args.coversDir, fileName));
          coverCount++;
          if (i == coverEntries.length - 1 || i % 10 == 0) {
            final pct = 0.25 + 0.20 * ((i + 1) / coverEntries.length);
            reply.send((
              'progress',
              '正在恢复封面缓存…',
              '${i + 1} / ${coverEntries.length} · $fileName',
              i + 1,
              coverEntries.length,
              pct,
            ));
          }
        }
      }

      final videoPaths = <String>[];
      if (videoEntries.isNotEmpty) {
        for (var i = 0; i < videoEntries.length; i++) {
          final entry = videoEntries[i];
          final fileName = _entryFileName(entry.name);
          if (fileName.isEmpty) continue;
          final pctBefore = 0.45 + 0.30 * (i / videoEntries.length);
          reply.send((
            'progress',
            '正在解压离线视频…',
            '${i + 1} / ${videoEntries.length} · $fileName',
            i + 1,
            videoEntries.length,
            pctBefore,
          ));

          final primaryPath = path.join(args.primaryDownloadsDir, fileName);
          try {
            Directory(args.primaryDownloadsDir).createSync(recursive: true);
            _extractArchiveEntry(entry, primaryPath);
            videoPaths.add(primaryPath);
          } on FileSystemException catch (e) {
            _safeDeleteFile(primaryPath);
            reply.send((
              'log',
              ZakoLogLevel.warn.index,
              'Primary dir write failed for $fileName ($e), falling back to ${args.fallbackDownloadsDir}',
            ));
            final fallbackPath = path.join(args.fallbackDownloadsDir, fileName);
            Directory(args.fallbackDownloadsDir).createSync(recursive: true);
            _extractArchiveEntry(entry, fallbackPath);
            videoPaths.add(fallbackPath);
          }
        }
      }

      reply.send((
        'log',
        ZakoLogLevel.info.index,
        'Unpacked archive resources: covers=$coverCount, videos=${videoPaths.length}',
      ));
      reply.send((
        'done',
        UnpackedBackupPayload(
          jsonMap: parsed,
          restoredCoverCount: coverCount,
          restoredVideoPaths: List<String>.unmodifiable(videoPaths),
        ),
      ));
    } finally {
      input.closeSync();
    }
  } catch (e, st) {
    reply.send(('log', ZakoLogLevel.error.index, 'Unpack worker failed: $e\n$st'));
    reply.send(('error', '$e'));
  }
}

void _extractArchiveEntry(ArchiveFile entry, String targetPath) {
  final outFile = File(targetPath);
  outFile.parent.createSync(recursive: true);
  final out = OutputFileStream(targetPath);
  try {
    entry.writeContent(out, freeMemory: true);
    out.flush();
  } finally {
    out.closeSync();
    entry.clear();
  }
}

void _safeDeleteFile(String targetPath) {
  try {
    final f = File(targetPath);
    if (f.existsSync()) f.deleteSync();
  } catch (_) {}
}
