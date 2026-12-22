import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const int kMaxConnectHeaderBytes = 16 * 1024;
const int _kReaderHighWaterBytes = 256 * 1024;
const int _kReaderLowWaterBytes = 64 * 1024;

final RegExp _kConnectStatusRe = RegExp(r'^HTTP/\d\.\d\s+(\d{3})');

final class CanonicalRedirectRecord {
  const CanonicalRedirectRecord({required this.statusCode, required this.method, required this.location});
  final int statusCode;
  final String method;
  final Uri location;
}

sealed class CanonicalHttpControlException implements Exception {
  const CanonicalHttpControlException(this.message, {this.timeout});
  final String message;
  final Duration? timeout;
  @override
  String toString() => message;
}

final class CanonicalConnectTimeoutException extends CanonicalHttpControlException {
  const CanonicalConnectTimeoutException(super.message, Duration timeout) : super(timeout: timeout);
}

final class CanonicalSendTimeoutException extends CanonicalHttpControlException {
  const CanonicalSendTimeoutException(super.message, Duration timeout) : super(timeout: timeout);
}

final class CanonicalReceiveTimeoutException extends CanonicalHttpControlException {
  const CanonicalReceiveTimeoutException(super.message, Duration timeout) : super(timeout: timeout);
}

final class CanonicalRequestCancelledException extends CanonicalHttpControlException {
  const CanonicalRequestCancelledException(super.message);
}

/// Unified byte transport hiding differences between [Socket] and [RawSocket].
abstract interface class CanonicalByteTransport {
  bool get isClosed;
  void writeBytes(Uint8List data);
  Future<void> flush();
  void destroy();
  StreamSubscription<Uint8List> listenBytes({
    required void Function(Uint8List chunk) onData,
    required void Function(Object error, StackTrace stackTrace) onError,
    required void Function() onDone,
  });
}

/// [CanonicalByteTransport] backed by a standard [Socket] or [SecureSocket].
final class IoSocketByteTransport implements CanonicalByteTransport {
  IoSocketByteTransport(this._socket);
  final Socket _socket;
  bool _closed = false;

  @override
  bool get isClosed => _closed;

  @override
  void writeBytes(Uint8List data) {
    if (!_closed && data.isNotEmpty) _socket.add(data);
  }

  @override
  Future<void> flush() async {
    if (!_closed) await _socket.flush();
  }

  @override
  void destroy() {
    if (_closed) return;
    _closed = true;
    _socket.destroy();
  }

  @override
  StreamSubscription<Uint8List> listenBytes({
    required void Function(Uint8List chunk) onData,
    required void Function(Object error, StackTrace stackTrace) onError,
    required void Function() onDone,
  }) => _socket.listen(onData, onError: onError, onDone: onDone);
}

/// [CanonicalByteTransport] backed by a [RawSocket] / [RawSecureSocket] tunnel.
final class RawSocketByteTransport implements CanonicalByteTransport {
  RawSocketByteTransport(this._socket);
  final RawSocket _socket;
  final Queue<Uint8List> _writeQueue = Queue<Uint8List>();
  final StreamController<Uint8List> _readController = StreamController<Uint8List>();
  StreamSubscription<RawSocketEvent>? _rawSub;
  Completer<void>? _flushCompleter;
  bool _closed = false;

  @override
  bool get isClosed => _closed;

  @override
  void writeBytes(Uint8List data) {
    if (_closed || data.isEmpty) return;
    _writeQueue.add(data);
    _drainWrites();
  }

  @override
  Future<void> flush() {
    if (_closed || _writeQueue.isEmpty) return Future<void>.value();
    return (_flushCompleter ??= Completer<void>()).future;
  }

  void _drainWrites() {
    while (!_closed && _writeQueue.isNotEmpty) {
      final front = _writeQueue.first;
      final written = _socket.write(front);
      if (written >= front.length) {
        _writeQueue.removeFirst();
      } else {
        if (written > 0) {
          _writeQueue
            ..removeFirst()
            ..addFirst(Uint8List.sublistView(front, written));
        }
        _socket.writeEventsEnabled = true;
        return;
      }
    }
    _completeFlush();
  }

  void _completeFlush([Object? error]) {
    final c = _flushCompleter;
    if (c == null || c.isCompleted) return;
    _flushCompleter = null;
    error != null ? c.completeError(error) : c.complete();
  }

  @override
  void destroy() {
    if (_closed) return;
    _closed = true;
    _writeQueue.clear();
    _completeFlush(const SocketException('Socket destroyed'));
    unawaited(_rawSub?.cancel());
    _socket.shutdown(SocketDirection.both);
    unawaited(_socket.close());
    if (!_readController.isClosed) unawaited(_readController.close());
  }

