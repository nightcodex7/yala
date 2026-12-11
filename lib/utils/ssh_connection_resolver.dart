// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/utils/ssh_target_helper.dart';

/// Immutable snapshot of the authorized target context captured before any async
/// storage read, RPC discovery probe, or SSH transport attempt.
class SshConnectionScope {
  final String routerId;
  final String rawAddress;
  final String normalizedHost;
  final bool useHttps;
  final String? sysauth;
  final IApiService? apiService;
  final int generation;
  final bool isReviewerMode;
  final model.Router? router;

  const SshConnectionScope({
    required this.routerId,
    required this.rawAddress,
    required this.normalizedHost,
    required this.useHttps,
    required this.sysauth,
    required this.apiService,
    required this.generation,
    required this.isReviewerMode,
    required this.router,
  });

  String get targetKey =>
      '${useHttps ? 'https' : 'http'}://${rawAddress.trim()}|$routerId';
}

class _CachedDropbearEntry {
  final int generation;
  final int discoveryRevision;
  final String targetKey;
  final DropbearSshConfig config;

  const _CachedDropbearEntry({
    required this.generation,
    required this.discoveryRevision,
    required this.targetKey,
    required this.config,
  });
}

class _UnavailableProbeRecord {
  final int generation;
  final int discoveryRevision;
  final String targetKey;
  final DateTime failedAt;
  final String? failedSysauth;
  final DropbearSshConfig config;

  const _UnavailableProbeRecord({
    required this.generation,
    required this.discoveryRevision,
    required this.targetKey,
    required this.failedAt,
    required this.failedSysauth,
    required this.config,
  });
}

/// Centralized, scope-guarded SSH port & profile credentials resolver owned by [AppState].
///
/// Guarantees:
/// - Single lazy `uci.get dropbear` probe per session/target until login, switch,
///   logout, permission repair, or explicit manual refresh.
/// - Concurrent caller deduplication via shared in-flight futures.
/// - Strict scope/generation validation before & after every await so stale
///   results can never leak across router switches or logins.
class SshConnectionResolver {
  SshConnectionResolver({
    required SecureStorageService Function() storageRef,
    required model.Router? Function() activeRouterRef,
    required String? Function() sysauthRef,
    required IApiService? Function() apiServiceRef,
    required bool Function() reviewerModeRef,
    Duration unavailableCooldown = const Duration(seconds: 15),
    DateTime Function()? clock,
  }) : _storageRef = storageRef,
       _activeRouterRef = activeRouterRef,
       _sysauthRef = sysauthRef,
       _apiServiceRef = apiServiceRef,
       _reviewerModeRef = reviewerModeRef,
       _unavailableCooldown = unavailableCooldown,
       _clock = clock ?? DateTime.now;

  final SecureStorageService Function() _storageRef;
  final model.Router? Function() _activeRouterRef;
  final String? Function() _sysauthRef;
  final IApiService? Function() _apiServiceRef;
  final bool Function() _reviewerModeRef;
  final Duration _unavailableCooldown;
  final DateTime Function() _clock;

  int _generation = 1;
  final Map<String, int> _discoveryRevisions = {};
  final Map<String, _CachedDropbearEntry> _dropbearCache = {};
  final Map<String, _UnavailableProbeRecord> _unavailableCooldowns = {};
  final Map<String, Future<DropbearSshConfig>> _inFlightProbes = {};
  final Map<String, SshProfileMetadata> _lastKnownMetadata = {};
  final Map<String, SshPortResolution> _lastPortResolutions = {};
  final Map<String, SshPortResolution> _lastAutoPortResolutions = {};

  int get currentGeneration => _generation;

  /// Current discovery revision for [routerId] (advances on targeted invalidation).
  int discoveryRevisionFor(String routerId) =>
      _discoveryRevisions[routerId] ?? 0;

  int _advanceDiscoveryRevision(String routerId) {
    final next = discoveryRevisionFor(routerId) + 1;
    _discoveryRevisions[routerId] = next;
    return next;
  }

