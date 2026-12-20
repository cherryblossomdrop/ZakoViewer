import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:quickjs_engine/quickjs_engine.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';

import 'js_bootstrap_lockdown.dart';
import 'js_plugin_manifest.dart';
import 'js_sandbox_runtime.dart';

/// QuickJS-NG (`quickjs_engine`) [JsEngineExecutor] isolated inside its own
/// dedicated background [Isolate]. Never runs JS on the main/UI isolate.
class QuickJsIsolateExecutor implements JsEngineExecutor {
  static final RegExp _kHostErrMarkerRe = RegExp(r'__ZAKO_HOST_ERR__:(\d+):');

  Isolate? _isolate;
  SendPort? _workerPort;
  ReceivePort? _hostReceivePort;
  ReceivePort? _exitReceivePort;
  JsHostRequestDispatcher? _onHostRequest;
  String _pluginId = '';
  bool _disposed = false;
  int _callSeq = 0;
  final Map<int, Completer<String>> _pendingCalls = {};
  final Map<int, Object> _hostErrors = {};
  final Set<int> _activeHttpReqs = {};
  final List<_CallWatchdog> _watchdogs = [];

  @override
  Future<void> initialize({
    required String pluginId,
    required String bootstrapScript,
    required String pluginSource,
    required JsSandboxPolicy policy,
    required JsHostRequestDispatcher onHostRequest,
  }) async {
    if (_disposed) {
      throw JsSandboxException(
        code: 'EXECUTOR_DISPOSED',
        pluginId: pluginId,
        message: 'QuickJS 执行器已释放',
      );
    }
    _pluginId = pluginId;
    _onHostRequest = onHostRequest;

    final hostPort = ReceivePort();
    _hostReceivePort = hostPort;
    final exitPort = ReceivePort();
    _exitReceivePort = exitPort;
    final readyCompleter = Completer<SendPort>();

    exitPort.listen((dynamic _) {
      if (!_disposed) {
        if (!readyCompleter.isCompleted) {
          readyCompleter.completeError(
            JsSandboxException(
              code: 'ISOLATE_CRASHED',
              pluginId: _pluginId,
              message: 'QuickJS 沙箱 Isolate 意外退出',
            ),
          );
        }
        unawaited(_failAllAndCleanup(code: 'ISOLATE_CRASHED', message: 'QuickJS 沙箱 Isolate 意外退出'));
      }
    });

    hostPort.listen((dynamic message) {
      if (message is SendPort) {
        if (!readyCompleter.isCompleted) {
          readyCompleter.complete(message);
        }
        return;
      }
      if (message is! Map) return;
      final kind = message['type'];
      if (kind == 'hostRequest') {
        _handleWorkerHostRequest(message);
      } else if (kind == 'callResult') {
        _handleWorkerCallResult(message);
      } else if (kind == 'initResult') {
        final callId = message['callId'] as int?;
        final completer = callId == null ? null : _pendingCalls.remove(callId);
        if (completer != null && !completer.isCompleted) {
          final ok = message['ok'] == true;
          if (ok) {
            completer.complete('');
          } else {
            completer.completeError(
              JsSandboxException(
                code: 'PLUGIN_INIT_FAILED',
                pluginId: _pluginId,
                message: (message['error'] ?? 'QuickJS 初始化失败').toString(),
              ),
            );
          }
        }
      }
    });

    try {
      _isolate = await Isolate.spawn<SendPort>(
        _quickJsWorkerMain,
        hostPort.sendPort,
        debugName: 'zako_qjs_$pluginId',
        errorsAreFatal: true,
        onExit: exitPort.sendPort,
      );
      _workerPort = await readyCompleter.future.timeout(policy.callTimeout);
      final initId = ++_callSeq;
      final initCompleter = Completer<String>();
      _pendingCalls[initId] = initCompleter;
      _workerPort!.send({
        'type': 'init',
        'callId': initId,
        'stackSize': policy.maxStackBytes,
        'memoryLimit': policy.memoryLimitBytes,
        'bootstrapScript': bootstrapScript,
        'pluginSource': pluginSource,
      });
      await initCompleter.future.timeout(
        policy.callTimeout,
        onTimeout: () {
          _pendingCalls.remove(initId);
          throw JsExecutionTimeoutException(policy.callTimeout, pluginId: _pluginId);
        },
      );
    } catch (e) {
      await _forceQuarantine();
      if (e is TimeoutException) {
        throw JsExecutionTimeoutException(policy.callTimeout, pluginId: _pluginId);
      }
      rethrow;
    }
  }

