import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:zako_viewer/data/models/models_api.dart';

import 'package:zako_viewer/core/download/download_api.dart';
import 'package:zako_viewer/core/js_engine/js_engine_api.dart';
import 'package:zako_viewer/core/logger/logger_api.dart';
import 'package:zako_viewer/core/network/network_api.dart';
import 'package:zako_viewer/core/webview/webview_api.dart';

/// Pending human verification challenge surfaced during download stream resolving.
@immutable
class DownloadPendingChallenge {
  const DownloadPendingChallenge({
    required this.seq,
    required this.videoId,
    required this.sourceId,
    required this.targetUrl,
    this.allowedDomains = const [],
    this.message = '站点要求进行人机验证，请通过验证后重试',
  });

  final int seq;
  final String videoId;
  final String sourceId;
  final String targetUrl;
  final List<String> allowedDomains;
  final String message;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DownloadPendingChallenge &&
          seq == other.seq &&
          videoId == other.videoId &&
          sourceId == other.sourceId &&
          targetUrl == other.targetUrl;

  @override
  int get hashCode => Object.hash(seq, videoId, sourceId, targetUrl);
}

/// Canonical diagnostic category for download stream resolution failures.
enum StreamResolveFailureCategory {
  challengeRequired('需要人机验证'),
  pluginQuarantined('插件被熔断'),
  domainNotAllowed('域名不在白名单'),
  networkError('网络异常'),
  emptyResult('全部候选返回空'),
  other('解析异常');

  const StreamResolveFailureCategory(this.label);

  final String label;
}

/// Structured failure summary captured when `resolveStreamLineFastWin` yields no stream.
@immutable
class StreamResolveFailureSummary {
  const StreamResolveFailureSummary({
    required this.category,
    required this.userMessage,
    required this.errorType,
    required this.sanitizedError,
    this.primaryError,
    this.challenge,
  });

  final StreamResolveFailureCategory category;
  final String userMessage;
  final String errorType;
  final String sanitizedError;
  final Object? primaryError;
  final CloudflareChallengeException? challenge;

  String get categoryLabel => category.label;
}

/// Classifies candidate stream-resolution errors into an actionable diagnostic
/// summary and concise user-visible task status label.
StreamResolveFailureSummary classifyStreamResolveFailure({
  required int candidateCount,
  required List<Object> errors,
  CloudflareChallengeException? challenge,
}) {
  if (challenge != null) {
    return StreamResolveFailureSummary(
      category: StreamResolveFailureCategory.challengeRequired,
      userMessage: '需人机验证',
      errorType: '${challenge.runtimeType}',
      sanitizedError: _sanitizeResolveError(challenge),
      primaryError: challenge,
      challenge: challenge,
    );
  }

  for (final err in errors) {
    if (err is CloudflareChallengeException) {
      return StreamResolveFailureSummary(
        category: StreamResolveFailureCategory.challengeRequired,
        userMessage: '需人机验证',
        errorType: '${err.runtimeType}',
        sanitizedError: _sanitizeResolveError(err),
        primaryError: err,
        challenge: err,
      );
    }
  }

  for (final err in errors) {
    if (isJsPluginQuarantineError(err)) {
      return StreamResolveFailureSummary(
        category: StreamResolveFailureCategory.pluginQuarantined,
        userMessage: '插件已熔断',
        errorType: '${err.runtimeType}',
        sanitizedError: _sanitizeResolveError(err),
        primaryError: err,
      );
    }
  }

  for (final err in errors) {
    if (err is JsSecurityViolationException &&
        err.code == 'DOMAIN_NOT_ALLOWED') {
      return StreamResolveFailureSummary(
        category: StreamResolveFailureCategory.domainNotAllowed,
        userMessage: '解析失败（域名未授权）',
        errorType: '${err.runtimeType}',
        sanitizedError: _sanitizeResolveError(err),
        primaryError: err,
      );
    }
  }

  for (final err in errors) {
    if (_isNetworkTimeout(err)) {
      return StreamResolveFailureSummary(
        category: StreamResolveFailureCategory.networkError,
        userMessage: '解析失败（网络超时）',
        errorType: '${err.runtimeType}',
        sanitizedError: _sanitizeResolveError(err),
        primaryError: err,
      );
    }
  }

  for (final err in errors) {
    if (_isNetworkFailure(err)) {
      return StreamResolveFailureSummary(
        category: StreamResolveFailureCategory.networkError,
        userMessage: '解析失败（网络异常）',
        errorType: '${err.runtimeType}',
        sanitizedError: _sanitizeResolveError(err),
        primaryError: err,
      );
    }
  }

  if (errors.isNotEmpty) {
    final first = errors.first;
    return StreamResolveFailureSummary(
      category: StreamResolveFailureCategory.other,
      userMessage: '解析失败',
      errorType: '${first.runtimeType}',
      sanitizedError: _sanitizeResolveError(first),
      primaryError: first,
    );
  }

  return StreamResolveFailureSummary(
    category: StreamResolveFailureCategory.emptyResult,
    userMessage: '解析失败（无可用线路）',
    errorType: 'EmptyResolveResult',
    sanitizedError: 'All $candidateCount candidate lines returned null or invalid stream URL',
  );
}

