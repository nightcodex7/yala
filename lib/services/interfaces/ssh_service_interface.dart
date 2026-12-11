// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:io';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart'
    show ChangeNotifier, Listenable, VoidCallback;
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';

/// Shared trigger notifier used to dismiss active interactive prompts and
/// abort in-flight SSH network waits on route disposal, router change, or cancel.
class SshPromptCancelTrigger extends ChangeNotifier {
  void cancel() => notifyListeners();
}

/// Authentication options supplied to SSH transports supporting extended auth.
class SshAuthOptions {
  final SshAuthMethod authMethod;
  final String? privateKeyPem;
  final String? keyPassphrase;
  final bool isForegroundInteractive;
  final Future<List<String>?> Function(SSHUserInfoRequest request)?
  onKeyboardInteractive;
  final bool Function()? isCancelled;
  final Listenable? cancelSignal;
  final VoidCallback? onCancelPendingPrompts;

  const SshAuthOptions({
    this.authMethod = SshAuthMethod.password,
    this.privateKeyPem,
    this.keyPassphrase,
    this.isForegroundInteractive = false,
    this.onKeyboardInteractive,
    this.isCancelled,
    this.cancelSignal,
    this.onCancelPendingPrompts,
  });

  const SshAuthOptions.password()
    : authMethod = SshAuthMethod.password,
      privateKeyPem = null,
      keyPassphrase = null,
      isForegroundInteractive = false,
      onKeyboardInteractive = null,
      isCancelled = null,
      cancelSignal = null,
      onCancelPendingPrompts = null;
}

/// Distinguishes pre-dispatch transport/auth failures from confirmed command
/// exit statuses and mid-execution disconnects.
enum SshExecutionOutcome {
  preDispatchFailure,
  executedZero,
  executedNonZero,
  disconnectedUncertain,
}

abstract class ISshService {
  Future<SshCommandResult> executeCommand({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
  });
}

/// Optional capability interface for [ISshService] implementations that support
/// extended auth methods and strict command-dispatch/exit-status reporting.
abstract interface class ISshAuthCapableService implements ISshService {
  Future<SshCommandResult> executeCommandWithAuth({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
    SshAuthOptions authOptions = const SshAuthOptions.password(),
  });
}

/// Sequentially reusable authenticated SSH exec session for scoped read-only
/// diagnostic batches. Callers must verify target/session scope before each
/// command and always call [close] when finished or cancelled.
abstract interface class ISshScopedExecSession {
  bool get isClosed;

  Future<SshCommandResult> executeCommand(
    String command, {
    Duration timeout = const Duration(seconds: 15),
  });

  Future<void> close();
}

/// Optional capability interface for SSH transports that support opening a
/// single scoped connection to run multiple sequential read-only exec commands
/// with one handshake.
abstract interface class ISshSessionPoolService
    implements ISshAuthCapableService {
  Future<ISshScopedExecSession> openScopedExecSession({
    required String host,
    required String username,
    required String password,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
    SshAuthOptions authOptions = const SshAuthOptions.password(),
  });
}

/// Dispatches an SSH command using [ISshAuthCapableService] when implemented,
/// preserving compatibility with legacy [ISshService] doubles.
Future<SshCommandResult> executeSshCommandWithAuthFallback(
  ISshService service, {
  required String host,
  required String username,
  required String password,
  required String command,
  int port = 22,
  Duration timeout = const Duration(seconds: 15),
  SshAuthOptions authOptions = const SshAuthOptions.password(),
}) {
  if (service is ISshAuthCapableService) {
    return service.executeCommandWithAuth(
      host: host,
      username: username,
      password: password,
      command: command,
      port: port,
      timeout: timeout,
      authOptions: authOptions,
    );
  }
  if (authOptions.authMethod != SshAuthMethod.password) {
    return Future.value(
      const SshCommandResult(
        exitCode: -1,
        stdout: '',
        stderr: '',
        success: false,
        errorMessage:
            'Configured SSH authentication method is unsupported by the active SSH service.',
        errorType: SshTransportErrorType.unsupportedAuthMethod,
        executionOutcome: SshExecutionOutcome.preDispatchFailure,
        commandDispatched: false,
        exitStatusConfirmed: false,
      ),
    );
  }
  return service.executeCommand(
    host: host,
    username: username,
    password: password,
    command: command,
    port: port,
    timeout: timeout,
  );
}

class SshCommandResult {
  final int exitCode;
  final String stdout;
  final String stderr;
  final bool success;
  final String? errorMessage;
  final SshTransportErrorType? errorType;
  final SshExecutionOutcome? executionOutcome;
  final bool commandDispatched;
  final bool exitStatusConfirmed;

