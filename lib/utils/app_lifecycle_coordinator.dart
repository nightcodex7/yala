// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/material.dart' show AppLifecycleState;

/// OS-presented foreground sheets/prompts that trigger [AppLifecycleState.inactive]
/// (or transient [AppLifecycleState.hidden]) without true backgrounding or lock.
enum TransientSystemUiKind { filePicker, localNetworkPrompt }

/// Normalized interpretation of [AppLifecycleState] transitions across screens.
enum AppLifecycleDisposition {
  transientInactive,
  trueBackgroundOrLock,
  resumed,
}

/// Coordinates lifecycle classification so transient system sheets (Face ID,
/// Files document picker, Local Network alert) are distinguished cleanly from
/// real app backgrounding or screen lock.
class AppLifecycleCoordinator {
  AppLifecycleCoordinator._();

  static final Map<TransientSystemUiKind, int> _activeCounts =
      <TransientSystemUiKind, int>{};

  static bool isKindActive(TransientSystemUiKind kind) =>
      (_activeCounts[kind] ?? 0) > 0;

  static bool get isAnyTransientUiActive =>
      _activeCounts.values.any((count) => count > 0);

  /// Runs [action] while marking [kind] active for lifecycle classification.
  static Future<T> runWithTransientUi<T>(
    TransientSystemUiKind kind,
    Future<T> Function() action,
  ) async {
    _activeCounts[kind] = (_activeCounts[kind] ?? 0) + 1;
    try {
      return await action();
    } finally {
      final next = (_activeCounts[kind] ?? 1) - 1;
      if (next <= 0) {
        _activeCounts.remove(kind);
      } else {
        _activeCounts[kind] = next;
      }
    }
  }

  /// Classifies [state] into transient inactivity, true backgrounding/lock, or resume.
  ///
  /// `paused` and `detached` are always treated as true backgrounding/lock.
  /// `inactive` (triggered by Face ID, Files picker, notification pull-down,
  /// or OS permission alerts) stays [AppLifecycleDisposition.transientInactive].
  /// `hidden` is transient only while an in-app OS sheet is tracked as active.
  static AppLifecycleDisposition classify(
    AppLifecycleState state, {
    bool isBiometricAuthenticating = false,
  }) {
    switch (state) {
      case AppLifecycleState.resumed:
        return AppLifecycleDisposition.resumed;
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        return AppLifecycleDisposition.trueBackgroundOrLock;
      case AppLifecycleState.inactive:
        return AppLifecycleDisposition.transientInactive;
      case AppLifecycleState.hidden:
        if (isBiometricAuthenticating || isAnyTransientUiActive) {
          return AppLifecycleDisposition.transientInactive;
        }
        return AppLifecycleDisposition.trueBackgroundOrLock;
    }
  }

  @visibleForTesting
  static void resetForTesting() {
    _activeCounts.clear();
  }
}
