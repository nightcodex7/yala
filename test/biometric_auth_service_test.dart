// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:local_auth_android/local_auth_android.dart';
import 'package:local_auth_darwin/local_auth_darwin.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/services/biometric_auth_service.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_biometric_auth_service.dart';
import 'package:yet_another_luci_app/services/screen_security_service.dart';

class _FakeLocalAuthentication implements LocalAuthentication {
  bool canCheckBiometricsValue = true;
  bool isDeviceSupportedValue = true;
  List<BiometricType> availableBiometricsValue = const [
    BiometricType.fingerprint,
  ];
  Future<bool> Function({
    required String localizedReason,
    required Iterable<AuthMessages> authMessages,
    required bool biometricOnly,
    required bool sensitiveTransaction,
    required bool persistAcrossBackgrounding,
  })?
  onAuthenticate;

  bool? lastPersistAcrossBackgrounding;
  bool? lastBiometricOnly;
  Iterable<AuthMessages>? lastAuthMessages;

  @override
  Future<bool> get canCheckBiometrics async => canCheckBiometricsValue;

  @override
  Future<bool> isDeviceSupported() async => isDeviceSupportedValue;

  @override
  Future<List<BiometricType>> getAvailableBiometrics() async =>
      availableBiometricsValue;

  @override
  Future<bool> authenticate({
    required String localizedReason,
    Iterable<AuthMessages> authMessages = const <AuthMessages>[],
    bool biometricOnly = false,
    bool sensitiveTransaction = true,
    bool persistAcrossBackgrounding = true,
  }) async {
    lastPersistAcrossBackgrounding = persistAcrossBackgrounding;
    lastBiometricOnly = biometricOnly;
    lastAuthMessages = authMessages;
    final handler = onAuthenticate;
    if (handler != null) {
      return handler(
        localizedReason: localizedReason,
        authMessages: authMessages,
        biometricOnly: biometricOnly,
        sensitiveTransaction: sensitiveTransaction,
        persistAcrossBackgrounding: persistAcrossBackgrounding,
      );
    }
    return true;
  }

  @override
  Future<bool> stopAuthentication() async => true;
}

