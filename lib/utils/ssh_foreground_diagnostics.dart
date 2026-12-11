// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:flutter/foundation.dart' show Listenable;
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:yet_another_luci_app/services/interfaces/ssh_persistent_session_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';

/// Shared foreground Local Network diagnostic & bounded first-prompt recovery
/// coordinator reused by SSH Config, SSH Terminal, and foreground repair flows.
///
/// Never runs extra probes before or after a successful SSH attempt, never
/// retries once command execution may have started, and keeps Local Network
/// denial, generic permission errors, VPN routing, refused ports, timeouts,
/// handshake errors, and authentication failures strictly distinct.
class SshForegroundDiagnostics {
  SshForegroundDiagnostics._();

  /// Single shared conservative retry gate used by both foreground Local Network
  /// recovery and Auto-port fallback on port 22.
  ///
  /// Requires:
  /// 1) Confirmed pre-exec failure (`executionOutcome == preDispatchFailure && !commandDispatched`),
  /// 2) Current target router & app lifecycle scope,
  /// 3) Positive remaining time under the caller's deadline budget.
  static bool canRetryCommandFailure(
    SshCommandResult result, {
    required bool isScopeValid,
    required Duration remainingBudget,
    Duration minRemainingBudget = Duration.zero,
  }) {
    return result.isConfirmedPreExecFailure &&
        isScopeValid &&
        remainingBudget > minRemainingBudget;
  }

  static bool _isEligibleForLocalNetworkDiagnosis(
    SshTransportErrorType? errorType,
  ) {
    return errorType == SshTransportErrorType.permissionDenied ||
        errorType == SshTransportErrorType.hostUnreachable ||
        errorType == SshTransportErrorType.connectionTimeout;
  }

  /// Ensures Android's explicit runtime Local Network permission check ran before
  /// a foreground action without introducing any pre-attempt probe on iOS.
  ///
  /// When [host] is provided, evaluates destination route rules so public or VPN/Tailscale
  /// endpoints do not trigger unnecessary LAN prompts. Never issues an OS prompt when
  /// [context] is null or unmounted.
  static Future<bool> ensureAndroidForegroundPermission(
    BuildContext? context, {
    String? host,
  }) async {
    if (!LocalNetworkPermissionService.isAndroidRuntime) return true;
    final hasForegroundContext = context != null && context.mounted;
    if (host != null && host.trim().isNotEmpty) {
      final access =
          await LocalNetworkPermissionService.ensureForegroundAccessForTarget(
            host: host,
            context: hasForegroundContext ? context : null,
            allowPrompt: hasForegroundContext,
          );
      return access.isAllowed;
    }
    final current =
        await LocalNetworkPermissionService.checkPermissionDetailed();
    if (current.isAllowed) return true;
    if (context == null || !context.mounted) return false;
    return await LocalNetworkPermissionService.requestWithRationale(context);
  }

