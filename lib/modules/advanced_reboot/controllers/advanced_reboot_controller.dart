// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import '../../../main.dart';
import '../../../services/interfaces/ssh_service_interface.dart';
import '../../../services/service_factory.dart';
import '../models/reboot_capability.dart';
import '../models/reboot_state.dart';
import '../services/advanced_reboot_coordinator.dart';
import '../services/advanced_reboot_detector.dart';

/// UI state for the Advanced Reboot feature.
class AdvancedRebootState {
  final AdvancedRebootCapabilities? capabilities;
  final RebootExecutionProgress progress;
  final bool isDetecting;
  final String? detectionError;

  const AdvancedRebootState({
    this.capabilities,
    this.progress = const RebootExecutionProgress(),
    this.isDetecting = false,
    this.detectionError,
  });

  bool get hasCapabilities => capabilities != null;

  AdvancedRebootState copyWith({
    AdvancedRebootCapabilities? capabilities,
    RebootExecutionProgress? progress,
    bool? isDetecting,
    String? detectionError,
  }) {
    return AdvancedRebootState(
      capabilities: capabilities ?? this.capabilities,
      progress: progress ?? this.progress,
      isDetecting: isDetecting ?? this.isDetecting,
      detectionError: detectionError,
    );
  }
}

/// Controller managing capability detection and reboot execution lifecycle.
class AdvancedRebootController extends StateNotifier<AdvancedRebootState> {
  final Ref ref;
  final AdvancedRebootDetector detector;
  final AdvancedRebootCoordinator coordinator;
  final SshPromptCancelTrigger _detectCancelSignal = SshPromptCancelTrigger();
  int _detectEpoch = 0;

  AdvancedRebootController({
    required this.ref,
    required this.detector,
    required this.coordinator,
  }) : super(const AdvancedRebootState()) {
    detectCapabilities();
  }

  /// Triggers a fresh, read-only capability detection probe.
  Future<void> detectCapabilities() async {
    final detectEpoch = ++_detectEpoch;
    _detectCancelSignal.cancel();
    state = state.copyWith(isDetecting: true, detectionError: null);

    final appState = ref.read(appStateProvider);
    final router = appState.selectedRouter;
    final sysauth = appState.sysauth;

    if (router == null || sysauth == null) {
      state = state.copyWith(
        isDetecting: false,
        detectionError: 'No router session active or router not selected.',
      );
      return;
    }

    final scope = appState.captureSshScope(expectedRouterId: router.id);
    if (scope == null) {
      state = state.copyWith(
        isDetecting: false,
        detectionError: 'No router session active or router not selected.',
      );
      return;
    }

    bool isScopeStillValid() =>
        mounted &&
        detectEpoch == _detectEpoch &&
        appState.isSshScopeCurrent(scope);

    try {
      final caps = await detector.detect(
        routerId: router.id,
        ipAddress: router.ipAddress,
        sysauth: sysauth,
        useHttps: router.useHttps,
        sshUsername: router.username,
        sshPassword: router.password,
        routerCapabilities: appState.capabilities,
        sshConnectionProviderOverride:
            ({String? routerId, bool forceRefresh = false}) =>
                appState.resolveSshConnection(
                  expectedRouterId: routerId ?? router.id,
                  forceRefreshDiscovery: forceRefresh,
                ),
        isScopeCurrent: isScopeStillValid,
        isResolutionCurrent: appState.isSshResolutionCurrent,
        cancelSignal: _detectCancelSignal,
      );

      if (!isScopeStillValid()) return;

      state = state.copyWith(
        capabilities: caps,
        isDetecting: false,
        detectionError: caps.detectionError,
      );
    } catch (e) {
      if (!isScopeStillValid()) return;
      state = state.copyWith(isDetecting: false, detectionError: e.toString());
    }
  }