  /// Returns the latest non-secret metadata known for [routerId], if any.
  SshProfileMetadata? getCachedMetadata(String routerId) =>
      _lastKnownMetadata[routerId];

  /// Returns the latest port resolution known for [routerId] without triggering I/O.
  SshPortResolution? getLastPortResolution(String routerId) =>
      _lastPortResolutions[routerId];

  /// Returns the latest Auto/Dropbear port resolution for [routerId] if valid for
  /// the current session generation and discovery revision, ignoring Custom overrides.
  SshPortResolution? getLastAutoPortResolution(String routerId) {
    final res = _lastAutoPortResolutions[routerId];
    if (res == null) return null;
    if (res.source == SshPortResolutionSource.custom) return null;
    final cached = _dropbearCache[routerId];
    if (cached != null &&
        (cached.generation != _generation ||
            cached.discoveryRevision != discoveryRevisionFor(routerId))) {
      return null;
    }
    return res;
  }

  /// Advances generation and clears all session-scoped discovery caches.
  void invalidateAll() {
    _generation++;
    _discoveryRevisions.clear();
    _dropbearCache.clear();
    _unavailableCooldowns.clear();
    _inFlightProbes.clear();
    _lastPortResolutions.clear();
    _lastAutoPortResolutions.clear();
    _lastKnownMetadata.clear();
  }

  /// Invalidates discovery & metadata cache for a single [routerId] (e.g. after
  /// settings save/reset, profile edit, or permission repair) without advancing
  /// session [_generation].
  void invalidateRouter(String routerId, {bool clearMetadata = true}) {
    final nextRev = _advanceDiscoveryRevision(routerId);
    _dropbearCache.remove(routerId);
    _unavailableCooldowns.remove(routerId);
    _inFlightProbes.removeWhere(
      (key, _) =>
          key.endsWith('|$routerId') &&
          !key.startsWith('$_generation|$nextRev|'),
    );
    _lastPortResolutions.remove(routerId);
    _lastAutoPortResolutions.remove(routerId);
    if (clearMetadata) {
      _lastKnownMetadata.remove(routerId);
    }
  }

  /// Invalidates only Dropbear discovery (preserving stored profile metadata),
  /// used after permission repair or firmware/Dropbear state changes.
  void invalidateDiscoveryForRouter(String routerId) {
    invalidateRouter(routerId, clearMetadata: false);
  }

  /// Captures the active target scope synchronously before any await.
  /// If [expectedRouterId] is supplied and does not match the active router,
  /// returns `null` (a router ID alone never authorizes mismatched tokens/targets).
  SshConnectionScope? captureScope({String? expectedRouterId}) {
    final isReviewer = _reviewerModeRef();
    final router = _activeRouterRef();
    if (router == null) return null;
    if (expectedRouterId != null &&
        expectedRouterId.isNotEmpty &&
        router.id != expectedRouterId) {
      return null;
    }
    final rawIp = router.ipAddress.trim();
    if (rawIp.isEmpty) return null;
    return SshConnectionScope(
      routerId: router.id,
      rawAddress: rawIp,
      normalizedHost: SshTargetHelper.extractHost(rawIp),
      useHttps: router.useHttps,
      sysauth: _sysauthRef(),
      apiService: _apiServiceRef(),
      generation: _generation,
      isReviewerMode: isReviewer,
      router: router,
    );
  }

  /// Verifies [captured] is still the active authorized scope.
  bool isScopeCurrent(SshConnectionScope captured) {
    if (captured.generation != _generation) return false;
    final currentRouter = _activeRouterRef();
    if (currentRouter == null) return false;
    if (currentRouter.id != captured.routerId) return false;
    if (currentRouter.ipAddress.trim() != captured.rawAddress) return false;
    if (currentRouter.useHttps != captured.useHttps) return false;
    final currentApi = _apiServiceRef();
    if (captured.apiService != null &&
        !identical(captured.apiService, currentApi)) {
      return false;
    }
    if (_reviewerModeRef() != captured.isReviewerMode) return false;
    return true;
  }