void main() {
  const promptStrings = BiometricPromptStrings(
    localizedReason: 'Verify identity',
    signInTitle: 'YALA Security',
    signInHint: 'Use biometrics',
    cancelButton: 'Cancel',
    localizedFallbackTitle: 'Use Password',
  );

  group('RealBiometricAuthService & LocalAuthExceptionCode Matrix', () {
    test(
      'maps every local_auth 3.0.2 LocalAuthExceptionCode deterministically',
      () async {
        final expectedMappings =
            <LocalAuthExceptionCode, BiometricFailureReason>{
              LocalAuthExceptionCode.noBiometricHardware:
                  BiometricFailureReason.noBiometricHardware,
              LocalAuthExceptionCode.noBiometricsEnrolled:
                  BiometricFailureReason.noBiometricsEnrolled,
              LocalAuthExceptionCode.noCredentialsSet:
                  BiometricFailureReason.noCredentialsSet,
              LocalAuthExceptionCode.biometricHardwareTemporarilyUnavailable:
                  BiometricFailureReason
                      .biometricHardwareTemporarilyUnavailable,
              LocalAuthExceptionCode.temporaryLockout:
                  BiometricFailureReason.temporaryLockout,
              LocalAuthExceptionCode.biometricLockout:
                  BiometricFailureReason.biometricLockout,
              LocalAuthExceptionCode.userCanceled:
                  BiometricFailureReason.userCanceled,
              LocalAuthExceptionCode.systemCanceled:
                  BiometricFailureReason.systemCanceled,
              LocalAuthExceptionCode.timeout: BiometricFailureReason.timeout,
              LocalAuthExceptionCode.userRequestedFallback:
                  BiometricFailureReason.userRequestedFallback,
              LocalAuthExceptionCode.authInProgress:
                  BiometricFailureReason.authInProgress,
              LocalAuthExceptionCode.uiUnavailable:
                  BiometricFailureReason.uiUnavailable,
              LocalAuthExceptionCode.deviceError:
                  BiometricFailureReason.deviceError,
              LocalAuthExceptionCode.unknownError:
                  BiometricFailureReason.unknownError,
            };

        expect(
          expectedMappings.keys.toSet(),
          equals(LocalAuthExceptionCode.values.toSet()),
        );

        for (final entry in expectedMappings.entries) {
          final fakeAuth = _FakeLocalAuthentication()
            ..onAuthenticate =
                ({
                  required localizedReason,
                  required authMessages,
                  required biometricOnly,
                  required sensitiveTransaction,
                  required persistAcrossBackgrounding,
                }) async {
                  throw LocalAuthException(
                    code: entry.key,
                    description: 'mock ${entry.key.name}',
                  );
                };

          final service = RealBiometricAuthService(localAuth: fakeAuth);
          final outcome = await service.authenticate(strings: promptStrings);

          expect(outcome.authenticated, isFalse);
          expect(outcome.failureReason, equals(entry.value));
          expect(
            RealBiometricAuthService.mapLocalAuthExceptionCode(entry.key),
            equals(entry.value),
          );
        }
      },
    );

    test(
      'passes persistAcrossBackgrounding and Android/iOS platform messages',
      () async {
        final fakeAuth = _FakeLocalAuthentication();
        final service = RealBiometricAuthService(localAuth: fakeAuth);

        final outcome = await service.authenticate(
          strings: promptStrings,
          biometricOnly: true,
        );

        expect(outcome.authenticated, isTrue);
        expect(fakeAuth.lastPersistAcrossBackgrounding, isTrue);
        expect(fakeAuth.lastBiometricOnly, isTrue);
        expect(fakeAuth.lastAuthMessages, isNotNull);
        expect(
          fakeAuth.lastAuthMessages!.whereType<AndroidAuthMessages>(),
          hasLength(1),
        );
        expect(
          fakeAuth.lastAuthMessages!.whereType<IOSAuthMessages>(),
          hasLength(1),
        );
      },
    );

    test(
      'defaults biometricOnly to false for OS credential fallback and honors explicit biometricOnly',
      () async {
        final fakeAuth = _FakeLocalAuthentication();
        final service = RealBiometricAuthService(localAuth: fakeAuth);

        final defaultOutcome = await service.authenticate(
          strings: promptStrings,
        );
        expect(defaultOutcome.authenticated, isTrue);
        expect(fakeAuth.lastBiometricOnly, isFalse);

        final fallbackOutcome = await service.authenticate(
          strings: promptStrings,
          biometricOnly: false,
        );
        expect(fallbackOutcome.authenticated, isTrue);
        expect(fakeAuth.lastBiometricOnly, isFalse);

        final strictOutcome = await service.authenticate(
          strings: promptStrings,
          biometricOnly: true,
        );
        expect(strictOutcome.authenticated, isTrue);
        expect(fakeAuth.lastBiometricOnly, isTrue);
      },
    );

    test(
      'rejects duplicate prompt while authentication is in progress',
      () async {
        final completer = Completer<bool>();
        final fakeAuth = _FakeLocalAuthentication()
          ..onAuthenticate =
              ({
                required localizedReason,
                required authMessages,
                required biometricOnly,
                required sensitiveTransaction,
                required persistAcrossBackgrounding,
              }) => completer.future;

        final service = RealBiometricAuthService(localAuth: fakeAuth);

        final firstFuture = service.authenticate(strings: promptStrings);
        expect(service.isAuthenticating, isTrue);

        final secondOutcome = await service.authenticate(
          strings: promptStrings,
        );
        expect(secondOutcome.authenticated, isFalse);
        expect(
          secondOutcome.failureReason,
          equals(BiometricFailureReason.authInProgress),
        );

        completer.complete(true);
        final firstOutcome = await firstFuture;
        expect(firstOutcome.authenticated, isTrue);
        expect(service.isAuthenticating, isFalse);
      },
    );
  });

  group('BiometricAvailability & BiometricPreferences', () {
    test(
      'canAuthenticate distinguishes strict biometric vs device credential',
      () {
        const enrolled = BiometricAvailability(
          canCheckBiometrics: true,
          isDeviceSupported: true,
          availableBiometrics: [BiometricType.weak],
        );
        expect(enrolled.hasEnrolledBiometrics, isTrue);
        expect(enrolled.canAuthenticate(biometricOnly: true), isTrue);
        expect(enrolled.canAuthenticate(biometricOnly: false), isTrue);

        const pinOnly = BiometricAvailability(
          canCheckBiometrics: true,
          isDeviceSupported: true,
          availableBiometrics: [],
        );
        expect(pinOnly.hasEnrolledBiometrics, isFalse);
        expect(pinOnly.canAuthenticate(biometricOnly: true), isFalse);
        expect(pinOnly.canAuthenticate(biometricOnly: false), isTrue);

        expect(
          BiometricAvailability.unavailable.canAuthenticate(
            biometricOnly: false,
          ),
          isFalse,
        );
      },
    );

    test(
      'BiometricPreferences serializes and enforces strict biometric mode',
      () {
        const defaults = BiometricPreferences();
        expect(defaults.anyEnabled, isFalse);
        expect(defaults.requireForPackageChanges, isFalse);
        expect(defaults.requireForFirmwareUpgrade, isFalse);
        expect(defaults.requireForFactoryReset, isFalse);
        expect(defaults.requireForSsh, isFalse);
        expect(defaults.preventScreenshots, isFalse);
        expect(defaults.protectsLoginScreenSavedCredentials, isFalse);
        expect(defaults.allowDeviceCredentialsFallback, isTrue);
        expect(defaults.isStrictBiometricOnly, isFalse);
        expect(defaults.autoPromptOnLaunch, isTrue);

        final enabled = defaults.copyWith(
          requireForProfileLogin: true,
          requireForRouterPasswords: true,
          requireForPackageChanges: true,
          requireForFirmwareUpgrade: true,
          requireForFactoryReset: true,
          requireForSsh: true,
          preventScreenshots: true,
          allowDeviceCredentialsFallback: true,
        );
        expect(enabled.anyEnabled, isTrue);
        expect(enabled.requireForPackageChanges, isTrue);
        expect(enabled.requireForFirmwareUpgrade, isTrue);
        expect(enabled.requireForFactoryReset, isTrue);
        expect(enabled.requireForSsh, isTrue);
        expect(enabled.preventScreenshots, isTrue);
        expect(enabled.allowDeviceCredentialsFallback, isTrue);
        expect(enabled.isStrictBiometricOnly, isFalse);

        final decoded = BiometricPreferences.fromJson({
          ...enabled.toJson(),
          'allowDeviceCredentialsFallback': false,
          'autoPromptOnLaunch': false,
        });
        expect(decoded, equals(enabled));
        expect(decoded.requireForPackageChanges, isTrue);
        expect(decoded.requireForFirmwareUpgrade, isTrue);
        expect(decoded.requireForFactoryReset, isTrue);
        expect(decoded.requireForSsh, isTrue);
        expect(decoded.preventScreenshots, isTrue);
        expect(decoded.protectsLoginScreenSavedCredentials, isTrue);
        expect(decoded.allowDeviceCredentialsFallback, isTrue);
        expect(decoded.isStrictBiometricOnly, isFalse);
        expect(decoded.autoPromptOnLaunch, isTrue);

        final allOps = defaults.withAllProtections(true);
        expect(allOps.requireForPackageChanges, isTrue);
        expect(allOps.requireForFirmwareUpgrade, isTrue);
        expect(allOps.requireForFactoryReset, isTrue);
        expect(allOps.requireForSsh, isTrue);
        expect(allOps.withAllProtections(false).anyEnabled, isFalse);

        // Optional FLAG_SECURE setting is independent of biometric quick toggle
        final onlyFlagSecure = defaults.copyWith(preventScreenshots: true);
        expect(onlyFlagSecure.anyEnabled, isFalse);
        expect(
          onlyFlagSecure.withAllProtections(true).preventScreenshots,
          isTrue,
        );
        expect(
          onlyFlagSecure.withAllProtections(false).preventScreenshots,
          isTrue,
        );
      },
    );
  });

  group('BiometricAuthorizationGrant Single-Use & Scope Enforcement', () {
    test(
      'grant is single-use, bound to routerId, expires on TTL, and clears',
      () {
        var now = DateTime(2026, 1, 1, 12, 0, 0);
        final service = MockBiometricAuthService(clock: () => now);

        service.issueScopedGrant(
          routerId: 'router_a',
          operation: BiometricScopedOperation.profileLogin,
          ttl: const Duration(seconds: 15),
        );

        // Wrong router must fail without consuming grant for router_a
        expect(
          service.consumeScopedGrant(
            routerId: 'router_b',
            operation: BiometricScopedOperation.profileLogin,
          ),
          isFalse,
        );

        // Matching router & operation consumes once
        expect(
          service.consumeScopedGrant(
            routerId: 'router_a',
            operation: BiometricScopedOperation.profileLogin,
          ),
          isTrue,
        );
        expect(
          service.consumeScopedGrant(
            routerId: 'router_a',
            operation: BiometricScopedOperation.profileLogin,
          ),
          isFalse,
        );

        // TTL expiry
        service.issueScopedGrant(
          routerId: 'router_a',
          operation: BiometricScopedOperation.profileLogin,
          ttl: const Duration(seconds: 15),
        );
        now = now.add(const Duration(seconds: 16));
        expect(
          service.consumeScopedGrant(
            routerId: 'router_a',
            operation: BiometricScopedOperation.profileLogin,
          ),
          isFalse,
        );

        // Explicit clear
        service.issueScopedGrant(
          routerId: 'router_a',
          operation: BiometricScopedOperation.profileLogin,
        );
        service.clearScopedGrants();
        expect(
          service.consumeScopedGrant(
            routerId: 'router_a',
            operation: BiometricScopedOperation.profileLogin,
          ),
          isFalse,
        );
      },
    );
  });

  group('Android Native Pre-Lockout Guard Channel', () {
    const channel = MethodChannel('com.nightcode.luci/biometric_guard');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test(
      'maps touchLimitReached, userCanceled with failedTouches, and availability statusCode',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        Map<dynamic, dynamic>? lastAuthArgs;
        final fakeAuth = _FakeLocalAuthentication();
        final service = RealBiometricAuthService(
          localAuth: fakeAuth,
          androidGuardChannel: channel,
          forceAndroidGuardForTesting: true,
        );

        var nextResponse = <String, dynamic>{
          'code': 'touchLimitReached',
          'failedTouches': 4,
          'message': 'Stopped before OS lockout',
        };

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'checkBiometricAvailability') {
                return <String, dynamic>{
                  'canCheckBiometrics': true,
                  'isDeviceSupported': true,
                  'hasStrong': false,
                  'hasWeak': false,
                  'hasEnrolled': false,
                  'statusCode': 'biometricHardwareTemporarilyUnavailable',
                };
              }
              if (call.method == 'authenticateBiometric') {
                lastAuthArgs = call.arguments as Map<dynamic, dynamic>?;
                return nextResponse;
              }
              if (call.method == 'stopAuthentication') {
                return true;
              }
              return null;
            });

        final availability = await service.checkAvailability();
        expect(
          availability.unavailableReason,
          equals(
            BiometricFailureReason.biometricHardwareTemporarilyUnavailable,
          ),
        );

        final limitOutcome = await service.authenticate(
          strings: promptStrings,
          biometricOnly: true,
        );
        expect(lastAuthArgs?['biometricOnly'], isTrue);
        expect(lastAuthArgs?['maxFailedTouches'], equals(4));
        expect(limitOutcome.authenticated, isFalse);
        expect(
          limitOutcome.failureReason,
          equals(BiometricFailureReason.temporaryLockout),
        );
        expect(limitOutcome.failedAttemptsCount, equals(4));

        nextResponse = <String, dynamic>{
          'code': 'userCanceled',
          'failedTouches': 2,
        };
        final cancelOutcome = await service.authenticate(
          strings: promptStrings,
          biometricOnly: true,
          maxFailedTouches: 4,
        );
        expect(lastAuthArgs?['maxFailedTouches'], equals(4));
        expect(
          cancelOutcome.failureReason,
          equals(BiometricFailureReason.userCanceled),
        );
        expect(cancelOutcome.failedAttemptsCount, equals(2));
      },
    );

    test(
      'maps deviceCredentialOnly availability and forwards biometricOnly: false',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        Map<dynamic, dynamic>? lastAuthArgs;
        final fakeAuth = _FakeLocalAuthentication();
        final service = RealBiometricAuthService(
          localAuth: fakeAuth,
          androidGuardChannel: channel,
          forceAndroidGuardForTesting: true,
        );

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'checkBiometricAvailability') {
                return <String, dynamic>{
                  'canCheckBiometrics': true,
                  'isDeviceSupported': true,
                  'hasDeviceCredential': true,
                  'hasStrong': false,
                  'hasWeak': false,
                  'hasEnrolled': false,
                  'statusCode': 'deviceCredentialOnly',
                };
              }
              if (call.method == 'authenticateBiometric') {
                lastAuthArgs = call.arguments as Map<dynamic, dynamic>?;
                return <String, dynamic>{'code': 'success'};
              }
              if (call.method == 'stopAuthentication') {
                return true;
              }
              return null;
            });

        final availability = await service.checkAvailability();
        expect(availability.isDeviceSupported, isTrue);
        expect(availability.hasEnrolledBiometrics, isFalse);
        expect(availability.canAuthenticate(biometricOnly: false), isTrue);
        expect(availability.canAuthenticate(biometricOnly: true), isFalse);

        final outcome = await service.authenticate(strings: promptStrings);
        expect(lastAuthArgs?['biometricOnly'], isFalse);
        expect(outcome.authenticated, isTrue);
      },
    );
  });

  group('iOS LAContext Availability & Non-Sticky Prompt Parity', () {
    const channel = MethodChannel('com.nightcode.luci/biometric_guard');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test(
      'maps iOS Face ID, permission denied with passcode, lockout, and noCredentialsSet, and uses non-sticky auth',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final fakeAuth = _FakeLocalAuthentication();
        final service = RealBiometricAuthService(
          localAuth: fakeAuth,
          androidGuardChannel: channel,
          forceIosGuardForTesting: true,
        );

        var nextAvailability = <String, dynamic>{
          'canCheckBiometrics': true,
          'isDeviceSupported': true,
          'hasFace': true,
          'hasFingerprint': false,
          'hasStrong': true,
          'hasWeak': false,
          'hasEnrolled': true,
          'hasDeviceCredential': true,
          'statusCode': 'success',
        };

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'checkBiometricAvailability') {
                return nextAvailability;
              }
              return null;
            });

        final faceReady = await service.checkAvailability();
        expect(faceReady.hasEnrolledBiometrics, isTrue);
        expect(faceReady.availableBiometrics, equals([BiometricType.face]));
        expect(faceReady.unavailableReason, isNull);

        // User denied Face ID permission ("Don't Allow") while iOS Passcode remains active.
        nextAvailability = <String, dynamic>{
          'canCheckBiometrics': true,
          'isDeviceSupported': true,
          'hasFace': false,
          'hasFingerprint': false,
          'hasStrong': false,
          'hasWeak': false,
          'hasEnrolled': false,
          'hasDeviceCredential': true,
          'statusCode': 'biometricHardwareTemporarilyUnavailable',
        };
        final permDenied = await service.checkAvailability();
        expect(permDenied.hasEnrolledBiometrics, isFalse);
        expect(permDenied.isDeviceSupported, isTrue);
        expect(permDenied.canAuthenticate(biometricOnly: false), isTrue);
        expect(
          permDenied.unavailableReason,
          equals(
            BiometricFailureReason.biometricHardwareTemporarilyUnavailable,
          ),
        );

        // User turned off iOS Passcode completely -> noCredentialsSet
        nextAvailability = <String, dynamic>{
          'canCheckBiometrics': false,
          'isDeviceSupported': false,
          'hasFace': false,
          'hasFingerprint': false,
          'hasStrong': false,
          'hasWeak': false,
          'hasEnrolled': false,
          'hasDeviceCredential': false,
          'statusCode': 'noCredentialsSet',
        };
        final noPasscode = await service.checkAvailability();
        expect(noPasscode.isDeviceSupported, isFalse);
        expect(noPasscode.canAuthenticate(biometricOnly: false), isFalse);
        expect(
          noPasscode.unavailableReason,
          equals(BiometricFailureReason.noCredentialsSet),
        );

        // authenticate on iOS delegates to local_auth with persistAcrossBackgrounding: false
        // so backgrounding cancels rather than staying wedged across background transitions.
        final authOutcome = await service.authenticate(
          strings: promptStrings,
          persistAcrossBackgrounding: true,
        );
        expect(authOutcome.authenticated, isTrue);
        expect(fakeAuth.lastPersistAcrossBackgrounding, isFalse);
        expect(fakeAuth.lastBiometricOnly, isFalse);
      },
    );
  });

  group('ScreenSecurityService FLAG_SECURE Channel', () {
    const channel = MethodChannel('com.nightcode.luci/app_security');

    tearDown(() {
      ScreenSecurityService.resetForTesting();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test(
      'invokes setFlagSecureEnabled and isFlagSecureEnabled on Android',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        ScreenSecurityService.configureForTesting(
          channel: channel,
          forceAndroid: true,
        );

        final calls = <MethodCall>[];
        var nativeSecureState = false;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call);
              if (call.method == 'setFlagSecureEnabled') {
                final args = call.arguments as Map<dynamic, dynamic>;
                nativeSecureState = args['enabled'] == true;
                return true;
              }
              if (call.method == 'isFlagSecureEnabled') {
                return nativeSecureState;
              }
              return null;
            });

        expect(await ScreenSecurityService.isFlagSecureEnabled(), isFalse);
        expect(await ScreenSecurityService.setFlagSecureEnabled(true), isTrue);
        expect(await ScreenSecurityService.isFlagSecureEnabled(), isTrue);
        expect(await ScreenSecurityService.setFlagSecureEnabled(false), isTrue);
        expect(await ScreenSecurityService.isFlagSecureEnabled(), isFalse);

        expect(
          calls.where((c) => c.method == 'setFlagSecureEnabled').map((c) {
            final args = c.arguments as Map<dynamic, dynamic>;
            return args['enabled'];
          }).toList(),
          equals([true, false]),
        );
      },
    );

    test('fails safely when native plugin is missing or non-Android', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      ScreenSecurityService.configureForTesting(
        channel: channel,
        forceAndroid: true,
      );
      expect(await ScreenSecurityService.setFlagSecureEnabled(true), isTrue);
      expect(await ScreenSecurityService.isFlagSecureEnabled(), isFalse);

      ScreenSecurityService.configureForTesting(
        channel: channel,
        forceAndroid: false,
      );
      expect(await ScreenSecurityService.setFlagSecureEnabled(true), isTrue);
      expect(await ScreenSecurityService.isFlagSecureEnabled(), isFalse);
    });

    test(
      'supports iOS protection channel for setFlagSecureEnabled and isFlagSecureEnabled',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        ScreenSecurityService.configureForTesting(
          channel: channel,
          forceIos: true,
        );

        final recordedStates = <bool>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'setFlagSecureEnabled') {
                final args = call.arguments as Map<dynamic, dynamic>;
                recordedStates.add(args['enabled'] == true);
                return true;
              }
              if (call.method == 'isFlagSecureEnabled') {
                return recordedStates.isNotEmpty && recordedStates.last;
              }
              return null;
            });

        expect(await ScreenSecurityService.isFlagSecureEnabled(), isFalse);
        expect(await ScreenSecurityService.setFlagSecureEnabled(true), isTrue);
        expect(await ScreenSecurityService.isFlagSecureEnabled(), isTrue);
        expect(recordedStates, equals([true]));

        expect(await ScreenSecurityService.setFlagSecureEnabled(false), isTrue);
        expect(await ScreenSecurityService.isFlagSecureEnabled(), isFalse);
        expect(recordedStates, equals([true, false]));
      },
    );
  });
}