  @override
  StreamSubscription<Uint8List> listenBytes({
    required void Function(Uint8List chunk) onData,
    required void Function(Object error, StackTrace stackTrace) onError,
    required void Function() onDone,
  }) {
    _readController
      ..onPause = () {
        if (!_closed) _socket.readEventsEnabled = false;
      }
      ..onResume = () {
        if (!_closed) _socket.readEventsEnabled = true;
      };
    _rawSub = _socket.listen(
      (event) {
        if (_closed) return;
        if (event == RawSocketEvent.read) {
          while (!_closed) {
            final chunk = _socket.read();
            if (chunk == null || chunk.isEmpty) break;
            if (!_readController.isClosed) _readController.add(chunk);
          }
        } else if (event == RawSocketEvent.write) {
          _drainWrites();
        } else if (event == RawSocketEvent.readClosed ||
            event == RawSocketEvent.closed) {
          _closed = true;
          _completeFlush(const SocketException('Connection closed'));
          if (!_readController.isClosed) unawaited(_readController.close());
        }
      },
      onError: (Object err, StackTrace st) {
        _closed = true;
        _completeFlush(err);
        if (!_readController.isClosed) {
          _readController.addError(err, st);
          unawaited(_readController.close());
        }
      },
      onDone: () {
        _closed = true;
        _completeFlush(const SocketException('Connection closed'));
        if (!_readController.isClosed) unawaited(_readController.close());
      },
    );
    return _readController.stream.listen(onData, onError: onError, onDone: onDone);
  }
}

/// Persistent single-subscription reader supporting Keep-Alive, idle EOF
/// monitoring, and read backpressure.
final class CanonicalSocketReader {
  CanonicalSocketReader(this.transport) {
    _sub = transport.listenBytes(
      onData: _onData,
      onError: _onError,
      onDone: _onDone,
    );
  }

  final CanonicalByteTransport transport;
  final Queue<Uint8List> _chunks = Queue<Uint8List>();
  int _headOffset = 0;
  int _bufferedBytes = 0;
  bool _eof = false;
  Object? _error;
  StackTrace? _stackTrace;
  Completer<void>? _waiter;
  void Function()? _idleDeadCallback;
  late final StreamSubscription<Uint8List> _sub;

  bool get isEof => _eof;
  bool get hasBuffered => _bufferedBytes > 0;
  bool get isClosed => transport.isClosed || _eof;

  void setIdleCallback(void Function() onDead) {
    _idleDeadCallback = onDead;
    if (_eof || _error != null || _bufferedBytes > 0) {
      _fireIdleDead();
      return;
    }
    if (_sub.isPaused) _sub.resume();
  }

  void clearIdleCallback() => _idleDeadCallback = null;

  void _fireIdleDead() {
    final cb = _idleDeadCallback;
    _idleDeadCallback = null;
    cb?.call();
  }

  void _notifyWaiter() {
    final w = _waiter;
    if (w != null && !w.isCompleted) {
      _waiter = null;
      w.complete();
    }
  }

  void _onData(Uint8List chunk) {
    if (chunk.isEmpty) return;
    if (_idleDeadCallback != null) {
      _fireIdleDead();
      transport.destroy();
      return;
    }
    _chunks.add(chunk);
    _bufferedBytes += chunk.length;
    if (_bufferedBytes >= _kReaderHighWaterBytes && !_sub.isPaused) _sub.pause();
    _notifyWaiter();
  }

  void _onError(Object error, StackTrace stackTrace) {
    _error = error;
    _stackTrace = stackTrace;
    _eof = true;
    _fireIdleDead();
    _notifyWaiter();
  }

  void _onDone() {
    _eof = true;
    _fireIdleDead();
    _notifyWaiter();
  }

  Future<void> _waitForData({Duration? timeout}) async {
    while (_bufferedBytes == 0 && !_eof) {
      final w = (_waiter ??= Completer<void>());
      timeout != null ? await w.future.timeout(timeout) : await w.future;
    }
    if (_bufferedBytes == 0 && _error != null) {
      Error.throwWithStackTrace(_error!, _stackTrace ?? StackTrace.current);
    }
  }

  void _maybeResume() {
    if (!_eof && _bufferedBytes <= _kReaderLowWaterBytes && _sub.isPaused) {
      _sub.resume();
    }
  }

  Future<Uint8List?> readSome({int? maxBytes, Duration? timeout}) async {
    await _waitForData(timeout: timeout);
    if (_bufferedBytes == 0) return null;
    final front = _chunks.first;
    final avail = front.length - _headOffset;
    final take = (maxBytes != null && maxBytes < avail) ? maxBytes : avail;
    final out = (_headOffset == 0 && take == front.length)
        ? front
        : Uint8List.sublistView(front, _headOffset, _headOffset + take);
    _headOffset += take;
    _bufferedBytes -= take;
    if (_headOffset >= front.length) {
      _chunks.removeFirst();
      _headOffset = 0;
    }
    _maybeResume();
    return out;
  }