  const SshCommandResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    required this.success,
    this.errorMessage,
    this.errorType,
    this.executionOutcome,
    this.commandDispatched = false,
    this.exitStatusConfirmed = false,
  });

  /// Conservative retry classification: returns `true` ONLY when transport
  /// evidence confirms the command failed before an `exec` request was
  /// attempted (`executionOutcome == preDispatchFailure && !commandDispatched`).
  /// Results from transports that omit dispatch evidence (`executionOutcome == null`)
  /// conservatively default to `false` (no automatic retry).
  bool get isConfirmedPreExecFailure =>
      !success &&
      !commandDispatched &&
      executionOutcome == SshExecutionOutcome.preDispatchFailure;

  /// Returns `true` when the command may have been delivered/started before the
  /// transport disconnected, timed out, or failed without a confirmed exit status.
  bool get isUncertainExecution =>
      !success &&
      (commandDispatched ||
          executionOutcome == SshExecutionOutcome.disconnectedUncertain);

  @override
  String toString() =>
      'SshCommandResult(exitCode: $exitCode, success: $success, errorType: $errorType, outcome: $executionOutcome, stdout: $stdout, stderr: $stderr, error: $errorMessage)';
}

/// Structured SSH transport error classification using dartssh2 exception hierarchy.
/// Avoids string matching on human-readable error messages.
enum SshTransportErrorType {
  authenticationFailed, // SSHAuthFailError or invalid key/passphrase
  authenticationAborted, // SSHAuthAbortError: connection dropped during auth
  handshakeFailed, // SSHHandshakeError / cipher / KEX / algorithm negotiation failure
  permissionDenied, // SocketException EPERM / EACCES
  localNetworkDenied, // Confirmed OS Local Network denial (e.g., iOS NWPath)
  connectionRefused, // SocketException (explicit connection refused)
  hostUnreachable, // SocketException (no route, network unreachable)
  vpnRoutingFailure, // Active VPN / tunnel preventing local LAN route
  connectionTimeout, // TimeoutException on socket connect / auth
  commandTimeout, // TimeoutException on command execution
  unsupportedAuthMethod, // Auth method unsupported by transport or server
  interactiveInputRequired, // Unattended caller encountered interactive auth/passphrase
  unknown, // SSHError or any other exception type
}

extension SshTransportErrorTypeX on SshTransportErrorType {
  /// Classify a caught exception from dartssh2 into a transport error type.
  static SshTransportErrorType fromException(
    Object e, {
    bool isCommandPhase = false,
  }) {
    if (e is SSHSocketError) {
      return fromException(e.error, isCommandPhase: isCommandPhase);
    }
    if (e is SSHAuthFailError) {
      return SshTransportErrorType.authenticationFailed;
    }
    if (e is SSHAuthAbortError) {
      return SshTransportErrorType.authenticationAborted;
    }
    if (e is SSHHandshakeError ||
        e is SSHHostkeyError ||
        _isHandshakeNegotiationError(e)) {
      return SshTransportErrorType.handshakeFailed;
    }
    if (e is SocketException) {
      final code = e.osError?.errorCode;
      final msg = '${e.message} ${e.osError?.message ?? ''}'.toLowerCase();
      // 1: EPERM (Darwin/Linux operation not permitted - e.g. iOS Local Network block),
      // 13: EACCES (permission denied)
      if (code == 1 ||
          code == 13 ||
          msg.contains('operation not permitted') ||
          msg.contains('permission denied')) {
        return SshTransportErrorType.permissionDenied;
      }
      // 65: EHOSTUNREACH (Darwin), 113: EHOSTUNREACH (Linux), 10065: WSAEHOSTUNREACH,
      // 51/101: ENETUNREACH
      if (code == 65 ||
          code == 113 ||
          code == 10065 ||
          code == 51 ||
          code == 101 ||
          msg.contains('no route') ||
          msg.contains('unreachable') ||
          msg.contains('network is down')) {
        return SshTransportErrorType.hostUnreachable;
      }
      // 61: ECONNREFUSED (Darwin), 111: ECONNREFUSED (Linux), 10061: WSAECONNREFUSED
      if (code == 61 ||
          code == 111 ||
          code == 10061 ||
          msg.contains('connection refused') ||
          msg.contains('refused')) {
        return SshTransportErrorType.connectionRefused;
      }
      return SshTransportErrorType.unknown;
    }
    if (e is TimeoutException) {
      return isCommandPhase
          ? SshTransportErrorType.commandTimeout
          : SshTransportErrorType.connectionTimeout;
    }
    return SshTransportErrorType.unknown;
  }

  static bool _isHandshakeNegotiationError(Object e) {
    if (e is! SSHDisconnectError &&
        e is! SSHPacketError &&
        e is! SSHStateError) {
      return false;
    }
    final msg = e.toString().toLowerCase();
    return msg.contains('no matching') ||
        msg.contains('key exchange') ||
        msg.contains('kex') ||
        msg.contains('negoti') ||
        msg.contains('handshake') ||
        msg.contains('algorithm') ||
        msg.contains('hostkey') ||
        msg.contains('host key');
  }
}
