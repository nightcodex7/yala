// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/modules/core/luci_module.dart';
import 'package:yet_another_luci_app/modules/ssh_console/screens/ssh_config_screen.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';

/// Status of an interactive biometric gate verification flow.
enum BiometricGateStatus {
  verified,
  cancelled,
  recoveredAndWiped,
  manualFallbackRequested,
  failed,
}

/// Structured result from [BiometricGateHelper.verify].
class BiometricGateResult {
  final BiometricGateStatus status;
  final BiometricFailureReason? failureReason;

  const BiometricGateResult(this.status, {this.failureReason});

  bool get isVerified => status == BiometricGateStatus.verified;
  bool get wasWiped => status == BiometricGateStatus.recoveredAndWiped;
  bool get isManualFallback =>
      status == BiometricGateStatus.manualFallbackRequested;
}

/// Centralized orchestrator for strict biometrics-only verification prompts,
/// pre-lockout touch caps, and single-use scoped grants across UI flows.
class BiometricGateHelper {
  const BiometricGateHelper._();

  /// Maximum native fingerprint mismatches allowed inside a single Android prompt
  /// before cancelling cleanly (Android hardware TEE locks out the OS at 5).
  static const int maxAndroidPreLockoutTouches = 4;

  /// Returns whether a native biometric prompt is currently in flight.
  static bool isAuthenticating(AppState appState) =>
      appState.biometricAuthService?.isAuthenticating ?? false;

  /// Verifies the user via OS biometrics or device credential fallback
  /// (PIN / pattern / password), or a single-use scoped grant when applicable.
  ///
  /// When all OS security layers have been disabled, unauthenticated flows
  /// fall back strictly to manual password entry and reset biometric guardrails
  /// after profile login.
  static Future<BiometricGateResult> verify(
    BuildContext context, {
    required AppState appState,
    required String localizedReason,
    bool allowManualPasswordFallback = false,
    bool trackProfileLoginAttempts = false,
    String? localizedFallbackTitle,
    String? scopedRouterId,
    BiometricScopedOperation? scopedOperation,
  }) async {
    if (trackProfileLoginAttempts &&
        appState.isBiometricOrDeviceLockBlockedForSession) {
      return BiometricGateResult(
        BiometricGateStatus.manualFallbackRequested,
        failureReason: appState.osSecurityUnavailableForSession
            ? BiometricFailureReason.noCredentialsSet
            : BiometricFailureReason.biometricLockout,
      );
    }

    final service = appState.biometricAuthService;
    if (service == null) {
      return const BiometricGateResult(
        BiometricGateStatus.failed,
        failureReason: BiometricFailureReason.uiUnavailable,
      );
    }

    if (scopedRouterId != null &&
        scopedOperation != null &&
        service.consumeScopedGrant(
          routerId: scopedRouterId,
          operation: scopedOperation,
        )) {
      if (trackProfileLoginAttempts) {
        appState.resetBiometricLoginFailureCount();
      }
      return const BiometricGateResult(BiometricGateStatus.verified);
    }

    final l10n = AppLocalizations.of(context);
    final strings = BiometricPromptStrings(
      localizedReason: localizedReason,
      signInTitle: l10n?.biometricPromptTitle ?? 'Biometric Verification',
      signInHint:
          l10n?.biometricPromptHint ?? 'Verify your identity to continue',
      cancelButton: l10n?.actionCancel ?? 'Cancel',
      localizedFallbackTitle: localizedFallbackTitle,
    );

    const bool biometricOnly = false;
    final availability = await service.checkAvailability();
    if (!context.mounted) {
      return const BiometricGateResult(BiometricGateStatus.cancelled);
    }

    if (!availability.canAuthenticate(biometricOnly: biometricOnly)) {
      final unavailableReason =
          availability.unavailableReason ??
          resolveUnavailableReason(availability, biometricOnly: biometricOnly);
      return await _handleUnavailableOrLockout(
        context,
        appState: appState,
        l10n: l10n,
        reason: unavailableReason,
        allowManualPasswordFallback: allowManualPasswordFallback,
        trackProfileLoginAttempts: trackProfileLoginAttempts,
      );
    }

    final int maxFailedTouches = trackProfileLoginAttempts
        ? (maxAndroidPreLockoutTouches - appState.biometricLoginFailureCount)
              .clamp(1, maxAndroidPreLockoutTouches)
        : maxAndroidPreLockoutTouches;

    final outcome = await service.authenticate(
      strings: strings,
      biometricOnly: biometricOnly,
      maxFailedTouches: maxFailedTouches,
    );
    if (!context.mounted) {
      return const BiometricGateResult(BiometricGateStatus.cancelled);
    }

    if (outcome.authenticated) {
      if (trackProfileLoginAttempts) {
        appState.resetBiometricLoginFailureCount();
      }
      return const BiometricGateResult(BiometricGateStatus.verified);
    }

    final reason =
        outcome.failureReason ?? BiometricFailureReason.authenticationFailed;

    if (reason == BiometricFailureReason.userRequestedFallback) {
      if (allowManualPasswordFallback) {
        return BiometricGateResult(
          BiometricGateStatus.manualFallbackRequested,
          failureReason: reason,
        );
      }
      return BiometricGateResult(
        BiometricGateStatus.cancelled,
        failureReason: reason,
      );
    }

    if (reason.isQuietCancellation ||
        reason == BiometricFailureReason.authInProgress) {
      if (trackProfileLoginAttempts && outcome.failedAttemptsCount > 0) {
        for (var i = 0; i < outcome.failedAttemptsCount; i++) {
          appState.recordBiometricLoginFailure();
        }
        if (appState.isBiometricLoginLockedForSession ||
            appState.biometricLoginFailureCount >=
                maxAndroidPreLockoutTouches) {
          return _lockSessionForProfileLogin(
            context,
            appState: appState,
            l10n: l10n,
            reason: reason,
          );
        }
      }
      return BiometricGateResult(
        BiometricGateStatus.cancelled,
        failureReason: reason,
      );
    }

    if (reason == BiometricFailureReason.temporaryLockout ||
        reason == BiometricFailureReason.biometricLockout ||
        reason.isRecoveryRelevant ||
        reason ==
            BiometricFailureReason.biometricHardwareTemporarilyUnavailable ||
        reason == BiometricFailureReason.deviceError ||
        reason == BiometricFailureReason.uiUnavailable) {
      return await _handleUnavailableOrLockout(
        context,
        appState: appState,
        l10n: l10n,
        reason: reason,
        allowManualPasswordFallback: allowManualPasswordFallback,
        trackProfileLoginAttempts: trackProfileLoginAttempts,
      );
    }

    if (trackProfileLoginAttempts) {
      final exceeded = appState.recordBiometricLoginFailure();
      if (exceeded) {
        return _lockSessionForProfileLogin(
          context,
          appState: appState,
          l10n: l10n,
          reason: reason,
        );
      }
      final remaining = appState.remainingBiometricLoginAttempts;
      LuciToastManager.showWarning(
        context,
        l10n?.biometricLoginAttemptsRemaining(remaining) ??
            'Biometric verification failed ($remaining attempts remaining)',
      );
      return BiometricGateResult(
        BiometricGateStatus.failed,
        failureReason: reason,
      );
    }

    LuciToastManager.showWarning(
      context,
      l10n?.biometricRetryPromptMsg ??
          'Biometric verification could not be completed. Please try again.',
    );
    return BiometricGateResult(
      BiometricGateStatus.failed,
      failureReason: reason,
    );
  }

