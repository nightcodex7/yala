// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart' show Listenable, VoidCallback;

/// Reason an in-flight SSH connection attempt was aborted by [SshNetworkAuthWatchdog].
enum SshAuthAbortReason { none, networkTimeout, externalCancel, userCancelled }

/// Exception thrown when an active SSH connection/auth attempt is cancelled
/// either by user action or by external scope/route/session invalidation.
class SshAuthCancelledException implements Exception {
  final SshAuthAbortReason reason;
  final String message;

  const SshAuthCancelledException(this.reason, this.message);

  bool get isUserCancelled => reason == SshAuthAbortReason.userCancelled;

  @override
  String toString() => message;
}

/// Bounds network waits separately from foreground user prompt input during SSH
/// authentication (including multi-round `keyboard-interactive`) and channel open.
///
/// Guarantees:
/// - Enforces [networkTimeout] for KEX handshake and each server-response leg
///   between `USERAUTH_INFO_REQUEST` / `USERAUTH_SUCCESS` / `USERAUTH_FAILURE`.
/// - Pauses the network response timer while awaiting user input inside
///   `onKeyboardInteractive`, then restarts a fresh [networkTimeout] upon
///   response submission.
/// - Immediately closes/destroys sockets and dismisses pending dialogs upon
///   timeout, user cancellation, route disposal, or router changes.
/// - Retires cleanly and ignores late callbacks once aborted or disposed.
class SshNetworkAuthWatchdog {
  SshNetworkAuthWatchdog({
    required this.networkTimeout,
    required FutureOr<void> Function() onAbortConnection,
    this.isCancelled,
    Listenable? cancelSignal,
    this.onCancelPendingPrompts,
  }) : _onAbortConnection = onAbortConnection,
       _cancelSignal = cancelSignal {
    _cancelSignal?.addListener(_onExternalCancelSignal);
    if (isCancelled != null) {
      _cancelPollTimer = Timer.periodic(const Duration(milliseconds: 50), (_) {
        if (_retired || _disposed) return;
        if (isCancelled!.call()) {
          abortExternally();
        }
      });
    }
  }

  final Duration networkTimeout;
  final FutureOr<void> Function() _onAbortConnection;
  final bool Function()? isCancelled;
  final Listenable? _cancelSignal;
  final VoidCallback? onCancelPendingPrompts;

  final Completer<void> _abortCompleter = Completer<void>();
  Timer? _networkTimer;
  Timer? _channelTimer;
  Timer? _cancelPollTimer;

  bool _retired = false;
  bool _disposed = false;
  bool _inUserPrompt = false;
  bool _authFinished = false;
  int _promptEpoch = 0;
  SshAuthAbortReason _abortReason = SshAuthAbortReason.none;

  bool get isRetired => _retired || _disposed;
  SshAuthAbortReason get abortReason => _abortReason;
  Future<void> get abortedFuture => _abortCompleter.future;

  void _onExternalCancelSignal() {
    abortExternally();
  }

  void _armNetworkTimer() {
    _networkTimer?.cancel();
    if (isRetired || _authFinished || _inUserPrompt) return;
    _networkTimer = Timer(networkTimeout, _triggerTimeout);
  }

  void _pauseNetworkTimer() {
    _networkTimer?.cancel();
    _networkTimer = null;
  }

  /// Starts waiting for initial KEX handshake / first server auth response.
  void startHandshakeWait() {
    if (isRetired) return;
    if (isCancelled?.call() ?? false) {
      abortExternally();
      return;
    }
    _armNetworkTimer();
  }

  /// Called when SSH KEX completes (host key received) so waiting for the first
  /// server auth challenge or auth result receives a full [networkTimeout] leg.
  void onHandshakeComplete() {
    if (isRetired || _authFinished || _inUserPrompt) return;
    _armNetworkTimer();
  }

  /// Marks authentication complete so subsequent in-session KEX rekeys do not
  /// re-arm auth deadlines.
  void markAuthFinished() {
    _authFinished = true;
    _pauseNetworkTimer();
  }

  void _triggerTimeout() {
    _abortWithReason(SshAuthAbortReason.networkTimeout);
  }

  /// Aborts the attempt due to route disposal, router switch, or caller cancel.
  void abortExternally() {
    _abortWithReason(SshAuthAbortReason.externalCancel);
  }

  /// Aborts the attempt because the user explicitly cancelled interactive entry.
  void abortByUser() {
    _abortWithReason(SshAuthAbortReason.userCancelled);
  }

  void _abortWithReason(SshAuthAbortReason reason) {
    if (_retired || _disposed) return;
    _retired = true;
    _abortReason = reason;
    _pauseNetworkTimer();
    _channelTimer?.cancel();
    _channelTimer = null;
    _cancelPollTimer?.cancel();
    _cancelPollTimer = null;
    _cancelSignal?.removeListener(_onExternalCancelSignal);

    try {
      onCancelPendingPrompts?.call();
    } catch (_) {}

    try {
      final result = _onAbortConnection();
      if (result is Future<void>) {
        result.catchError((_) {});
      }
    } catch (_) {}

    if (!_abortCompleter.isCompleted) {
      _abortCompleter.complete();
    }
  }