  bool _isDiscoveryProbeCurrent(
    SshConnectionScope scope,
    int discoveryRevision,
  ) {
    return isScopeCurrent(scope) &&
        discoveryRevisionFor(scope.routerId) == discoveryRevision;
  }

  /// Resolves SSH port, profile metadata, and optionally a short-lived credentials
  /// snapshot for the captured or active target profile.
  Future<SshResolvedConnection> resolveConnection({
    String? expectedRouterId,
    SshConnectionScope? explicitScope,
    bool forceRefreshDiscovery = false,
    bool forceAutoDraftProbe = false,
    bool includeCredentials = true,
  }) async {
    final scope =
        explicitScope ?? captureScope(expectedRouterId: expectedRouterId);
    if (scope == null || !isScopeCurrent(scope)) {
      return SshResolvedConnection(
        routerId: expectedRouterId ?? '',
        rawAddress: '',
        normalizedHost: '',
        useHttps: false,
        generation: _generation,
        portResolution: const SshPortResolution(
          port: 22,
          source: SshPortResolutionSource.unavailable,
          isConfirmed: false,
        ),
        metadata: SshProfileMetadata.defaults(expectedRouterId ?? ''),
        errorMessage: 'No matching active router session.',
        isCancelled: true,
      );
    }

    final capturedDiscoveryRevision = discoveryRevisionFor(scope.routerId);
    final storage = _storageRef();
    final readRes = await storage.readSshProfileConfig(scope.routerId);
    if (!_isDiscoveryProbeCurrent(scope, capturedDiscoveryRevision)) {
      return _cancelledResult(scope);
    }

    if (readRes.isTemporarilyUnavailable) {
      return SshResolvedConnection(
        routerId: scope.routerId,
        rawAddress: scope.rawAddress,
        normalizedHost: scope.normalizedHost,
        useHttps: scope.useHttps,
        generation: scope.generation,
        portResolution: const SshPortResolution(
          port: 22,
          source: SshPortResolutionSource.unavailable,
          isConfirmed: false,
        ),
        metadata:
            _lastKnownMetadata[scope.routerId] ??
            SshProfileMetadata.defaults(scope.routerId),
        isStorageTemporarilyUnavailable: true,
        errorMessage:
            readRes.errorMessage ??
            'Secure storage is temporarily unavailable. Unlock your device and try again.',
      );
    }

    final metadata = readRes.metadataFor(scope.routerId);
    _lastKnownMetadata[scope.routerId] = metadata;

    if (readRes.isCorrupt) {
      return SshResolvedConnection(
        routerId: scope.routerId,
        rawAddress: scope.rawAddress,
        normalizedHost: scope.normalizedHost,
        useHttps: scope.useHttps,
        generation: scope.generation,
        portResolution: const SshPortResolution(
          port: 22,
          source: SshPortResolutionSource.unavailable,
          isConfirmed: false,
        ),
        metadata: metadata,
        errorMessage:
            readRes.errorMessage ??
            'Stored SSH settings are unreadable. Reset SSH settings to continue.',
      );
    }

    final cfg = readRes.config ?? SshProfileConfig.defaults(scope.routerId);
    final SshPortResolution portResolution;

    if (!forceAutoDraftProbe &&
        cfg.portMode == SshPortMode.custom &&
        cfg.customPort != null) {
      portResolution = SshPortResolution(
        port: cfg.customPort!,
        source: SshPortResolutionSource.custom,
        isConfirmed: false,
      );
      _lastPortResolutions[scope.routerId] = portResolution;
    } else {
      final resolvedAuto = await _resolveAutoPort(
        scope,
        discoveryRevision: capturedDiscoveryRevision,
        forceRefresh: forceRefreshDiscovery,
      );
      if (resolvedAuto == null ||
          !_isDiscoveryProbeCurrent(scope, capturedDiscoveryRevision)) {
        return _cancelledResult(scope);
      }
      portResolution = resolvedAuto;
      if (!forceAutoDraftProbe || cfg.portMode == SshPortMode.auto) {
        _lastPortResolutions[scope.routerId] = portResolution;
      }
      if (portResolution.source != SshPortResolutionSource.preLoginDefault) {
        _lastAutoPortResolutions[scope.routerId] = portResolution;
      }
    }

    return SshResolvedConnection(
      routerId: scope.routerId,
      rawAddress: scope.rawAddress,
      normalizedHost: scope.normalizedHost,
      useHttps: scope.useHttps,
      generation: scope.generation,
      portResolution: portResolution,
      metadata: metadata,
      credentialsSnapshot: includeCredentials ? cfg : null,
    );
  }