  Future<String?> readLine({int maxBytes = 8192, Duration? timeout}) async {
    final bytes = BytesBuilder(copy: false);
    while (true) {
      await _waitForData(timeout: timeout);
      if (_bufferedBytes == 0) {
        if (bytes.length == 0) return null;
        throw const HttpException('Connection closed before CRLF line ending');
      }
      final front = _chunks.first;
      final lfIdx = front.indexOf(0x0A, _headOffset);
      if (lfIdx != -1) {
        final take = lfIdx - _headOffset + 1;
        if (bytes.length + take > maxBytes) {
          throw const HttpException('HTTP line exceeded maximum length');
        }
        bytes.add(Uint8List.sublistView(front, _headOffset, lfIdx + 1));
        _headOffset += take;
        _bufferedBytes -= take;
        if (_headOffset >= front.length) {
          _chunks.removeFirst();
          _headOffset = 0;
        }
        _maybeResume();
        final line = bytes.takeBytes();
        var end = line.length - 1;
        if (end > 0 && line[end - 1] == 0x0D) end--;
        return latin1.decode(Uint8List.sublistView(line, 0, end));
      }
      final avail = front.length - _headOffset;
      if (bytes.length + avail > maxBytes) {
        throw const HttpException('HTTP line exceeded maximum length');
      }
      bytes.add(Uint8List.sublistView(front, _headOffset, front.length));
      _chunks.removeFirst();
      _headOffset = 0;
      _bufferedBytes -= avail;
      _maybeResume();
    }
  }

  void dispose() {
    _idleDeadCallback = null;
    _eof = true;
    _notifyWaiter();
    unawaited(_sub.cancel());
    transport.destroy();
  }
}

/// Opens an HTTP `CONNECT` tunnel using [RawSocket] and upgrades to strict TLS
/// via [RawSecureSocket.secure] without losing any ServerHello bytes.
Future<CanonicalSocketReader> openHttpsConnectTunnel({
  required String proxyHost,
  required int proxyPort,
  required String targetHost,
  required Uint8List connectRequestBytes,
  required Duration? connectTimeout,
  required bool Function() isCancelled,
  required void Function(ConnectionTask<RawSocket>? task) onRawTask,
  required Future<T> Function<T>(Future<T> future, Duration? timeout) withTimeout,
  required Exception Function() cancelledError,
}) async {
  final task = await withTimeout(
    RawSocket.startConnect(proxyHost, proxyPort),
    connectTimeout,
  );
  onRawTask(task);
  RawSocket? raw;
  StreamSubscription<RawSocketEvent>? sub;
  try {
    final socket = await withTimeout(task.socket, connectTimeout);
    raw = socket;
    if (isCancelled()) throw cancelledError();
    var offset = 0;
    while (offset < connectRequestBytes.length) {
      offset += socket.write(
        connectRequestBytes,
        offset,
        connectRequestBytes.length - offset,
      );
      if (offset < connectRequestBytes.length) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    // Read 1 byte at a time so zero TLS ServerHello bytes are over-read.
    final headerBuf = <int>[];
    final headerDone = Completer<void>();
    sub = socket.listen(
      (event) {
        if (event == RawSocketEvent.read && !headerDone.isCompleted) {
          while (socket.available() > 0) {
            final b = socket.read(1);
            if (b == null || b.isEmpty) break;
            headerBuf.add(b[0]);
            if (headerBuf.length > kMaxConnectHeaderBytes) {
              headerDone.completeError(const HttpException('CONNECT response too large'));
              return;
            }
            final len = headerBuf.length;
            if (len >= 4 &&
                headerBuf[len - 4] == 0x0D &&
                headerBuf[len - 3] == 0x0A &&
                headerBuf[len - 2] == 0x0D &&
                headerBuf[len - 1] == 0x0A) {
              headerDone.complete();
              return;
            }
          }
        } else if ((event == RawSocketEvent.readClosed ||
                event == RawSocketEvent.closed) &&
            !headerDone.isCompleted) {
          headerDone.completeError(const HttpException('Proxy closed during CONNECT'));
        }
      },
      onError: (Object err, StackTrace st) {
        if (!headerDone.isCompleted) headerDone.completeError(err, st);
      },
      onDone: () {
        if (!headerDone.isCompleted) {
          headerDone.completeError(const HttpException('Proxy closed during CONNECT'));
        }
      },
    );

    await withTimeout(headerDone.future, connectTimeout);
    final firstLine = latin1.decode(headerBuf).split('\r\n').first;
    final status = int.tryParse(_kConnectStatusRe.firstMatch(firstLine)?.group(1) ?? '');
    if (status != 200) {
      throw HttpException('Proxy CONNECT rejected ($status): $firstLine');
    }
    if (isCancelled()) throw cancelledError();

    // Pass unpaused subscription directly so RawSecureSocket receives TLS data.
    final secure = await withTimeout(
      RawSecureSocket.secure(socket, subscription: sub, host: targetHost),
      connectTimeout,
    );
    raw = null;
    sub = null;
    return CanonicalSocketReader(RawSocketByteTransport(secure));
  } catch (_) {
    unawaited(sub?.cancel());
    raw?.shutdown(SocketDirection.both);
    await raw?.close();
    task.cancel();
    rethrow;
  } finally {
    onRawTask(null);
  }
}
