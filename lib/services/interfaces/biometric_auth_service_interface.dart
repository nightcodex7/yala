// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:local_auth/local_auth.dart';

/// Structured failure reasons aligned with `local_auth` 3.0.2 [LocalAuthExceptionCode].
enum BiometricFailureReason {
  noBiometricHardware,
  noBiometricsEnrolled,
  noCredentialsSet,
  biometricHardwareTemporarilyUnavailable,
  temporaryLockout,
  biometricLockout,
  userCanceled,
  systemCanceled,
  timeout,
  userRequestedFallback,
  authInProgress,
  uiUnavailable,
  deviceError,
  unknownError,
  authenticationFailed;

  /// Whether this failure requires device recovery options (settings/reset/manual fallback)
  /// rather than a simple retry.
  bool get isRecoveryRelevant =>
      this == BiometricFailureReason.noBiometricHardware ||
      this == BiometricFailureReason.noBiometricsEnrolled ||
      this == BiometricFailureReason.noCredentialsSet ||
      this == BiometricFailureReason.biometricLockout;

  /// Whether cancellation occurred gracefully without requiring an error alert.
  bool get isQuietCancellation =>
      this == BiometricFailureReason.userCanceled ||
      this == BiometricFailureReason.systemCanceled ||
      this == BiometricFailureReason.timeout;
}

/// Device biometric & credential support snapshot.
class BiometricAvailability {
  final bool canCheckBiometrics;
  final bool isDeviceSupported;
  final List<BiometricType> availableBiometrics;
  final BiometricFailureReason? unavailableReason;

  const BiometricAvailability({
    required this.canCheckBiometrics,
    required this.isDeviceSupported,
    required this.availableBiometrics,
    this.unavailableReason,
  });

  static const BiometricAvailability unavailable = BiometricAvailability(
    canCheckBiometrics: false,
    isDeviceSupported: false,
    availableBiometrics: <BiometricType>[],
  );

  /// True only when at least one biometric is actively enrolled and usable by this app.
  bool get hasEnrolledBiometrics => availableBiometrics.isNotEmpty;

  /// Whether local authentication can be attempted under [biometricOnly].
  bool canAuthenticate({required bool biometricOnly}) {
    if (biometricOnly) {
      return hasEnrolledBiometrics;
    }
    return hasEnrolledBiometrics || isDeviceSupported;
  }
}

/// Platform-localized strings passed into native biometric prompts.
class BiometricPromptStrings {
  final String localizedReason;
  final String signInTitle;
  final String signInHint;
  final String cancelButton;
  final String? localizedFallbackTitle;

  const BiometricPromptStrings({
    required this.localizedReason,
    required this.signInTitle,
    required this.signInHint,
    required this.cancelButton,
    this.localizedFallbackTitle,
  });
}

/// Outcome of a local authentication attempt.
class BiometricAuthOutcome {
  final bool authenticated;
  final BiometricFailureReason? failureReason;
  final String? errorMessage;
  final int failedAttemptsCount;

  const BiometricAuthOutcome._({
    required this.authenticated,
    this.failureReason,
    this.errorMessage,
    this.failedAttemptsCount = 0,
  });

  const BiometricAuthOutcome.success()
    : this._(authenticated: true, failureReason: null, errorMessage: null);

  const BiometricAuthOutcome.failure(
    BiometricFailureReason reason, {
    String? errorMessage,
    int failedAttemptsCount = 0,
  }) : this._(
         authenticated: false,
         failureReason: reason,
         errorMessage: errorMessage,
         failedAttemptsCount: failedAttemptsCount,
       );
}

/// Strictly bounded operations eligible for a one-time scoped grant.
///
/// Scoped grants are intentionally limited to preventing duplicate prompts
/// when transitioning directly from profile selection into profile login,
/// and are never valid for password reveals, exports, Wi-Fi QR, or settings changes.
enum BiometricScopedOperation { profileLogin }

/// Single-use, profile- and operation-bound authorization grant.
class BiometricAuthorizationGrant {
  final String routerId;
  final BiometricScopedOperation operation;
  final DateTime expiresAt;

  const BiometricAuthorizationGrant({
    required this.routerId,
    required this.operation,
    required this.expiresAt,
  });
}

/// Shared single-use scoped authorization grant store with expiration enforcement.
mixin BiometricScopedGrantMixin {
  BiometricAuthorizationGrant? _activeGrant;

  DateTime currentTimestamp();

  void issueScopedGrant({
    required String routerId,
    required BiometricScopedOperation operation,
    Duration ttl = const Duration(seconds: 15),
  }) {
    if (routerId.isEmpty) return;
    _activeGrant = BiometricAuthorizationGrant(
      routerId: routerId,
      operation: operation,
      expiresAt: currentTimestamp().add(ttl),
    );
  }

  bool consumeScopedGrant({
    required String routerId,
    required BiometricScopedOperation operation,
  }) {
    final grant = _activeGrant;
    if (grant == null) return false;
    if (currentTimestamp().isAfter(grant.expiresAt)) {
      _activeGrant = null;
      return false;
    }
    if (grant.routerId != routerId || grant.operation != operation) {
      return false;
    }
    _activeGrant = null;
    return true;
  }

  void clearScopedGrants() {
    _activeGrant = null;
  }
}

/// Abstraction over OS-backed biometric / device credential authentication.
abstract class IBiometricAuthService {
  bool get isAuthenticating;

  Future<BiometricAvailability> checkAvailability();

  Future<BiometricAuthOutcome> authenticate({
    required BiometricPromptStrings strings,
    bool biometricOnly = false,
    bool sensitiveTransaction = true,
    bool persistAcrossBackgrounding = true,
    int? maxFailedTouches,
  });

  Future<bool> stopAuthentication();

  void issueScopedGrant({
    required String routerId,
    required BiometricScopedOperation operation,
    Duration ttl = const Duration(seconds: 15),
  });

  bool consumeScopedGrant({
    required String routerId,
    required BiometricScopedOperation operation,
  });

  void clearScopedGrants();
}