  /// Resolves only the Dropbear auto-detection status for [scope] (reusing
  /// session cache and coalescing concurrent probes). Returns `null` if [scope]
  /// or [discoveryRevision] was invalidated before the probe finished.
  Future<SshPortResolution?> _resolveAutoPort(
    SshConnectionScope scope, {
    required int discoveryRevision,
    required bool forceRefresh,
  }) async {
    if (scope.isReviewerMode ||
        RouterService.isMockRouterId(scope.routerId) ||
        scope.apiService is MockApiService) {
      return const SshPortResolution(
        port: 22,
        source: SshPortResolutionSource.mock,
        isConfirmed: true,
        dropbearConfig: DropbearSshConfig(
          port: 22,
          portSource: 'Reviewer / Mock Mode',
          configFound: true,
          isAvailable: true,
        ),
      );
    }

    final targetKey = scope.targetKey;
    final probeKey = '${scope.generation}|$discoveryRevision|$targetKey';

    // Always join an active in-flight probe for the current scope & discovery revision.
    final existingInFlight = _inFlightProbes[probeKey];
    if (existingInFlight != null) {
      final cfg = await existingInFlight;
      if (!_isDiscoveryProbeCurrent(scope, discoveryRevision)) {
        return null;
      }
      return _mapDropbearConfigToResolution(cfg);
    }

    if (!forceRefresh) {
      final cached = _dropbearCache[scope.routerId];
      if (cached != null &&
          cached.generation == scope.generation &&
          cached.discoveryRevision == discoveryRevision &&
          cached.targetKey == targetKey) {
        return _mapDropbearConfigToResolution(cached.config);
      }
    } else {
      _dropbearCache.remove(scope.routerId);
      _unavailableCooldowns.remove(scope.routerId);
    }

    final sysauth = scope.sysauth;
    final api = scope.apiService;
    if (api == null || sysauth == null || sysauth.isEmpty) {
      // Pre-login / no RPC token: offer port 22 as unconfirmed fallback without caching.
      return const SshPortResolution(
        port: 22,
        source: SshPortResolutionSource.preLoginDefault,
        isConfirmed: false,
      );
    }

    // Honor short cooldown on repeated unavailable failures unless token changed
    // (same-target auth renewal) or caller explicitly forced refresh.
    if (!forceRefresh) {
      final cooldown = _unavailableCooldowns[scope.routerId];
      if (cooldown != null &&
          cooldown.generation == scope.generation &&
          cooldown.discoveryRevision == discoveryRevision &&
          cooldown.targetKey == targetKey &&
          cooldown.failedSysauth == sysauth &&
          _clock().difference(cooldown.failedAt) < _unavailableCooldown) {
        return _mapDropbearConfigToResolution(cooldown.config);
      }
    }

    final probeFuture = _runDropbearProbe(scope);
    _inFlightProbes[probeKey] = probeFuture;
    try {
      final cfg = await probeFuture;
      if (!_isDiscoveryProbeCurrent(scope, discoveryRevision)) {
        return null;
      }
      if (cfg.isAvailable) {
        _dropbearCache[scope.routerId] = _CachedDropbearEntry(
          generation: scope.generation,
          discoveryRevision: discoveryRevision,
          targetKey: targetKey,
          config: cfg,
        );
        _unavailableCooldowns.remove(scope.routerId);
      } else {
        _unavailableCooldowns[scope.routerId] = _UnavailableProbeRecord(
          generation: scope.generation,
          discoveryRevision: discoveryRevision,
          targetKey: targetKey,
          failedAt: _clock(),
          failedSysauth: sysauth,
          config: cfg,
        );
      }
      return _mapDropbearConfigToResolution(cfg);
    } finally {
      _inFlightProbes.removeWhere(
        (key, existing) => key == probeKey && identical(existing, probeFuture),
      );
    }
  }

