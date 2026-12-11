// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:local_auth_android/local_auth_android.dart';
import 'package:local_auth_darwin/local_auth_darwin.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/utils/logger.dart';

/// Production implementation of [IBiometricAuthService] backed by `local_auth`
/// and a native Android guard channel enforcing pre-lockout touch caps and strict
/// biometric-only prompts without falling through to OS lockscreen handoff.
class RealBiometricAuthService
    with BiometricScopedGrantMixin
    implements IBiometricAuthService {
  static const MethodChannel _defaultAndroidGuardChannel = MethodChannel(
    'com.nightcode.luci/biometric_guard',
  );

  RealBiometricAuthService({
    LocalAuthentication? localAuth,
    DateTime Function()? clock,
    @visibleForTesting MethodChannel? androidGuardChannel,
    @visibleForTesting bool? forceAndroidGuardForTesting,
    @visibleForTesting bool? forceIosGuardForTesting,
  }) : _localAuth = localAuth ?? LocalAuthentication(),
       _clock = clock ?? DateTime.now,
       _androidGuardChannel =
           androidGuardChannel ?? _defaultAndroidGuardChannel,
       _forceAndroidGuardForTesting = forceAndroidGuardForTesting,
       _forceIosGuardForTesting = forceIosGuardForTesting;

  final LocalAuthentication _localAuth;
  final DateTime Function() _clock;
  final MethodChannel _androidGuardChannel;
  final bool? _forceAndroidGuardForTesting;
  final bool? _forceIosGuardForTesting;
  bool _isAuthenticating = false;

  bool get _useAndroidGuard =>
      _forceAndroidGuardForTesting ?? (!kIsWeb && Platform.isAndroid);

  bool get _useIosGuard =>
      _forceIosGuardForTesting ??
      (_forceAndroidGuardForTesting == true
          ? false
          : (!kIsWeb && Platform.isIOS));

  bool get _useNativeAvailabilityChannel => _useAndroidGuard || _useIosGuard;

  @override
  DateTime currentTimestamp() => _clock();

  @override
  bool get isAuthenticating => _isAuthenticating;

  @override
  Future<BiometricAvailability> checkAvailability() async {
    if (_useNativeAvailabilityChannel) {
      try {
        final raw = await _androidGuardChannel.invokeMapMethod<String, dynamic>(
          'checkBiometricAvailability',
        );
        if (raw != null) {
          final hasStrong = raw['hasStrong'] == true;
          final hasWeak = raw['hasWeak'] == true;
          final hasFace = raw['hasFace'] == true;
          final hasFingerprint = raw['hasFingerprint'] == true;
          final hasEnrolled = raw['hasEnrolled'] == true;
          final hasDeviceCredential = raw['hasDeviceCredential'] == true;
          final isDeviceSupported =
              raw['isDeviceSupported'] == true ||
              hasEnrolled ||
              hasDeviceCredential;
          final statusCode = raw['statusCode'] as String?;
          final biometrics = <BiometricType>[
            if (hasFace) BiometricType.face,
            if (hasFingerprint) BiometricType.fingerprint,
            if (!hasFace && !hasFingerprint && hasStrong) BiometricType.strong,
            if (!hasFace && !hasFingerprint && hasWeak) BiometricType.weak,
            if (hasEnrolled &&
                !hasFace &&
                !hasFingerprint &&
                !hasStrong &&
                !hasWeak)
              BiometricType.fingerprint,
          ];
          final mappedStatus = _mapNativeStatusCode(statusCode);
          return BiometricAvailability(
            canCheckBiometrics: raw['canCheckBiometrics'] == true,
            isDeviceSupported: isDeviceSupported,
            availableBiometrics: List<BiometricType>.unmodifiable(biometrics),
            unavailableReason:
                mappedStatus == BiometricFailureReason.authenticationFailed
                ? null
                : mappedStatus,
          );
        }
      } on MissingPluginException {
        // Fall back to local_auth below when native channel is unavailable.
      } catch (e, stack) {
        Logger.exception('Native checkBiometricAvailability failed', e, stack);
      }
    }

    try {
      final canCheck = await _localAuth.canCheckBiometrics;
      final isSupported = await _localAuth.isDeviceSupported();
      List<BiometricType> available = const <BiometricType>[];
      try {
        available = await _localAuth.getAvailableBiometrics();
      } on LocalAuthException catch (e) {
        Logger.info(
          'BiometricAuthService.getAvailableBiometrics exception: ${e.code.name}',
        );
      } on PlatformException catch (e) {
        Logger.info(
          'BiometricAuthService.getAvailableBiometrics platform exception: ${e.code}',
        );
      } on MissingPluginException {
        return BiometricAvailability.unavailable;
      }

      return BiometricAvailability(
        canCheckBiometrics: canCheck,
        isDeviceSupported: isSupported,
        availableBiometrics: List<BiometricType>.unmodifiable(available),
      );
    } on LocalAuthException catch (e) {
      Logger.info(
        'BiometricAuthService.checkAvailability exception: ${e.code.name}',
      );
      return BiometricAvailability.unavailable;
    } on MissingPluginException {
      return BiometricAvailability.unavailable;
    } catch (e, stack) {
      Logger.exception(
        'BiometricAuthService.checkAvailability failed',
        e,
        stack,
      );
      return BiometricAvailability.unavailable;
    }
  }

  @override
  Future<BiometricAuthOutcome> authenticate({
    required BiometricPromptStrings strings,
    bool biometricOnly = false,
    bool sensitiveTransaction = true,
    bool persistAcrossBackgrounding = true,
    int? maxFailedTouches,
  }) async {
    if (_isAuthenticating) {
      return const BiometricAuthOutcome.failure(
        BiometricFailureReason.authInProgress,
        errorMessage: 'An authentication prompt is already in progress.',
      );
    }

    _isAuthenticating = true;
    try {
      final reason = strings.localizedReason.trim().isEmpty
          ? 'Verify your identity to continue'
          : strings.localizedReason.trim();

      if (_useAndroidGuard) {
        try {
          final raw = await _androidGuardChannel
              .invokeMapMethod<String, dynamic>('authenticateBiometric', {
                'reason': reason,
                'signInTitle': strings.signInTitle,
                'signInHint': strings.signInHint,
                'cancelButton': strings.cancelButton,
                'biometricOnly': biometricOnly,
                'sensitiveTransaction': sensitiveTransaction,
                'maxFailedTouches': maxFailedTouches ?? 4,
              });
          if (raw != null) {
            return _mapNativeAuthenticateResult(raw);
          }
        } on MissingPluginException {
          // Fall back to local_auth below when native channel is unavailable.
        }
      }

      // On iOS, backgrounding during an active Face ID / Passcode prompt
      // cancels with LAError.systemCancel; align with Android by not keeping
      // the prompt suspended indefinitely across background transitions.
      final effectivePersistAcrossBackgrounding = _useIosGuard
          ? false
          : persistAcrossBackgrounding;

      final didAuthenticate = await _localAuth.authenticate(
        localizedReason: reason,
        biometricOnly: biometricOnly,
        sensitiveTransaction: sensitiveTransaction,
        persistAcrossBackgrounding: effectivePersistAcrossBackgrounding,
        authMessages: <AuthMessages>[
          AndroidAuthMessages(
            signInTitle: strings.signInTitle,
            signInHint: strings.signInHint,
            cancelButton: strings.cancelButton,
          ),
          IOSAuthMessages(
            cancelButton: strings.cancelButton,
            localizedFallbackTitle: strings.localizedFallbackTitle,
          ),
        ],
      );
      if (didAuthenticate) {
        return const BiometricAuthOutcome.success();
      }
      return const BiometricAuthOutcome.failure(
        BiometricFailureReason.authenticationFailed,
        errorMessage: 'Authentication did not succeed.',
      );
    } on LocalAuthException catch (e) {
      return BiometricAuthOutcome.failure(
        mapLocalAuthExceptionCode(e.code),
        errorMessage: e.description,
      );
    } on MissingPluginException {
      return const BiometricAuthOutcome.failure(
        BiometricFailureReason.noBiometricHardware,
        errorMessage:
            'Biometric authentication is unavailable on this platform.',
      );
    } on PlatformException catch (e) {
      Logger.warning('Biometric PlatformException: ${e.code}');
      return BiometricAuthOutcome.failure(
        BiometricFailureReason.deviceError,
        errorMessage: e.message,
      );
    } catch (e, stack) {
      Logger.exception('Biometric authenticate unexpected failure', e, stack);
      return BiometricAuthOutcome.failure(
        BiometricFailureReason.unknownError,
        errorMessage: e.toString(),
      );
    } finally {
      _isAuthenticating = false;
    }
  }

  @override
  Future<bool> stopAuthentication() async {
    if (_useAndroidGuard) {
      try {
        final stopped = await _androidGuardChannel.invokeMethod<bool>(
          'stopAuthentication',
        );
        return stopped == true;
      } on MissingPluginException {
        // Fall back to local_auth below.
      } catch (_) {
        return false;
      }
    }
    try {
      return await _localAuth.stopAuthentication();
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  static BiometricFailureReason _mapNativeStatusCode(String? statusCode) {
    switch (statusCode) {
      case 'success':
      case 'deviceCredentialOnly':
        return BiometricFailureReason.authenticationFailed;
      case 'noBiometricsEnrolled':
        return BiometricFailureReason.noBiometricsEnrolled;
      case 'noBiometricHardware':
        return BiometricFailureReason.noBiometricHardware;
      case 'biometricHardwareTemporarilyUnavailable':
        return BiometricFailureReason.biometricHardwareTemporarilyUnavailable;
      case 'temporaryLockout':
      case 'touchLimitReached':
        return BiometricFailureReason.temporaryLockout;
      case 'biometricLockout':
        return BiometricFailureReason.biometricLockout;
      case 'noCredentialsSet':
        return BiometricFailureReason.noCredentialsSet;
      case 'deviceError':
        return BiometricFailureReason.deviceError;
      default:
        return BiometricFailureReason.unknownError;
    }
  }

  static BiometricAuthOutcome _mapNativeAuthenticateResult(
    Map<String, dynamic> raw,
  ) {
    final code = raw['code'] as String?;
    final failedTouches = (raw['failedTouches'] as num?)?.toInt() ?? 0;
    final message = raw['message'] as String?;
    if (code == 'success') {
      return const BiometricAuthOutcome.success();
    }
    final BiometricFailureReason reason;
    switch (code) {
      case 'touchLimitReached':
      case 'temporaryLockout':
        reason = BiometricFailureReason.temporaryLockout;
        break;
      case 'biometricLockout':
        reason = BiometricFailureReason.biometricLockout;
        break;
      case 'userCanceled':
        reason = BiometricFailureReason.userCanceled;
        break;
      case 'systemCanceled':
        reason = BiometricFailureReason.systemCanceled;
        break;
      case 'timeout':
        reason = BiometricFailureReason.timeout;
        break;
      case 'authInProgress':
        reason = BiometricFailureReason.authInProgress;
        break;
      case 'noBiometricsEnrolled':
        reason = BiometricFailureReason.noBiometricsEnrolled;
        break;
      case 'noBiometricHardware':
        reason = BiometricFailureReason.noBiometricHardware;
        break;
      case 'biometricHardwareTemporarilyUnavailable':
        reason = BiometricFailureReason.biometricHardwareTemporarilyUnavailable;
        break;
      case 'noCredentialsSet':
        reason = BiometricFailureReason.noCredentialsSet;
        break;
      case 'deviceError':
        reason = BiometricFailureReason.deviceError;
        break;
      default:
        reason = BiometricFailureReason.unknownError;
        break;
    }
    return BiometricAuthOutcome.failure(
      reason,
      errorMessage: message,
      failedAttemptsCount: failedTouches,
    );
  }

  /// Maps every `local_auth` 3.0.2 [LocalAuthExceptionCode] with an explicit
  /// fallback case for forward compatibility with future plugin releases.
  static BiometricFailureReason mapLocalAuthExceptionCode(
    LocalAuthExceptionCode code,
  ) {
    switch (code) {
      case LocalAuthExceptionCode.noBiometricHardware:
        return BiometricFailureReason.noBiometricHardware;
      case LocalAuthExceptionCode.noBiometricsEnrolled:
        return BiometricFailureReason.noBiometricsEnrolled;
      case LocalAuthExceptionCode.noCredentialsSet:
        return BiometricFailureReason.noCredentialsSet;
      case LocalAuthExceptionCode.biometricHardwareTemporarilyUnavailable:
        return BiometricFailureReason.biometricHardwareTemporarilyUnavailable;
      case LocalAuthExceptionCode.temporaryLockout:
        return BiometricFailureReason.temporaryLockout;
      case LocalAuthExceptionCode.biometricLockout:
        return BiometricFailureReason.biometricLockout;
      case LocalAuthExceptionCode.userCanceled:
        return BiometricFailureReason.userCanceled;
      case LocalAuthExceptionCode.systemCanceled:
        return BiometricFailureReason.systemCanceled;
      case LocalAuthExceptionCode.timeout:
        return BiometricFailureReason.timeout;
      case LocalAuthExceptionCode.userRequestedFallback:
        return BiometricFailureReason.userRequestedFallback;
      case LocalAuthExceptionCode.authInProgress:
        return BiometricFailureReason.authInProgress;
      case LocalAuthExceptionCode.uiUnavailable:
        return BiometricFailureReason.uiUnavailable;
      case LocalAuthExceptionCode.deviceError:
        return BiometricFailureReason.deviceError;
      case LocalAuthExceptionCode.unknownError:
        return BiometricFailureReason.unknownError;
      // ignore: unreachable_switch_default
      default:
        return BiometricFailureReason.unknownError;
    }
  }
}