  Exception _exceptionForAbortReason() {
    switch (_abortReason) {
      case SshAuthAbortReason.networkTimeout:
        return TimeoutException(
          'SSH network wait timed out after ${networkTimeout.inMilliseconds}ms',
        );
      case SshAuthAbortReason.userCancelled:
        return const SshAuthCancelledException(
          SshAuthAbortReason.userCancelled,
          'Authentication cancelled.',
        );
      case SshAuthAbortReason.externalCancel:
      case SshAuthAbortReason.none:
        return const SshAuthCancelledException(
          SshAuthAbortReason.externalCancel,
          'Connection cancelled.',
        );
    }
  }

  /// Wraps `SSHClient.onUserInfoRequest`: pauses the server-response timer while
  /// awaiting user input, restarts a fresh timer upon answer submission, and
  /// aborts cleanly if cancelled, timed out, or retired.
  Future<List<String>?> handleUserInfoRequest(
    SSHUserInfoRequest request,
    SSHUserInfoRequestHandler? delegate,
  ) async {
    if (isRetired || delegate == null) {
      return null;
    }
    if (isCancelled?.call() ?? false) {
      abortExternally();
      return null;
    }

    final myPromptEpoch = ++_promptEpoch;
    _inUserPrompt = true;
    _pauseNetworkTimer();

    List<String>? responses;
    try {
      responses = await Future.sync(() => delegate(request));
    } catch (_) {
      responses = null;
    } finally {
      if (myPromptEpoch == _promptEpoch) {
        _inUserPrompt = false;
      }
    }

    if (isRetired || myPromptEpoch != _promptEpoch) {
      return null;
    }

    if (isCancelled?.call() ?? false) {
      abortExternally();
      return null;
    }

    if (responses == null || responses.length != request.prompts.length) {
      abortByUser();
      return null;
    }

    // Restart a fresh server-response timer before sending challenge answers.
    _armNetworkTimer();
    return responses;
  }

  /// Throws immediately if this watchdog has already been aborted or externally
  /// cancelled, triggering external abort handlers if needed.
  void throwIfInactive() {
    if (isRetired) {
      throw _exceptionForAbortReason();
    }
    if (isCancelled?.call() ?? false) {
      abortExternally();
      throw _exceptionForAbortReason();
    }
  }

  /// Races socket connect against external cancellation, ensuring any late
  /// resolved socket from an aborted attempt is destroyed immediately.
  Future<SSHSocket> guardSocketConnect(Future<SSHSocket> connectFuture) async {
    unawaited(
      connectFuture.then<void>((sock) {
        if (isRetired) {
          try {
            sock.destroy();
          } catch (_) {}
        }
      }, onError: (_) {}),
    );

    if (isRetired) {
      throw _exceptionForAbortReason();
    }
    if (isCancelled?.call() ?? false) {
      abortExternally();
      throw _exceptionForAbortReason();
    }

    final abortFuture = abortedFuture.then<SSHSocket>(
      (_) => throw _exceptionForAbortReason(),
    );
    return await Future.any<SSHSocket>([connectFuture, abortFuture]);
  }

  /// Awaits `client.authenticated` under handshake and per-round server wait
  /// deadlines (pausing during user interactive prompts) and external cancellation.
  Future<void> awaitAuthenticated(SSHClient client) async {
    // Prevent unhandled late socket-destroy errors if abortedFuture wins first.
    unawaited(client.authenticated.then<void>((_) {}, onError: (_) {}));

    if (isRetired) {
      throw _exceptionForAbortReason();
    }
    if (isCancelled?.call() ?? false) {
      abortExternally();
      throw _exceptionForAbortReason();
    }

    startHandshakeWait();
    final abortFuture = abortedFuture.then<void>(
      (_) => throw _exceptionForAbortReason(),
    );

    try {
      await Future.any<void>([client.authenticated, abortFuture]);
      if (isRetired) {
        throw _exceptionForAbortReason();
      }
      markAuthFinished();
    } catch (e) {
      _pauseNetworkTimer();
      if (isRetired) {
        throw _exceptionForAbortReason();
      }
      rethrow;
    }
  }

  /// Bounds a post-auth channel operation (such as `shell`, `execute`, or
  /// awaiting command completion) against [deadline] (default [networkTimeout])
  /// and external cancellation.
  Future<T> guardChannelOperation<T>(
    Future<T> operation, {
    Duration? deadline,
  }) async {
    unawaited(operation.then<void>((_) {}, onError: (_) {}));

    if (isRetired) {
      throw _exceptionForAbortReason();
    }
    if (isCancelled?.call() ?? false) {
      abortExternally();
      throw _exceptionForAbortReason();
    }

    final effectiveDeadline = deadline ?? networkTimeout;
    if (effectiveDeadline <= Duration.zero) {
      _triggerTimeout();
      throw _exceptionForAbortReason();
    }

    _channelTimer?.cancel();
    _channelTimer = Timer(effectiveDeadline, _triggerTimeout);
    final abortFuture = abortedFuture.then<T>(
      (_) => throw _exceptionForAbortReason(),
    );

    try {
      final result = await Future.any<T>([operation, abortFuture]);
      if (isRetired) {
        throw _exceptionForAbortReason();
      }
      return result;
    } catch (_) {
      if (isRetired) {
        throw _exceptionForAbortReason();
      }
      rethrow;
    } finally {
      _channelTimer?.cancel();
      _channelTimer = null;
    }
  }

  /// Releases all timers and listeners without calling `_onAbortConnection` again
  /// for normally completed attempts.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _pauseNetworkTimer();
    _channelTimer?.cancel();
    _channelTimer = null;
    _cancelPollTimer?.cancel();
    _cancelPollTimer = null;
    _cancelSignal?.removeListener(_onExternalCancelSignal);
  }
}