  Future<DropbearSshConfig> _runDropbearProbe(SshConnectionScope scope) async {
    try {
      final res = await scope.apiService!
          .call(
            scope.rawAddress,
            scope.sysauth!,
            scope.useHttps,
            object: 'uci',
            method: 'get',
            params: const {'config': 'dropbear'},
          )
          .timeout(const Duration(seconds: 4));
      return SshTargetHelper.inspectDropbearConfig(res);
    } catch (_) {
      return const DropbearSshConfig(
        port: 22,
        portSource: 'Standard default port (22)',
        configFound: false,
        isAvailable: false,
      );
    }
  }

  /// Seeds the session Dropbear cache externally (e.g. from Account & Access
  /// explicit diagnostic inspection) when [scope] and optional [expectedDiscoveryRevision]
  /// are still current.
  void seedDropbearFromDiagnostic(
    SshConnectionScope scope,
    DropbearSshConfig cfg, {
    int? expectedDiscoveryRevision,
  }) {
    if (!isScopeCurrent(scope)) return;
    final currentRevision = discoveryRevisionFor(scope.routerId);
    if (expectedDiscoveryRevision != null &&
        expectedDiscoveryRevision != currentRevision) {
      return;
    }
    if (cfg.isAvailable) {
      _dropbearCache[scope.routerId] = _CachedDropbearEntry(
        generation: scope.generation,
        discoveryRevision: currentRevision,
        targetKey: scope.targetKey,
        config: cfg,
      );
      _unavailableCooldowns.remove(scope.routerId);
      _lastAutoPortResolutions[scope.routerId] = _mapDropbearConfigToResolution(
        cfg,
      );
    }
  }

  static SshPortResolution _mapDropbearConfigToResolution(
    DropbearSshConfig cfg,
  ) {
    if (!cfg.isAvailable) {
      return SshPortResolution(
        port: 22,
        source: SshPortResolutionSource.unavailable,
        isConfirmed: false,
        dropbearConfig: cfg,
      );
    }
    if (cfg.isExplicitlyDisabled) {
      return SshPortResolution(
        port: 22,
        source: SshPortResolutionSource.explicitlyDisabled,
        isConfirmed: false,
        dropbearConfig: cfg,
      );
    }
    if (cfg.isConfirmedAbsent) {
      return SshPortResolution(
        port: 22,
        source: SshPortResolutionSource.confirmedAbsent,
        isConfirmed: true,
        dropbearConfig: cfg,
      );
    }
    return SshPortResolution(
      port: cfg.port,
      source: SshPortResolutionSource.detected,
      isConfirmed: false,
      dropbearConfig: cfg,
    );
  }

  SshResolvedConnection _cancelledResult(SshConnectionScope scope) {
    return SshResolvedConnection(
      routerId: scope.routerId,
      rawAddress: scope.rawAddress,
      normalizedHost: scope.normalizedHost,
      useHttps: scope.useHttps,
      generation: scope.generation,
      portResolution: const SshPortResolution(
        port: 22,
        source: SshPortResolutionSource.unavailable,
        isConfirmed: false,
      ),
      metadata: SshProfileMetadata.defaults(scope.routerId),
      isCancelled: true,
    );
  }

  @visibleForTesting
  int get cacheCountForTesting => _dropbearCache.length;

  @visibleForTesting
  int get inFlightProbeCountForTesting => _inFlightProbes.length;
}
