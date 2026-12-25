import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:zako_viewer/core/cdn/cdn_api.dart';
import 'package:zako_viewer/core/cover/cover_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/player/player_api.dart';
import 'package:zako_viewer/features/settings/settings_api.dart'; 

class _FakeDiagnosticKernel implements PlayerKernel, PlayerKernelDiagnostics {
  final _pos = StreamController<Duration>.broadcast();
  final _dur = StreamController<Duration>.broadcast();
  final _buf = StreamController<Duration>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _buffering = StreamController<bool>.broadcast();
  final _speed = StreamController<int?>.broadcast();
  final _completed = StreamController<bool>.broadcast();
  final _size = StreamController<PlayerVideoSize>.broadcast();
  final _error = StreamController<String>.broadcast();
  final _log = StreamController<PlayerKernelLogEntry>.broadcast();

  String? lastHwDec;
  Object? hwDecError;
  bool disposed = false;

  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<Duration> get durationStream => _dur.stream;
  @override
  Stream<Duration> get bufferStream => _buf.stream;
  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Stream<bool> get bufferingStream => _buffering.stream;
  @override
  Stream<int?> get bufferingSpeedStream => _speed.stream;
  @override
  Stream<bool> get completedStream => _completed.stream;
  @override
  Stream<PlayerVideoSize> get videoSizeStream => _size.stream;
  @override
  Stream<String> get errorStream => _error.stream;
  @override
  Stream<PlayerKernelLogEntry> get logStream => _log.stream;
  @override
  PlayerVideoHandle? get videoController => null;

  void emitPosition(Duration d) => _pos.add(d);
  void emitDuration(Duration d) => _dur.add(d);
  void emitBuffer(Duration d) => _buf.add(d);
  void emitBuffering(bool b) => _buffering.add(b);
  void emitVideoSize(int w, int h) => _size.add(PlayerVideoSize(width: w, height: h));
  void emitError(String err) => _error.add(err);
  void emitLog(String prefix, String level, String text) =>
      _log.add(PlayerKernelLogEntry(prefix: prefix, level: level, text: text));

  @override
  Future<void> open(
    String uriOrPath, {
    Map<String, String> headers = const {},
    bool autoPlay = true,
    Duration? initialPosition,
  }) async {}
  @override
  Future<void> play() async => _playing.add(true);
  @override
  Future<void> pause() async => _playing.add(false);
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<void> setVolume(double volumeZeroToOne) async {}
  @override
  Future<void> setHardwareDecoding(String hwDecMode) async {
    lastHwDec = hwDecMode;
    if (hwDecError != null) throw hwDecError!;
  }

  @override
  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    await _pos.close();
    await _dur.close();
    await _buf.close();
    await _playing.close();
    await _buffering.close();
    await _speed.close();
    await _completed.close();
    await _size.close();
    await _error.close();
    await _log.close();
  }
}

class _OkCounter extends Notifier<int> {
  @override
  int build() => 0;
  void inc() => state++;
}

