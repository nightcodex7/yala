// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart' show Listenable, VoidCallback;
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import '../utils/logger.dart';
import '../utils/ssh_key_validator.dart';
import '../utils/ssh_network_auth_watchdog.dart';
import '../utils/ssh_target_helper.dart';
import 'interfaces/ssh_service_interface.dart';

// Security note:
// 1. Host-key verification: Accepts server host keys automatically per
//    established LAN-only project posture while retaining dartssh2 handshake &
//    within-connection rekey checks.
// 2. Credential safety: Logger.exception logs '$username@$host:$port' — never logs
//    passwords, private keys, passphrases, or interactive challenge responses.
// 3. Error handling: Exceptions are typed via SshTransportErrorTypeX.fromException.
// 4. Per-command sessions: RealSshService defaults to single-command execution
//    for mutating or one-shot SSH operations, while read-only batch diagnostics
//    can explicitly opt into a short-lived ISshScopedExecSession.
class RealSshService implements ISshSessionPoolService {
  Duration _remainingBudget(Stopwatch sw, Duration totalTimeout) {
    final remaining = totalTimeout - sw.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException(
        'SSH operation timed out after ${totalTimeout.inSeconds}s',
      );
    }
    return remaining;
  }

  static void _abortTransport(SSHSocket? socket, SSHClient? client) {
    // Destroy underlying OS socket before closing client/socket so wedged or
    // silent peers abort immediately instead of stalling on graceful FIN.
    try {
      socket?.destroy();
    } catch (_) {}
    try {
      client?.close().catchError((_) {});
    } catch (_) {}
    try {
      socket?.close().catchError((_) {});
    } catch (_) {}
  }

  static Future<void> _closeTransport(
    SSHSocket? socket,
    SSHClient? client,
  ) async {
    try {
      socket?.destroy();
    } catch (_) {}
    try {
      await client?.close().timeout(const Duration(milliseconds: 50));
    } catch (_) {}
    try {
      await socket?.close().timeout(const Duration(milliseconds: 50));
    } catch (_) {}
  }

  @override
  Future<SshCommandResult> executeCommand({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
  }) {
    return _executeInternal(
      host: host,
      username: username,
      password: password,
      command: command,
      port: port,
      timeout: timeout,
      authOptions: const SshAuthOptions.password(),
      strictExitStatus: false,
    );
  }

  @override
  Future<SshCommandResult> executeCommandWithAuth({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
    SshAuthOptions authOptions = const SshAuthOptions.password(),
  }) {
    return _executeInternal(
      host: host,
      username: username,
      password: password,
      command: command,
      port: port,
      timeout: timeout,
      authOptions: authOptions,
      strictExitStatus: true,
    );
  }

  SshCommandResult? _validateConnectPreconditions(
    String host,
    int port,
    SshAuthOptions authOptions,
  ) {
    final cleanHost = SshTargetHelper.extractHost(host);
    if (cleanHost.isEmpty) {
      return const SshCommandResult(
        exitCode: -1,
        stdout: '',
        stderr: '',
        success: false,
        errorMessage: 'Invalid SSH target host',
        errorType: SshTransportErrorType.unknown,
        executionOutcome: SshExecutionOutcome.preDispatchFailure,
      );
    }
    if (!SshProfileConfig.isValidPort(port)) {
      return SshCommandResult(
        exitCode: -1,
        stdout: '',
        stderr: '',
        success: false,
        errorMessage: 'Invalid SSH port ($port)',
        errorType: SshTransportErrorType.unknown,
        executionOutcome: SshExecutionOutcome.preDispatchFailure,
      );
    }
    if (authOptions.authMethod == SshAuthMethod.keyboardInteractive &&
        (!authOptions.isForegroundInteractive ||
            authOptions.onKeyboardInteractive == null)) {
      return const SshCommandResult(
        exitCode: -1,
        stdout: '',
        stderr: '',
        success: false,
        errorMessage:
            'Keyboard-interactive authentication requires foreground user input.',
        errorType: SshTransportErrorType.interactiveInputRequired,
        executionOutcome: SshExecutionOutcome.preDispatchFailure,
      );
    }
    return null;
  }

  Future<({SSHSocket? socket, SSHClient? client, SshCommandResult? failure})>
  _openAuthenticatedClient({
    required String cleanHost,
    required String username,
    required String password,
    required int port,
    required Duration timeout,
    required SshAuthOptions authOptions,
    required bool strictExitStatus,
    required Stopwatch sw,
  }) async {
    SSHSocket? socket;
    SSHClient? client;
    final watchdog = SshNetworkAuthWatchdog(
      networkTimeout: timeout,
      onAbortConnection: () => _abortTransport(socket, client),
      isCancelled: authOptions.isCancelled,
      cancelSignal: authOptions.cancelSignal,
      onCancelPendingPrompts: authOptions.onCancelPendingPrompts,
    );

    try {
      List<SSHIdentity>? identities;
      if (authOptions.authMethod == SshAuthMethod.publicKey ||
          authOptions.authMethod ==
              SshAuthMethod.publicKeyWithPasswordFallback) {
        final pem = authOptions.privateKeyPem?.trim() ?? '';
        if (pem.isEmpty) {
          return (
            socket: null,
            client: null,
            failure: const SshCommandResult(
              exitCode: -1,
              stdout: '',
              stderr: '',
              success: false,
              errorMessage: 'No SSH private key configured for this profile.',
              errorType: SshTransportErrorType.authenticationFailed,
              executionOutcome: SshExecutionOutcome.preDispatchFailure,
            ),
          );
        }
        try {
          identities = await SshKeyValidator.decodeKeyPairsAsync(
            pem,
            passphrase: authOptions.keyPassphrase,
            timeout: _remainingBudget(sw, timeout),
            isCancelled: () =>
                watchdog.isRetired ||
                (authOptions.isCancelled?.call() ?? false),
            cancelSignal: authOptions.cancelSignal,
          );
        } on SshKeyCancelledException catch (e) {
          return (
            socket: null,
            client: null,
            failure: SshCommandResult(
              exitCode: -1,
              stdout: '',
              stderr: '',
              success: false,
              errorMessage: e.message,
              errorType: SshTransportErrorType.authenticationAborted,
              executionOutcome: SshExecutionOutcome.preDispatchFailure,
            ),
          );
        } on SshKeyDecodeException catch (e) {
          final isMissingPassphrase =
              e.kind == SshKeyErrorKind.passphraseRequired &&
              !authOptions.isForegroundInteractive;
          return (
            socket: null,
            client: null,
            failure: SshCommandResult(
              exitCode: -1,
              stdout: '',
              stderr: '',
              success: false,
              errorMessage: e.message,
              errorType: isMissingPassphrase
                  ? SshTransportErrorType.interactiveInputRequired
                  : SshTransportErrorType.authenticationFailed,
              executionOutcome: SshExecutionOutcome.preDispatchFailure,
            ),
          );
        }
      }

      if (authOptions.authMethod ==
              SshAuthMethod.publicKeyWithPasswordFallback &&
          password.isEmpty &&
          (identities == null || identities.isEmpty)) {
        return (
          socket: null,
          client: null,
          failure: const SshCommandResult(
            exitCode: -1,
            stdout: '',
            stderr: '',
            success: false,
            errorMessage: 'Neither private key nor password is available.',
            errorType: SshTransportErrorType.authenticationFailed,
            executionOutcome: SshExecutionOutcome.preDispatchFailure,
          ),
        );
      }

      final remaining = _remainingBudget(sw, timeout);
      final connectBudget =
          authOptions.authMethod == SshAuthMethod.keyboardInteractive
          ? timeout
          : remaining;
      socket = await watchdog.guardSocketConnect(
        SSHSocket.connect(cleanHost, port, timeout: connectBudget),
      );

      var passwordSubmitted = false;
      String? boundedPasswordRequest() {
        if (watchdog.isRetired || passwordSubmitted || password.isEmpty) {
          return null;
        }
        passwordSubmitted = true;
        return password;
      }

      final SSHPasswordRequestHandler? passwordHandler;
      switch (authOptions.authMethod) {
        case SshAuthMethod.password:
          passwordHandler = strictExitStatus
              ? boundedPasswordRequest
              : () => password;
          break;
        case SshAuthMethod.publicKeyWithPasswordFallback:
          passwordHandler = password.isNotEmpty ? boundedPasswordRequest : null;
          break;
        case SshAuthMethod.publicKey:
        case SshAuthMethod.keyboardInteractive:
          passwordHandler = null;
          break;
      }

      final activeClient = SSHClient(
        socket,
        username: username,
        identities: identities,
        onVerifyHostKey: (type, fingerprint) {
          // Accept host keys (including rotated server keys) per LAN posture
          // while resetting the server-response wait after KEX completes.
          watchdog.onHandshakeComplete();
          return true;
        },
        onPasswordRequest: passwordHandler,
        onUserInfoRequest:
            authOptions.authMethod == SshAuthMethod.keyboardInteractive
            ? (req) => watchdog.handleUserInfoRequest(
                req,
                authOptions.onKeyboardInteractive,
              )
            : null,
      );
      client = activeClient;

      if (authOptions.authMethod == SshAuthMethod.keyboardInteractive) {
        await watchdog.awaitAuthenticated(activeClient);
      } else {
        await watchdog.guardChannelOperation(
          activeClient.authenticated,
          deadline: _remainingBudget(sw, timeout),
        );
      }

      return (socket: socket, client: client, failure: null);
    } on SshAuthCancelledException catch (e) {
      await _closeTransport(socket, client);
      return (
        socket: null,
        client: null,
        failure: SshCommandResult(
          exitCode: -1,
          stdout: '',
          stderr: '',
          success: false,
          errorMessage: e.message,
          errorType: e.isUserCancelled
              ? SshTransportErrorType.authenticationFailed
              : SshTransportErrorType.authenticationAborted,
          executionOutcome: SshExecutionOutcome.preDispatchFailure,
        ),
      );
    } catch (e, stack) {
      await _closeTransport(socket, client);
      final errType = SshTransportErrorTypeX.fromException(
        e,
        isCommandPhase: false,
      );
      Logger.exception(
        'SSH authentication/handshake failed for $username@$cleanHost:$port ($errType)',
        e,
        stack,
      );
      return (
        socket: null,
        client: null,
        failure: SshCommandResult(
          exitCode: -1,
          stdout: '',
          stderr: '',
          success: false,
          errorMessage: errType == SshTransportErrorType.handshakeFailed
              ? 'SSH handshake/algorithm negotiation failed: $e'
              : e.toString(),
          errorType: errType,
          executionOutcome: SshExecutionOutcome.preDispatchFailure,
        ),
      );
    } finally {
      watchdog.dispose();
    }
  }

  Future<SshCommandResult> _executeCommandOnClient({
    required SSHClient client,
    required String logIdentity,
    required String command,
    required Duration deadline,
    required SshNetworkAuthWatchdog watchdog,
    required bool strictExitStatus,
    required Stopwatch sw,
  }) async {
    var commandDispatched = false;
    try {
      final execBudget = _remainingBudget(sw, deadline);
      watchdog.throwIfInactive();
      // Once client.execute is invoked, treat command delivery as possible
      // even if channel-open / exec acknowledgement never arrives.
      commandDispatched = true;
      final execFuture = client.execute(command);
      final session = await watchdog.guardChannelOperation(
        execFuture,
        deadline: execBudget,
      );

      final stdoutFuture = utf8.decodeStream(session.stdout);
      final stderrFuture = utf8.decodeStream(session.stderr);

      await watchdog.guardChannelOperation(
        session.done,
        deadline: _remainingBudget(sw, deadline),
      );
      final stdout = await watchdog.guardChannelOperation(
        stdoutFuture,
        deadline: _remainingBudget(sw, deadline),
      );
      final stderr = await watchdog.guardChannelOperation(
        stderrFuture,
        deadline: _remainingBudget(sw, deadline),
      );

      final rawExitCode = session.exitCode;
      if (strictExitStatus && rawExitCode == null) {
        return SshCommandResult(
          exitCode: -1,
          stdout: stdout,
          stderr: stderr,
          success: false,
          errorMessage:
              'SSH session closed before reporting command exit status.',
          errorType: SshTransportErrorType.unknown,
          executionOutcome: SshExecutionOutcome.disconnectedUncertain,
          commandDispatched: true,
          exitStatusConfirmed: false,
        );
      }

      final exitCode = rawExitCode ?? 0;
      return SshCommandResult(
        exitCode: exitCode,
        stdout: stdout,
        stderr: stderr,
        success: exitCode == 0,
        executionOutcome: exitCode == 0
            ? SshExecutionOutcome.executedZero
            : SshExecutionOutcome.executedNonZero,
        commandDispatched: true,
        exitStatusConfirmed: rawExitCode != null,
      );
    } on SshAuthCancelledException catch (e) {
      return SshCommandResult(
        exitCode: -1,
        stdout: '',
        stderr: '',
        success: false,
        errorMessage: e.message,
        errorType: SshTransportErrorType.authenticationAborted,
        executionOutcome: commandDispatched
            ? SshExecutionOutcome.disconnectedUncertain
            : SshExecutionOutcome.preDispatchFailure,
        commandDispatched: commandDispatched,
        exitStatusConfirmed: false,
      );
    } catch (e, stack) {
      final errType = SshTransportErrorTypeX.fromException(
        e,
        isCommandPhase: true,
      );
      Logger.exception(
        'SSH command execution failed for $logIdentity ($errType)',
        e,
        stack,
      );
      return SshCommandResult(
        exitCode: -1,
        stdout: '',
        stderr: '',
        success: false,
        errorMessage: e.toString(),
        errorType: errType,
        executionOutcome: commandDispatched
            ? SshExecutionOutcome.disconnectedUncertain
            : SshExecutionOutcome.preDispatchFailure,
        commandDispatched: commandDispatched,
        exitStatusConfirmed: false,
      );
    }
  }

  @override
  Future<ISshScopedExecSession> openScopedExecSession({
    required String host,
    required String username,
    required String password,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
    SshAuthOptions authOptions = const SshAuthOptions.password(),
  }) async {
    final preconditionFailure = _validateConnectPreconditions(
      host,
      port,
      authOptions,
    );
    if (preconditionFailure != null) {
      return _FailedScopedExecSession(preconditionFailure);
    }

    final cleanHost = SshTargetHelper.extractHost(host);
    final sw = Stopwatch()..start();
    final opened = await _openAuthenticatedClient(
      cleanHost: cleanHost,
      username: username,
      password: password,
      port: port,
      timeout: timeout,
      authOptions: authOptions,
      strictExitStatus: true,
      sw: sw,
    );
    if (opened.failure != null ||
        opened.client == null ||
        opened.socket == null) {
      return _FailedScopedExecSession(
        opened.failure ??
            const SshCommandResult(
              exitCode: -1,
              stdout: '',
              stderr: '',
              success: false,
              errorMessage: 'SSH connection unavailable.',
              errorType: SshTransportErrorType.unknown,
              executionOutcome: SshExecutionOutcome.preDispatchFailure,
            ),
      );
    }

    return _RealSshScopedExecSession(
      service: this,
      socket: opened.socket!,
      client: opened.client!,
      logIdentity: '$username@$cleanHost:$port',
      isCancelled: authOptions.isCancelled,
      cancelSignal: authOptions.cancelSignal,
      onCancelPendingPrompts: authOptions.onCancelPendingPrompts,
    );
  }

  Future<SshCommandResult> _executeInternal({
    required String host,
    required String username,
    required String password,
    required String command,
    required int port,
    required Duration timeout,
    required SshAuthOptions authOptions,
    required bool strictExitStatus,
  }) async {
    final preconditionFailure = _validateConnectPreconditions(
      host,
      port,
      authOptions,
    );
    if (preconditionFailure != null) {
      return preconditionFailure;
    }

    final cleanHost = SshTargetHelper.extractHost(host);
    final sw = Stopwatch()..start();
    final opened = await _openAuthenticatedClient(
      cleanHost: cleanHost,
      username: username,
      password: password,
      port: port,
      timeout: timeout,
      authOptions: authOptions,
      strictExitStatus: strictExitStatus,
      sw: sw,
    );
    if (opened.failure != null ||
        opened.client == null ||
        opened.socket == null) {
      return opened.failure!;
    }

    final socket = opened.socket!;
    final client = opened.client!;
    final cmdSw = authOptions.authMethod == SshAuthMethod.keyboardInteractive
        ? (Stopwatch()..start())
        : sw;
    final watchdog = SshNetworkAuthWatchdog(
      networkTimeout: timeout,
      onAbortConnection: () => _abortTransport(socket, client),
      isCancelled: authOptions.isCancelled,
      cancelSignal: authOptions.cancelSignal,
      onCancelPendingPrompts: authOptions.onCancelPendingPrompts,
    );

    try {
      return await _executeCommandOnClient(
        client: client,
        logIdentity: '$username@$cleanHost:$port',
        command: command,
        deadline: timeout,
        watchdog: watchdog,
        strictExitStatus: strictExitStatus,
        sw: cmdSw,
      );
    } finally {
      watchdog.dispose();
      await _closeTransport(socket, client);
    }
  }
}