  @override
  Future<String> invokeMethod({
    required String methodName,
    required String argsJson,
    required Duration timeout,
  }) async {
    final worker = _workerPort;
    if (_disposed || worker == null) {
      throw JsSandboxException(
        code: 'EXECUTOR_DISPOSED',
        pluginId: _pluginId,
        message: 'QuickJS 执行器不可用',
      );
    }
    final callId = ++_callSeq;
    final completer = Completer<String>();
    _pendingCalls[callId] = completer;

    final watchdog = _CallWatchdog(
      timeout: timeout,
      onTimeout: () {
        final removed = _pendingCalls.remove(callId);
        if (removed != null && !removed.isCompleted) {
          removed.completeError(
            JsExecutionTimeoutException(timeout, pluginId: _pluginId),
          );
        }
        unawaited(_forceQuarantine());
      },
    );
    _watchdogs.add(watchdog);
    if (_activeHttpReqs.isEmpty) {
      watchdog.start();
    }

    worker.send({
      'type': 'invoke',
      'callId': callId,
      'methodName': methodName,
      'argsJson': argsJson,
    });

    try {
      return await completer.future;
    } finally {
      watchdog.cancel();
      _watchdogs.remove(watchdog);
      if (_pendingCalls.isEmpty) {
        _hostErrors.clear();
        _activeHttpReqs.clear();
      }
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final worker = _workerPort;
    _workerPort = null;
    if (worker != null) {
      try {
        worker.send({'type': 'dispose'});
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await _forceQuarantine();
  }

  void _handleWorkerCallResult(Map<dynamic, dynamic> message) {
    final callId = message['callId'] as int?;
    final completer = callId == null ? null : _pendingCalls.remove(callId);
    if (completer == null || completer.isCompleted) return;
    if (message['ok'] == true) {
      completer.complete((message['resultJson'] ?? 'null').toString());
    } else {
      final errorText = (message['error'] ?? 'JS execution error').toString();
      final match = _kHostErrMarkerRe.firstMatch(errorText);
      final hostErrId = match == null ? null : int.tryParse(match.group(1)!);
      final hostErr = hostErrId == null ? null : _hostErrors.remove(hostErrId);
      if (hostErr != null) {
        if (hostErr is CloudflareChallengeException) {
          completer.completeError(hostErr);
          return;
        }
        completer.completeError(hostErr);
        return;
      }
      completer.completeError(
        JsSandboxException(
          code: 'PLUGIN_RUNTIME_ERROR',
          pluginId: _pluginId,
          message: errorText,
        ),
      );
    }
  }

  void _handleWorkerHostRequest(Map<dynamic, dynamic> message) {
    final reqId = message['reqId'];
    final reqIdInt = reqId is int ? reqId : int.tryParse('$reqId');
    final op = (message['op'] ?? '').toString();
    final payloadJson = (message['payloadJson'] ?? '{}').toString();
    final handler = _onHostRequest;
    if (handler == null || _disposed || _workerPort == null) return;

    final isHttpOp = op == 'http.request';
    if (isHttpOp && reqIdInt != null) {
      _activeHttpReqs.add(reqIdInt);
      for (final w in _watchdogs) {
        w.pause();
      }
    }

    void settleHttpWatchdog() {
      if (!isHttpOp || reqIdInt == null) return;
      _activeHttpReqs.remove(reqIdInt);
      if (_activeHttpReqs.isEmpty && !_disposed) {
        for (final w in _watchdogs) {
          w.resume();
        }
      }
    }

    unawaited(
      Future<String>.sync(() => handler(op, payloadJson)).then(
        (resultJson) {
          settleHttpWatchdog();
          if (_disposed || _workerPort == null) return;
          _workerPort!.send({
            'type': 'hostReply',
            'reqId': reqId,
            'ok': true,
            'data': resultJson,
          });
        },
        onError: (Object err) {
          settleHttpWatchdog();
          if (_disposed || _workerPort == null) return;
          var errorPayload = err.toString();
          if (reqIdInt != null) {
            _hostErrors[reqIdInt] = err;
            errorPayload = '__ZAKO_HOST_ERR__:$reqIdInt:$errorPayload';
          }
          _workerPort!.send({
            'type': 'hostReply',
            'reqId': reqId,
            'ok': false,
            'data': errorPayload,
          });
        },
      ),
    );
  }

  Future<void> _failAllAndCleanup({
    required String code,
    required String message,
  }) async {
    _disposed = true;
    _workerPort = null;
    for (final w in _watchdogs) {
      w.cancel();
    }
    _watchdogs.clear();
    _activeHttpReqs.clear();
    _hostErrors.clear();
    for (final completer in _pendingCalls.values) {
      if (!completer.isCompleted) {
        completer.completeError(
          JsSandboxException(
            code: code,
            pluginId: _pluginId,
            message: message,
          ),
        );
      }
    }
    _pendingCalls.clear();
    _hostReceivePort?.close();
    _hostReceivePort = null;
    _exitReceivePort?.close();
    _exitReceivePort = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
  }

  Future<void> _forceQuarantine() => _failAllAndCleanup(
    code: 'EXECUTOR_QUARANTINED',
    message: '沙箱 Isolate 已熔断销毁',
  );
}

class _CallWatchdog {
  _CallWatchdog({required Duration timeout, required this.onTimeout})
    : _remaining = timeout;

  final void Function() onTimeout;
  Duration _remaining;
  Timer? _timer;
  Stopwatch? _elapsed;
  bool _cancelled = false;

  void start() {
    if (_cancelled || _timer != null) return;
    _elapsed = Stopwatch()..start();
    _timer = Timer(_remaining, () {
      _timer = null;
      if (!_cancelled) onTimeout();
    });
  }

  void pause() {
    if (_cancelled || _timer == null) return;
    _timer?.cancel();
    _timer = null;
    final spent = _elapsed?.elapsed ?? Duration.zero;
    _elapsed?.stop();
    _elapsed = null;
    final left = _remaining - spent;
    _remaining = left > const Duration(milliseconds: 50)
        ? left
        : const Duration(milliseconds: 50);
  }

  void resume() {
    if (_cancelled || _timer != null) return;
    start();
  }

  void cancel() {
    _cancelled = true;
    _timer?.cancel();
    _timer = null;
    _elapsed?.stop();
    _elapsed = null;
  }
}

void _quickJsWorkerMain(SendPort hostPort) {
  final workerPort = ReceivePort();
  hostPort.send(workerPort.sendPort);

  QuickJsRuntime2? runtime;
  JSInvokable? invokeExportFn;
  JSInvokable? settleHostFn;
  Timer? jobPumpTimer;

  void pumpJobs() {
    final rt = runtime;
    if (rt == null) return;
    try {
      rt.executePendingJob();
    } catch (_) {}
  }

  void cleanupRuntime() {
    jobPumpTimer?.cancel();
    jobPumpTimer = null;
    final inv = invokeExportFn;
    final stl = settleHostFn;
    invokeExportFn = null;
    settleHostFn = null;
    if (inv != null) {
      try {
        inv.free();
      } catch (_) {}
    }
    if (stl != null) {
      try {
        stl.free();
      } catch (_) {}
    }
    final rt = runtime;
    runtime = null;
    if (rt != null) {
      JavascriptRuntime.channelFunctionsRegistered.remove(
        rt.getEngineInstanceId(),
      );
      try {
        rt.dispose();
      } catch (_) {}
    }
  }

  workerPort.listen((dynamic msg) {
    if (msg is! Map) return;
    switch (msg['type']) {
      case 'init':
        final callId = msg['callId'] as int;
        try {
          final rt = QuickJsRuntime2(
            stackSize: msg['stackSize'] as int,
            memoryLimit: msg['memoryLimit'] as int,
          );
          runtime = rt;
          // Remove default ConsoleLog / SetTimeout bridge channels registered by init().
          final channels =
              JavascriptRuntime.channelFunctionsRegistered[rt.getEngineInstanceId()];
          channels?.remove('ConsoleLog');
          channels?.remove('SetTimeout');

          rt.onMessage(kJsHostRequestChannel, (dynamic rawArgs) {
            if (rawArgs is Map) {
              hostPort.send({
                'type': 'hostRequest',
                'reqId': rawArgs['reqId'],
                'op': rawArgs['op'],
                'payloadJson': rawArgs['payloadJson'],
              });
            }
          });
          rt.onMessage(kJsCallResultChannel, (dynamic rawArgs) {
            if (rawArgs is Map) {
              hostPort.send({
                'type': 'callResult',
                'callId': rawArgs['callId'],
                'ok': rawArgs['ok'],
                'resultJson': rawArgs['resultJson'],
                'error': rawArgs['error'],
              });
            }
          });

          final bootEval = rt.evaluate(
            msg['bootstrapScript'] as String,
            name: '<lockdown>',
          );
          if (bootEval.isError) {
            throw JsSandboxException(
              code: 'BOOTSTRAP_EVAL_FAILED',
              message: bootEval.stringResult,
            );
          }
          final bootHandles = bootEval.rawResult;
          if (bootHandles is! List || bootHandles.length < 2) {
            throw const JsSandboxException(
              code: 'BOOTSTRAP_HANDLES_INVALID',
              message: '内核锁定引导脚本未返回合法控制句柄',
            );
          }
          invokeExportFn = bootHandles[0] as JSInvokable;
          settleHostFn = bootHandles[1] as JSInvokable;

          final srcEval = rt.evaluate(
            msg['pluginSource'] as String,
            name: '<plugin>',
          );
          if (srcEval.isError) {
            throw JsSandboxException(
              code: 'PLUGIN_EVAL_FAILED',
              message: srcEval.stringResult,
            );
          }
          pumpJobs();
          jobPumpTimer = Timer.periodic(
            const Duration(milliseconds: 10),
            (_) => pumpJobs(),
          );
          hostPort.send({'type': 'initResult', 'callId': callId, 'ok': true});
        } catch (e) {
          cleanupRuntime();
          hostPort.send({
            'type': 'initResult',
            'callId': callId,
            'ok': false,
            'error': e.toString(),
          });
        }
        break;
      case 'invoke':
        final callId = msg['callId'] as int;
        final inv = invokeExportFn;
        if (inv == null) {
          hostPort.send({
            'type': 'callResult',
            'callId': callId,
            'ok': false,
            'error': 'QuickJS runtime not initialized',
          });
          return;
        }
        try {
          inv.invoke([
            callId,
            msg['methodName'] as String,
            msg['argsJson'] as String,
          ]);
          pumpJobs();
        } catch (e) {
          hostPort.send({
            'type': 'callResult',
            'callId': callId,
            'ok': false,
            'error': e.toString(),
          });
        }
        break;
      case 'hostReply':
        final stl = settleHostFn;
        if (stl == null) return;
        try {
          stl.invoke([
            msg['reqId'],
            msg['ok'] == true,
            (msg['data'] ?? '').toString(),
          ]);
          pumpJobs();
        } catch (_) {}
        break;
      case 'dispose':
        cleanupRuntime();
        workerPort.close();
        break;
    }
  });
}

// Keep jsonEncode referenced so linter never flags unused imports in worker helpers.
String encodeWorkerPayload(Object? value) => jsonEncode(value);