void main() {
  group('1. Global log redactor', () {
    test('redacts URL sensitive keys, Authorization, Cookie, Set-Cookie while preserving diagnostic params', () {
      const rawUrl =
          'https://cdn.example.com/hls/master.m3u8'
          '?t=tt11&s=ss22&token=tok33&key=k44&sig=sg55&sign=sn66'
          '&signature=sig77&auth=au88&authorization=az99&pass=pa10'
          '&password=pw11&pwd=pd12&cookie=ck13&secret=sc14&jwt=jw15'
          '&session=se16&session_id=sid17&access_token=at18&apikey=ak19'
          '&api_key=ak20&page=2&order=mv&quality=1080P&status=200&line=1';
      final exc = HttpException('GET failed for $rawUrl');
      final combined =
          '$exc | Authorization: Bearer secret_bearer_999 '
          '| Cookie: cf_clearance=cf_val_888; sid=abc '
          '| Set-Cookie: session_id=set_val_777; HttpOnly';

      final masked = redactLogMessage(combined);

      for (final secret in const [
        'tt11', 'ss22', 'tok33', 'k44', 'sg55', 'sn66', 'sig77', 'au88',
        'az99', 'pa10', 'pw11', 'pd12', 'ck13', 'sc14', 'jw15', 'se16',
        'sid17', 'at18', 'ak19', 'ak20', 'secret_bearer_999', 'cf_val_888',
        'set_val_777',
      ]) {
        expect(masked, isNot(contains(secret)), reason: 'leaked $secret');
      }

      expect(masked, contains('https://cdn.example.com/hls/master.m3u8'));
      expect(masked, contains('t=[REDACTED]'));
      expect(masked, contains('s=[REDACTED]'));
      expect(masked, contains('token=[REDACTED]'));
      expect(masked, contains('api_key=[REDACTED]'));
      expect(masked, contains('Authorization: [REDACTED]'));
      expect(masked, contains('Cookie: [REDACTED]'));
      expect(masked, contains('Set-Cookie: [REDACTED]'));
      expect(masked, contains('page=2'));
      expect(masked, contains('order=mv'));
      expect(masked, contains('quality=1080P'));
      expect(masked, contains('status=200'));
      expect(masked, contains('line=1'));

      expect(extractLogHost(rawUrl), 'cdn.example.com');
      expect(redactUrlForLog(rawUrl), contains('token=[REDACTED]'));
      expect(redactUrlForLog(rawUrl), isNot(contains('tok33')));
      expect(redactLogMessage('items=12, elapsedMs=45, status=200'), 'items=12, elapsedMs=45, status=200');
    });

    test('LogsNotifier and FileLogSink enforce global redaction', () async {
      final dir = Directory.systemTemp.createTempSync('zako_v301_log_redact_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final sink = FileLogSink(
        logsDir: dir.path,
        appVersion: '3.0.1',
        buildNumber: 101,
        buildMode: 'debug',
      );
      await sink.initialize(platformLabel: 'windows');
      final container = ProviderContainer(
        overrides: [zakoLogSinkProvider.overrideWithValue(sink)],
      );
      addTearDown(container.dispose);

      container.read(logsProvider.notifier).warn(
        'TestDomain',
        'GET https://media.example.com/v?t=abc&s=def&token=ghi&page=3&order=mv Authorization: Bearer zzz',
      );
      await sink.flush();

      final inMem = container.read(logsProvider).last.message;
      expect(inMem, contains('token=[REDACTED]'));
      expect(inMem, contains('page=3&order=mv'));
      expect(inMem, isNot(contains('zzz')));
      final onDisk = File(sink.filePath).readAsStringSync();
      expect(onDisk, contains('Authorization: [REDACTED]'));
      expect(onDisk, isNot(contains('abc')));
      expect(onDisk, isNot(contains('ghi')));
    });
  });

  group('2. Burst rate limiter', () {
    test('caps 50 rapid mpv warnings to 12 and emits suppressed 38 summary', () {
      var now = DateTime(2026, 12, 21, 18, 0, 0);
      final limiter = LogBurstRateLimiter(
        window: const Duration(seconds: 10),
        maxPerWindow: 12,
        clock: () => now,
      );
      final emitted = <({String level, String tag, String message})>[];
      for (var i = 0; i < 50; i++) {
        emitted.addAll(
          limiter.accept(
            sourceKey: 'mpv',
            level: 'WARN',
            tag: 'Libmpv',
            message: '[ffmpeg] frame drop #$i',
          ),
        );
      }
      expect(emitted.length, 12);

      // Next entry from a different source flushes the summary without reopening the window.
      final flushedByOther = limiter.accept(
        sourceKey: 'local_proxy',
        level: 'WARN',
        tag: 'LocalStreamProxy',
        message: 'upstream 502',
      );
      expect(flushedByOther.length, 2);
      expect(flushedByOther.first.message, '[mpv] suppressed 38 messages');
      expect(flushedByOther.last.tag, 'LocalStreamProxy');

      // Same window still capped for mpv.
      expect(
        limiter.accept(
          sourceKey: 'mpv',
          level: 'WARN',
          tag: 'Libmpv',
          message: '[ffmpeg] still noisy',
        ),
        isEmpty,
      );

      // Advancing past window rolls over and emits the pending drop count.
      now = now.add(const Duration(seconds: 11));
      final rolled = limiter.accept(
        sourceKey: 'mpv',
        level: 'WARN',
        tag: 'Libmpv',
        message: '[ffmpeg] recovered',
      );
      expect(rolled.length, 2);
      expect(rolled.first.message, '[mpv] suppressed 1 messages');
      expect(rolled.last.message, '[ffmpeg] recovered');
    });

    test('LogsNotifier automatically rate-limits Libmpv tag', () {
      var now = DateTime(2026, 12, 21, 18, 5, 0);
      final sink = InMemoryLogSink(initial: const []);
      final container = ProviderContainer(
        overrides: [
          zakoLogSinkProvider.overrideWithValue(sink),
          logsProvider.overrideWith(
            () => LogsNotifier(
              throttler: LogRepeatThrottler(clock: () => now),
              burstLimiter: LogBurstRateLimiter(
                window: const Duration(seconds: 10),
                maxPerWindow: 12,
                clock: () => now,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final logs = container.read(logsProvider.notifier);
      for (var i = 0; i < 50; i++) {
        logs.warn('Libmpv', '[demux] warning #$i');
      }
      expect(container.read(logsProvider).length, 12);
      logs.flushThrottled();
      final records = container.read(logsProvider);
      expect(records.length, 13);
      expect(records.last.message, contains('suppressed 38 messages'));
    });
  });

  group('3. PlayerSessionDiagnosticTracker & kernel diagnostics', () {
    test('logs open metadata, firstFrame, >5s stall snapshot, 15s repeat, recovery, and mpv level filter', () async {
      var now = DateTime(2026, 12, 21, 18, 10, 0);
      final entries = <({ZakoLogLevel level, String tag, String msg})>[];
      final tracker = PlayerSessionDiagnosticTracker(
        sessionId: 's_1',
        videoId: 'vid_1',
        clock: () => now,
        onLog: (level, tag, msg) => entries.add((level: level, tag: tag, msg: msg)),
      );
      addTearDown(tracker.dispose);

      tracker.onOpen(
        sourceId: 'src_demo',
        streamType: 'hls',
        isLocalFile: false,
        usesProxy: true,
        proxyReason: 'engine_proxy_enabled',
        targetUriOrPath: 'https://edge.example.com/live/stream.m3u8?token=hidden123&page=1',
        headers: const {'Referer': 'https://ref.example.com/', 'User-Agent': 'Zako'},
        hwDecMode: 'auto-safe',
        autoPlay: true,
        lineName: '线路 1',
        qualityLabel: '1080P',
      );
      final openMsg = entries.single.msg;
      expect(openMsg, contains('line=线路 1'));
      expect(openMsg, contains('quality=1080P'));
      expect(openMsg, contains('host=edge.example.com'));
      expect(openMsg, contains('headerKeys=Referer|User-Agent'));
      expect(openMsg, contains('refererHost=ref.example.com'));
      expect(openMsg, contains('proxyMode=direct'));
      expect(openMsg, contains('proxy=true'));
      expect(openMsg, contains('proxyReason=engine_proxy_enabled'));
      expect(openMsg, isNot(contains('hidden123')));
      expect(openMsg, isNot(contains('https://ref.example.com/')));

      now = now.add(const Duration(milliseconds: 620));
      tracker.onFirstFrameCandidate(positionSeconds: 0.1);
      tracker.onFirstFrameCandidate(positionSeconds: 1.0); // Emits only once.
      expect(entries.where((e) => e.msg.contains('firstFrame:')).length, 1);
      expect(entries.last.msg, contains('elapsedMs=620'));

      tracker.updateMetrics(positionSeconds: 12.5, bufferedSeconds: 14.0, durationSeconds: 120.0);
      tracker.onBufferingChanged(true);
      now = now.add(const Duration(seconds: 4));
      tracker.evaluateStall(now: now);
      expect(entries.where((e) => e.msg.contains('stall:')), isEmpty);

      now = now.add(const Duration(seconds: 2)); // Total 6s > 5s threshold.
      tracker.evaluateStall(now: now);
      final stallLog = entries.last;
      expect(stallLog.level, ZakoLogLevel.warn);
      expect(stallLog.msg, contains('stall:'));
      expect(stallLog.msg, contains('posMs=12500'));
      expect(stallLog.msg, contains('bufferedMs=14000'));
      expect(stallLog.msg, contains('hasFirstFrame=true'));
      expect(stallLog.msg, contains('durationMs=120000'));

      now = now.add(const Duration(seconds: 10)); // Within 15s repeat window.
      tracker.evaluateStall(now: now);
      expect(entries.where((e) => e.msg.contains('stall:')).length, 1);

      now = now.add(const Duration(seconds: 6)); // Total 16s >= 15s repeat interval.
      tracker.evaluateStall(now: now);
      expect(entries.where((e) => e.msg.contains('stall:')).length, 2);

      now = now.add(const Duration(seconds: 1));
      tracker.onBufferingChanged(false);
      expect(entries.last.msg, contains('stallRecovered:'));

      // mpv level filtering: ignore debug/v/info/trace, keep warn/error + redact.
      tracker.onKernelLog(const PlayerKernelLogEntry(prefix: 'cplayer', level: 'debug', text: 'skip debug'));
      tracker.onKernelLog(const PlayerKernelLogEntry(prefix: 'cplayer', level: 'v', text: 'skip v'));
      tracker.onKernelLog(const PlayerKernelLogEntry(prefix: 'cplayer', level: 'info', text: 'skip info'));
      tracker.onKernelLog(const PlayerKernelLogEntry(prefix: 'cplayer', level: 'trace', text: 'skip trace'));
      tracker.onKernelLog(const PlayerKernelLogEntry(prefix: 'ffmpeg', level: 'warn', text: 'GET https://cdn.example.com/a.ts?token=mpvsec'));
      tracker.onKernelLog(const PlayerKernelLogEntry(prefix: 'vo', level: 'error', text: 'hwdec fallback triggered'));
      final mpvLogs = entries.where((e) => e.tag == 'Libmpv').toList();
      expect(mpvLogs.length, 2);
      expect(mpvLogs.first.level, ZakoLogLevel.warn);
      expect(mpvLogs.first.msg, contains('[ffmpeg]'));
      expect(mpvLogs.first.msg, contains('token=[REDACTED]'));
      expect(mpvLogs.first.msg, isNot(contains('mpvsec')));
      expect(mpvLogs.last.level, ZakoLogLevel.warn); // hwdec fallback forced WARN.
    });

    test('PlayerKernelSessionController forwards diagnostic kernel errors, logs, and hwdec failures', () async {
      final kernel = _FakeDiagnosticKernel()..hwDecError = StateError('unsupported hwdec');
      final proxy = LocalStreamProxy();
      final logs = <({ZakoLogLevel level, String tag, String msg})>[];
      final ctrl = PlayerKernelSessionController(
        kernel: kernel,
        streamProxy: proxy,
        videoId: 'vid_diag',
        onLog: (level, tag, msg) => logs.add((level: level, tag: tag, msg: msg)),
      );
      addTearDown(() async {
        await ctrl.dispose();
        await proxy.dispose();
      });

      await ctrl.openResolvedSource(
        source: const ResolvedPlaybackSource(
          uriOrPath: 'https://edge.example.com/video.mp4',
          isLocalFile: false,
          selectedNode: CdnNode(index: 0, name: '线路 1', url: 'https://edge.example.com/video.mp4'),
          headers: {'Referer': 'https://example.com/'},
          usesProxy: false,
          proxyReason: 'libmpv_direct',
        ),
        hwDecMode: 'd3d11va',
        autoPlay: true,
        sourceId: 'src_test',
        qualityLabel: '720P',
      );
      kernel.emitError('decode error token=errsecret');
      kernel.emitLog('ffmpeg', 'error', '403 Forbidden Cookie: secret_ck=1');
      kernel.emitLog('cplayer', 'info', 'ignored info');
      kernel.emitVideoSize(1280, 720);
      kernel.emitDuration(const Duration(seconds: 60));
      kernel.emitPosition(const Duration(seconds: 1));
      kernel.emitBuffer(const Duration(seconds: 10));
      kernel.emitBuffering(false);
      await Future<void>.delayed(Duration.zero);

      expect(logs.any((e) => e.msg.contains('hwdecFallback:')), isTrue);
      expect(logs.any((e) => e.msg.contains('kernelError:') && e.msg.contains('token=[REDACTED]')), isTrue);
      expect(logs.any((e) => e.tag == 'Libmpv' && e.msg.contains('Cookie: [REDACTED]')), isTrue);
      expect(logs.any((e) => e.msg.contains('ignored info')), isFalse);
      expect(logs.any((e) => e.msg.contains('firstFrame:')), isTrue);
    });
  });

  group('4. Export header, error/lifecycle observers & CDN summary', () {
    test('export header includes Platform, OS, dynamic InstalledPlugins, AutoCheckUpdate without secrets', () {
      final exportedEmpty = buildDiagnosticExportText(
        const [],
        appVersion: '3.0.1',
        buildNumber: 101,
        sessionId: 'abc123',
        installedPlugins: const [],
        autoCheckUpdate: false,
      );
      expect(exportedEmpty, contains('# Platform:'));
      expect(exportedEmpty, contains('# OS:'));
      expect(exportedEmpty, contains('# InstalledPlugins: none'));
      expect(exportedEmpty, contains('# AutoCheckUpdate: false'));

      final exported = buildDiagnosticExportText(
        [
          LogRecord.now(
            level: 'INFO',
            tag: 'Net',
            message: 'GET https://a.example.com/x?sig=secretSig&page=1',
          ),
        ],
        appVersion: '3.0.1',
        buildNumber: 101,
        sessionId: 'abc123',
        installedPlugins: const ['demo_plugin@1.2.3[enabled]', 'alt_plugin@0.9.0[disabled]'],
        autoCheckUpdate: true,
        contextSummary: const {'ActiveSource': 'demo_plugin'},
      );
      expect(exported, contains('# InstalledPlugins: demo_plugin@1.2.3[enabled], alt_plugin@0.9.0[disabled]'));
      expect(exported, contains('# AutoCheckUpdate: true'));
      expect(exported, contains('sig=[REDACTED]'));
      expect(exported, contains('page=1'));
      expect(exported, isNot(contains('secretSig')));
    });

    test('global error hooks, ProviderObserver, and AppLifecycleLogObserver capture only relevant events', () async {
      final sink = InMemoryLogSink(initial: const []);
      var forwardedToPrev = false;
      final savedFlutterOnError = FlutterError.onError;
      FlutterError.onError = (_) => forwardedToPrev = true;
      final restore = installGlobalErrorHooks(logSink: sink);
      addTearDown(() {
        restore();
        FlutterError.onError = savedFlutterOnError;
      });

      FlutterError.onError?.call(
        FlutterErrorDetails(
          exception: const FormatException('bad payload token=flutSecret'),
          stack: StackTrace.current,
          library: 'test_lib',
        ),
      );
      expect(forwardedToPrev, isTrue);
      PlatformDispatcher.instance.onError?.call(
        StateError('async boom Cookie: platSecret=1'),
        StackTrace.current,
      );
      await Future<void>.delayed(Duration.zero);

      final errLogs = sink.initialRecords();
      expect(errLogs.any((r) => r.tag == 'GlobalError' && r.message.contains('token=[REDACTED]')), isTrue);
      expect(errLogs.any((r) => r.tag == 'GlobalError' && r.message.contains('Cookie: [REDACTED]')), isTrue);
      expect(errLogs.any((r) => r.message.contains('flutSecret') || r.message.contains('platSecret')), isFalse);
      expect(summarizeErrorStack(StackTrace.fromString('a\nb\nc\nd\ne\nf\ng\nh')).split(' | ').length, 6);

      final observerSink = InMemoryLogSink(initial: const []);
      final okProvider = NotifierProvider<_OkCounter, int>(_OkCounter.new, name: 'okCounter');
      final failProvider = Provider<int>((ref) => throw StateError('provFail token=pvSec'), name: 'brokenProv');
      final container = ProviderContainer(observers: [ZakoProviderErrorObserver(observerSink)]);
      addTearDown(container.dispose);

      container.read(okProvider.notifier).inc();
      container.read(okProvider.notifier).inc();
      expect(observerSink.initialRecords(), isEmpty); // Normal updates are never logged.

      expect(() => container.read(failProvider), throwsA(isA<Object>()));
      await Future<void>.delayed(Duration.zero);
      expect(
        observerSink.initialRecords().any((r) => r.tag == 'ProviderError' && r.message.contains('token=[REDACTED]')),
        isTrue,
      );

      final lifecycleEvents = <String>[];
      final life = AppLifecycleLogObserver(
        initialState: AppLifecycleState.resumed,
        onLog: (level, tag, message) => lifecycleEvents.add('$level|$tag|$message'),
      );
      life.didChangeAppLifecycleState(AppLifecycleState.resumed);
      life.didChangeAppLifecycleState(AppLifecycleState.paused);
      life.didChangeAppLifecycleState(AppLifecycleState.paused);
      life.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(lifecycleEvents.length, 2);
      expect(lifecycleEvents.first, contains('state=paused, prev=resumed'));
      expect(lifecycleEvents.last, contains('state=resumed, prev=paused'));
    });

    test('CDN probe round summary records manifest/segment mode, per-line metrics, error types, and reason', () {
      const nodes = [
        CdnNode(
          index: 0,
          name: '线路 1',
          url: 'https://cdn1.example.com/master.m3u8',
          latencyMs: 42,
          speedBps: 512 * 1024,
          statusCode: 200,
          probedBytes: 32768,
          probeKind: 'manifest',
          testSuccess: true,
        ),
        CdnNode(
          index: 1,
          name: '线路 2',
          url: 'https://cdn2.example.com/seg.ts',
          statusCode: 403,
          probeKind: 'segment',
          testSuccess: false,
          errorType: 'HttpStatus(403)',
        ),
      ];
      final summary = formatCdnProbeRoundSummary(
        mode: 'full',
        nodes: nodes,
        selected: nodes.first,
        reason: 'highest_throughput',
      );
      expect(summary, contains('probe=manifest'));
      expect(summary, contains('selected=线路 1'));
      expect(summary, contains('reason=highest_throughput'));
      expect(summary, contains('status=200,bytes=32768,latencyMs=42,speedKBps=512'));
      expect(summary, contains('err=HttpStatus(403)'));
      expect(
        describeCdnProbeError(DioException.connectionTimeout(
          timeout: const Duration(seconds: 2),
          requestOptions: RequestOptions(path: '/test'),
        )),
        'Dio(connectionTimeout)',
      );
    });

    test('HttpDiagnosticFormatter extracts safe headers/context/text body, guards binaries, and never leaks secrets', () {
      final respHeaders = Headers.fromMap({
        'server': ['cloudflare'],
        'cf-mitigated': ['challenge'],
        'cf-ray': ['8a1b2c3d4e-SIN'],
        'content-type': ['text/html; charset=utf-8'],
        'content-length': ['256'],
        'location': ['https://edge.example.com/verify?token=locSecret123&next=1'],
        'set-cookie': ['cf_clearance=topSecretCookie; Path=/'],
      });
      final reqHeaders = <String, String>{
        'User-Agent': 'ZakoTest/1.0',
        'Referer': 'https://ref.example.com/watch/42?sig=refSecret999',
        'Origin': 'https://origin.example.com/',
        'Cookie': 'session_id=reqCookieSecret',
        'Authorization': 'Bearer bearerSecretXYZ',
      };
      const proxyCfg = NetworkProxyConfig.custom(
        host: '127.0.0.1',
        port: 7890,
        username: 'proxyUserSecret',
        password: 'proxyPassSecret',
      );
      final longHtml =
          '<html>\r\n<body>\t<h1>Just a moment</h1> token=bodySecret777 ${'x' * 240}</body></html>';
      final bodyPreview = HttpDiagnosticFormatter.formatBodyPreview(
        utf8.encode(longHtml),
        contentType: 'text/html; charset=utf-8',
      );
      expect(bodyPreview.length, lessThanOrEqualTo(HttpDiagnosticFormatter.defaultMaxBodyChars));
      expect(bodyPreview, contains('Just a moment'));
      expect(bodyPreview, contains('token=[REDACTED]'));
      expect(bodyPreview, isNot(contains('\n')));
      expect(bodyPreview, isNot(contains('bodySecret777')));

      final formatted = HttpDiagnosticFormatter.formatUpstreamNon2xx(
        statusCode: 403,
        responseHeaders: respHeaders,
        requestHeaders: reqHeaders,
        bodyPreview: bodyPreview,
        proxyConfig: proxyCfg,
      );
      expect(formatted, contains('status=403'));
      expect(formatted, contains('server=cloudflare'));
      expect(formatted, contains('cfMitigated=challenge'));
      expect(formatted, contains('cfRay=8a1b2c3d4e-SIN'));
      expect(formatted, contains('contentType=text/html; charset=utf-8'));
      expect(formatted, contains('location=https://edge.example.com/verify'));
      expect(formatted, contains('referer=https://ref.example.com/watch/42'));
      expect(formatted, contains('origin=https://origin.example.com/'));
      expect(formatted, contains('hasUa=true'));
      expect(formatted, contains('hasCookie=true'));
      expect(formatted, contains('proxyMode=custom'));
      for (final secret in [
        'locSecret123',
        'topSecretCookie',
        'refSecret999',
        'reqCookieSecret',
        'bearerSecretXYZ',
        'proxyUserSecret',
        'proxyPassSecret',
        'bodySecret777',
      ]) {
        expect(formatted, isNot(contains(secret)));
      }

      // Binary payloads must never produce garbled text.
      final tsBytes = <int>[0x47, 0x40, 0x11, 0xFF, 0xFE, 0x00, 0x80, 0x99];
      expect(
        HttpDiagnosticFormatter.formatBodyPreview(tsBytes, contentType: 'video/mp2t'),
        '<binary 8 bytes>',
      );
      expect(
        HttpDiagnosticFormatter.formatBodyPreview(
          tsBytes,
          contentType: 'application/octet-stream',
          declaredByteLength: 4096,
        ),
        '<binary 4096 bytes>',
      );
      expect(
        HttpDiagnosticFormatter.formatBodyPreview(tsBytes),
        '<binary 8 bytes>',
      );

      // Proxy export header summary never exposes credentials.
      expect(
        HttpDiagnosticFormatter.formatProxyHeaderSummary(const NetworkProxyConfig.direct()),
        'direct',
      );
      expect(
        HttpDiagnosticFormatter.formatProxyHeaderSummary(const NetworkProxyConfig.system()),
        'system',
      );
      final customSummary = HttpDiagnosticFormatter.formatProxyHeaderSummary(proxyCfg);
      expect(customSummary, 'custom(127.0.0.1:7890)');
      expect(customSummary, isNot(contains('proxyUserSecret')));
      expect(customSummary, isNot(contains('proxyPassSecret')));
    });

    test('LocalStreamProxy logs structured sanitized diagnostics on simulated upstream 403 challenge', () async {
      NetworkProxyRuntime.resetForTest();
      addTearDown(NetworkProxyRuntime.resetForTest);

      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      upstream.listen((req) async {
        if (req.uri.path == '/master.m3u8') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.set('content-type', 'application/vnd.apple.mpegurl')
            ..write('#EXTM3U\n#EXT-X-VERSION:3\n#EXTINF:4.0,\nseg0.ts\n');
          await req.response.close();
          return;
        }
        req.response
          ..statusCode = HttpStatus.forbidden
          ..headers.set('server', 'cloudflare')
          ..headers.set('cf-mitigated', 'challenge')
          ..headers.set('content-type', 'text/html; charset=utf-8')
          ..headers.set('set-cookie', 'cf_clearance=neverLeak403')
          ..write('<html><title>Attention Required</title><body>challenge token=htmlSecret1</body></html>');
        await req.response.close();
      });

      final logs = <String>[];
      final proxy = LocalStreamProxy(
        allowLoopbackForTest: true,
        onDiagnostic: (level, tag, message) => logs.add('${level.label}|$tag|$message'),
      );
      addTearDown(proxy.dispose);

      final proxyUri = await proxy.registerSession(
        videoId: 'v403',
        cdnUrls: ['http://127.0.0.1:${upstream.port}/master.m3u8'],
        headers: const {
          'Referer': 'https://ref.example.com/play?token=refSecret403',
          'Origin': 'https://origin.example.com/',
          'Cookie': 'sid=cookieSecret403',
        },
        isHls: true,
      );

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final m3u8Req = await client.getUrl(proxyUri);
      final m3u8Resp = await m3u8Req.close();
      final rewritten = await utf8.decodeStream(m3u8Resp);
      final segLine = rewritten
          .split('\n')
          .map((l) => l.trim())
          .firstWhere((l) => l.startsWith('http://127.0.0.1:'));

      final segReq = await client.getUrl(Uri.parse(segLine));
      final segResp = await segReq.close();
      await segResp.drain<void>();
      expect(segResp.statusCode, HttpStatus.forbidden);

      final warnLog = logs.firstWhere(
        (l) => l.contains('Upstream HLS non-2xx:'),
        orElse: () => '',
      );
      expect(warnLog, contains('status=403'));
      expect(warnLog, contains('server=cloudflare'));
      expect(warnLog, contains('cfMitigated=challenge'));
      expect(warnLog, contains('contentType=text/html; charset=utf-8'));
      expect(warnLog, contains('proxyMode=direct'));
      expect(warnLog, contains('referer=https://ref.example.com/play'));
      expect(warnLog, contains('origin=https://origin.example.com/'));
      expect(warnLog, contains('Attention Required'));
      expect(warnLog, isNot(contains('neverLeak403')));
      expect(warnLog, isNot(contains('refSecret403')));
      expect(warnLog, isNot(contains('cookieSecret403')));
      expect(warnLog, isNot(contains('htmlSecret1')));
    });

    test('diagnostic export header includes sanitized NetworkProxy and PlayerKernel/Cover/CDN emit enriched clues', () async {
      NetworkProxyRuntime.resetForTest();
      addTearDown(NetworkProxyRuntime.resetForTest);
      NetworkProxyRuntime.setCurrent(
        const NetworkProxyConfig.custom(
          host: '127.0.0.1',
          port: 7897,
          username: 'exportUser',
          password: 'exportPassword',
        ),
      );

      final exported = buildDiagnosticExportText(
        const [],
        appVersion: '3.2.0',
        buildNumber: 104,
        networkProxySummary: HttpDiagnosticFormatter.formatProxyHeaderSummary(
          NetworkProxyRuntime.current,
        ),
      );
      expect(exported, contains('# NetworkProxy: custom(127.0.0.1:7897)'));
      expect(exported, isNot(contains('exportUser')));
      expect(exported, isNot(contains('exportPassword')));

      // PlayerKernel: open includes refererHost, origin, and proxyMode.
      final openLogs = <String>[];
      final tracker = PlayerSessionDiagnosticTracker(
        sessionId: 'abc123',
        videoId: 'v1',
        onLog: (_, tag, msg) => openLogs.add('$tag|$msg'),
      );
      addTearDown(tracker.dispose);
      tracker.onOpen(
        sourceId: 'src1',
        streamType: 'hls',
        isLocalFile: false,
        usesProxy: true,
        proxyReason: 'hls_headers',
        targetUriOrPath: 'https://cdn.example.com/master.m3u8',
        headers: const {
          'Referer': 'https://ref.example.com/video/1?token=openSecret',
          'Origin': 'https://origin.example.com/',
          'Cookie': 'sid=openCookieSecret',
        },
        hwDecMode: 'auto-safe',
        autoPlay: true,
      );
      expect(openLogs.single, contains('refererHost=ref.example.com'));
      expect(openLogs.single, contains('origin=https://origin.example.com/'));
      expect(openLogs.single, contains('proxyMode=custom'));
      expect(openLogs.single, isNot(contains('openSecret')));
      expect(openLogs.single, isNot(contains('openCookieSecret')));

      // CoverCacheManager logs structured non-2xx warning on 403 cover fetch.
      NetworkProxyRuntime.resetForTest();
      final coverServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => coverServer.close(force: true));
      coverServer.listen((req) async {
        req.response
          ..statusCode = HttpStatus.forbidden
          ..headers.set('server', 'cloudflare')
          ..headers.set('cf-mitigated', 'challenge')
          ..headers.set('content-type', 'text/html')
          ..write('forbidden cover');
        await req.response.close();
      });
      final tmpDir = Directory.systemTemp.createTempSync('zako_cover_diag_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final coverLogs = <String>[];
      final coverMgr = CoverCacheManager(
        cacheDir: tmpDir.path,
        coverDio: Dio(),
        allowLoopbackForTest: true,
        onDiagnostic: (level, tag, msg) => coverLogs.add('${level.label}|$tag|$msg'),
      );
      final file = await coverMgr.ensureCoverPersisted(
        'vid403',
        'http://127.0.0.1:${coverServer.port}/thumb.jpg',
        headers: const {'Referer': 'https://img-ref.example.com/page?sig=coverSecret'},
      );
      expect(file, isNull);
      expect(coverLogs.single, contains('Cover fetch non-2xx:'));
      expect(coverLogs.single, contains('status=403'));
      expect(coverLogs.single, contains('host=127.0.0.1'));
      expect(coverLogs.single, contains('referer=https://img-ref.example.com/page'));
      expect(coverLogs.single, contains('server=cloudflare'));
      expect(coverLogs.single, contains('cfMitigated=challenge'));
      expect(coverLogs.single, contains('proxyMode=direct'));
      expect(coverLogs.single, isNot(contains('coverSecret')));

      // CdnSpeedTester includes upstream clues on non-2xx probe failure.
      final tester = CdnSpeedTester(dio: Dio(), allowLoopbackForTest: true);
      final probed = await tester.testSingleNode(
        0,
        'http://127.0.0.1:${coverServer.port}/stream.mp4',
      );
      expect(probed.testSuccess, isFalse);
      expect(probed.statusCode, HttpStatus.forbidden);
      expect(probed.errorDetail, contains('server=cloudflare'));
      expect(probed.errorDetail, contains('cf=challenge'));
      expect(probed.errorDetail, contains('ct=text/html'));
      expect(probed.errorDetail, contains('body=forbidden cover'));
      final roundLog = formatCdnProbeRoundSummary(
        mode: 'full',
        nodes: [probed],
        selected: null,
        reason: 'all_failed',
      );
      expect(roundLog, contains('err=HttpStatus(403),server=cloudflare,cf=challenge,ct=text/html,body=forbidden cover'));
    });
  });

  group('5. Unified single-file log with per-line version and dual cap', () {
    Directory makeTempDir() {
      final dir = Directory.systemTemp.createTempSync('zako_unified_log_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      return dir;
    }

    test('cross-version writes share one zako.log, each line version-stamped', () async {
      final dir = makeTempDir();
      final now = DateTime(2026, 12, 25, 12);
      final oldSink = FileLogSink(
        logsDir: dir.path,
        appVersion: '3.2.0',
        buildNumber: 104,
        buildMode: 'release',
        clock: () => now,
      );
      await oldSink.initialize();
      await oldSink.append(
        const LogRecord(
          timestamp: '2026-12-25 12:01:00.000',
          level: 'INFO',
          tag: 'OldBuild',
          message: 'before upgrade',
        ),
      );
      await oldSink.flush();

      final newSink = FileLogSink(
        logsDir: dir.path,
        appVersion: '4.0.0',
        buildNumber: 201,
        buildMode: 'release',
        clock: () => now,
      );
      await newSink.initialize();
      await newSink.append(
        const LogRecord(
          timestamp: '2026-12-25 12:02:00.000',
          level: 'WARN',
          tag: 'NewBuild',
          message: 'after upgrade token=leakCheck1',
        ),
      );
      await newSink.flush();

      final files = dir.listSync().whereType<File>().toList();
      expect(files, hasLength(1));
      expect(files.single.path, endsWith('zako.log'));
      final raw = files.single.readAsStringSync();
      expect(raw, contains('[v3.2.0+104] [INFO] OldBuild: before upgrade'));
      expect(raw, contains('[v4.0.0+201] [WARN] NewBuild: after upgrade'));
      expect(raw, contains('token=[REDACTED]'));
      expect(raw, isNot(contains('leakCheck1')));
      expect(newSink.initialRecords().map((r) => r.version).toSet(), {
        'v3.2.0+104',
        'v4.0.0+201',
      });
    });

    test('version filter, version search, and cross-version export', () {
      final sink = InMemoryLogSink(
        initial: const [
          LogRecord(
            timestamp: '2026-12-24 10:00:00.000',
            level: 'INFO',
            tag: 'Old',
            message: 'old entry',
            version: 'v3.2.0+104',
          ),
          LogRecord(
            timestamp: '2026-12-25 10:00:00.000',
            level: 'WARN',
            tag: 'New',
            message: 'new entry token=exportSecret',
            version: 'v4.0.0+201',
          ),
        ],
      );
      final container = ProviderContainer(
        overrides: [zakoLogSinkProvider.overrideWithValue(sink)],
      );
      addTearDown(container.dispose);

      expect(container.read(availableLogVersionsProvider), [
        'v4.0.0+201',
        'v3.2.0+104',
      ]);
      expect(container.read(filteredLogsProvider), hasLength(2));

      final filter = container.read(logViewerFilterProvider.notifier);
      filter.setSelectedVersion('v3.2.0+104');
      expect(
        container.read(filteredLogsProvider).map((r) => r.message),
        ['old entry'],
      );

      filter.setSelectedVersion(kAllLogVersions);
      filter.setQuery('v4.0.0');
      expect(
        container.read(filteredLogsProvider).map((r) => r.version),
        ['v4.0.0+201'],
      );

      final exported = buildDiagnosticExportText(
        container.read(logsProvider),
        appVersion: '4.0.0',
        buildNumber: 201,
      );
      expect(exported, contains('# LogFile: zako.log'));
      expect(exported, contains('# Versions: v3.2.0+104, v4.0.0+201'));
      expect(exported, contains('[v3.2.0+104] [INFO] Old: old entry'));
      expect(exported, contains('[v4.0.0+201] [WARN] New: new entry'));
      expect(exported, contains('token=[REDACTED]'));
      expect(exported, isNot(contains('exportSecret')));
    });
  });
}