class _FailedScopedExecSession implements ISshScopedExecSession {
  final SshCommandResult _failure;
  bool _reportedFailure = false;

  _FailedScopedExecSession(this._failure);

  @override
  bool get isClosed => _reportedFailure;

  @override
  Future<SshCommandResult> executeCommand(
    String command, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    _reportedFailure = true;
    return _failure;
  }

  @override
  Future<void> close() async {
    _reportedFailure = true;
  }
}

class _RealSshScopedExecSession implements ISshScopedExecSession {
  final RealSshService _service;
  final SSHSocket _socket;
  final SSHClient _client;
  final String _logIdentity;
  final bool Function()? _isCancelled;
  final Listenable? _cancelSignal;
  final VoidCallback? _onCancelPendingPrompts;

  bool _closed = false;

  _RealSshScopedExecSession({
    required RealSshService service,
    required SSHSocket socket,
    required SSHClient client,
    required String logIdentity,
    bool Function()? isCancelled,
    Listenable? cancelSignal,
    VoidCallback? onCancelPendingPrompts,
  }) : _service = service,
       _socket = socket,
       _client = client,
       _logIdentity = logIdentity,
       _isCancelled = isCancelled,
       _cancelSignal = cancelSignal,
       _onCancelPendingPrompts = onCancelPendingPrompts {
    unawaited(
      _client.done.then((_) => _closed = true, onError: (_) => _closed = true),
    );
  }

