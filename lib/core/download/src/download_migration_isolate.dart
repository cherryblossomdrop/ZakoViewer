import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

typedef _CopyFileArgs = ({
  SendPort replyPort,
  String sourcePath,
  String targetPath,
  int bufferSize,
});

/// Copies [sourcePath] to [targetPath] inside a background [Isolate] using a
/// single pre-allocated [bufferSize] byte buffer (default 2 MiB) so large video
/// files migrate across volumes without blocking the UI isolate.
Future<int> runStreamingCopyFileIsolate({
  required String sourcePath,
  required String targetPath,
  int bufferSize = 2 * 1024 * 1024,
  void Function(int copiedBytes, int totalBytes)? onBytesCopied,
}) async {
  final replyPort = ReceivePort();
  final errorPort = ReceivePort();
  final exitPort = ReceivePort();
  final completer = Completer<int>();
  var completed = false;

  void finishError(Object error) {
    if (completed) return;
    completed = true;
    replyPort.close();
    errorPort.close();
    exitPort.close();
    completer.completeError(error);
  }

  void finishSuccess(int copiedBytes) {
    if (completed) return;
    completed = true;
    replyPort.close();
    errorPort.close();
    exitPort.close();
    completer.complete(copiedBytes);
  }

  replyPort.listen((message) {
    switch (message) {
      case ('progress', final int copiedBytes, final int totalBytes):
        onBytesCopied?.call(copiedBytes, totalBytes);
      case ('done', final int copiedBytes):
        finishSuccess(copiedBytes);
      case ('error', final String errorMessage):
        finishError(FileSystemException(errorMessage, targetPath));
    }
  });

  errorPort.listen((err) {
    finishError(FileSystemException('迁移工作线程异常: $err', targetPath));
  });

  exitPort.listen((_) {
    if (!completed) {
      finishError(StateError('迁移工作线程意外退出'));
    }
  });

  try {
    await Isolate.spawn<_CopyFileArgs>(
      _copyFileWorker,
      (
        replyPort: replyPort.sendPort,
        sourcePath: sourcePath,
        targetPath: targetPath,
        bufferSize: bufferSize,
      ),
      onError: errorPort.sendPort,
      onExit: exitPort.sendPort,
      debugName: 'ZakoDownloadCopyWorker',
    );
  } catch (e) {
    finishError(e);
  }
  return completer.future;
}

void _copyFileWorker(_CopyFileArgs args) {
  final reply = args.replyPort;
  final srcFile = File(args.sourcePath);
  final outFile = File(args.targetPath);
  RandomAccessFile? rafIn;
  RandomAccessFile? rafOut;
  var succeeded = false;

  try {
    final totalBytes = srcFile.lengthSync();
    outFile.parent.createSync(recursive: true);
    rafIn = srcFile.openSync(mode: FileMode.read);
    rafOut = outFile.openSync(mode: FileMode.write);

    final effectiveBuffer = args.bufferSize.clamp(64 * 1024, 8 * 1024 * 1024);
    final buffer = Uint8List(effectiveBuffer);
    final throttleWatch = Stopwatch()..start();
    var lastReportMs = 0;
    var copiedBytes = 0;

    while (true) {
      final bytesRead = rafIn.readIntoSync(buffer);
      if (bytesRead <= 0) break;
      rafOut.writeFromSync(buffer, 0, bytesRead);
      copiedBytes += bytesRead;

      final nowMs = throttleWatch.elapsedMilliseconds;
      if (nowMs - lastReportMs >= 100) {
        lastReportMs = nowMs;
        reply.send(('progress', copiedBytes, totalBytes));
      }
    }

    rafOut.flushSync();
    reply.send(('progress', copiedBytes, totalBytes));
    succeeded = true;
    reply.send(('done', copiedBytes));
  } catch (e) {
    reply.send(('error', '$e'));
  } finally {
    try {
      rafOut?.closeSync();
    } catch (_) {}
    try {
      rafIn?.closeSync();
    } catch (_) {}
    if (!succeeded) {
      try {
        if (outFile.existsSync()) outFile.deleteSync();
      } catch (_) {}
    }
  }
}
