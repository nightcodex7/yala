// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:local_auth/local_auth.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';

/// Deterministic mock implementation of [IBiometricAuthService] for Reviewer Mode
/// and automated unit/widget testing.
class MockBiometricAuthService
    with BiometricScopedGrantMixin
    implements IBiometricAuthService {
  MockBiometricAuthService({
    BiometricAvailability? availability,
    BiometricAuthOutcome? nextOutcome,
    DateTime Function()? clock,
  }) : _availability =
           availability ??
           const BiometricAvailability(
             canCheckBiometrics: true,
             isDeviceSupported: true,
             availableBiometrics: <BiometricType>[BiometricType.fingerprint],
           ),
       _nextOutcome = nextOutcome ?? const BiometricAuthOutcome.success(),
       _clock = clock ?? DateTime.now;

  BiometricAvailability _availability;
  BiometricAuthOutcome _nextOutcome;
  final List<BiometricAuthOutcome> _outcomeQueue = [];
  final DateTime Function() _clock;

  bool _isAuthenticating = false;
  Completer<BiometricAuthOutcome>? _pendingCompleter;
  int authenticateCalls = 0;
  bool? lastBiometricOnly;
  int? lastMaxFailedTouches;
  bool? lastPersistAcrossBackgrounding;
  bool? lastSensitiveTransaction;
  BiometricPromptStrings? lastStrings;

  void setAvailability(BiometricAvailability availability) {
    _availability = availability;
  }

  void setNextOutcome(BiometricAuthOutcome outcome) {
    _nextOutcome = outcome;
  }

  void enqueueOutcomes(Iterable<BiometricAuthOutcome> outcomes) {
    _outcomeQueue.addAll(outcomes);
  }

  /// Holds the next `authenticate()` call open until [completePending] is called,
  /// enabling tests for concurrent call guards and lifecycle transitions.
  Completer<BiometricAuthOutcome> holdNextAuthentication() {
    final completer = Completer<BiometricAuthOutcome>();
    _pendingCompleter = completer;
    return completer;
  }

  @override
  DateTime currentTimestamp() => _clock();

  @override
  bool get isAuthenticating => _isAuthenticating;

  @override
  Future<BiometricAvailability> checkAvailability() async => _availability;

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
      );
    }

    authenticateCalls++;
    lastBiometricOnly = biometricOnly;
    lastSensitiveTransaction = sensitiveTransaction;
    lastPersistAcrossBackgrounding = persistAcrossBackgrounding;
    lastMaxFailedTouches = maxFailedTouches;
    lastStrings = strings;

    _isAuthenticating = true;
    try {
      final pending = _pendingCompleter;
      if (pending != null) {
        _pendingCompleter = null;
        return await pending.future;
      }
      if (_outcomeQueue.isNotEmpty) {
        return _outcomeQueue.removeAt(0);
      }
      return _nextOutcome;
    } finally {
      _isAuthenticating = false;
    }
  }

  @override
  Future<bool> stopAuthentication() async {
    final pending = _pendingCompleter;
    if (pending != null && !pending.isCompleted) {
      pending.complete(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );
    }
    return true;
  }
}