  static bool _isMissingOsSecurityReason(BiometricFailureReason reason) =>
      reason == BiometricFailureReason.noCredentialsSet ||
      reason == BiometricFailureReason.noBiometricsEnrolled ||
      reason == BiometricFailureReason.noBiometricHardware;

  static Future<BiometricGateResult> _handleUnavailableOrLockout(
    BuildContext context, {
    required AppState appState,
    required AppLocalizations? l10n,
    required BiometricFailureReason reason,
    required bool allowManualPasswordFallback,
    required bool trackProfileLoginAttempts,
  }) async {
    if (_isMissingOsSecurityReason(reason)) {
      if (!appState.hasActiveSession &&
          (trackProfileLoginAttempts || allowManualPasswordFallback)) {
        appState.setOsSecurityUnavailableForSession(true);
        if (context.mounted) {
          LuciToastManager.showWarning(
            context,
            _unavailableMessage(l10n, reason),
          );
        }
        return BiometricGateResult(
          BiometricGateStatus.manualFallbackRequested,
          failureReason: reason,
        );
      }
      if (appState.biometricPreferences.anyEnabled &&
          (appState.hasActiveSession ||
              (!trackProfileLoginAttempts && !allowManualPasswordFallback))) {
        await appState.resetBiometricProtectionsDueToMissingOsSecurity();
        if (!context.mounted) {
          return BiometricGateResult(
            BiometricGateStatus.failed,
            failureReason: reason,
          );
        }
      }
    }

    if (trackProfileLoginAttempts) {
      final isLockout =
          reason == BiometricFailureReason.temporaryLockout ||
          reason == BiometricFailureReason.biometricLockout ||
          reason ==
              BiometricFailureReason.biometricHardwareTemporarilyUnavailable;
      return _lockSessionForProfileLogin(
        context,
        appState: appState,
        l10n: l10n,
        reason: reason,
        messageOverride: isLockout ? null : _unavailableMessage(l10n, reason),
      );
    }

    LuciToastManager.showWarning(context, _unavailableMessage(l10n, reason));
    if (allowManualPasswordFallback) {
      return BiometricGateResult(
        BiometricGateStatus.manualFallbackRequested,
        failureReason: reason,
      );
    }
    return BiometricGateResult(
      BiometricGateStatus.failed,
      failureReason: reason,
    );
  }