  /// Executes an SSH attempt directly and diagnoses failures only when transport
  /// failed before execution could have started with a block/reachability/timeout
  /// error. Performs at most one bounded retry using remaining deadline budget
  /// if OS Local Network permission transitioned to reachable during the wait.
  static Future<T> runWithLocalNetworkRecovery<T>({
    required String host,
    required int port,
    Future<T> Function()? runAttempt,
    Future<T> Function(Duration remainingBudget)? runAttemptWithBudget,
    Duration timeout = const Duration(seconds: 15),
    Duration minRetryBudget = const Duration(milliseconds: 50),
    required bool Function(T result) isSuccess,
    required bool Function(T result) isCancelledResult,
    required SshTransportErrorType? Function(T result) errorTypeOf,
    required String? Function(T result) errorMessageOf,
    bool Function(T result)? isUncertainResult,
    bool Function(T result, bool scopeValid, Duration remainingBudget)?
    canRetryFailure,
    required T Function(
      T original,
      SshTransportErrorType mappedErrorType,
      String mappedMessage,
    )
    mapFailure,
    bool Function()? isScopeValid,
    Listenable? cancelSignal,
    bool allowRecoveryRetry = true,
  }) async {
    assert(
      runAttempt != null || runAttemptWithBudget != null,
      'Provide either runAttempt or runAttemptWithBudget',
    );
    Future<T> invokeWithBudget(Duration budget) {
      if (runAttemptWithBudget != null) {
        return runAttemptWithBudget(budget);
      }
      return runAttempt!();
    }

    bool scopeIsValid() => isScopeValid == null || isScopeValid();

    final sw = Stopwatch()..start();
    final first = await invokeWithBudget(timeout);
    if (isSuccess(first)) {
      LocalNetworkPermissionService.notifyConnectionSucceeded();
      return first;
    }
    if (isCancelledResult(first) || !scopeIsValid()) {
      return first;
    }
    if (isUncertainResult != null && isUncertainResult(first)) {
      // Command delivery may have begun; never retry or replace uncertain result.
      return first;
    }

    final initialErrorType = errorTypeOf(first);
    if (!_isEligibleForLocalNetworkDiagnosis(initialErrorType)) {
      return first;
    }

    final remainingBeforeDiag = timeout - sw.elapsed;
    if (remainingBeforeDiag <= Duration.zero || !scopeIsValid()) {
      return first;
    }

    final initialRetryAllowed =
        allowRecoveryRetry &&
        LocalNetworkPermissionService.canAttemptFirstForegroundRecovery &&
        (canRetryFailure == null ||
            canRetryFailure(first, scopeIsValid(), remainingBeforeDiag));

    final diag = await LocalNetworkPermissionService.diagnoseTargetFailure(
      host: host,
      port: port,
      isFirstForegroundAttempt: initialRetryAllowed,
      timeoutOverride: remainingBeforeDiag,
      isCancelled: () => !scopeIsValid(),
      cancelSignal: cancelSignal,
    );
    if (!scopeIsValid() ||
        diag.status == LocalNetworkDiagnosticStatus.cancelled) {
      return first;
    }

    final remainingBeforeRetry = timeout - sw.elapsed;
    final canRetryNow =
        initialRetryAllowed &&
        diag.status == LocalNetworkDiagnosticStatus.allowed &&
        (canRetryFailure != null
            ? canRetryFailure(first, scopeIsValid(), remainingBeforeRetry)
            : remainingBeforeRetry > minRetryBudget && scopeIsValid());

    if (canRetryNow) {
      LocalNetworkPermissionService.markFirstForegroundRecoveryConsumed();
      final retried = await invokeWithBudget(remainingBeforeRetry);
      if (isSuccess(retried)) {
        LocalNetworkPermissionService.notifyConnectionSucceeded();
        return retried;
      }
      if (isCancelledResult(retried) || !scopeIsValid()) {
        return retried;
      }
      if (isUncertainResult != null && isUncertainResult(retried)) {
        return retried;
      }
      final retryErr = errorTypeOf(retried);
      if (!_isEligibleForLocalNetworkDiagnosis(retryErr)) {
        return retried;
      }
      final remainingAfterRetry = timeout - sw.elapsed;
      if (remainingAfterRetry <= Duration.zero) {
        return retried;
      }
      final postDiag =
          await LocalNetworkPermissionService.diagnoseTargetFailure(
            host: host,
            port: port,
            isFirstForegroundAttempt: false,
            timeoutOverride: remainingAfterRetry,
            isCancelled: () => !scopeIsValid(),
            cancelSignal: cancelSignal,
          );
      if (!scopeIsValid() ||
          postDiag.status == LocalNetworkDiagnosticStatus.cancelled) {
        return retried;
      }
      return _applyMappedFailure<T>(
        original: retried,
        diag: postDiag,
        host: host,
        port: port,
        initialErrorType: retryErr ?? SshTransportErrorType.unknown,
        initialMessage: errorMessageOf(retried),
        mapFailure: mapFailure,
      );
    }

    if (allowRecoveryRetry &&
        diag.status == LocalNetworkDiagnosticStatus.denied) {
      LocalNetworkPermissionService.markFirstForegroundRecoveryConsumed();
    }

    return _applyMappedFailure<T>(
      original: first,
      diag: diag,
      host: host,
      port: port,
      initialErrorType: initialErrorType ?? SshTransportErrorType.unknown,
      initialMessage: errorMessageOf(first),
      mapFailure: mapFailure,
    );
  }

  /// Convenience wrapper for one-shot [SshCommandResult] foreground calls.
  static Future<SshCommandResult> executeCommandWithRecovery({
    required String host,
    required int port,
    Future<SshCommandResult> Function()? runAttempt,
    Future<SshCommandResult> Function(Duration remainingBudget)?
    runAttemptWithBudget,
    Duration timeout = const Duration(seconds: 15),
    Duration minRetryBudget = const Duration(milliseconds: 50),
    bool Function()? isScopeValid,
    Listenable? cancelSignal,
    bool allowRecoveryRetry = true,
  }) {
    return runWithLocalNetworkRecovery<SshCommandResult>(
      host: host,
      port: port,
      runAttempt: runAttempt,
      runAttemptWithBudget: runAttemptWithBudget,
      timeout: timeout,
      minRetryBudget: minRetryBudget,
      isSuccess: (r) => r.success,
      isCancelledResult: (r) =>
          r.errorType == SshTransportErrorType.authenticationAborted,
      errorTypeOf: (r) => r.errorType,
      errorMessageOf: (r) => r.errorMessage,
      isUncertainResult: (r) => r.isUncertainExecution,
      canRetryFailure: (r, scopeValid, remaining) => canRetryCommandFailure(
        r,
        isScopeValid: scopeValid,
        remainingBudget: remaining,
        minRemainingBudget: minRetryBudget,
      ),
      isScopeValid: isScopeValid,
      cancelSignal: cancelSignal,
      allowRecoveryRetry: allowRecoveryRetry,
      mapFailure: (original, mappedType, mappedMessage) {
        return SshCommandResult(
          exitCode: original.exitCode,
          stdout: original.stdout,
          stderr: original.stderr,
          success: false,
          errorMessage: mappedMessage,
          errorType: mappedType,
          executionOutcome: original.executionOutcome,
          commandDispatched: original.commandDispatched,
          exitStatusConfirmed: original.exitStatusConfirmed,
        );
      },
    );
  }