  @override
  bool get isClosed => _closed || _client.isClosed;

  @override
  Future<SshCommandResult> executeCommand(
    String command, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (isClosed) {
      return const SshCommandResult(
        exitCode: -1,
        stdout: '',
        stderr: '',
        success: false,
        errorMessage: 'SSH session closed.',
        errorType: SshTransportErrorType.unknown,
        executionOutcome: SshExecutionOutcome.preDispatchFailure,
      );
    }

    final watchdog = SshNetworkAuthWatchdog(
      networkTimeout: timeout,
      onAbortConnection: () {
        _closed = true;
        RealSshService._abortTransport(_socket, _client);
      },
      isCancelled: () => _closed || (_isCancelled?.call() ?? false),
      cancelSignal: _cancelSignal,
      onCancelPendingPrompts: _onCancelPendingPrompts,
    );

    try {
      final res = await _service._executeCommandOnClient(
        client: _client,
        logIdentity: _logIdentity,
        command: command,
        deadline: timeout,
        watchdog: watchdog,
        strictExitStatus: true,
        sw: Stopwatch()..start(),
      );

      final lostConnection =
          res.executionOutcome == SshExecutionOutcome.disconnectedUncertain ||
          (!res.exitStatusConfirmed && res.errorType != null) ||
          _client.isClosed;
      if (lostConnection) {
        await close();
      }
      return res;
    } finally {
      watchdog.dispose();
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await RealSshService._closeTransport(_socket, _client);
  }
}