bool _isNetworkTimeout(Object err) {
  if (err is TimeoutException || isNetworkTimeoutError(err)) return true;
  if (err is DioException && err.error is TimeoutException) return true;
  return false;
}

bool _isNetworkFailure(Object err) =>
    isNetworkRequestError(err) ||
    err is SocketException ||
    err is HttpException ||
    err is TlsException ||
    err is HandshakeException ||
    (err is JsSecurityViolationException && err.code == 'DNS_EMPTY');

String _sanitizeResolveError(Object error) {
  final redacted = redactLogMessage(error.toString());
  return sanitizeLogText(redacted, maxLength: 240);
}

/// Builds a formatted log string + failed [DownloadTask] update for stream-resolve failures.
({String logMessage, DownloadTask failedTask, DownloadPendingChallenge? challenge})
buildStreamResolveFailureUpdate({
  required DownloadTask task,
  required String effectiveSourceId,
  required int candidateCount,
  required StreamResolveFailureSummary failure,
  required int nextChallengeSeq,
}) {
  final logMessage = 'Stream resolve failed: ${formatLogFields({
    'videoId': task.videoId,
    'sourceId': effectiveSourceId,
    'candidates': candidateCount,
    'category': failure.categoryLabel,
    'reason': failure.userMessage,
    'errorType': failure.errorType,
    'error': failure.sanitizedError,
  })}';
  final failedTask = task.copyWith(
    phase: DownloadTaskPhase.failed,
    speedBytesPerSec: 0,
    isPaused: false,
    speedLabel: failure.userMessage,
    status: 'FAILED',
    errorMessage: failure.userMessage,
    sourceId: effectiveSourceId,
  );
  final ch = failure.challenge;
  final challenge = ch == null
      ? null
      : DownloadPendingChallenge(
          seq: nextChallengeSeq,
          videoId: task.videoId,
          sourceId: ch.sourceId.isNotEmpty ? ch.sourceId : effectiveSourceId,
          targetUrl: ch.targetUrl,
          allowedDomains: ch.allowedDomains,
          message: ch.message,
        );
  return (logMessage: logMessage, failedTask: failedTask, challenge: challenge);
}

/// Maps a download exception to a concise, human-readable Chinese interruption reason.
String formatDownloadErrorReason(Object error) {
  if (error is InvalidDownloadContentException) return error.reason;
  if (error is CloudflareChallengeException) return '需人机验证';
  if (isJsPluginQuarantineError(error)) return '插件已熔断';
  if (error is TimeoutException) return '连接超时';
  if (error is DioException) {
    final status = error.response?.statusCode;
    if (status == 401 || status == 403 || status == 404 || status == 410) {
      return '链接已失效';
    }
    if (status == 429 || status == 503) return '服务器限流';
    if (status != null && status >= 500) return '服务器异常';
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.transformTimeout:
        return '连接超时';
      case DioExceptionType.connectionError:
        return '网络中断';
      case DioExceptionType.badCertificate:
        return '证书异常';
      case DioExceptionType.badResponse:
        return '服务器异常';
      case DioExceptionType.cancel:
      case DioExceptionType.unknown:
        if (error.error is TimeoutException) return '连接超时';
        if (error.error is SocketException ||
            error.error is HttpException ||
            error.error is TlsException) {
          return '网络中断';
        }
        return '下载失败';
    }
  }
  if (error is SocketException ||
      error is HttpException ||
      error is TlsException) {
    return '网络中断';
  }
  return '下载失败';
}

/// Formats a compact download task lifecycle transition log line.
String formatDownloadTransitionLog(
  String action, {
  required String videoId,
  String? sourceId,
  Map<String, Object?> extra = const {},
}) =>
    'Task $action: ${formatLogFields({'videoId': videoId, if (sourceId != null && sourceId.isNotEmpty) 'sourceId': sourceId, ...extra})}';