  /// Convenience wrapper for interactive persistent shell [SshConnectResult] calls.
  static Future<SshConnectResult> connectPersistentWithRecovery({
    required String host,
    required int port,
    Future<SshConnectResult> Function()? runAttempt,
    Future<SshConnectResult> Function(Duration remainingBudget)?
    runAttemptWithBudget,
    Duration timeout = const Duration(seconds: 15),
    Duration minRetryBudget = const Duration(milliseconds: 50),
    bool Function()? isScopeValid,
    Listenable? cancelSignal,
    bool allowRecoveryRetry = true,
  }) {
    return runWithLocalNetworkRecovery<SshConnectResult>(
      host: host,
      port: port,
      runAttempt: runAttempt,
      runAttemptWithBudget: runAttemptWithBudget,
      timeout: timeout,
      minRetryBudget: minRetryBudget,
      isSuccess: (r) => r.status == SshSessionStatus.connected,
      isCancelledResult: (r) =>
          r.status == SshSessionStatus.disconnected ||
          r.errorType == SshTransportErrorType.authenticationAborted,
      errorTypeOf: (r) => r.errorType,
      errorMessageOf: (r) => r.errorMessage,
      isScopeValid: isScopeValid,
      cancelSignal: cancelSignal,
      allowRecoveryRetry: allowRecoveryRetry,
      mapFailure: (original, mappedType, mappedMessage) {
        return SshConnectResult(
          status: SshSessionStatus.connectionFailed,
          errorType: mappedType,
          errorMessage: mappedMessage,
        );
      },
    );
  }

  static T _applyMappedFailure<T>({
    required T original,
    required LocalNetworkDiagnosticResult diag,
    required String host,
    required int port,
    required SshTransportErrorType initialErrorType,
    required String? initialMessage,
    required T Function(
      T original,
      SshTransportErrorType mappedErrorType,
      String mappedMessage,
    )
    mapFailure,
  }) {
    final mapped = mapDiagnosticToTransportError(
      host: host,
      port: port,
      diag: diag,
      fallbackErrorType: initialErrorType,
      fallbackMessage: initialMessage,
    );
    if (mapped == null) {
      return original;
    }
    return mapFailure(original, mapped.$1, mapped.$2);
  }

  /// Translates [LocalNetworkDiagnosticResult] into a distinct SSH transport
  /// failure type & user-facing message, or returns `null` when inconclusive.
  static (SshTransportErrorType, String)? mapDiagnosticToTransportError({
    required String host,
    required int port,
    required LocalNetworkDiagnosticResult diag,
    required SshTransportErrorType fallbackErrorType,
    String? fallbackMessage,
  }) {
    switch (diag.status) {
      case LocalNetworkDiagnosticStatus.denied:
        return (
          SshTransportErrorType.localNetworkDenied,
          'Local Network permission is denied for $host. Open Settings and allow Local Network access for YALA.',
        );
      case LocalNetworkDiagnosticStatus.permissionDenied:
        // Generic socket EPERM/EACCES without `.localNetworkDenied` evidence:
        // preserve original error and keep distinct from Local Network denial.
        return null;
      case LocalNetworkDiagnosticStatus.vpnRoutingFailure:
        return (
          SshTransportErrorType.vpnRoutingFailure,
          'Active VPN appears to route or block local access to $host:$port. Disconnect VPN or allow LAN bypass.',
        );
      case LocalNetworkDiagnosticStatus.connectionRefused:
        return (
          SshTransportErrorType.connectionRefused,
          'Connection refused by $host:$port. Verify Dropbear SSH is enabled on that port.',
        );
      case LocalNetworkDiagnosticStatus.timeout:
        final vpnSuffix = diag.isVpnActive
            ? ' An active VPN connection may also affect local routing.'
            : '';
        return (
          SshTransportErrorType.connectionTimeout,
          'Connection to $host:$port timed out. Check router power, Wi-Fi/LAN link, and firewall.$vpnSuffix',
        );
      case LocalNetworkDiagnosticStatus.hostUnreachable:
        final vpnSuffix = diag.isVpnActive
            ? ' An active VPN connection may also route traffic away from the local network.'
            : '';
        return (
          SshTransportErrorType.hostUnreachable,
          'Router $host is unreachable on the local network. Verify Wi-Fi/Ethernet connectivity and router IP.$vpnSuffix',
        );
      case LocalNetworkDiagnosticStatus.allowed:
      case LocalNetworkDiagnosticStatus.cancelled:
      case LocalNetworkDiagnosticStatus.unknown:
        return null;
    }
  }
}