  static String _unavailableMessage(
    AppLocalizations? l10n,
    BiometricFailureReason reason,
  ) {
    switch (reason) {
      case BiometricFailureReason.temporaryLockout:
      case BiometricFailureReason.biometricLockout:
        return l10n?.biometricTemporaryLockoutMsg ??
            'Too many attempts. Biometrics are temporarily locked. Please wait a moment and try again.';
      case BiometricFailureReason.noBiometricsEnrolled:
        return l10n?.biometricStatusNotEnrolledDesc ??
            'Enroll a fingerprint or Face ID in your device settings to use biometric locks.';
      default:
        return l10n?.biometricStatusUnavailableDesc ??
            'Biometrics are currently unavailable on this device.';
    }
  }

  static BiometricGateResult _lockSessionForProfileLogin(
    BuildContext context, {
    required AppState appState,
    required AppLocalizations? l10n,
    required BiometricFailureReason reason,
    String? messageOverride,
  }) {
    appState.lockBiometricLoginForSession();
    LuciToastManager.showWarning(
      context,
      messageOverride ??
          l10n?.biometricLoginAttemptsExceeded ??
          'Too many failed biometric attempts. Enter your password manually or reopen the app to use biometrics again.',
    );
    return BiometricGateResult(
      BiometricGateStatus.manualFallbackRequested,
      failureReason: reason,
    );
  }

  /// Resolves the unavailable reason matching [availability] and [biometricOnly].
  static BiometricFailureReason resolveUnavailableReason(
    BiometricAvailability availability, {
    required bool biometricOnly,
  }) {
    if (biometricOnly) {
      return availability.canCheckBiometrics
          ? BiometricFailureReason.noBiometricsEnrolled
          : BiometricFailureReason.noBiometricHardware;
    }
    if (availability.canCheckBiometrics) {
      return availability.isDeviceSupported
          ? BiometricFailureReason.noBiometricsEnrolled
          : BiometricFailureReason.noCredentialsSet;
    }
    return BiometricFailureReason.noCredentialsSet;
  }

  /// Opens [module] via [Navigator], gating `ssh_console` behind
  /// [BiometricPreferences.requireForSsh] before pushing so an SSH session
  /// never connects when authentication is canceled or fails.
  static Future<void> openModule(
    BuildContext context, {
    required AppState appState,
    required LuciModule module,
  }) async {
    Map<String, dynamic>? params;
    if (module.id == 'ssh_console' &&
        appState.biometricPreferences.requireForSsh) {
      final l10n = AppLocalizations.of(context);
      final gate = await verify(
        context,
        appState: appState,
        localizedReason:
            l10n?.biometricPromptReasonSsh ??
            'Authenticate to open SSH Terminal',
      );
      if (!context.mounted || !gate.isVerified) return;
      params = const <String, dynamic>{'biometricallyVerified': true};
    }
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (ctx) => module.buildScreen(ctx, params: params),
      ),
    );
  }

  /// Opens [SshConfigScreen] for [expectedRouterId] (or the active router),
  /// gating entry behind [BiometricPreferences.requireForSsh] when enabled.
  ///
  /// Returns `true` if SSH configuration was saved and a caller should reconnect,
  /// `false` if canceled, or `null` if dismissed/blocked.
  static Future<bool?> openSshConfig(
    BuildContext context, {
    required AppState appState,
    String? expectedRouterId,
    bool alreadyVerified = false,
  }) async {
    var gateVerified = alreadyVerified;
    if (!gateVerified && appState.biometricPreferences.requireForSsh) {
      final l10n = AppLocalizations.of(context);
      final gate = await verify(
        context,
        appState: appState,
        localizedReason:
            l10n?.sshConfigBiometricPrompt ??
            'Authenticate to configure SSH settings',
      );
      if (!context.mounted || !gate.isVerified) return null;
      gateVerified = true;
    }
    if (!context.mounted) return null;
    final targetRouterId = expectedRouterId ?? appState.selectedRouter?.id;
    return Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => SshConfigScreen(
          biometricallyVerified: gateVerified,
          expectedRouterId: targetRouterId,
        ),
      ),
    );
  }
}