  /// Executes the requested reboot operation.
  Future<void> executeOperation(
    RebootOperationType operation, {
    String? targetSlot,
  }) async {
    final appState = ref.read(appStateProvider);
    final router = appState.selectedRouter;
    final sysauth = appState.sysauth;
    final caps = state.capabilities;

    if (router == null || sysauth == null || caps == null) {
      state = state.copyWith(
        progress: state.progress.copyWith(
          state: RebootExecutionState.failed,
          message: 'Cannot execute: active session or capabilities missing.',
          failureReason: 'Missing router session or capabilities',
        ),
      );
      return;
    }

    await coordinator.execute(
      router: router,
      sysauth: sysauth,
      operation: operation,
      capabilities: caps,
      targetSlot: targetSlot,
      sshUsername: router.username,
      sshPassword: router.password,
      sshConnectionProviderOverride:
          ({String? routerId, bool forceRefresh = false}) =>
              appState.resolveSshConnection(
                expectedRouterId: routerId ?? router.id,
                forceRefreshDiscovery: forceRefresh,
              ),
      onPostBootInvalidateOverride: (routerId) {
        appState.invalidateSshDiscovery(routerId: routerId);
      },
      postBootSessionProviderOverride: (routerId) async {
        final current = appState.selectedRouter;
        if (current == null || current.id != routerId) {
          return (sysauth: null, isCurrentScope: false);
        }
        // Re-verify LuCI session token against the post-boot router if needed.
        var token = appState.sysauth;
        if (token == null || token.isEmpty) {
          await appState.tryAutoLogin(force: true, fetchDashboard: false);
          token = appState.sysauth;
        } else if (appState.apiService != null) {
          try {
            final boardRes = await appState.apiService!.call(
              current.ipAddress,
              token,
              current.useHttps,
              object: 'system',
              method: 'board',
            );
            final valid =
                (boardRes is List && boardRes.isNotEmpty && boardRes[0] == 0) ||
                (boardRes is Map && boardRes['model'] != null);
            if (!valid) {
              await appState.tryAutoLogin(force: true, fetchDashboard: false);
              token = appState.sysauth;
            }
          } catch (_) {
            await appState.tryAutoLogin(force: true, fetchDashboard: false);
            token = appState.sysauth;
          }
        }
        final postCheckRouter = appState.selectedRouter;
        final isStillCurrent =
            postCheckRouter != null && postCheckRouter.id == routerId;
        return (sysauth: token, isCurrentScope: isStillCurrent);
      },
      onProgress: (p) {
        state = state.copyWith(progress: p);
      },
    );
  }

  /// Cancels an in-flight operation if still in pre-flight.
  void cancel() {
    _detectEpoch++;
    _detectCancelSignal.cancel();
    coordinator.cancel();
  }

  /// Resets execution progress back to idle.
  void resetProgress() {
    state = state.copyWith(progress: const RebootExecutionProgress());
  }

  @override
  void dispose() {
    _detectEpoch++;
    _detectCancelSignal.cancel();
    _detectCancelSignal.dispose();
    super.dispose();
  }
}

/// Provider for AdvancedRebootController.
final advancedRebootControllerProvider =
    StateNotifierProvider.autoDispose<
      AdvancedRebootController,
      AdvancedRebootState
    >((ref) {
      final apiService = ServiceContainer.instance.factory.createApiService();
      final sshService = ServiceContainer.instance.factory.createSshService();
      final appState = ref.read(appStateProvider);
      Future<SshResolvedConnection?> lazyProvider({
        String? routerId,
        bool forceRefresh = false,
      }) => appState.resolveSshConnection(
        expectedRouterId: routerId,
        forceRefreshDiscovery: forceRefresh,
      );
      final detector = AdvancedRebootDetector(
        apiService: apiService,
        sshService: sshService,
        sshConnectionProvider: lazyProvider,
      );
      final coordinator = AdvancedRebootCoordinator(
        apiService: apiService,
        sshService: sshService,
        detector: detector,
        sshConnectionProvider: lazyProvider,
        onPostBootInvalidate: (routerId) =>
            appState.invalidateSshDiscovery(routerId: routerId),
      );

      return AdvancedRebootController(
        ref: ref,
        detector: detector,
        coordinator: coordinator,
      );
    });
