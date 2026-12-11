// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:yet_another_luci_app/modules/vpn_connectivity/models/vpn_info.dart';
import 'package:yet_another_luci_app/models/dashboard_preferences.dart';
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/modules/storage_monitoring/models/storage_info.dart';
import 'package:yet_another_luci_app/modules/system_monitoring/models/router_temperature.dart';
import 'package:yet_another_luci_app/modules/system_monitoring/models/system_metrics.dart'
    show ProcStatSample, SystemMetrics;
import 'package:yet_another_luci_app/services/api_service.dart'
    show RealApiService, RpcBatchItem;
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/state/controllers/throughput_controller.dart';
import 'package:yet_another_luci_app/utils/logger.dart';
import 'package:yet_another_luci_app/utils/ssh_target_helper.dart';

/// Enum matching AppState connection status for reporting connection failures.
enum DashboardConnectionStatus { connected, reconnecting, disconnected }

/// Immutable scope key binding Dashboard SSH fallback execution & cache
/// results to one active router, session generation, and SSH settings revision.
class DashboardSshFallbackScope {
  final String routerId;
  final String targetIp;
  final int sessionEpoch;
  final int sshGeneration;
  final int sshConfigRevision;
  final int discoveryRevision;
  final int storageEpoch;

  const DashboardSshFallbackScope({
    required this.routerId,
    required this.targetIp,
    required this.sessionEpoch,
    required this.sshGeneration,
    required this.sshConfigRevision,
    required this.discoveryRevision,
    required this.storageEpoch,
  });

  String get scopeKey =>
      '$routerId|$targetIp|$sessionEpoch|$sshGeneration|$sshConfigRevision|$discoveryRevision|$storageEpoch';

  @override
  bool operator ==(Object other) =>
      other is DashboardSshFallbackScope &&
      other.routerId == routerId &&
      other.targetIp == targetIp &&
      other.sessionEpoch == sessionEpoch &&
      other.sshGeneration == sshGeneration &&
      other.sshConfigRevision == sshConfigRevision &&
      other.discoveryRevision == discoveryRevision &&
      other.storageEpoch == storageEpoch;

  @override
  int get hashCode => Object.hash(
    routerId,
    targetIp,
    sessionEpoch,
    sshGeneration,
    sshConfigRevision,
    discoveryRevision,
    storageEpoch,
  );
}

/// Encapsulates central dashboard data aggregation, capability probing/caching,
/// router hardware capabilities detection, and multi-RPC parallel fetching.
///
/// Extracted from [AppState] to enforce single-responsibility.
class DashboardController {
  DashboardController({
    required IApiService? Function() apiServiceRef,
    required IAuthService? Function() authServiceRef,
    ISshService? Function()? sshServiceRef,
    required RouterService? Function() routerServiceRef,
    required SecureStorageService Function() secureStorageServiceRef,
    required ThroughputController? Function() throughputControllerRef,
    required DashboardPreferences Function() dashboardPreferencesRef,
    required bool Function() reviewerModeRef,
    required Future<bool> Function({bool force, bool fetchDashboard})
    tryAutoLogin,
    required Future<void> Function() fetchPublicIps,
    required void Function(String v4, String v6) setPublicIps,
    DashboardConnectionStatus Function()? connectionStatusRef,
    required void Function(DashboardConnectionStatus status)
    setConnectionStatus,
    required void Function() startThroughputTimer,
    required Map<String, dynamic> Function(Map<String, dynamic> rawDhcpData)
    processDhcpLeases,
    required VoidCallback notifyListeners,
    Future<SshResolvedConnection?> Function({
      String? routerId,
      bool forceRefresh,
    })?
    resolveSshConnection,
    bool Function(String routerId, int generation)? isSshResolutionCurrent,
    DashboardSshFallbackScope? Function()? sshFallbackScopeRef,
  }) : _apiServiceRef = apiServiceRef,
       _authServiceRef = authServiceRef,
       _sshServiceRef = sshServiceRef,
       _routerServiceRef = routerServiceRef,
       _secureStorageServiceRef = secureStorageServiceRef,
       _throughputControllerRef = throughputControllerRef,
       _dashboardPreferencesRef = dashboardPreferencesRef,
       _reviewerModeRef = reviewerModeRef,
       _tryAutoLogin = tryAutoLogin,
       _fetchPublicIps = fetchPublicIps,
       _setPublicIps = setPublicIps,
       _connectionStatusRef = connectionStatusRef,
       _setConnectionStatus = setConnectionStatus,
       _startThroughputTimer = startThroughputTimer,
       _processDhcpLeases = processDhcpLeases,
       _notifyListeners = notifyListeners,
       _resolveSshConnection = resolveSshConnection,
       _isSshResolutionCurrent = isSshResolutionCurrent,
       _sshFallbackScopeRef = sshFallbackScopeRef;

  final IApiService? Function() _apiServiceRef;
  final IAuthService? Function() _authServiceRef;
  final ISshService? Function()? _sshServiceRef;
  final RouterService? Function() _routerServiceRef;
  final SecureStorageService Function() _secureStorageServiceRef;
  final ThroughputController? Function() _throughputControllerRef;
  final DashboardPreferences Function() _dashboardPreferencesRef;
  final bool Function() _reviewerModeRef;
  // ignore: unused_field
  final Future<bool> Function({bool force, bool fetchDashboard}) _tryAutoLogin;
  final Future<void> Function() _fetchPublicIps;
  final void Function(String v4, String v6) _setPublicIps;
  final DashboardConnectionStatus Function()? _connectionStatusRef;
  final void Function(DashboardConnectionStatus status) _setConnectionStatus;
  final Future<SshResolvedConnection?> Function({
    String? routerId,
    bool forceRefresh,
  })?
  _resolveSshConnection;
  final bool Function(String routerId, int generation)? _isSshResolutionCurrent;
  final DashboardSshFallbackScope? Function()? _sshFallbackScopeRef;
  DashboardConnectionStatus _currentConnectionStatus =
      DashboardConnectionStatus.connected;

  DashboardConnectionStatus get currentConnectionStatus =>
      _connectionStatusRef?.call() ?? _currentConnectionStatus;

  void _updateConnectionStatus(DashboardConnectionStatus status) {
    _currentConnectionStatus = status;
    _setConnectionStatus(status);
  }

  final void Function() _startThroughputTimer;
  final Map<String, dynamic> Function(Map<String, dynamic> rawDhcpData)
  _processDhcpLeases;
  final VoidCallback _notifyListeners;

  Map<String, dynamic>? _dashboardData;
  bool _isDashboardLoading = false;
  String? _dashboardError;
  RouterCapabilities? _capabilities;
  Future<void>? _activeFetchFuture;
  Future<RouterCapabilities>? _activeCapabilityProbeFuture;
  String? _activeCapabilityProbeRouterId;
  final Map<String, RouterCapabilities> _inMemoryProbedCapabilities = {};
  final Set<String> _routersWithAuthoritativeFileAcls = {};
  final Map<String, Set<String>> _absentOptionalUciConfigsByRouter = {};
  final Map<String, String> _winningStorageStrategyByRouter = {};
  final Map<String, String> _winningDhcpLeaseStrategyByRouter = {};
  final Set<String> _routersWithoutThermalSensors = {};
  final Map<String, ProcStatSample> _lastProcStatByRouter = {};
  final Set<String> _routersDisallowingProcStat = {};
  ({
    String routerId,
    DateTime capturedAt,
    dynamic boardRes,
    dynamic rcRes,
    dynamic serviceRes,
    dynamic uciNetworkRes,
    dynamic uciFirewallRes,
  })?
  _freshProbePrefetch;
  static const Duration _inMemoryProbeTtl = Duration(minutes: 5);
  static const Duration _freshPrefetchMaxAge = Duration(seconds: 10);
  int _fetchEpoch = 0;

  Map<String, dynamic>? get dashboardData => _dashboardData;
  bool get isDashboardLoading => _isDashboardLoading;
  String? get dashboardError => _dashboardError;
  RouterCapabilities? get capabilities => _capabilities;

  static Map<String, dynamic>? _asStringMap(dynamic value) {
    if (value is Map<String, dynamic>) {
      return Map<String, dynamic>.from(value);
    }
    if (value is Map) {
      return value.map((k, v) => MapEntry(k.toString(), v));
    }
    return null;
  }

  static Map<String, dynamic>? _normalizeInterfaceDump(dynamic value) {
    final asMap = _asStringMap(value);
    if (asMap != null) {
      return asMap;
    }
    if (value is List && value.isNotEmpty) {
      final entries = value
          .whereType<Map>()
          .map(_asStringMap)
          .whereType<Map<String, dynamic>>()
          .toList();
      if (entries.isNotEmpty) {
        return {'interface': entries};
      }
    }
    return null;
  }

  static int? _extractUbusErrorCode(dynamic result) {
    if (result is List &&
        result.isNotEmpty &&
        result[0] is int &&
        result[0] != 0) {
      return result[0] as int;
    }
    return null;
  }

  static int? _extractTotalMemoryBytes(Map<String, dynamic>? sysInfo) {
    final mem = sysInfo?['memory'];
    if (mem is! Map) return null;
    final rawTotal = mem['total'];
    if (rawTotal is int) return rawTotal;
    if (rawTotal is num) return rawTotal.toInt();
    return int.tryParse(rawTotal?.toString() ?? '');
  }

  void setDashboardDataForTesting(Map<String, dynamic>? data) {
    _dashboardData = data;
    _notifyListeners();
  }

  void setCapabilitiesForTesting(RouterCapabilities? capabilities) {
    _capabilities = capabilities;
    _notifyListeners();
  }

  void setIsDashboardLoadingForTesting(bool loading) {
    _isDashboardLoading = loading;
    _notifyListeners();
  }

  IApiService? get _apiService => _apiServiceRef();
  IAuthService? get _authService => _authServiceRef();
  ISshService? get _sshService => _sshServiceRef?.call();
  RouterService? get _routerService => _routerServiceRef();
  SecureStorageService get _secureStorageService => _secureStorageServiceRef();
  ThroughputController? get _throughputController => _throughputControllerRef();
  DashboardPreferences get _dashboardPreferences => _dashboardPreferencesRef();
  bool get _isReviewerMode => _reviewerModeRef();

  /// Resets cached dashboard state and capabilities (e.g. on logout/router change).
  void resetState() {
    _dashboardData = null;
    _capabilities = null;
    _dashboardError = null;
    _isDashboardLoading = false;
    _activeFetchFuture = null;
    _activeCapabilityProbeFuture = null;
    _activeCapabilityProbeRouterId = null;
    _freshProbePrefetch = null;
    _inMemoryProbedCapabilities.clear();
    _routersWithAuthoritativeFileAcls.clear();
    _absentOptionalUciConfigsByRouter.clear();
    _winningStorageStrategyByRouter.clear();
    _winningDhcpLeaseStrategyByRouter.clear();
    _routersWithoutThermalSensors.clear();
    _lastProcStatByRouter.clear();
    _routersDisallowingProcStat.clear();
    _sshFallbackCache.clear();
    _inFlightSshFallbacks.clear();
    _standaloneSshPortByRouter.clear();
    _fetchEpoch++;
    _updateConnectionStatus(DashboardConnectionStatus.connected);
  }

  /// Clears short-TTL SSH UCI fallback results (e.g. when SSH settings change).
  void clearSshFallbackCache() {
    _sshFallbackCache.clear();
    _inFlightSshFallbacks.clear();
    _standaloneSshPortByRouter.clear();
  }

  /// Invalidates any in-flight background dashboard fetch to prevent stale overrides.
  void invalidateInFlightFetches() {
    _fetchEpoch++;
    _activeFetchFuture = null;
  }

  /// Returns true when polling `/proc/stat` via `file.read` is permitted and needed for CPU metrics.
  bool shouldPollProcStat({
    String? routerId,
    bool forRealtimeCharting = false,
  }) {
    if (_isReviewerMode) return false;
    final targetId = routerId ?? _routerService?.selectedRouter?.id;
    if (targetId == null ||
        targetId.isEmpty ||
        _routersDisallowingProcStat.contains(targetId)) {
      return false;
    }
    final caps = _capabilities;
    if (caps == null || caps.probeFailed || !caps.canReadFile('/proc/stat')) {
      return false;
    }
    if (!forRealtimeCharting &&
        (!_dashboardPreferences.isSectionVisible('system_vitals') ||
            !_dashboardPreferences.showCpuLoad)) {
      return false;
    }
    return true;
  }

  /// Records a `file.read /proc/stat` ubus response for [routerId], enriching [sysInfoData]
  /// with exact `cpu_cores` and delta `cpu_usage` (%) when a previous sample exists.
  void recordProcStatResult(
    String? routerId,
    dynamic procStatRaw,
    Map<String, dynamic>? sysInfoData,
  ) {
    if (routerId == null || routerId.isEmpty || procStatRaw == null) return;
    final errCode = _extractUbusErrorCode(procStatRaw);
    if (errCode == 6 || errCode == 4) {
      _routersDisallowingProcStat.add(routerId);
      return;
    }
    if (procStatRaw is! List ||
        procStatRaw.length < 2 ||
        procStatRaw[0] != 0 ||
        procStatRaw[1] is! Map) {
      return;
    }
    final rawText = (procStatRaw[1] as Map)['data']?.toString();
    final current = SystemMetrics.parseProcStat(rawText);
    if (current == null) return;

    final previous = _lastProcStatByRouter[routerId];
    _lastProcStatByRouter[routerId] = current;

    if (sysInfoData == null) return;
    if (current.coreCount > 0) {
      sysInfoData['cpu_cores'] = current.coreCount;
    }
    if (previous != null) {
      final cpuPercent = SystemMetrics.computeCpuUsageFromSnapshots(
        previous: previous,
        current: current,
      );
      if (cpuPercent != null) {
        sysInfoData['cpu_usage'] = cpuPercent;
      }
    }
  }

  /// Updates system information in cached dashboard data (e.g. from throughput ticks).
  /// Only updates if boardInfo is already populated to avoid premature partial data.
  void updateSysInfo(Map<String, dynamic> sysInfoData) {
    if (_dashboardData != null && _dashboardData!.containsKey('boardInfo')) {
      final targetId = _routerService?.selectedRouter?.id;
      if (targetId != null && !sysInfoData.containsKey('cpu_cores')) {
        final knownCores = _lastProcStatByRouter[targetId]?.coreCount ?? 0;
        if (knownCores > 0) {
          sysInfoData['cpu_cores'] = knownCores;
        }
      }
      _dashboardData!['sysInfo'] = sysInfoData;
    }
  }

  /// Updates network devices in cached dashboard data (e.g. from throughput ticks).
  void updateNetworkDevices(Map<String, dynamic> networkData) {
    if (_dashboardData != null && _dashboardData!.containsKey('boardInfo')) {
      _dashboardData!['networkDevices'] = networkData;
    }
  }

  /// Clears cached absent optional UCI configs for the currently selected router
  /// (e.g., after installing or removing packages such as ddns-scripts or sqm).
  void clearOptionalUciCacheForActiveRouter() {
    final routerId = _routerService?.selectedRouter?.id;
    if (routerId != null) {
      _absentOptionalUciConfigsByRouter.remove(routerId);
    }
  }

  /// Action to re-detect capabilities for the active router
  Future<void> redetectCapabilities() async {
    final routerId = _routerService?.selectedRouter?.id;
    if (routerId != null) {
      _inMemoryProbedCapabilities.remove(routerId);
      _routersWithAuthoritativeFileAcls.remove(routerId);
      _absentOptionalUciConfigsByRouter.remove(routerId);
      _lastProcStatByRouter.remove(routerId);
      _routersDisallowingProcStat.remove(routerId);
    }
    _freshProbePrefetch = null;
    await probeRouterCapabilities(forceRefresh: true);
  }

  /// Clears in-memory and persistent 24h capability caches for [routerId] (or active router).
  Future<void> invalidateCapabilitiesCache({String? routerId}) async {
    final targetId = routerId ?? _routerService?.selectedRouter?.id;
    if (targetId == null || targetId.isEmpty) return;
    _inMemoryProbedCapabilities.remove(targetId);
    _routersWithAuthoritativeFileAcls.remove(targetId);
    _absentOptionalUciConfigsByRouter.remove(targetId);
    _winningStorageStrategyByRouter.remove(targetId);
    _winningDhcpLeaseStrategyByRouter.remove(targetId);
    _routersWithoutThermalSensors.remove(targetId);
    _lastProcStatByRouter.remove(targetId);
    _routersDisallowingProcStat.remove(targetId);
    if (_freshProbePrefetch?.routerId == targetId) {
      _freshProbePrefetch = null;
    }
    try {
      await _secureStorageService.deleteValue('router_capabilities_$targetId');
    } catch (e) {
      Logger.warning('Failed to clear cached capabilities for $targetId: $e');
    }
  }

  @visibleForTesting
  bool hasCachedCapabilitiesForTesting(String routerId) =>
      _inMemoryProbedCapabilities.containsKey(routerId);

  @visibleForTesting
  void setCachedCapabilitiesForTesting(
    String routerId,
    RouterCapabilities caps,
  ) {
    _inMemoryProbedCapabilities[routerId] = caps;
  }

  /// Migrates in-memory capability and strategy caches when a router profile's
  /// canonical ID changes (e.g., HTTP <-> HTTPS toggle), without overwriting
  /// pre-existing destination entries.
  void migrateRouterCache(String oldId, String newId) {
    if (oldId.isEmpty || newId.isEmpty || oldId == newId) return;

    void moveMapEntry<V>(Map<String, V> map) {
      final value = map.remove(oldId);
      if (value != null) {
        map.putIfAbsent(newId, () => value);
      }
    }

    void moveSetEntry(Set<String> set) {
      if (set.remove(oldId)) {
        set.add(newId);
      }
    }

    moveMapEntry(_inMemoryProbedCapabilities);
    moveMapEntry(_absentOptionalUciConfigsByRouter);
    moveMapEntry(_winningStorageStrategyByRouter);
    moveMapEntry(_winningDhcpLeaseStrategyByRouter);
    moveMapEntry(_lastProcStatByRouter);
    moveMapEntry(_standaloneSshPortByRouter);
    moveSetEntry(_routersWithAuthoritativeFileAcls);
    moveSetEntry(_routersWithoutThermalSensors);
    moveSetEntry(_routersDisallowingProcStat);

    if (_activeCapabilityProbeRouterId == oldId) {
      _activeCapabilityProbeRouterId = newId;
    }
    if (_freshProbePrefetch?.routerId == oldId) {
      _freshProbePrefetch = null;
    }
  }

  /// Returns true unless `session.access` explicitly populated file ACLs for the
  /// active router and denied [command].
  bool _canAttemptFileExec(String command) {
    final routerId = _routerService?.selectedRouter?.id;
    final caps = _capabilities;
    if (routerId == null ||
        caps == null ||
        caps.probeFailed ||
        !_routersWithAuthoritativeFileAcls.contains(routerId)) {
      return true;
    }
    return caps.canExecCommand(command);
  }

  static bool _isUciEntryNotFound(dynamic raw) =>
      raw is List && raw.isNotEmpty && raw[0] == 4;

  static bool _isUciReadableEmpty(dynamic raw) {
    if (raw is! List || raw.isEmpty || raw[0] != 0) return false;
    if (raw.length < 2 || raw[1] == null) return true;
    final payload = raw[1];
    if (payload is List) return payload.isEmpty;
    if (payload is Map) {
      if (payload.isEmpty) return true;
      final values = payload['values'];
      if (values is Map) return values.isEmpty;
      if (values is List) return values.isEmpty;
    }
    return false;
  }

  static Set<String> _extractServiceKeys(
    dynamic servicesData,
    dynamic initScriptsData,
  ) {
    final keys = <String>{};
    if (servicesData is Map) {
      for (final k in servicesData.keys) {
        keys.add(k.toString().toLowerCase());
      }
    }
    if (initScriptsData is Map) {
      for (final k in initScriptsData.keys) {
        keys.add(k.toString().toLowerCase());
      }
    }
    return keys;
  }

  /// Probe and cache actual ubus objects, methods, package manager engine, firewall backend, and network model.
  Future<RouterCapabilities> probeRouterCapabilities({
    bool forceRefresh = false,
  }) async {
    if (_isReviewerMode) {
      _capabilities = RouterCapabilities.mock();
      _notifyListeners();
      return _capabilities!;
    }

    if (_routerService?.selectedRouter == null ||
        _authService?.sysauth == null) {
      _capabilities = RouterCapabilities.conservative('unknown');
      return _capabilities!;
    }

    final routerId = _routerService!.selectedRouter!.id;
    final cacheKey = 'router_capabilities_$routerId';

    if (forceRefresh) {
      _inMemoryProbedCapabilities.remove(routerId);
      _freshProbePrefetch = null;
    } else {
      if (_activeCapabilityProbeFuture != null &&
          _activeCapabilityProbeRouterId == routerId) {
        return _activeCapabilityProbeFuture!;
      }

      try {
        final cachedJsonStr = await _secureStorageService.readValue(cacheKey);
        if (cachedJsonStr != null && cachedJsonStr.isNotEmpty) {
          final Map<String, dynamic> cachedMap = jsonDecode(cachedJsonStr);
          final cachedCaps = RouterCapabilities.fromJson(cachedMap);
          if (cachedCaps.schemaVersion >=
                  RouterCapabilities.currentSchemaVersion &&
              !cachedCaps.probeFailed &&
              cachedCaps.isRpcVerified &&
              DateTime.now().difference(cachedCaps.probedAt).inHours < 24) {
            _capabilities = cachedCaps;
            _inMemoryProbedCapabilities[routerId] = cachedCaps;
            Logger.info('Loaded router capabilities from cache for $routerId');
            _notifyListeners();
            return _capabilities!;
          }
        }
      } catch (e) {
        Logger.warning('Failed to load cached router capabilities: $e');
      }

      // Reuse short-lived session cache even for restricted-ACL routers (where
      // isRpcComplete is false because /bin/sh file.exec is disallowed) so
      // refreshes do not re-run 10+ capability probes on every request.
      final memCached = _inMemoryProbedCapabilities[routerId];
      if (memCached != null &&
          !memCached.probeFailed &&
          DateTime.now().difference(memCached.probedAt) < _inMemoryProbeTtl) {
        _capabilities = memCached;
        Logger.info(
          'Loaded session router capabilities from memory cache for $routerId',
        );
        _notifyListeners();
        return _capabilities!;
      }
    }

    late final Future<RouterCapabilities> probeFuture;
    probeFuture = _probeRouterCapabilitiesInternal(routerId, cacheKey);
    _activeCapabilityProbeFuture = probeFuture;
    _activeCapabilityProbeRouterId = routerId;
    try {
      return await probeFuture;
    } finally {
      if (identical(_activeCapabilityProbeFuture, probeFuture)) {
        _activeCapabilityProbeFuture = null;
        _activeCapabilityProbeRouterId = null;
      }
    }
  }

  Future<RouterCapabilities> _probeRouterCapabilitiesInternal(
    String routerId,
    String cacheKey,
  ) async {
    final ip = _routerService!.selectedRouter!.ipAddress;
    final String initialSysauth = _authService?.sysauth ?? '';
    String effectiveSysauth() {
      final live = _authService?.sysauth;
      return (live != null && live.isNotEmpty) ? live : initialSysauth;
    }

    if (initialSysauth.isEmpty && !_isReviewerMode) {
      return _capabilities ??
          RouterCapabilities.conservative('unauthenticated');
    }
    final useHttps = _routerService!.selectedRouter!.useHttps;

    final ubusObjects = <String>{};
    final ubusMethods = <String, List<String>>{};
    final uciPermissions = <String, List<String>>{};
    final filePermissions = <String, List<String>>{};
    final cgiIoPermissions = <String>{};
    PackageManagerEngine pkgEngine = PackageManagerEngine.opkg;
    FirewallBackend fwBackend = FirewallBackend.fw4;
    NetworkModel netModel = NetworkModel.dsa;
    String releaseVer = '';
    String board = '';
    bool probeFailed = false;
    String? probeError;
    bool anyRpcResponded = false;
    String? firstProbeError;
    Map<String, dynamic> featuresData = {};
    bool hasAdGuardHome = false;
    bool hasOdhcpd = false;
    bool hasCron = false;
    bool hasDropbear = false;
    bool hasAuthoritativeFileAcls = false;
    bool shellExecProbed = false;
    bool shellExecAllowed = false;
    bool hasYalaAclGroup = false;
    Map<String, dynamic>? probedBoardJson;
    dynamic probedRcRaw;
    dynamic probedServiceRaw;
    dynamic probedUciFirewallRaw;
    dynamic probedUciNetworkRaw;
    dynamic probedBoardRaw;

    try {
      // 1. Authoritative check: OpenWrt rpcd session.access returns exact effective permissions
      try {
        final accessRes = await _apiService!.call(
          ip,
          effectiveSysauth(),
          useHttps,
          object: 'session',
          method: 'access',
        );
        if (accessRes is List && accessRes.isNotEmpty) {
          if (accessRes[0] == 0 && accessRes.length > 1) {
            anyRpcResponded = true;
          }
        }
        if (accessRes is List && accessRes.length > 1 && accessRes[0] == 0) {
          final data = accessRes[1];
          if (data is Map) {
            final accessGroupMap = data['access-group'];
            if (accessGroupMap is Map) {
              hasYalaAclGroup = accessGroupMap.containsKey(
                'yet-another-luci-app',
              );
            }
            final ubusMap = data['ubus'];
            if (ubusMap is Map) {
              for (final entry in ubusMap.entries) {
                final objName = entry.key.toString();
                ubusObjects.add(objName);
                if (entry.value is List) {
                  ubusMethods[objName] = (entry.value as List)
                      .map((e) => e.toString())
                      .toList();
                }
              }
            }
            final uciMap = data['uci'];
            if (uciMap is Map) {
              for (final entry in uciMap.entries) {
                final configName = entry.key.toString();
                if (entry.value is List) {
                  uciPermissions[configName] = (entry.value as List)
                      .map((e) => e.toString())
                      .toList();
                }
              }
            }
            final fileMap = data['file'];
            if (fileMap is Map && fileMap.isNotEmpty) {
              hasAuthoritativeFileAcls = true;
              for (final entry in fileMap.entries) {
                final filePath = entry.key.toString();
                if (entry.value is List) {
                  filePermissions[filePath] = (entry.value as List)
                      .map((e) => e.toString())
                      .toList();
                }
              }
            }
            final cgiIoRaw = data['cgi-io'];
            if (cgiIoRaw is Map) {
              for (final key in cgiIoRaw.keys) {
                cgiIoPermissions.add(key.toString());
              }
            } else if (cgiIoRaw is List) {
              for (final item in cgiIoRaw) {
                cgiIoPermissions.add(item.toString());
              }
            }
          }
        }
      } catch (e) {
        firstProbeError ??= e.toString();
        Logger.info('session.access probe skipped or failed: $e');
      }

      // 2. Direct lightweight RPC queries for verification / fallback
      if (!ubusObjects.contains('system')) {
        try {
          final sysInfo = await _apiService!.call(
            ip,
            effectiveSysauth(),
            useHttps,
            object: 'system',
            method: 'info',
          );
          if (sysInfo is List && sysInfo.isNotEmpty) {
            anyRpcResponded = true;
          }
          if (sysInfo != null &&
              (sysInfo is! List || (sysInfo.isNotEmpty && sysInfo[0] == 0))) {
            ubusObjects.add('system');
          }
        } catch (e) {
          firstProbeError ??= e.toString();
        }
      }

      if (!ubusObjects.contains('uci')) {
        try {
          final uciRes = await _apiService!.call(
            ip,
            effectiveSysauth(),
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'system'},
          );
          if (uciRes is List && uciRes.isNotEmpty) {
            anyRpcResponded = true;
          }
          if (uciRes != null &&
              (uciRes is! List || (uciRes.isNotEmpty && uciRes[0] == 0))) {
            ubusObjects.add('uci');
            ubusMethods['uci'] = ['get', 'set', 'commit'];
          }
        } catch (e) {
          firstProbeError ??= e.toString();
        }
      }

      // File module & execution capability check.
      // When session.access did NOT return non-empty file ACLs (e.g. older rpcd or
      // partial responses that expose ubus.file=['exec'] without listing file paths),
      // always probe `/bin/sh` execution live instead of trusting ubus.file alone.
      if (hasAuthoritativeFileAcls) {
        shellExecProbed = true;
        shellExecAllowed = RouterCapabilities(
          routerId: routerId,
          ubusObjects: ubusObjects,
          ubusMethods: ubusMethods,
          filePermissions: filePermissions,
          probedAt: DateTime.now(),
        ).canExecCommand('/bin/sh');
      } else if (!ubusObjects.contains('*')) {
        if (!ubusObjects.contains('file')) {
          try {
            // Probe file.stat first with /etc/board.json (whitelisted in standard LuCI)
            final fileStatRes = await _apiService!.call(
              ip,
              effectiveSysauth(),
              useHttps,
              object: 'file',
              method: 'stat',
              params: {'path': '/etc/board.json'},
            );
            if (fileStatRes is List && fileStatRes.isNotEmpty) {
              anyRpcResponded = true;
            }
            if (fileStatRes is List &&
                fileStatRes.isNotEmpty &&
                fileStatRes[0] == 0) {
              ubusObjects.add('file');
              final fm = ubusMethods.putIfAbsent('file', () => []);
              if (!fm.contains('stat')) fm.add('stat');
              if (!fm.contains('read')) fm.add('read');
            }
          } catch (e) {
            firstProbeError ??= e.toString();
          }
        }

        // Multi-binary candidate probing for file.exec
        // Priority candidate: /bin/sh (required for speed tests and shell-backed tools)
        try {
          var fileExecSuccess = false;

          // 1. Always probe /bin/sh first when file ACLs were not authoritatively populated
          var shRes = await _apiService!.call(
            ip,
            effectiveSysauth(),
            useHttps,
            object: 'file',
            method: 'exec',
            params: {
              'command': '/bin/sh',
              'params': ['-c', 'true'],
            },
          );
          if (shRes is List && shRes.isNotEmpty) {
            anyRpcResponded = true;
          }
          if (shRes is List && shRes.isNotEmpty && shRes[0] == 0) {
            fileExecSuccess = true;
            shellExecProbed = true;
            shellExecAllowed = true;
            filePermissions['/bin/sh'] = ['exec'];
          } else {
            shRes = await _apiService!.call(
              ip,
              effectiveSysauth(),
              useHttps,
              object: 'file',
              method: 'exec',
              params: {
                'command': '/bin/sh',
                'args': ['-c', 'true'],
              },
            );
            if (shRes is List && shRes.isNotEmpty) {
              anyRpcResponded = true;
            }
            if (shRes is List && shRes.isNotEmpty && shRes[0] == 0) {
              fileExecSuccess = true;
              shellExecProbed = true;
              shellExecAllowed = true;
              filePermissions['/bin/sh'] = ['exec'];
            } else if (shRes is List && shRes.isNotEmpty) {
              shellExecProbed = true;
              shellExecAllowed = false;
            }
          }

          // 2. If /bin/sh is not permitted, test restricted binaries for individual command permissions
          if (!shellExecAllowed &&
              (!ubusObjects.contains('file') ||
                  ubusMethods['file'] == null ||
                  (!ubusMethods['file']!.contains('exec') &&
                      !ubusMethods['file']!.contains('*')))) {
            var fileRes = await _apiService!.call(
              ip,
              effectiveSysauth(),
              useHttps,
              object: 'file',
              method: 'exec',
              params: {'command': 'true'},
            );
            if (fileRes is List && fileRes.isNotEmpty && fileRes[0] == 0) {
              fileExecSuccess = true;
              filePermissions['true'] = ['exec'];
            } else {
              fileRes = await _apiService!.call(
                ip,
                effectiveSysauth(),
                useHttps,
                object: 'file',
                method: 'exec',
                params: {
                  'command': '/bin/ping',
                  'params': ['-c', '1', '127.0.0.1'],
                },
              );
              if (fileRes is List && fileRes.isNotEmpty && fileRes[0] == 0) {
                fileExecSuccess = true;
                filePermissions['/bin/ping'] = ['exec'];
              } else {
                fileRes = await _apiService!.call(
                  ip,
                  effectiveSysauth(),
                  useHttps,
                  object: 'file',
                  method: 'exec',
                  params: {'command': '/sbin/ip'},
                );
                if (fileRes is List && fileRes.isNotEmpty && fileRes[0] == 0) {
                  fileExecSuccess = true;
                  filePermissions['/sbin/ip'] = ['exec'];
                }
              }
            }
          }

          if (fileExecSuccess) {
            ubusObjects.add('file');
            final fm = ubusMethods.putIfAbsent('file', () => []);
            if (!fm.contains('exec')) fm.add('exec');
            if (!fm.contains('read')) fm.add('read');
            if (!fm.contains('stat')) fm.add('stat');
          }
        } catch (e) {
          firstProbeError ??= e.toString();
        }
      }

      // Check iwinfo & luci-rpc
      if (!ubusObjects.contains('iwinfo')) {
        try {
          final iwinfoRes = await _apiService!.call(
            ip,
            effectiveSysauth(),
            useHttps,
            object: 'iwinfo',
            method: 'devices',
          );
          if (iwinfoRes is List && iwinfoRes.isNotEmpty) {
            anyRpcResponded = true;
          }
          if (iwinfoRes is List && iwinfoRes.isNotEmpty && iwinfoRes[0] == 0) {
            ubusObjects.add('iwinfo');
          }
        } catch (e) {
          firstProbeError ??= e.toString();
        }
      }

      try {
        final luciRpcRes = await _apiService!.call(
          ip,
          effectiveSysauth(),
          useHttps,
          object: 'luci-rpc',
          method: 'getBoardJSON',
        );
        if (luciRpcRes is List && luciRpcRes.isNotEmpty) {
          anyRpcResponded = true;
        }
        if (luciRpcRes is List && luciRpcRes.isNotEmpty && luciRpcRes[0] == 0) {
          ubusObjects.add('luci-rpc');
          if (luciRpcRes.length > 1 && luciRpcRes[1] is Map) {
            probedBoardJson = Map<String, dynamic>.from(luciRpcRes[1] as Map);
          }
        }
      } catch (e) {
        firstProbeError ??= e.toString();
      }

      if (probedBoardJson == null && ubusObjects.contains('file')) {
        try {
          final fileRes = await _apiService!.call(
            ip,
            effectiveSysauth(),
            useHttps,
            object: 'file',
            method: 'read',
            params: {'path': '/etc/board.json'},
          );
          if (fileRes is List &&
              fileRes.isNotEmpty &&
              fileRes[0] == 0 &&
              fileRes.length > 1 &&
              fileRes[1] is Map) {
            final dataStr = (fileRes[1] as Map)['data']?.toString();
            if (dataStr != null && dataStr.trim().startsWith('{')) {
              probedBoardJson = jsonDecode(dataStr) as Map<String, dynamic>;
            }
          }
        } catch (_) {}
      }

      Map<String, dynamic> rcServices = {};
      try {
        final rcRes = await _apiService!.call(
          ip,
          effectiveSysauth(),
          useHttps,
          object: 'rc',
          method: 'list',
        );
        if (rcRes is List && rcRes.isNotEmpty && rcRes[0] == 0) {
          anyRpcResponded = true;
          probedRcRaw = rcRes;
          ubusObjects.add('rc');
          if (rcRes.length > 1 && rcRes[1] is Map) {
            rcServices = Map<String, dynamic>.from(rcRes[1] as Map);
          }
        }
      } catch (_) {}

      if (rcServices.isEmpty) {
        try {
          final srvRes = await _apiService!.call(
            ip,
            effectiveSysauth(),
            useHttps,
            object: 'service',
            method: 'list',
          );
          if (srvRes is List &&
              srvRes.length > 1 &&
              srvRes[0] == 0 &&
              srvRes[1] is Map) {
            anyRpcResponded = true;
            probedServiceRaw = srvRes;
            ubusObjects.add('service');
            rcServices = Map<String, dynamic>.from(srvRes[1] as Map);
          }
        } catch (_) {}
      }

      final serviceKeys = rcServices.keys.map((k) => k.toLowerCase()).toSet();
      hasAdGuardHome =
          serviceKeys.contains('adguardhome') ||
          uciPermissions.containsKey('adguardhome');
      hasOdhcpd =
          serviceKeys.contains('odhcpd') || ubusObjects.contains('odhcpd');
      hasCron = serviceKeys.contains('cron') || serviceKeys.contains('crond');
      hasDropbear =
          serviceKeys.contains('dropbear') ||
          uciPermissions.containsKey('dropbear');

      try {
        final featuresRes = await _apiService!.call(
          ip,
          effectiveSysauth(),
          useHttps,
          object: 'luci',
          method: 'getFeatures',
        );
        if (featuresRes is List &&
            featuresRes.length > 1 &&
            featuresRes[0] == 0) {
          anyRpcResponded = true;
          ubusObjects.add('luci');
          final data = featuresRes[1];
          if (data is Map) {
            featuresData = Map<String, dynamic>.from(data);
          }
        }
      } catch (_) {}

      // 2. Probe Package Manager engine: check /etc/apk vs /etc/opkg or ubus objects
      try {
        if (featuresData['apk'] == true || ubusObjects.contains('apk')) {
          pkgEngine = PackageManagerEngine.apk;
        } else if (featuresData['opkg'] == true ||
            ubusObjects.contains('opkg')) {
          pkgEngine = PackageManagerEngine.opkg;
        } else {
          final apkStat = await _apiService!.call(
            ip,
            effectiveSysauth(),
            useHttps,
            object: 'file',
            method: 'stat',
            params: {'path': '/lib/apk/db/installed'},
          );
          if (apkStat is List && apkStat.length > 1 && apkStat[0] == 0) {
            pkgEngine = PackageManagerEngine.apk;
          } else {
            final opkgStat = await _apiService!.call(
              ip,
              effectiveSysauth(),
              useHttps,
              object: 'file',
              method: 'stat',
              params: {'path': '/usr/lib/opkg/status'},
            );
            if (opkgStat is List && opkgStat.length > 1 && opkgStat[0] == 0) {
              pkgEngine = PackageManagerEngine.opkg;
            }
          }
        }
      } catch (e) {
        Logger.warning('Package engine probe failed: $e');
      }

      // 3. Probe Firewall backend (fw3 vs fw4)
      try {
        if (featuresData['firewall4'] == true || ubusObjects.contains('fw4')) {
          fwBackend = FirewallBackend.fw4;
        } else if (featuresData['firewall'] == true ||
            ubusObjects.contains('fw3')) {
          fwBackend = FirewallBackend.fw3;
        } else {
          final uciFw = await _apiService!.call(
            ip,
            effectiveSysauth(),
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'firewall'},
          );
          if (uciFw is List && uciFw.length > 1 && uciFw[0] == 0) {
            probedUciFirewallRaw = uciFw;
            final values = uciFw[1] as Map<String, dynamic>?;
            if (values != null && values.toString().contains('nftables')) {
              fwBackend = FirewallBackend.fw4;
            } else {
              fwBackend = FirewallBackend.fw3;
            }
          }
        }
      } catch (e) {
        Logger.warning('Firewall backend probe failed: $e');
      }

      // 4. Probe Network model (DSA vs swconfig)
      try {
        final uciNet = await _apiService!.call(
          ip,
          effectiveSysauth(),
          useHttps,
          object: 'uci',
          method: 'get',
          params: {'config': 'network'},
        );
        if (uciNet is List && uciNet.length > 1 && uciNet[0] == 0) {
          probedUciNetworkRaw = uciNet;
          final values = uciNet[1] as Map<String, dynamic>?;
          if (values != null) {
            final strVal = values.toString();
            if (strVal.contains('switch_vlan') || strVal.contains('swconfig')) {
              netModel = NetworkModel.swconfig;
            } else {
              netModel = NetworkModel.dsa;
            }
          }
        }
      } catch (e) {
        Logger.warning('Network model probe failed: $e');
      }

      // 5. System board / release info
      try {
        final boardRes = await _apiService!.call(
          ip,
          effectiveSysauth(),
          useHttps,
          object: 'system',
          method: 'board',
        );
        if (boardRes is List && boardRes.length > 1 && boardRes[0] == 0) {
          anyRpcResponded = true;
          probedBoardRaw = boardRes;
          final bData = _asStringMap(boardRes[1]);
          board =
              bData?['model']?.toString() ??
              bData?['hostname']?.toString() ??
              '';
          final release = _asStringMap(bData?['release']);
          releaseVer = release?['version']?.toString() ?? '';
        }
      } catch (e) {
        firstProbeError ??= e.toString();
        Logger.warning('Board probe failed: $e');
      }
    } catch (e) {
      probeFailed = true;
      probeError = e.toString();
      Logger.error('Router capability probe error: $e');
    }

    if (ubusObjects.isEmpty && !anyRpcResponded && !probeFailed) {
      probeFailed = true;
      probeError ??=
          firstProbeError ?? 'All router capability probes failed cleanly';
    }

    _capabilities = RouterCapabilities(
      routerId: routerId,
      ubusObjects: ubusObjects,
      ubusMethods: ubusMethods,
      uciPermissions: uciPermissions,
      filePermissions: filePermissions,
      cgiIoPermissions: cgiIoPermissions,
      packageEngine: pkgEngine,
      firewallBackend: fwBackend,
      networkModel: netModel,
      releaseVersion: releaseVer,
      boardName: board,
      probedAt: DateTime.now(),
      probeFailed: probeFailed,
      lastProbeError: probeError,
      hasAdGuardHome: hasAdGuardHome,
      hasOdhcpd: hasOdhcpd,
      hasCron: hasCron,
      hasDropbear: hasDropbear,
      shellExecProbed: shellExecProbed,
      shellExecAllowed: shellExecAllowed,
      hasYalaAclGroup: hasYalaAclGroup,
      boardJson: probedBoardJson,
    );

    if (hasAuthoritativeFileAcls) {
      _routersWithAuthoritativeFileAcls.add(routerId);
    } else {
      _routersWithAuthoritativeFileAcls.remove(routerId);
    }

    final caps = _capabilities;
    if (caps != null && !caps.probeFailed) {
      _inMemoryProbedCapabilities[routerId] = caps;
      _freshProbePrefetch = (
        routerId: routerId,
        capturedAt: DateTime.now(),
        boardRes: probedBoardRaw,
        rcRes: probedRcRaw,
        serviceRes: probedServiceRaw,
        uciNetworkRes: probedUciNetworkRaw,
        uciFirewallRes: probedUciFirewallRaw,
      );
      if (caps.isRpcVerified) {
        try {
          await _secureStorageService.writeValue(
            cacheKey,
            jsonEncode(caps.toJson()),
          );
        } catch (e) {
          Logger.warning('Failed to cache router capabilities: $e');
        }
      }
    }

    _notifyListeners();
    return _capabilities ?? caps ?? RouterCapabilities.conservative('unknown');
  }

  /// Update package engine dynamically if detected during package manager operations
  void updatePackageEngine(PackageManagerEngine engine) {
    if (_capabilities != null && _capabilities!.packageEngine != engine) {
      Logger.info('Updating router capability packageEngine to $engine');
      _capabilities = _capabilities!.copyWith(packageEngine: engine);
      final routerId = _routerService?.selectedRouter?.id;
      if (routerId != null) {
        _inMemoryProbedCapabilities[routerId] = _capabilities!;
        final cacheKey = 'router_capabilities_$routerId';
        try {
          _secureStorageService.writeValue(
            cacheKey,
            jsonEncode(_capabilities!.toJson()),
          );
        } catch (_) {}
      }
      _notifyListeners();
    }
  }

  /// Central method to fetch all dashboard data concurrently
  Future<void> fetchDashboardData({bool force = false}) {
    if (force) {
      _activeFetchFuture = null;
    }
    if (_activeFetchFuture != null) {
      return _activeFetchFuture!;
    }
    final future = _fetchDashboardDataInternal(force: force);
    _activeFetchFuture = future;
    return future.whenComplete(() {
      if (_activeFetchFuture == future) {
        _activeFetchFuture = null;
      }
    });
  }

  Future<void> _fetchDashboardDataInternal({bool force = false}) async {
    if (_isReviewerMode) {
      _isDashboardLoading = true;
      _dashboardError = null;
      _notifyListeners();

      await probeRouterCapabilities();

      await Future.delayed(const Duration(milliseconds: 500));

      try {
        final results = await Future.wait([
          _apiService!.callSimple('system', 'board', {}),
          _apiService!.callSimple('system', 'info', {}),
          _apiService!.callSimple('network', 'device', {}),
          _apiService!.callSimple('network.interface', 'dump', {}),
          _apiService!.callSimple('wireless', 'devices', {}),
          _apiService!.callSimple('luci-rpc', 'getDHCPLeases', {}),
          _apiService!.callSimple('uci', 'get', {'config': 'wireless'}),
          _apiService!.callSimple('uci', 'get', {'config': 'network'}),
          _apiService!.callSimple('uci', 'get', {'config': 'dhcp'}),
          _apiService!.callSimple('uci', 'get', {'config': 'firewall'}),
          _apiService!.callSimple('service', 'list', {}),
          _apiService!.callSimple('rc', 'list', {}),
          _apiService!.callSimple('uci', 'get', {'config': 'openvpn'}),
          _apiService!.callSimple('uci', 'get', {'config': 'tailscale'}),
          _apiService!.callSimple('uci', 'get', {'config': 'nextdns'}),
          _apiService!.callSimple('uci', 'get', {'config': 'cloudflared'}),
          _apiService!.fetchAssociatedStations(),
          _apiService!.fetchWireGuardPeers(
            ipAddress: '192.168.1.1',
            sysauth: 'mock',
            useHttps: false,
            interface: 'wg0',
          ),
          _apiService!.callSimple('file', 'read', {
            'path': '/etc/crontabs/root',
          }),
        ]);

        dynamic getResData(dynamic res) {
          if (res is List && res.length > 1 && res[0] == 0) return res[1];
          if (res is Map) return res;
          return null;
        }

        final interfaceDump =
            _normalizeInterfaceDump(getResData(results[3])) ?? {};
        final rawDhcpData = _asStringMap(getResData(results[5])) ?? {};
        final processedDhcpData = _processDhcpLeases(rawDhcpData);
        final wirelessStations = results[16] as Map<String, Set<String>>? ?? {};
        final wireguardRaw = results[17];
        final cronRes = getResData(results[18]);
        final cronJobs = cronRes is Map && cronRes['data'] != null
            ? (cronRes['data'] as String).split('\n')
            : ['0 4 * * * /sbin/reboot', '*/15 * * * * /usr/bin/check_wan.sh'];

        final uciNetworkConfig = getResData(results[7]);
        final networkDevices = getResData(results[2]);
        final servicesData = getResData(results[10]);
        final initScriptsData = getResData(results[11]);
        final uciOpenvpnRaw = results[12];

        Map<String, dynamic>? liveWg;
        if (wireguardRaw is Map<String, dynamic>) {
          if (wireguardRaw.containsKey('peers') ||
              wireguardRaw.containsKey('public_key')) {
            liveWg = {
              wireguardRaw['interface']?.toString() ?? 'wg0': wireguardRaw,
            };
          } else {
            liveWg = wireguardRaw;
          }
        }

        final wireguardData = synthesizeWireGuardData(
          interfaceDump: interfaceDump,
          uciNetworkConfig: uciNetworkConfig,
          liveWireGuardData: liveWg,
        );

        final openvpnData = synthesizeOpenVpnData(
          uciOpenvpnRaw: uciOpenvpnRaw,
          interfaceDump: interfaceDump,
          networkDevices: networkDevices,
          servicesData: servicesData,
          initScriptsData: initScriptsData,
        );

        _dashboardData = {
          'boardInfo': getResData(results[0]),
          'sysInfo': getResData(results[1]),
          'networkDevices': networkDevices,
          'interfaceDump': interfaceDump,
          'wireless': getResData(results[4]),
          'wirelessStations': wirelessStations,
          'dhcpLeases': processedDhcpData,
          'uciWirelessConfig': getResData(results[6]),
          'uciNetworkConfig': uciNetworkConfig,
          'uciDhcpConfig': getResData(results[8]),
          'uciFirewallConfig': getResData(results[9]),
          'services': servicesData,
          'initScripts': initScriptsData,
          'openvpn': openvpnData,
          'tailscale': getResData(results[13]),
          'nextdns': getResData(results[14]),
          'cloudflared': getResData(results[15]),
          'https-dns-proxy': null,
          'stubby': null,
          'smartdns': null,
          'wireguard': wireguardData,
          'cronJobs': cronJobs,
          'packageManager': PackageManagerEngine.opkg,
          'wan': extractWanData(interfaceDump),
          'mountPoints': [
            {
              'mount': '/',
              'device': '/dev/root',
              'fs': 'squashfs',
              'size': 131072,
              'used': 46080,
              'avail': 84992,
            },
            {
              'mount': '/overlay',
              'device': '/dev/mtdblock6',
              'fs': 'ext4',
              'size': 65536,
              'used': 16384,
              'avail': 49152,
            },
            {
              'mount': '/tmp',
              'device': 'tmpfs',
              'fs': 'tmpfs',
              'size': 262144,
              'used': 2048,
              'avail': 260096,
            },
          ],
          'temperature': RouterTemperature.mock(),
          '_lastUpdated': DateTime.now().millisecondsSinceEpoch,
        };

        _setPublicIps('203.0.113.195', '2001:db8:85a3::8a2e:0370:7334');

        if (_throughputController != null) {
          final networkData =
              (results[2] is List && (results[2] as List).length > 1)
              ? _asStringMap((results[2] as List)[1])
              : _asStringMap(results[2]);
          final wanDeviceNames = {'eth0', 'wlan0', 'br-lan'};

          final prefs = _dashboardPreferences;
          final specificInterface =
              ThroughputController.resolveSpecificInterface(
                prefs,
                deviceNameResolver: (iface) => getDeviceNameForInterface(iface),
              );

          _throughputController!.updateThroughput(
            networkData,
            wanDeviceNames,
            specificInterface: specificInterface,
          );
        }

        _startThroughputTimer();

        _isDashboardLoading = false;
        _updateConnectionStatus(DashboardConnectionStatus.connected);
        _notifyListeners();
      } catch (e) {
        _dashboardError = 'Failed to fetch dashboard data: $e';
        _isDashboardLoading = false;
        _notifyListeners();
      }
      return;
    }

    final currentEpoch = ++_fetchEpoch;
    final targetRouterId = _routerService?.selectedRouter?.id;

    if (_routerService?.selectedRouter == null ||
        _authService?.sysauth == null) {
      return;
    }

    if (force &&
        currentConnectionStatus == DashboardConnectionStatus.disconnected) {
      _updateConnectionStatus(DashboardConnectionStatus.reconnecting);
    }

    if (_dashboardData == null) {
      _isDashboardLoading = true;
      _dashboardError = null;
      _notifyListeners();
    }

    if (force && targetRouterId != null) {
      _absentOptionalUciConfigsByRouter.remove(targetRouterId);
      _winningStorageStrategyByRouter.remove(targetRouterId);
      _winningDhcpLeaseStrategyByRouter.remove(targetRouterId);
      _routersWithoutThermalSensors.remove(targetRouterId);
      _routersDisallowingProcStat.remove(targetRouterId);
    }

    await probeRouterCapabilities();

    // Yield to the event loop so the UI has a chance to render the loading state
    // and avoid dropping Choreographer frames when firing 20+ parallel requests.
    await Future.delayed(const Duration(milliseconds: 100));

    final ip = _routerService!.selectedRouter!.ipAddress;
    final useHttps = _routerService!.selectedRouter!.useHttps;

    final prefetch =
        (_freshProbePrefetch != null &&
            _freshProbePrefetch!.routerId == targetRouterId &&
            DateTime.now().difference(_freshProbePrefetch!.capturedAt) <=
                _freshPrefetchMaxAge)
        ? _freshProbePrefetch
        : null;
    _freshProbePrefetch = null;

    final currentSysauth = _authService?.sysauth;
    if (currentSysauth == null || currentSysauth.isEmpty) {
      if (!_isReviewerMode) {
        Logger.warning(
          'fetchDashboardData aborted: no sysauth session token available',
        );
        return;
      }
    }
    final activeSysauth = currentSysauth ?? '';

    try {
      Future<dynamic> callOptionalRpc({
        required String object,
        required String method,
        Map<String, dynamic>? params,
        bool rethrowOnAuthError = false,
        void Function(Object error)? onError,
      }) async {
        try {
          final currentToken = _authService?.sysauth;
          if (currentToken == null || currentToken.isEmpty) {
            if (!_isReviewerMode) {
              throw Exception('No active sysauth token');
            }
          }
          return await _apiService!.call(
            ip,
            currentToken ?? '',
            useHttps,
            object: object,
            method: method,
            params: params,
          );
        } catch (e, stack) {
          onError?.call(e);
          final errStr = e.toString().toLowerCase();
          final isAuthErr =
              errStr.contains('unauthenticated') ||
              errStr.contains('http 401') ||
              errStr.contains('http 403') ||
              errStr.contains('invalid sysauth') ||
              errStr.contains('session expired') ||
              errStr.contains('access denied') ||
              errStr.contains('no active sysauth token');
          if (rethrowOnAuthError && isAuthErr) {
            Logger.warning('RPC $object.$method failed with auth error: $e');
            rethrow;
          } else {
            Logger.warning('Optional RPC $object.$method failed: $e');
            Logger.debug('Optional RPC $object.$method stack: $stack');
          }
          return null;
        }
      }

      dynamic getData(dynamic result) {
        if (result is List) {
          if (result.isNotEmpty && result[0] == 0) {
            return result.length > 1 ? result[1] : null;
          } else {
            final errorMessage = (result.length > 1 && result[1] is String)
                ? result[1]
                : 'UBUS RPC Error (${result.isNotEmpty ? result[0] : "empty"})';
            throw Exception(errorMessage);
          }
        }
        return result;
      }

      dynamic getOptionalData(dynamic result, String label) {
        try {
          return getData(result);
        } catch (e) {
          Logger.warning('Optional RPC $label returned error: $e');
          return null;
        }
      }

      // Stage 1: Fetch core system & network topology RPCs first so auth/connectivity
      // failures fail fast and vitals are never queued behind optional fallback probes.
      Object? coreBoardError;
      Object? coreSysInfoError;
      final bool pollProcStat = shouldPollProcStat(routerId: targetRouterId);
      final results = await Future.wait([
        prefetch?.boardRes != null
            ? Future<dynamic>.value(prefetch!.boardRes)
            : callOptionalRpc(
                object: 'system',
                method: 'board',
                params: {},
                rethrowOnAuthError: true,
                onError: (err) => coreBoardError ??= err,
              ),
        callOptionalRpc(
          object: 'system',
          method: 'info',
          params: {},
          rethrowOnAuthError: true,
          onError: (err) => coreSysInfoError ??= err,
        ),
        callOptionalRpc(
          object: 'luci-rpc',
          method: 'getNetworkDevices',
          params: {},
        ),
        callOptionalRpc(
          object: 'network.interface',
          method: 'dump',
          params: {},
        ),
        pollProcStat
            ? callOptionalRpc(
                object: 'file',
                method: 'read',
                params: {'path': '/proc/stat'},
              )
            : Future<dynamic>.value(null),
      ]);

      final boardInfoData = _asStringMap(
        getOptionalData(results[0], 'system.board'),
      );
      final sysInfoData = _asStringMap(
        getOptionalData(results[1], 'system.info'),
      );
      if (pollProcStat) {
        recordProcStatResult(targetRouterId, results[4], sysInfoData);
      }
      if (!_isReviewerMode && boardInfoData == null && sysInfoData == null) {
        final boardCode = _extractUbusErrorCode(results[0]);
        final sysCode = _extractUbusErrorCode(results[1]);
        if (boardCode == 6 || sysCode == 6) {
          throw Exception(
            'Access denied (ubus code 6): core system info permission denied',
          );
        }
        final rootError = coreBoardError ?? coreSysInfoError;
        if (rootError != null) {
          throw Exception('Core system info failed: $rootError');
        }
        if (boardCode == 7 || sysCode == 7) {
          throw Exception(
            'Request timed out (ubus error 7): core system info timed out',
          );
        }
        throw Exception(
          'Session expired or router unreachable: core system info failed',
        );
      }
      Map<String, dynamic>? networkData = _asStringMap(
        getOptionalData(results[2], 'luci-rpc.getNetworkDevices'),
      );
      final interfaceDump = _normalizeInterfaceDump(
        getOptionalData(results[3], 'network.interface.dump'),
      );
      final routerTotalMemoryBytes = _extractTotalMemoryBytes(sysInfoData);

      // Stage 2: Optional feature & telemetry RPCs (bounded per host by RealApiService).
      final wirelessFuture = callOptionalRpc(
        object: 'luci-rpc',
        method: 'getWirelessDevices',
        params: {},
      );

      final uciWirelessFuture = callOptionalRpc(
        object: 'uci',
        method: 'get',
        params: {'config': 'wireless'},
      );

      final uciDhcpFuture = callOptionalRpc(
        object: 'uci',
        method: 'get',
        params: {'config': 'dhcp'},
      );

      final uciFirewallFuture = prefetch?.uciFirewallRes != null
          ? Future<dynamic>.value(prefetch!.uciFirewallRes)
          : callOptionalRpc(
              object: 'uci',
              method: 'get',
              params: {'config': 'firewall'},
            );

      final uciNetworkFuture = prefetch?.uciNetworkRes != null
          ? Future<dynamic>.value(prefetch!.uciNetworkRes)
          : callOptionalRpc(
              object: 'uci',
              method: 'get',
              params: {'config': 'network'},
            );

      const optionalDaemonConfigs = <String>[
        'openvpn',
        'tailscale',
        'nextdns',
        'cloudflared',
        'ddns',
        'sqm',
        'https-dns-proxy',
        'stubby',
        'smartdns',
      ];

      Future<Map<String, dynamic>> fetchOptionalDaemonUcis() async {
        final output = <String, dynamic>{};
        final absentSet = (!force && targetRouterId != null)
            ? _absentOptionalUciConfigsByRouter[targetRouterId]
            : null;
        final configsToFetch = <String>[];
        for (final cfg in optionalDaemonConfigs) {
          if (absentSet != null && absentSet.contains(cfg)) {
            output[cfg] = const [4];
          } else {
            configsToFetch.add(cfg);
          }
        }
        if (configsToFetch.isEmpty) {
          return output;
        }

        void recordAbsentIfNotFound(String cfg, dynamic res) {
          if (targetRouterId != null && _isUciEntryNotFound(res)) {
            _absentOptionalUciConfigsByRouter
                .putIfAbsent(targetRouterId, () => <String>{})
                .add(cfg);
          }
        }

        final api = _apiService;
        if (api is RealApiService) {
          final currentToken = _authService?.sysauth;
          if (currentToken == null || currentToken.isEmpty) {
            if (!_isReviewerMode) {
              Logger.warning(
                'Optional daemon UCI batch aborted: no active sysauth token',
              );
              return output;
            }
          }
          try {
            final batchItems = <RpcBatchItem>[
              for (final cfg in configsToFetch)
                (object: 'uci', method: 'get', params: {'config': cfg}),
            ];
            final outcomes = await api.callBatchWithContext(
              ip,
              currentToken ?? activeSysauth,
              useHttps,
              batchItems,
              maxBatchSize: RealApiService.maxSafeBatchSize,
              totalMemoryBytes: routerTotalMemoryBytes,
            );
            for (int i = 0; i < configsToFetch.length; i++) {
              final cfg = configsToFetch[i];
              final item = i < outcomes.length
                  ? outcomes[i]
                  : const (data: null, error: null);
              if (item.error != null) {
                Logger.warning(
                  'Optional RPC uci.get($cfg) failed: ${item.error}',
                );
                output[cfg] = null;
              } else {
                output[cfg] = item.data;
                recordAbsentIfNotFound(cfg, item.data);
              }
            }
            return output;
          } catch (e) {
            Logger.warning('Optional daemon UCI micro-batch failed: $e');
          }
        }

        final singleResults = await Future.wait([
          for (final cfg in configsToFetch)
            callOptionalRpc(
              object: 'uci',
              method: 'get',
              params: {'config': cfg},
            ),
        ]);
        for (int i = 0; i < configsToFetch.length; i++) {
          final cfg = configsToFetch[i];
          final res = singleResults[i];
          output[cfg] = res;
          recordAbsentIfNotFound(cfg, res);
        }
        return output;
      }

      final optionalDaemonUcisFuture = fetchOptionalDaemonUcis();

      Future<dynamic> fetchTailscaleExecData() async {
        const tailscaleCandidates = [
          (
            command: '/usr/sbin/tailscale',
            args: ['status', '--json'],
            label: 'file.exec.tailscale1',
          ),
          (
            command: '/usr/bin/tailscale',
            args: ['status', '--json'],
            label: 'file.exec.tailscale2',
          ),
          (
            command: 'tailscale',
            args: ['status', '--json'],
            label: 'file.exec.tailscale3',
          ),
          (
            command: '/usr/sbin/tailscale',
            args: ['ip', '-4'],
            label: 'file.exec.tailscale4',
          ),
        ];
        try {
          for (final candidate in tailscaleCandidates) {
            if (!_canAttemptFileExec(candidate.command)) continue;
            final res = await callOptionalRpc(
              object: 'file',
              method: 'exec',
              params: {
                'command': candidate.command,
                'params': candidate.args,
                'args': candidate.args,
              },
            );
            final data = getOptionalData(res, candidate.label);
            if (data is Map &&
                data['stdout'] is String &&
                (data['stdout'] as String).trim().isNotEmpty) {
              return data;
            }
          }
        } catch (_) {}
        return null;
      }

      Future<dynamic> fetchCronData() async {
        try {
          final res1 = await callOptionalRpc(
            object: 'file',
            method: 'read',
            params: {'path': '/etc/crontabs/root'},
          );
          final data1 = getOptionalData(res1, 'file.read.cron');
          if (data1 is Map && data1['data'] != null) {
            return (data1['data'] as String).split('\n');
          }

          if (_canAttemptFileExec('crontab') ||
              _canAttemptFileExec('/usr/bin/crontab')) {
            final res2 = await callOptionalRpc(
              object: 'file',
              method: 'exec',
              params: {
                'command': 'crontab',
                'params': ['-l'],
                'args': ['-l'],
              },
            );
            final data2 = getOptionalData(res2, 'file.exec.cron');
            if (data2 is Map && data2['stdout'] != null) {
              return (data2['stdout'] as String).split('\n');
            }
          }
        } catch (_) {}
        return null;
      }

      Future<dynamic> fetchDhcpLeasesData() async {
        try {
          bool hasLeases(dynamic data) {
            if (data == null) return false;
            if (data is List) return data.isNotEmpty;
            if (data is Map) {
              final leases =
                  data['dhcp_leases'] ?? data['dhcpLeases'] ?? data['leases'];
              if (leases is List) return leases.isNotEmpty;
              if (data['data'] != null || data['stdout'] != null) {
                final str = (data['data'] ?? data['stdout']).toString().trim();
                return str.isNotEmpty;
              }
              return data.isNotEmpty;
            }
            return false;
          }

          const leasePaths = [
            '/tmp/dhcp.leases',
            '/var/dhcp.leases',
            '/tmp/dnsmasq.leases',
            '/var/lib/misc/dnsmasq.leases',
          ];

          final cachedStrategy = (!force && targetRouterId != null)
              ? _winningDhcpLeaseStrategyByRouter[targetRouterId]
              : null;
          dynamic rawLuciRpcData;

          Future<(bool, dynamic)> runStrategy(String strategyKey) async {
            if (strategyKey == 'luci-rpc') {
              final res1 = await callOptionalRpc(
                object: 'luci-rpc',
                method: 'getDHCPLeases',
                params: {},
              );
              final data1 = getOptionalData(res1, 'luci-rpc.getDHCPLeases');
              rawLuciRpcData = data1;
              return (hasLeases(data1), data1);
            }
            if (strategyKey.startsWith('file:')) {
              final path = strategyKey.substring(5);
              final resFile = await callOptionalRpc(
                object: 'file',
                method: 'read',
                params: {'path': path},
              );
              final dataFile = getOptionalData(resFile, 'file.read.$path');
              if (dataFile is Map && dataFile['data'] != null) {
                final processed = _processDhcpLeases(
                  Map<String, dynamic>.from(dataFile),
                );
                return (hasLeases(processed), processed);
              }
            }
            return (false, null);
          }

          final strategyOrder = <String>[
            'luci-rpc',
            for (final p in leasePaths) 'file:$p',
          ];

          if (cachedStrategy != null &&
              strategyOrder.contains(cachedStrategy)) {
            final (ok, data) = await runStrategy(cachedStrategy);
            if (ok) return data;
            if (targetRouterId != null) {
              _winningDhcpLeaseStrategyByRouter.remove(targetRouterId);
            }
          }

          for (final key in strategyOrder) {
            if (key == cachedStrategy) continue;
            final (ok, data) = await runStrategy(key);
            if (ok) {
              if (targetRouterId != null) {
                _winningDhcpLeaseStrategyByRouter[targetRouterId] = key;
              }
              return data;
            }
          }

          if (rawLuciRpcData != null) return rawLuciRpcData;
        } catch (_) {}
        return null;
      }

      final cronFuture = fetchCronData();
      final dhcpLeasesFuture = fetchDhcpLeasesData();

      final servicesFuture = prefetch?.serviceRes != null
          ? Future<dynamic>.value(prefetch!.serviceRes)
          : callOptionalRpc(object: 'service', method: 'list', params: {});

      final initScriptsFuture = prefetch?.rcRes != null
          ? Future<dynamic>.value(prefetch!.rcRes)
          : callOptionalRpc(object: 'rc', method: 'list', params: {});

      Future<dynamic> fetchStorageData() async {
        // If the user has disabled the system_modules card and force is not set,
        // don't waste time and battery probing multiple storage RPC fallback paths.
        if (!force &&
            !_dashboardPreferences.isSectionVisible('system_modules')) {
          return _dashboardData?['mountPoints'];
        }

        try {
          bool hasValidMounts(dynamic rawData) {
            if (rawData == null) return false;
            final overview = StorageOverview.fromRpcData(rawData);
            return overview.mountPoints.isNotEmpty;
          }

          Future<dynamic> safeCandidateCall({
            required String object,
            required String method,
            Map<String, dynamic>? params,
          }) async {
            try {
              return await callOptionalRpc(
                object: object,
                method: method,
                params: params,
              );
            } catch (e) {
              Logger.warning('Candidate RPC $object.$method failed: $e');
              return null;
            }
          }

          const procMountPaths = [
            '/proc/mounts',
            '/proc/self/mounts',
            '/etc/mtab',
          ];

          const dfVariations = [
            {
              'command': 'df',
              'params': ['-k'],
              'args': ['-k'],
            },
            {
              'command': '/bin/df',
              'params': ['-k'],
              'args': ['-k'],
            },
            {
              'command': '/usr/bin/df',
              'params': ['-k'],
              'args': ['-k'],
            },
            {
              'command': 'df',
              'params': ['-h'],
              'args': ['-h'],
            },
            {
              'command': 'df',
              'params': ['-P'],
              'args': ['-P'],
            },
            {'command': 'df', 'params': <String>[], 'args': <String>[]},
            {
              'command': 'sh',
              'params': ['-c', 'df -k'],
              'args': ['-c', 'df -k'],
            },
            {
              'command': '/bin/sh',
              'params': ['-c', 'df -k'],
              'args': ['-c', 'df -k'],
            },
            {
              'command': 'cat',
              'params': ['/proc/mounts'],
              'args': ['/proc/mounts'],
            },
          ];

          final candidates = <(String key, Future<dynamic> Function() run)>[
            (
              'luci-rpc.getMountPoints',
              () async {
                final res = await safeCandidateCall(
                  object: 'luci-rpc',
                  method: 'getMountPoints',
                  params: {},
                );
                return getOptionalData(res, 'luci-rpc.getMountPoints');
              },
            ),
            (
              'system.mounts',
              () async {
                final res = await safeCandidateCall(
                  object: 'system',
                  method: 'mounts',
                  params: {},
                );
                return getOptionalData(res, 'system.mounts');
              },
            ),
            (
              'luci.getMountPoints',
              () async {
                final res = await safeCandidateCall(
                  object: 'luci',
                  method: 'getMountPoints',
                  params: {},
                );
                return getOptionalData(res, 'luci.getMountPoints');
              },
            ),
            for (final mountPath in procMountPaths)
              (
                'proc:$mountPath',
                () async {
                  final resProc = await callOptionalRpc(
                    object: 'file',
                    method: 'read',
                    params: {'path': mountPath},
                  );
                  final dataProc = getOptionalData(
                    resProc,
                    'file.read.$mountPath',
                  );
                  return dataProc is Map ? dataProc['data']?.toString() : null;
                },
              ),
            (
              'uci:fstab',
              () async {
                final res4 = await callOptionalRpc(
                  object: 'uci',
                  method: 'get',
                  params: {'config': 'fstab'},
                );
                return getOptionalData(res4, 'uci.get.fstab');
              },
            ),
            for (int idx = 0; idx < dfVariations.length; idx++)
              (
                'df:$idx',
                () async {
                  final dfParams = dfVariations[idx];
                  final cmd = dfParams['command']?.toString() ?? '';
                  if (cmd.isNotEmpty && !_canAttemptFileExec(cmd)) return null;
                  final resDf = await callOptionalRpc(
                    object: 'file',
                    method: 'exec',
                    params: dfParams,
                  );
                  final dataDf = getOptionalData(resDf, 'file.exec.df');
                  return dataDf is Map ? dataDf['stdout']?.toString() : null;
                },
              ),
          ];

          final cachedKey = (!force && targetRouterId != null)
              ? _winningStorageStrategyByRouter[targetRouterId]
              : null;

          if (cachedKey != null) {
            for (final (key, run) in candidates) {
              if (key == cachedKey) {
                final data = await run();
                if (hasValidMounts(data)) return data;
                if (targetRouterId != null) {
                  _winningStorageStrategyByRouter.remove(targetRouterId);
                }
                break;
              }
            }
          }

          for (final (key, run) in candidates) {
            if (key == cachedKey) continue;
            final data = await run();
            if (hasValidMounts(data)) {
              if (targetRouterId != null) {
                _winningStorageStrategyByRouter[targetRouterId] = key;
              }
              return data;
            }
          }
        } catch (e) {
          Logger.warning('Storage data RPC error: $e');
        }
        return null;
      }

      final mountPointsFuture = fetchStorageData();

      Future<RouterTemperature> fetchTemperatureData() async {
        // If temperature or vitals card is disabled and not force refreshing,
        // avoid running the thermal sysfs scan.
        if (!force &&
            (!_dashboardPreferences.isSectionVisible('system_vitals') ||
                !_dashboardPreferences.showTemperature)) {
          final existing = _dashboardData?['temperature'];
          if (existing is RouterTemperature) {
            return existing;
          }
          return RouterTemperature.unavailable(
            hasPhysicalSensors: false,
            isHandlerInstalled: false,
            reason: 'Temperature monitoring disabled in dashboard settings.',
          );
        }

        if (!force &&
            targetRouterId != null &&
            _routersWithoutThermalSensors.contains(targetRouterId)) {
          return RouterTemperature.unavailable(
            hasPhysicalSensors: false,
            isHandlerInstalled: false,
            reason:
                'Thermal sensors are not supported on this router hardware.',
          );
        }

        bool isHandlerInstalled = false;
        try {
          // 1. Try ubus luci.temp-status getSensors (if luci-app-temp-status is installed)
          try {
            final res = await callOptionalRpc(
              object: 'luci.temp-status',
              method: 'getSensors',
              params: {},
            );
            final data = getOptionalData(res, 'luci.temp-status.getSensors');
            if (data != null) {
              isHandlerInstalled = true;
              final parsed = RouterTemperature.parse(data);
              if (parsed.isSupported && parsed.sensors.isNotEmpty) {
                return parsed;
              }
            }
          } catch (_) {}

          // 2. Direct sysfs scan via file.exec
          if (_canAttemptFileExec('/bin/sh')) {
            try {
              const script =
                  'for f in /sys/class/thermal/thermal_zone*; do '
                  '[ -d "\$f" ] || continue; '
                  't=\$(cat "\$f/temp" 2>/dev/null); '
                  '[ -n "\$t" ] && echo "thermal|\$(cat "\$f/type" 2>/dev/null)|\${f##*/}|\$t"; '
                  'done; '
                  'for f in /sys/class/hwmon/hwmon*; do '
                  '[ -d "\$f" ] || continue; '
                  'n=\$(cat "\$f/name" 2>/dev/null); '
                  'for i in "\$f"/temp*_input; do '
                  '[ -f "\$i" ] || continue; '
                  't=\$(cat "\$i" 2>/dev/null); '
                  'l=\$(cat "\${i%_input}_label" 2>/dev/null); '
                  '[ -n "\$t" ] && echo "hwmon|\${n:-hwmon}\${l:+ (\$l)}|\${f##*/}/\${i##*/}|\$t"; '
                  'done; '
                  'done';

              final res = await callOptionalRpc(
                object: 'file',
                method: 'exec',
                params: {
                  'command': '/bin/sh',
                  'params': ['-c', script],
                  'args': ['-c', script],
                },
              );
              final data = getOptionalData(res, 'file.exec.temperature');
              if (data is Map && data['stdout'] is String) {
                final stdout = (data['stdout'] as String).trim();
                if (stdout.isNotEmpty) {
                  final parsed = RouterTemperature.parse(stdout);
                  if (parsed.isSupported && parsed.sensors.isNotEmpty) {
                    return parsed;
                  }
                }
              }
            } catch (_) {}
          }

          // 3. Fallback: file.read on primary common sysfs paths
          final fallbackPaths = [
            (
              '/sys/class/thermal/thermal_zone0/temp',
              'thermal_zone0',
              'CPU Thermal',
              'thermal_zone',
            ),
            (
              '/sys/class/thermal/thermal_zone1/temp',
              'thermal_zone1',
              'SoC Thermal',
              'thermal_zone',
            ),
            (
              '/sys/class/hwmon/hwmon0/temp1_input',
              'hwmon0/temp1_input',
              'Hardware Sensor 0',
              'hwmon',
            ),
            (
              '/sys/class/hwmon/hwmon1/temp1_input',
              'hwmon1/temp1_input',
              'Hardware Sensor 1',
              'hwmon',
            ),
            (
              '/sys/class/hwmon/hwmon2/temp1_input',
              'hwmon2/temp1_input',
              'Hardware Sensor 2',
              'hwmon',
            ),
          ];

          final probedSensors = <ThermalSensor>[];
          for (final (path, id, name, type) in fallbackPaths) {
            try {
              final res = await callOptionalRpc(
                object: 'file',
                method: 'read',
                params: {'path': path},
              );
              final fileData = getOptionalData(res, 'file.read.$path');
              if (fileData is Map && fileData['data'] != null) {
                final tempStr = fileData['data'].toString().trim();
                final temp = RouterTemperature.normalizeTemperature(tempStr);
                if (temp != null) {
                  probedSensors.add(
                    ThermalSensor(
                      id: id,
                      name: name,
                      rawName: id,
                      type: type,
                      value: temp,
                    ),
                  );
                }
              }
            } catch (_) {}
          }

          if (probedSensors.isNotEmpty) {
            return RouterTemperature.fromSensors(probedSensors);
          }

          // 4. Probing hardware sensor presence via file.list
          // LuCI default ACL grants "/*": ["list"] on all OpenWrt routers.
          bool hasPhysicalSensors = false;
          try {
            final hwmonRes = await callOptionalRpc(
              object: 'file',
              method: 'list',
              params: {'path': '/sys/class/hwmon'},
            );
            final hwmonData = getOptionalData(
              hwmonRes,
              'file.list./sys/class/hwmon',
            );
            if (hwmonData is Map && hwmonData['entries'] is List) {
              final entries = hwmonData['entries'] as List;
              if (entries.isNotEmpty) {
                hasPhysicalSensors = true;
              }
            }
          } catch (_) {}

          if (!hasPhysicalSensors) {
            try {
              final thermalRes = await callOptionalRpc(
                object: 'file',
                method: 'list',
                params: {'path': '/sys/class/thermal'},
              );
              final thermalData = getOptionalData(
                thermalRes,
                'file.list./sys/class/thermal',
              );
              if (thermalData is Map && thermalData['entries'] is List) {
                final entries = thermalData['entries'] as List;
                for (final e in entries) {
                  if (e is Map && e['name'] != null) {
                    final name = e['name'].toString();
                    if (name.startsWith('thermal_zone')) {
                      hasPhysicalSensors = true;
                      break;
                    }
                  }
                }
              }
            } catch (_) {}
          }

          if (hasPhysicalSensors) {
            return RouterTemperature.unavailable(
              hasPhysicalSensors: true,
              isHandlerInstalled: isHandlerInstalled,
              reason: isHandlerInstalled
                  ? 'Temperature script is installed, but thermal sensors are currently offline or inactive.'
                  : 'Hardware thermal sensors detected, but native OpenWrt RPC handler is not installed.',
            );
          }
        } catch (e) {
          Logger.warning('Temperature fetch error: $e');
        }

        if (!isHandlerInstalled && targetRouterId != null) {
          _routersWithoutThermalSensors.add(targetRouterId);
        }
        return RouterTemperature.unavailable(
          hasPhysicalSensors: false,
          isHandlerInstalled: isHandlerInstalled,
          reason: isHandlerInstalled
              ? 'Temperature script is installed, but no thermal sensors are detected on this hardware.'
              : 'Thermal sensors are not supported on this router hardware.',
        );
      }

      final temperatureFuture = fetchTemperatureData();

      final deviceStatusFuture = callOptionalRpc(
        object: 'network.device',
        method: 'status',
        params: {},
      );

      final swconfigFuture =
          (_capabilities?.networkModel == NetworkModel.swconfig ||
              _capabilities?.networkModel == NetworkModel.unknown)
          ? callOptionalRpc(
              object: 'luci',
              method: 'getSwconfigPortState',
              params: {'switch': 'switch0'},
            )
          : Future<dynamic>.value(null);

      final optionalResults = await Future.wait([
        wirelessFuture,
        uciWirelessFuture,
        uciDhcpFuture,
        uciFirewallFuture,
        servicesFuture,
        initScriptsFuture,
        mountPointsFuture,
        cronFuture,
        dhcpLeasesFuture,
        uciNetworkFuture,
        temperatureFuture,
        deviceStatusFuture,
        swconfigFuture,
        optionalDaemonUcisFuture,
      ]);
      final wirelessRaw = optionalResults[0];
      final uciWirelessRaw = optionalResults[1];
      final uciDhcpRaw = optionalResults[2];
      final uciFirewallRaw = optionalResults[3];
      final servicesRaw = optionalResults[4];
      final initScriptsRaw = optionalResults[5];
      final mountPointsRaw = optionalResults[6];
      final cronRaw = optionalResults[7];
      final dhcpLeasesRaw = optionalResults[8];
      final uciNetworkRaw = optionalResults[9];
      final temperatureRaw = optionalResults[10];
      final deviceStatusRaw = optionalResults[11];
      final swconfigRaw = optionalResults[12];
      final daemonUcis = optionalResults[13] as Map<String, dynamic>;
      final uciOpenvpnRaw = daemonUcis['openvpn'];
      final uciTailscaleRaw = daemonUcis['tailscale'];
      final uciNextdnsRaw = daemonUcis['nextdns'];
      final uciCloudflaredRaw = daemonUcis['cloudflared'];
      final uciDdnsRaw = daemonUcis['ddns'];
      final uciSqmRaw = daemonUcis['sqm'];
      final uciHttpsDnsProxyRaw = daemonUcis['https-dns-proxy'];
      final uciStubbyRaw = daemonUcis['stubby'];
      final uciSmartdnsRaw = daemonUcis['smartdns'];

      final serviceKeys = _extractServiceKeys(
        servicesRaw != null
            ? getOptionalData(servicesRaw, 'service.list')
            : null,
        initScriptsRaw != null
            ? getOptionalData(initScriptsRaw, 'rc.list')
            : null,
      );
      bool hasServiceMatching(String needle) =>
          serviceKeys.any((k) => k.contains(needle));

      final bool hasTailscaleService = hasServiceMatching('tailscale');
      final bool hasTailscaleUci =
          uciTailscaleRaw is List &&
          uciTailscaleRaw.isNotEmpty &&
          uciTailscaleRaw[0] == 0 &&
          !_isUciReadableEmpty(uciTailscaleRaw);
      final bool shouldProbeTailscaleCli =
          hasTailscaleService ||
          hasTailscaleUci ||
          (serviceKeys.isEmpty &&
              (_canAttemptFileExec('/usr/sbin/tailscale') ||
                  _canAttemptFileExec('/usr/bin/tailscale') ||
                  _canAttemptFileExec('tailscale')));
      final dynamic tailscaleExecRaw = shouldProbeTailscaleCli
          ? await fetchTailscaleExecData()
          : null;

      dynamic parsedNextdns = getOptionalData(uciNextdnsRaw, 'uci.get nextdns');
      dynamic parsedCloudflared = getOptionalData(
        uciCloudflaredRaw,
        'uci.get cloudflared',
      );
      dynamic parsedOpenvpn = getOptionalData(uciOpenvpnRaw, 'uci.get openvpn');
      dynamic parsedHttpsDnsProxy = getOptionalData(
        uciHttpsDnsProxyRaw,
        'uci.get https-dns-proxy',
      );
      dynamic parsedStubby = getOptionalData(uciStubbyRaw, 'uci.get stubby');
      dynamic parsedSmartdns = getOptionalData(
        uciSmartdnsRaw,
        'uci.get smartdns',
      );
      dynamic effectiveTailscaleExec = tailscaleExecRaw;
      dynamic effectiveUciTailscale = uciTailscaleRaw;

      final hasNextdnsMap = parsedNextdns is Map && parsedNextdns.isNotEmpty;
      final hasCloudflaredMap =
          parsedCloudflared is Map && parsedCloudflared.isNotEmpty;
      final hasOpenvpnMap = parsedOpenvpn is Map && parsedOpenvpn.isNotEmpty;
      final hasHttpsDnsProxyMap =
          parsedHttpsDnsProxy is Map && parsedHttpsDnsProxy.isNotEmpty;
      final hasStubbyMap = parsedStubby is Map && parsedStubby.isNotEmpty;
      final hasTailscaleExec =
          effectiveTailscaleExec != null &&
          (effectiveTailscaleExec is Map &&
              effectiveTailscaleExec['stdout'] is String &&
              (effectiveTailscaleExec['stdout'] as String).trim().isNotEmpty);

      bool hasLoopbackDnsForwarder = false;
      if (uciDhcpRaw != null) {
        final rawDhcp = getOptionalData(uciDhcpRaw, 'uci.get dhcp');
        final dhcpVals = (rawDhcp is Map && rawDhcp['values'] is Map)
            ? rawDhcp['values'] as Map
            : (rawDhcp is Map ? rawDhcp : null);
        if (dhcpVals != null) {
          for (final sec in dhcpVals.values) {
            if (sec is Map &&
                (sec['.type'] == 'dnsmasq' || sec['type'] == 'dnsmasq')) {
              final serverVal = sec['server'];
              final servers = serverVal is List ? serverVal : [serverVal];
              if (servers.any(
                (s) =>
                    s != null &&
                    (s.toString().contains('127.0.0.1') ||
                        s.toString().contains('localhost') ||
                        s.toString().contains('::1')),
              )) {
                hasLoopbackDnsForwarder = true;
                break;
              }
            }
          }
        }
      }

      // Only trigger SSH fallback when a config appears ACL-blocked/ambiguous or
      // installed as a router service (or dnsmasq forwards to loopback DoH/DoT),
      // avoiding spurious SSH connections on clean routers where those packages
      // legitimately returned OpenWrt UBUS_STATUS_NOT_FOUND (4) or empty status 0.
      final needsNextdnsSsh =
          !hasNextdnsMap &&
          ((!_isUciEntryNotFound(uciNextdnsRaw) &&
                  !_isUciReadableEmpty(uciNextdnsRaw)) ||
              hasServiceMatching('nextdns'));
      final needsCloudflaredSsh =
          !hasCloudflaredMap &&
          ((!_isUciEntryNotFound(uciCloudflaredRaw) &&
                  !_isUciReadableEmpty(uciCloudflaredRaw)) ||
              hasServiceMatching('cloudflared'));
      final needsOpenvpnSsh =
          !hasOpenvpnMap &&
          ((!_isUciEntryNotFound(uciOpenvpnRaw) &&
                  !_isUciReadableEmpty(uciOpenvpnRaw)) ||
              hasServiceMatching('openvpn'));
      final needsTailscaleSsh =
          !hasTailscaleExec &&
          (hasTailscaleService ||
              hasTailscaleUci ||
              (serviceKeys.isEmpty &&
                  !_isUciEntryNotFound(uciTailscaleRaw) &&
                  !_isUciReadableEmpty(uciTailscaleRaw)));

      if ((needsNextdnsSsh ||
              needsCloudflaredSsh ||
              needsOpenvpnSsh ||
              needsTailscaleSsh ||
              (hasLoopbackDnsForwarder &&
                  !hasHttpsDnsProxyMap &&
                  !hasStubbyMap)) &&
          _sshService != null &&
          !_isReviewerMode) {
        final sshFallbackData = await _fetchUciConfigsViaSsh(ip, force: force);
        if (!hasNextdnsMap && sshFallbackData.containsKey('nextdns')) {
          parsedNextdns = sshFallbackData['nextdns'];
        }
        if (!hasCloudflaredMap && sshFallbackData.containsKey('cloudflared')) {
          parsedCloudflared = sshFallbackData['cloudflared'];
        }
        if (!hasOpenvpnMap && sshFallbackData.containsKey('openvpn')) {
          parsedOpenvpn = sshFallbackData['openvpn'];
        }
        if (!hasHttpsDnsProxyMap &&
            sshFallbackData.containsKey('https-dns-proxy')) {
          parsedHttpsDnsProxy = sshFallbackData['https-dns-proxy'];
        }
        if (!hasStubbyMap && sshFallbackData.containsKey('stubby')) {
          parsedStubby = sshFallbackData['stubby'];
        }
        if (sshFallbackData.containsKey('smartdns')) {
          parsedSmartdns = sshFallbackData['smartdns'];
        }
        if (!hasTailscaleExec &&
            sshFallbackData.containsKey('tailscale_exec')) {
          effectiveTailscaleExec = sshFallbackData['tailscale_exec'];
        }
        if (sshFallbackData.containsKey('tailscale')) {
          effectiveUciTailscale = sshFallbackData['tailscale'];
        }
      }

      final deviceStatusData = getOptionalData(
        deviceStatusRaw,
        'network.device.status',
      );
      if (deviceStatusData is Map<String, dynamic>) {
        if (networkData == null || networkData.isEmpty) {
          networkData = Map<String, dynamic>.from(deviceStatusData);
        } else {
          deviceStatusData.forEach((k, v) {
            if (!networkData!.containsKey(k)) {
              networkData[k] = v;
            } else if (networkData[k] is Map && v is Map) {
              final existing = networkData[k] as Map;
              final incoming = v;
              if (!existing.containsKey('carrier') &&
                  incoming.containsKey('carrier')) {
                existing['carrier'] = incoming['carrier'];
              }
              if (!existing.containsKey('speed') &&
                  incoming.containsKey('speed')) {
                existing['speed'] = incoming['speed'];
              }
            }
          });
        }
      }

      if (swconfigRaw != null) {
        final swData = getOptionalData(
          swconfigRaw,
          'luci.getSwconfigPortState',
        );
        if (swData is Map<String, dynamic>) {
          networkData ??= <String, dynamic>{};
          networkData['swconfigPortState'] = swData;
        }
      }

      final temperatureData = temperatureRaw is RouterTemperature
          ? temperatureRaw
          : RouterTemperature.parse(temperatureRaw);

      Map<String, dynamic>? wirelessData;
      if (wirelessRaw != null) {
        final parsedWireless = getOptionalData(
          wirelessRaw,
          'luci-rpc.getWirelessDevices',
        );
        if (parsedWireless is Map<String, dynamic>) {
          wirelessData = parsedWireless;
        }
      }

      dynamic uciWirelessConfig;
      if (uciWirelessRaw != null) {
        uciWirelessConfig = getOptionalData(uciWirelessRaw, 'uci.get wireless');
      }

      dynamic uciNetworkConfig;
      if (uciNetworkRaw != null) {
        uciNetworkConfig = getOptionalData(uciNetworkRaw, 'uci.get network');
      }

      dynamic uciDhcpConfig;
      if (uciDhcpRaw != null) {
        uciDhcpConfig = getOptionalData(uciDhcpRaw, 'uci.get dhcp');
      }

      dynamic uciFirewallConfig;
      if (uciFirewallRaw != null) {
        uciFirewallConfig = getOptionalData(uciFirewallRaw, 'uci.get firewall');
      }

      Map<String, dynamic>? tailscaleData;

      // 1. CLI status lookup via file.exec
      String? cliNodeName;
      String? cliTailscaleIp;
      String? cliState;
      bool cliIsRunning = false;
      bool cliConfigured = false;

      String? cliTailnet;
      String? cliMagicDns;
      int cliPeersCount = 0;
      bool cliIsExitNode = false;

      if (effectiveTailscaleExec != null) {
        final parsedExec = effectiveTailscaleExec is Map<String, dynamic>
            ? effectiveTailscaleExec
            : (effectiveTailscaleExec is Map
                  ? Map<String, dynamic>.from(effectiveTailscaleExec)
                  : getOptionalData(
                      effectiveTailscaleExec,
                      'file.exec.tailscale',
                    ));

        if (parsedExec is Map<String, dynamic> &&
            parsedExec['stdout'] is String) {
          final stdoutStr = (parsedExec['stdout'] as String).trim();
          if (stdoutStr.isNotEmpty) {
            if (stdoutStr.startsWith('{')) {
              try {
                final jsonStatus =
                    jsonDecode(stdoutStr) as Map<String, dynamic>;
                cliState = jsonStatus['BackendState']?.toString();
                if (cliState != null && cliState.isNotEmpty) {
                  cliConfigured = true;
                  cliIsRunning = (cliState == 'Running');
                }
                final selfObj = jsonStatus['Self'] as Map<String, dynamic>?;
                if (selfObj != null) {
                  cliNodeName =
                      selfObj['HostName']?.toString() ??
                      selfObj['DNSName']?.toString();
                  cliIsExitNode =
                      selfObj['ExitNode'] == true ||
                      selfObj['ExitNodeOption'] == true;
                }
                cliMagicDns = jsonStatus['MagicDNSSuffix']?.toString();
                final tailnetObj = jsonStatus['CurrentTailnet'];
                if (tailnetObj is Map) {
                  cliTailnet = tailnetObj['Name']?.toString();
                }
                final peerObj = jsonStatus['Peer'];
                if (peerObj is Map) {
                  cliPeersCount = peerObj.length;
                }
                final ips = jsonStatus['TailscaleIPs'];
                if (ips is List && ips.isNotEmpty) {
                  final v4 = ips.firstWhere(
                    (ip) => !ip.toString().contains(':'),
                    orElse: () => ips.first,
                  );
                  cliTailscaleIp = v4.toString();
                }
              } catch (_) {}
            } else if (!stdoutStr.contains(' ')) {
              cliTailscaleIp = stdoutStr;
              cliConfigured = true;
              cliIsRunning = true;
            }
          }
        }
      }

      // 2. Service process manager lookup
      bool serviceIsRunning = false;
      bool serviceIsConfigured = false;
      final parsedServices = getOptionalData(servicesRaw, 'service.list');
      final parsedInit = getOptionalData(initScriptsRaw, 'rc.list');

      if (parsedServices is Map<String, dynamic> &&
          parsedServices.containsKey('tailscale')) {
        serviceIsConfigured = true;
        final sObj = parsedServices['tailscale'];
        if (sObj is Map && sObj['instances'] is Map) {
          final instances = sObj['instances'] as Map;
          if (instances.isNotEmpty) {
            serviceIsRunning = instances.values.any(
              (i) => i is Map && (i['running'] == true || i['running'] == 1),
            );
          }
        } else if (sObj is Map && sObj.containsKey('running')) {
          serviceIsRunning = sObj['running'] == true || sObj['running'] == 1;
        }
      }
      if (!serviceIsRunning &&
          parsedInit is Map<String, dynamic> &&
          parsedInit.containsKey('tailscale')) {
        final iObj = parsedInit['tailscale'];
        if (iObj is Map) {
          if (iObj.containsKey('running')) {
            serviceIsRunning = iObj['running'] == true || iObj['running'] == 1;
          }
          if (iObj.containsKey('enabled')) {
            if (iObj['enabled'] == true || iObj['enabled'] == 1) {
              serviceIsConfigured = true;
            }
          }
        }
      }

      // 3. UCI configuration lookup
      Map<String, dynamic>? uciSec;
      bool uciConfigured = false;
      bool uciEnabled = false;
      if (effectiveUciTailscale != null) {
        final parsedTailscale = effectiveUciTailscale is Map<String, dynamic>
            ? effectiveUciTailscale
            : getOptionalData(effectiveUciTailscale, 'uci.get tailscale');
        if (parsedTailscale is Map<String, dynamic>) {
          final values = parsedTailscale['values'] is Map<String, dynamic>
              ? parsedTailscale['values'] as Map<String, dynamic>
              : parsedTailscale;
          if (values.containsKey('settings')) {
            uciSec = values['settings'] as Map<String, dynamic>?;
          } else if (values.isNotEmpty) {
            uciSec =
                values.values.firstWhere(
                      (v) => v is Map<String, dynamic>,
                      orElse: () => null,
                    )
                    as Map<String, dynamic>?;
          }
          if (uciSec != null) {
            uciConfigured = true;
            uciEnabled = uciSec['enabled'] == '1' || uciSec['enabled'] == true;
          }
        }
      }

      final isTailscaleConfigured =
          cliConfigured || serviceIsConfigured || uciConfigured;
      final isTailscaleRunning = cliIsRunning || serviceIsRunning;

      if (isTailscaleConfigured || isTailscaleRunning) {
        final finalNodeName = (cliNodeName != null && cliNodeName.isNotEmpty)
            ? cliNodeName
            : (uciSec?['hostname']?.toString() ??
                  uciSec?['node_name']?.toString() ??
                  sysInfoData?['hostname']?.toString() ??
                  'OpenWrt-Router');

        final finalIp = (cliTailscaleIp != null && cliTailscaleIp.isNotEmpty)
            ? cliTailscaleIp
            : (uciSec?['ip']?.toString() ?? '');

        final finalState =
            cliState ??
            (isTailscaleRunning
                ? 'Running'
                : (uciEnabled ? 'Starting' : 'Stopped'));

        tailscaleData = {
          'configured': true,
          'enabled': isTailscaleRunning || uciEnabled,
          'running': isTailscaleRunning,
          'node_name': finalNodeName,
          'tailscale_ip': finalIp,
          'state': finalState,
          'tailnet': cliTailnet ?? '',
          'magic_dns': cliMagicDns ?? '',
          'peers_count': cliPeersCount,
          'is_exit_node': cliIsExitNode,
        };
      }

      Map<String, dynamic>? nextdnsData;
      if (parsedNextdns != null) {
        if (parsedNextdns is Map<String, dynamic>) {
          final values = parsedNextdns['values'] is Map<String, dynamic>
              ? parsedNextdns['values'] as Map<String, dynamic>
              : parsedNextdns;
          Map<String, dynamic>? sec;
          if (values.containsKey('main')) {
            sec = values['main'] as Map<String, dynamic>?;
          } else if (values.isNotEmpty) {
            sec =
                values.values.firstWhere(
                      (v) => v is Map<String, dynamic>,
                      orElse: () => null,
                    )
                    as Map<String, dynamic>?;
          }
          if (sec != null) {
            final isEnabled = sec['enabled'] == '1' || sec['enabled'] == true;
            bool isRunning = isEnabled;

            final parsedServices = servicesRaw != null
                ? getOptionalData(servicesRaw, 'service.list')
                : null;
            final parsedInit = initScriptsRaw != null
                ? getOptionalData(initScriptsRaw, 'rc.list')
                : null;

            if (parsedServices is Map<String, dynamic> &&
                parsedServices.containsKey('nextdns')) {
              final sObj = parsedServices['nextdns'];
              if (sObj is Map && sObj['instances'] is Map) {
                final instances = sObj['instances'] as Map;
                if (instances.isNotEmpty) {
                  isRunning = instances.values.any(
                    (i) =>
                        i is Map && (i['running'] == true || i['running'] == 1),
                  );
                } else {
                  isRunning = false;
                }
              } else if (sObj is Map && sObj.containsKey('running')) {
                isRunning = sObj['running'] == true || sObj['running'] == 1;
              }
            } else if (parsedInit is Map<String, dynamic> &&
                parsedInit.containsKey('nextdns')) {
              final iObj = parsedInit['nextdns'];
              if (iObj is Map && iObj.containsKey('running')) {
                isRunning = iObj['running'] == true || iObj['running'] == 1;
              }
            }

            final profileVal =
                (sec['profile'] is List
                        ? (sec['profile'] as List).firstOrNull
                        : sec['profile'])
                    ?.toString() ??
                sec['profile_id']?.toString() ??
                '';

            nextdnsData = {
              'configured': true,
              'enabled': isEnabled,
              'running': isRunning,
              'profile': profileVal,
              'report_client_info':
                  sec['report_client_info'] == '1' ||
                  sec['report_client_info'] == true,
            };
          }
        }
      }

      Map<String, dynamic>? cloudflaredData;
      if (parsedCloudflared != null) {
        final parsedCf = parsedCloudflared;
        if (parsedCf is Map<String, dynamic>) {
          final values = parsedCf['values'] is Map<String, dynamic>
              ? parsedCf['values'] as Map<String, dynamic>
              : parsedCf;

          String foundTunnelId = '';
          String foundTunnelName = '';
          String foundToken = '';
          bool isEnabled = false;

          for (final entry in values.entries) {
            if (entry.value is! Map) continue;
            final secMap = Map<String, dynamic>.from(entry.value as Map);
            secMap['.name'] = entry.key;

            final secEnabled =
                secMap['enabled'] == '1' ||
                secMap['enabled'] == true ||
                secMap['enable'] == '1' ||
                secMap['enable'] == true;
            if (secEnabled) isEnabled = true;

            final secTunnelId = CloudflaredStatus.extractTunnelId(secMap);
            if (secTunnelId.isNotEmpty && secTunnelId != 'N/A') {
              foundTunnelId = secTunnelId;
            }

            final secName =
                secMap['tunnel_name']?.toString() ??
                secMap['name']?.toString() ??
                secMap['tunnel']?.toString() ??
                '';
            if (secName.isNotEmpty &&
                secName != foundTunnelId &&
                secName != 'config' &&
                secName != 'main' &&
                secName != 'global') {
              foundTunnelName = secName;
            }

            final secToken =
                secMap['token']?.toString() ??
                secMap['tunnel_token']?.toString() ??
                '';
            if (secToken.isNotEmpty) {
              foundToken = secToken;
            }
          }

          if (values.isNotEmpty) {
            bool isRunning = isEnabled;
            final parsedServices = servicesRaw != null
                ? getOptionalData(servicesRaw, 'service.list')
                : null;
            final parsedInit = initScriptsRaw != null
                ? getOptionalData(initScriptsRaw, 'rc.list')
                : null;

            if (parsedServices is Map<String, dynamic> &&
                parsedServices.containsKey('cloudflared')) {
              final sObj = parsedServices['cloudflared'];
              if (sObj is Map && sObj['instances'] is Map) {
                final instances = sObj['instances'] as Map;
                if (instances.isNotEmpty) {
                  isRunning = instances.values.any(
                    (i) =>
                        i is Map && (i['running'] == true || i['running'] == 1),
                  );
                } else {
                  isRunning = false;
                }
              } else if (sObj is Map && sObj.containsKey('running')) {
                isRunning = sObj['running'] == true || sObj['running'] == 1;
              }
            } else if (parsedInit is Map<String, dynamic> &&
                parsedInit.containsKey('cloudflared')) {
              final iObj = parsedInit['cloudflared'];
              if (iObj is Map && iObj.containsKey('running')) {
                isRunning = iObj['running'] == true || iObj['running'] == 1;
              }
            }

            cloudflaredData = {
              'configured': true,
              'enabled': isEnabled,
              'running': isRunning,
              'tunnel_id': foundTunnelId,
              'tunnel_name': foundTunnelName.isNotEmpty
                  ? foundTunnelName
                  : ((foundTunnelId.isNotEmpty && foundTunnelId != 'N/A')
                        ? 'Cloudflare Tunnel'
                        : ''),
              'token': foundToken,
              'connections': isRunning ? 4 : 0,
            };
          }
        }
      }

      dynamic servicesData;
      if (servicesRaw != null) {
        servicesData = getOptionalData(servicesRaw, 'service.list');
      }

      dynamic initScriptsData;
      if (initScriptsRaw != null) {
        initScriptsData = getOptionalData(initScriptsRaw, 'rc.list');
      }

      final dynamic mountPointsData = mountPointsRaw;

      final pkgMgrType = _capabilities?.packageEngine.name ?? 'opkg';

      final openvpnData = synthesizeOpenVpnData(
        uciOpenvpnRaw: parsedOpenvpn ?? uciOpenvpnRaw,
        interfaceDump: interfaceDump,
        networkDevices: networkData,
        servicesData: servicesData,
        initScriptsData: initScriptsData,
      );

      bool hasWireGuard = false;
      if (interfaceDump != null && interfaceDump['interface'] is List) {
        hasWireGuard = (interfaceDump['interface'] as List).any((iface) {
          if (iface is Map<String, dynamic>) {
            final proto = iface['proto'] as String?;
            final dev = (iface['device'] ?? iface['l3_device']) as String?;
            return proto == 'wireguard' ||
                (dev != null && dev.toLowerCase().startsWith('wg'));
          }
          return false;
        });
      }
      if (!hasWireGuard && uciNetworkConfig is Map) {
        final uciValues = uciNetworkConfig['values'] is Map
            ? uciNetworkConfig['values'] as Map
            : uciNetworkConfig;
        hasWireGuard = uciValues.values.any((sec) {
          if (sec is Map) {
            return sec['proto'] == 'wireguard' ||
                sec['.type']?.toString().startsWith('wireguard') == true;
          }
          return false;
        });
      }

      Map<String, dynamic>? liveWireGuardData;
      if (hasWireGuard && _apiService != null) {
        try {
          liveWireGuardData = await _apiService!.fetchWireGuardPeers(
            ipAddress: ip,
            sysauth: activeSysauth,
            useHttps: useHttps,
            interface: '',
          );
        } catch (e) {
          Logger.warning('Failed to fetch live WireGuard peers: $e');
        }
      }

      final wireguardData = synthesizeWireGuardData(
        interfaceDump: interfaceDump,
        uciNetworkConfig: uciNetworkConfig,
        liveWireGuardData: liveWireGuardData,
      );

      final wirelessStationsMap = <String, dynamic>{};
      final wirelessDevs =
          wirelessData ??
          (uciWirelessConfig is Map<String, dynamic>
              ? uciWirelessConfig
              : null);
      final ifnamesToQuery = <String>{};

      if (wirelessDevs is Map<String, dynamic>) {
        wirelessDevs.forEach((k, v) {
          if (v is Map<String, dynamic>) {
            final ifaces = v['interfaces'];
            if (ifaces is List) {
              for (final ifc in ifaces) {
                if (ifc is Map<String, dynamic>) {
                  final name =
                      ifc['ifname']?.toString() ?? ifc['section']?.toString();
                  if (name != null && name.isNotEmpty) {
                    ifnamesToQuery.add(name);
                  }
                }
              }
            } else if (v['ifname'] != null) {
              ifnamesToQuery.add(v['ifname'].toString());
            }
          }
        });
      }

      try {
        final devRes = await callOptionalRpc(
          object: 'iwinfo',
          method: 'devices',
        );
        final devData = getOptionalData(devRes, 'iwinfo.devices');
        if (devData is List) {
          for (final item in devData) {
            if (item != null && item.toString().isNotEmpty) {
              ifnamesToQuery.add(item.toString());
            }
          }
        }
      } catch (_) {}

      if (interfaceDump is Map<String, dynamic> &&
          interfaceDump['interface'] is List) {
        for (final ifc in interfaceDump['interface']) {
          if (ifc is Map<String, dynamic>) {
            final dev =
                ifc['device']?.toString() ?? ifc['l3_device']?.toString();
            if (dev != null &&
                (dev.contains('wlan') ||
                    dev.contains('phy') ||
                    dev.contains('wifi') ||
                    dev.contains('ath') ||
                    dev.contains('ra'))) {
              ifnamesToQuery.add(dev);
            }
          }
        }
      }

      final assocResults = await Future.wait(
        ifnamesToQuery.map((ifname) async {
          try {
            final res = await callOptionalRpc(
              object: 'iwinfo',
              method: 'assoclist',
              params: {'device': ifname},
            );
            return MapEntry(
              ifname,
              getOptionalData(res, 'iwinfo.assoclist.$ifname'),
            );
          } catch (_) {
            return MapEntry(ifname, null);
          }
        }),
      );

      for (final entry in assocResults) {
        if (entry.value != null) {
          wirelessStationsMap[entry.key] = entry.value;
        }
      }

      Map<String, dynamic>? ddnsData;
      if (uciDdnsRaw != null) {
        final parsedDdns = getOptionalData(uciDdnsRaw, 'uci.get ddns');
        if (parsedDdns is Map<String, dynamic>) {
          final values = parsedDdns['values'] is Map<String, dynamic>
              ? parsedDdns['values'] as Map<String, dynamic>
              : parsedDdns;
          ddnsData = Map<String, dynamic>.from(values);
        }
      }

      Map<String, dynamic>? sqmData;
      if (uciSqmRaw != null) {
        final parsedSqm = getOptionalData(uciSqmRaw, 'uci.get sqm');
        if (parsedSqm is Map<String, dynamic>) {
          final values = parsedSqm['values'] is Map<String, dynamic>
              ? parsedSqm['values'] as Map<String, dynamic>
              : parsedSqm;
          sqmData = Map<String, dynamic>.from(values);
        }
      }

      if (currentEpoch != _fetchEpoch ||
          targetRouterId != _routerService?.selectedRouter?.id) {
        Logger.info(
          'Discarding stale dashboard data for router $targetRouterId',
        );
        return;
      }

      _dashboardData = {
        'boardInfo': boardInfoData,
        'boardJson': _capabilities?.boardJson,
        'sysInfo': sysInfoData,
        'networkDevices': networkData,
        'interfaceDump': interfaceDump,
        'wireless': wirelessData ?? <String, dynamic>{},
        'wirelessStations': wirelessStationsMap,
        'dhcpLeases': dhcpLeasesRaw,
        'wan': extractWanData(interfaceDump),
        'uciWirelessConfig': uciWirelessConfig,
        'uciNetworkConfig': uciNetworkConfig,
        'uciDhcpConfig': uciDhcpConfig,
        'uciFirewallConfig': uciFirewallConfig,
        'packageManager': pkgMgrType,
        'installedPackages': null,
        'availablePackages': null,
        'cronJobs': cronRaw,
        'services': servicesData,
        'initScripts': initScriptsData,
        'mountPoints': mountPointsData ?? sysInfoData,
        'wireguard': wireguardData,
        'openvpn': openvpnData,
        'tailscale': tailscaleData,
        'nextdns': nextdnsData,
        'cloudflared': cloudflaredData,
        'https-dns-proxy': parsedHttpsDnsProxy,
        'stubby': parsedStubby,
        'smartdns': parsedSmartdns,
        'ddns': ddnsData,
        'sqm': sqmData,
        'temperature': temperatureData,
        '_lastUpdated': DateTime.now().millisecondsSinceEpoch,
      };

      final boardInfo = _asStringMap(_dashboardData?['boardInfo']);
      final hostname = boardInfo?['hostname']?.toString();
      if (hostname != null && hostname.isNotEmpty) {
        await _routerService?.updateSelectedRouterHostname(hostname);
      }

      _dashboardError = null;
      _updateConnectionStatus(DashboardConnectionStatus.connected);

      _startThroughputTimer();
      unawaited(_fetchPublicIps());
    } catch (e) {
      if (currentEpoch != _fetchEpoch ||
          targetRouterId != _routerService?.selectedRouter?.id) {
        Logger.info(
          'Ignoring error from stale dashboard fetch for router $targetRouterId',
        );
        return;
      }

      _activeFetchFuture = null;
      if (currentEpoch != _fetchEpoch ||
          targetRouterId != _routerService?.selectedRouter?.id) {
        return;
      }
      _updateConnectionStatus(DashboardConnectionStatus.disconnected);
      final errorMessage = e.toString();
      final lowerError = errorMessage.toLowerCase();
      if (lowerError.contains('access denied') ||
          lowerError.contains('permission denied') ||
          lowerError.contains('ubus error 6') ||
          lowerError.contains('ubus rpc error (6)') ||
          lowerError.contains('ubus code 6') ||
          lowerError.contains('-32002') ||
          lowerError.contains('http 403')) {
        _dashboardError = 'Access Denied: Check RPC permissions for this user.';
      } else {
        _dashboardError = 'Failed to fetch dashboard data: $e';
      }
      _notifyListeners();
      // Preserve cached _dashboardData if present so existing UI components remain populated during temporary network interruptions
    } finally {
      if (currentEpoch == _fetchEpoch &&
          targetRouterId == _routerService?.selectedRouter?.id) {
        _isDashboardLoading = false;
        _notifyListeners();
      }
    }
  }

  /// Maps an interface name to its actual Linux device name (e.g. eth0, br-lan)
  String? getDeviceNameForInterface(String interfaceName) {
    if (interfaceName.contains('(')) {
      final match = RegExp(r'\(([^)]+)\)').firstMatch(interfaceName);
      return match?.group(1);
    }

    final rawDump = _dashboardData?['interfaceDump'];
    if (rawDump is Map && rawDump['interface'] is List) {
      for (final interface in (rawDump['interface'] as List)) {
        if (interface is Map) {
          final ifname = interface['interface']?.toString();
          if (ifname == interfaceName) {
            final l3Dev = interface['l3_device']?.toString();
            final dev = interface['device']?.toString();
            if (l3Dev != null && l3Dev.isNotEmpty && !l3Dev.startsWith('@')) {
              return l3Dev;
            }
            if (dev != null && dev.isNotEmpty && !dev.startsWith('@')) {
              return dev;
            }
            final fallback = l3Dev ?? dev;
            if (fallback != null && fallback.isNotEmpty) {
              return fallback;
            }
          }
        }
      }
    }

    // Smart fallbacks for common OpenWrt logical interface names
    if (interfaceName == 'lan') return 'br-lan';
    if (interfaceName == 'wan') return 'eth0';

    return interfaceName;
  }

  static Map<String, dynamic>? extractWanData(
    Map<String, dynamic>? interfaceDump,
  ) {
    final rawInterfaces = interfaceDump?['interface'];
    if (rawInterfaces is! List) {
      return null;
    }
    try {
      for (final interface in rawInterfaces) {
        if (interface is! Map) continue;
        final routes = interface['route'];
        if (routes is List) {
          for (final route in routes) {
            if (route is Map &&
                route['target'] == '0.0.0.0' &&
                route['mask'] == 0) {
              return _asStringMap(interface);
            }
          }
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// Multi-source synthesis of WireGuard interfaces and peers from interfaceDump,
  /// UCI network configuration, and live LuCI WireGuard stats.
  static Map<String, dynamic> synthesizeWireGuardData({
    required dynamic interfaceDump,
    required dynamic uciNetworkConfig,
    Map<String, dynamic>? liveWireGuardData,
  }) {
    final wireguardData = <String, Map<String, dynamic>>{};

    // 1. Scan interfaceDump for WireGuard interfaces
    List<dynamic>? interfaces;
    if (interfaceDump is Map && interfaceDump['interface'] is List) {
      interfaces = interfaceDump['interface'] as List;
    } else if (interfaceDump is List) {
      interfaces = interfaceDump;
    }

    if (interfaces != null) {
      for (final item in interfaces) {
        if (item is Map<String, dynamic>) {
          final ifname = item['interface']?.toString() ?? '';
          final proto = item['proto']?.toString().toLowerCase() ?? '';
          final dev =
              (item['device'] ?? item['l3_device'])?.toString() ?? ifname;
          final isUp =
              item['up'] == true || item['up'] == 1 || item['up'] == '1';

          if (ifname.isNotEmpty &&
              (proto == 'wireguard' || dev.toLowerCase().startsWith('wg'))) {
            wireguardData[ifname] = {
              'interface': ifname,
              'device': dev,
              'public_key': '',
              'listen_port': 51820,
              'up': isUp,
              'peers': <String, dynamic>{},
            };
          }
        }
      }
    }

    // 2. Scan UCI network configuration for interface and peer sections
    if (uciNetworkConfig is Map) {
      final uciValues = uciNetworkConfig['values'] is Map
          ? uciNetworkConfig['values'] as Map
          : uciNetworkConfig;

      // 2a. Identify WireGuard interface sections
      uciValues.forEach((secName, sec) {
        if (sec is Map) {
          final proto = sec['proto']?.toString().toLowerCase();
          if (proto == 'wireguard') {
            final name = sec['.name']?.toString() ?? secName.toString();
            final dev = sec['device']?.toString() ?? name;
            final listenPort =
                int.tryParse(sec['listen_port']?.toString() ?? '') ?? 51820;

            if (wireguardData.containsKey(name)) {
              if (sec['listen_port'] != null) {
                wireguardData[name]!['listen_port'] = listenPort;
              }
            } else {
              wireguardData[name] = {
                'interface': name,
                'device': dev,
                'public_key': '',
                'listen_port': listenPort,
                'up': false,
                'peers': <String, dynamic>{},
              };
            }
          }
        }
      });

      // 2b. Identify WireGuard peer sections
      uciValues.forEach((secName, sec) {
        if (sec is Map) {
          final type = sec['.type']?.toString() ?? '';
          final pubKey = sec['public_key']?.toString();
          final isPeerSection =
              type.startsWith('wireguard_') ||
              type == 'wireguard_peer' ||
              (pubKey != null && pubKey.isNotEmpty);

          if (isPeerSection && pubKey != null && pubKey.isNotEmpty) {
            String targetIface = '';
            if (sec['interface'] != null) {
              targetIface = sec['interface'].toString();
            } else if (type.startsWith('wireguard_') &&
                type != 'wireguard_peer') {
              targetIface = type.substring('wireguard_'.length);
            } else if (wireguardData.length == 1) {
              targetIface = wireguardData.keys.first;
            } else if (wireguardData.isNotEmpty) {
              targetIface = wireguardData.keys.first;
            } else {
              targetIface = 'wg0';
            }

            if (!wireguardData.containsKey(targetIface)) {
              wireguardData[targetIface] = {
                'interface': targetIface,
                'device': targetIface,
                'public_key': '',
                'listen_port': 51820,
                'up': false,
                'peers': <String, dynamic>{},
              };
            }

            final endpointHost = sec['endpoint_host']?.toString() ?? '';
            final endpointPort = sec['endpoint_port']?.toString();
            final endpoint = endpointHost.isNotEmpty
                ? (endpointPort != null
                      ? '$endpointHost:$endpointPort'
                      : endpointHost)
                : 'N/A';

            final allowedIps = <String>[];
            final rawAllowed = sec['allowed_ips'];
            if (rawAllowed is List) {
              allowedIps.addAll(rawAllowed.map((e) => e.toString()));
            } else if (rawAllowed != null) {
              allowedIps.add(rawAllowed.toString());
            }

            final peers =
                wireguardData[targetIface]!['peers'] as Map<String, dynamic>;
            peers[pubKey] = {
              'public_key': pubKey,
              'endpoint': endpoint,
              'allowed_ips': allowedIps,
              'last_handshake': 0,
              'rx_bytes': 0,
              'tx_bytes': 0,
            };
          }
        }
      });
    }

    // 3. Merge live stats if available
    if (liveWireGuardData != null && liveWireGuardData.isNotEmpty) {
      liveWireGuardData.forEach((liveKey, liveVal) {
        if (liveVal is Map<String, dynamic>) {
          String? matchedKey;
          if (wireguardData.containsKey(liveKey)) {
            matchedKey = liveKey;
          } else {
            for (final entry in wireguardData.entries) {
              if (entry.value['device'] == liveKey ||
                  (liveVal['device'] != null &&
                      entry.value['device'] == liveVal['device']) ||
                  (liveVal['interface'] != null &&
                      entry.key == liveVal['interface'])) {
                matchedKey = entry.key;
                break;
              }
            }
          }

          if (matchedKey == null) {
            matchedKey = liveKey;
            wireguardData[matchedKey] = Map<String, dynamic>.from(liveVal);
          } else {
            final ifaceMap = wireguardData[matchedKey]!;
            if (liveVal['public_key'] != null &&
                liveVal['public_key'].toString().isNotEmpty) {
              ifaceMap['public_key'] = liveVal['public_key'];
            }
            if (liveVal['listen_port'] != null) {
              ifaceMap['listen_port'] = liveVal['listen_port'];
            }
            if (liveVal['up'] != null) {
              ifaceMap['up'] =
                  liveVal['up'] == true ||
                  liveVal['up'] == 1 ||
                  liveVal['up'] == '1';
            }

            final livePeers = liveVal['peers'];
            if (ifaceMap['peers'] is! Map) {
              ifaceMap['peers'] = <String, dynamic>{};
            }
            final existingPeers = ifaceMap['peers'] is Map<String, dynamic>
                ? ifaceMap['peers'] as Map<String, dynamic>
                : (ifaceMap['peers'] = Map<String, dynamic>.from(
                    ifaceMap['peers'] as Map,
                  ));
            if (livePeers is Map) {
              livePeers.forEach((pKey, pVal) {
                if (pVal is Map) {
                  final pValMap = Map<String, dynamic>.from(pVal);
                  if (existingPeers.containsKey(pKey) &&
                      existingPeers[pKey] is Map) {
                    final pExisting =
                        existingPeers[pKey] is Map<String, dynamic>
                        ? existingPeers[pKey] as Map<String, dynamic>
                        : (existingPeers[pKey] = Map<String, dynamic>.from(
                            existingPeers[pKey] as Map,
                          ));
                    if (pValMap['endpoint'] != null &&
                        pValMap['endpoint'] != 'N/A') {
                      pExisting['endpoint'] = pValMap['endpoint'];
                    }
                    if (pValMap['last_handshake'] != null &&
                        pValMap['last_handshake'] != 0) {
                      pExisting['last_handshake'] = pValMap['last_handshake'];
                    }
                    pExisting['rx_bytes'] =
                        pValMap['rx_bytes'] ?? pExisting['rx_bytes'] ?? 0;
                    pExisting['tx_bytes'] =
                        pValMap['tx_bytes'] ?? pExisting['tx_bytes'] ?? 0;
                    if (pValMap['allowed_ips'] is List &&
                        (pValMap['allowed_ips'] as List).isNotEmpty) {
                      pExisting['allowed_ips'] = pValMap['allowed_ips'];
                    }
                  } else {
                    existingPeers[pKey.toString()] = pValMap;
                  }
                }
              });
            }
          }
        }
      });
    }

    return wireguardData;
  }

  /// Multi-source synthesis of OpenVPN instances, computing runtime status
  /// from network devices, interfaceDump, and service states.
  static Map<String, dynamic> synthesizeOpenVpnData({
    required dynamic uciOpenvpnRaw,
    required dynamic interfaceDump,
    required dynamic networkDevices,
    required dynamic servicesData,
    required dynamic initScriptsData,
  }) {
    final openvpnData = <String, Map<String, dynamic>>{};

    // 1. Gather all UP network devices
    final activeDevices = <String>{};
    if (interfaceDump is Map && interfaceDump['interface'] is List) {
      for (final iface in interfaceDump['interface'] as List) {
        if (iface is Map<String, dynamic>) {
          final isUp =
              iface['up'] == true || iface['up'] == 1 || iface['up'] == '1';
          if (isUp) {
            if (iface['device'] != null) {
              activeDevices.add(iface['device'].toString().toLowerCase());
            }
            if (iface['l3_device'] != null) {
              activeDevices.add(iface['l3_device'].toString().toLowerCase());
            }
            if (iface['interface'] != null) {
              activeDevices.add(iface['interface'].toString().toLowerCase());
            }
          }
        }
      }
    }
    if (networkDevices is Map<String, dynamic>) {
      networkDevices.forEach((devName, devInfo) {
        if (devInfo is Map<String, dynamic>) {
          final isUp =
              devInfo['up'] == true ||
              devInfo['up'] == 1 ||
              devInfo['up'] == '1';
          final flags = devInfo['flags'];
          final hasUpFlag = flags is List && flags.contains('UP');
          if (isUp || hasUpFlag) {
            activeDevices.add(devName.toLowerCase());
          }
        }
      });
    }

    final anyTunTapActive = activeDevices.any(
      (d) => d.startsWith('tun') || d.startsWith('tap'),
    );

    // 2. Check service status
    bool isServiceRunning = false;
    if (servicesData is Map<String, dynamic>) {
      final ovpnSvc = servicesData['openvpn'];
      if (ovpnSvc is Map &&
          (ovpnSvc['running'] == true || ovpnSvc['running'] == 1)) {
        isServiceRunning = true;
      }
    }

    // 3. Parse UCI openvpn config
    if (uciOpenvpnRaw != null) {
      dynamic parsedOpenvpn = uciOpenvpnRaw;
      if (parsedOpenvpn is List &&
          parsedOpenvpn.length > 1 &&
          parsedOpenvpn[0] == 0) {
        parsedOpenvpn = parsedOpenvpn[1];
      }
      if (parsedOpenvpn is Map<String, dynamic>) {
        final values = parsedOpenvpn['values'] is Map<String, dynamic>
            ? parsedOpenvpn['values'] as Map<String, dynamic>
            : parsedOpenvpn;

        values.forEach((name, sec) {
          if (sec is Map<String, dynamic>) {
            final type = sec['.type']?.toString();
            if (type == 'openvpn' || type == 'instance' || type == null) {
              final instanceMap = Map<String, dynamic>.from(sec);

              // Enabled by default unless explicitly disabled
              final enabledVal = instanceMap['enabled'];
              final disabledVal = instanceMap['disabled'];
              final isEnabled =
                  enabledVal != '0' &&
                  enabledVal != false &&
                  disabledVal != '1' &&
                  disabledVal != true;
              instanceMap['enabled'] = isEnabled ? '1' : '0';

              // Dynamic running check
              final dev = (instanceMap['dev'] ?? '').toString().toLowerCase();
              final nameLower = name.toLowerCase();
              final hasMatchingDevice =
                  dev.isNotEmpty && activeDevices.contains(dev);
              final hasMatchingName = activeDevices.contains(nameLower);

              final isRunning =
                  (instanceMap['running'] == true ||
                      instanceMap['running'] == 1) ||
                  hasMatchingDevice ||
                  hasMatchingName ||
                  (isEnabled && anyTunTapActive) ||
                  (isEnabled && isServiceRunning);

              instanceMap['running'] = isRunning;
              openvpnData[name] = instanceMap;
            }
          }
        });
      }
    }

    // 4. Scan interfaceDump for OpenVPN interfaces not configured in UCI
    if (interfaceDump is Map && interfaceDump['interface'] is List) {
      for (final iface in interfaceDump['interface'] as List) {
        if (iface is Map<String, dynamic>) {
          final proto = iface['proto']?.toString().toLowerCase() ?? '';
          final ifname = iface['interface']?.toString() ?? '';
          final dev =
              (iface['device'] ?? iface['l3_device'])
                  ?.toString()
                  .toLowerCase() ??
              '';
          final isUp =
              iface['up'] == true || iface['up'] == 1 || iface['up'] == '1';

          if (proto == 'openvpn' ||
              dev.startsWith('tun') ||
              dev.startsWith('tap') ||
              ifname.toLowerCase().contains('openvpn') ||
              ifname.toLowerCase().contains('ovpn')) {
            final key = ifname.isNotEmpty ? ifname : dev;
            if (key.isNotEmpty && !openvpnData.containsKey(key)) {
              openvpnData[key] = {
                '.type': 'openvpn',
                '.name': key,
                'dev': dev.isNotEmpty ? dev : 'tun',
                'proto': 'udp',
                'enabled': '1',
                'running': isUp,
              };
            }
          }
        }
      }
    }

    return openvpnData;
  }

  /// Parses raw UCI text (as found in /etc/config/*) into a Map structure
  /// matching OpenWrt's `uci.get` JSON RPC response format: `{'values': {section_name: {...}}}`.
  static Map<String, dynamic> parseUciText(String uciContent) {
    final values = <String, Map<String, dynamic>>{};
    Map<String, dynamic>? currentSection;
    int anonIndex = 0;

    String cleanVal(String raw) {
      var s = raw.trim();
      if ((s.startsWith("'") && s.endsWith("'")) ||
          (s.startsWith('"') && s.endsWith('"'))) {
        if (s.length >= 2) {
          s = s.substring(1, s.length - 1);
        }
      }
      return s;
    }

    final lines = uciContent.split('\n');
    for (final rawLine in lines) {
      var line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;

      // Strip trailing comment if outside quotes
      final hashIdx = line.indexOf('#');
      if (hashIdx > 0) {
        final singleQuotes = "'".allMatches(line.substring(0, hashIdx)).length;
        final doubleQuotes = '"'.allMatches(line.substring(0, hashIdx)).length;
        if (singleQuotes % 2 == 0 && doubleQuotes % 2 == 0) {
          line = line.substring(0, hashIdx).trim();
        }
      }

      if (line.startsWith('config ')) {
        final rest = line.substring(7).trim();
        final tokens = <String>[];
        final tokenRegex = RegExp(r'''[^\s"']+|"([^"]*)"|'([^']*)' ''');
        for (final match in tokenRegex.allMatches(rest)) {
          tokens.add(cleanVal(match.group(0)!));
        }

        if (tokens.isNotEmpty) {
          final type = tokens[0];
          final name = tokens.length > 1 && tokens[1].isNotEmpty
              ? tokens[1]
              : 'cfg${anonIndex.toString().padLeft(6, '0')}';
          final isAnon = tokens.length <= 1 || tokens[1].isEmpty;
          if (isAnon) anonIndex++;

          currentSection = <String, dynamic>{
            '.type': type,
            '.name': name,
            '.anonymous': isAnon,
          };
          values[name] = currentSection;
        }
      } else if (line.startsWith('option ') && currentSection != null) {
        final rest = line.substring(7).trim();
        final firstSpace = rest.indexOf(RegExp(r'\s'));
        if (firstSpace != -1) {
          final key = rest.substring(0, firstSpace).trim();
          final val = cleanVal(rest.substring(firstSpace + 1));
          currentSection[key] = val;
        }
      } else if (line.startsWith('list ') && currentSection != null) {
        final rest = line.substring(5).trim();
        final firstSpace = rest.indexOf(RegExp(r'\s'));
        if (firstSpace != -1) {
          final key = rest.substring(0, firstSpace).trim();
          final val = cleanVal(rest.substring(firstSpace + 1));
          if (currentSection[key] is! List) {
            currentSection[key] = <String>[];
          }
          (currentSection[key] as List).add(val);
        }
      }
    }

    return {'values': values};
  }

  static Map<String, dynamic>? _parseUciChunk(String chunk) {
    if (chunk.isEmpty) return null;
    final trimmed = chunk.trim();
    final firstBrace = trimmed.indexOf('{');
    final lastBrace = trimmed.lastIndexOf('}');
    if (firstBrace != -1 && lastBrace != -1 && lastBrace > firstBrace) {
      try {
        final jsonSub = trimmed.substring(firstBrace, lastBrace + 1);
        final decoded = jsonDecode(jsonSub);
        if (decoded is Map<String, dynamic>) {
          return decoded;
        }
      } catch (_) {}
    }
    if (trimmed.contains('config ')) {
      return parseUciText(trimmed);
    }
    return null;
  }

  @visibleForTesting
  static Map<String, dynamic>? parseUciChunkForTesting(String chunk) =>
      _parseUciChunk(chunk);

  final Map<String, (DateTime, Map<String, dynamic>)> _sshFallbackCache = {};
  final Map<String, Future<Map<String, dynamic>>> _inFlightSshFallbacks = {};
  final Map<String, int> _standaloneSshPortByRouter = {};

  DashboardSshFallbackScope? _captureSshFallbackScope(String ip) {
    final trimmedIp = ip.trim();
    if (trimmedIp.isEmpty) return null;

    final externalScope = _sshFallbackScopeRef?.call();
    if (externalScope != null) {
      if (externalScope.targetIp != trimmedIp) {
        return null;
      }
      return externalScope;
    }

    final selected = _routerService?.selectedRouter;
    if (_resolveSshConnection != null) {
      if (selected == null || selected.ipAddress.trim() != trimmedIp) {
        return null;
      }
      return DashboardSshFallbackScope(
        routerId: selected.id,
        targetIp: trimmedIp,
        sessionEpoch: _fetchEpoch,
        sshGeneration: 0,
        sshConfigRevision: 0,
        discoveryRevision: 0,
        storageEpoch: SecureStorageService.currentSshStorageEpoch,
      );
    }

    final allRouters = _routerService?.routers ?? [];
    final router = (selected?.ipAddress.trim() == trimmedIp)
        ? selected
        : allRouters.where((r) => r.ipAddress.trim() == trimmedIp).firstOrNull;
    if (router == null) return null;
    return DashboardSshFallbackScope(
      routerId: router.id,
      targetIp: trimmedIp,
      sessionEpoch: _fetchEpoch,
      sshGeneration: 0,
      sshConfigRevision: 0,
      discoveryRevision: 0,
      storageEpoch: SecureStorageService.currentSshStorageEpoch,
    );
  }

  Future<int> _resolveStandaloneSshPort(
    String routerKey,
    String ip,
    bool useHttps,
  ) async {
    final cached = _standaloneSshPortByRouter[routerKey];
    if (cached != null) return cached;

    final api = _apiService;
    final auth = _authService?.sysauth;
    if (api != null &&
        auth != null &&
        auth.isNotEmpty &&
        api is! MockApiService) {
      try {
        final res = await api
            .call(
              ip,
              auth,
              useHttps,
              object: 'uci',
              method: 'get',
              params: const {'config': 'dropbear'},
            )
            .timeout(const Duration(seconds: 4));
        final cfg = SshTargetHelper.inspectDropbearConfig(res);
        if (cfg.isAvailable) {
          _standaloneSshPortByRouter[routerKey] = cfg.port;
          return cfg.port;
        }
      } catch (_) {}
    }
    return 22;
  }

  Future<Map<String, dynamic>> _fetchUciConfigsViaSsh(
    String ip, {
    bool force = false,
  }) {
    final capturedScope = _captureSshFallbackScope(ip);
    if (capturedScope == null) {
      if (_resolveSshConnection != null) {
        Logger.warning(
          'SSH fallback aborted: target $ip no longer matches active router',
        );
      } else {
        Logger.warning(
          'SSH fallback aborted: no matching router profile for $ip',
        );
      }
      return Future.value(<String, dynamic>{});
    }

    final scopeKey = capturedScope.scopeKey;
    if (!force) {
      final cached = _sshFallbackCache[scopeKey];
      final now = DateTime.now();
      if (cached != null &&
          now.difference(cached.$1) < const Duration(seconds: 45)) {
        return Future.value(cached.$2);
      }
    }

    if (_sshService == null) return Future.value(<String, dynamic>{});

    // Coalesce simultaneous requests for the exact same router, session, and
    // effective SSH settings revision BEFORE reading credentials or connecting.
    final inFlight = _inFlightSshFallbacks[scopeKey];
    if (inFlight != null) {
      return inFlight;
    }

    late final Future<Map<String, dynamic>> future;
    future = _executeFetchUciConfigsViaSsh(ip, capturedScope, scopeKey)
        .whenComplete(() {
          if (identical(_inFlightSshFallbacks[scopeKey], future)) {
            _inFlightSshFallbacks.remove(scopeKey);
          }
        });
    _inFlightSshFallbacks[scopeKey] = future;
    return future;
  }

  Future<Map<String, dynamic>> _executeFetchUciConfigsViaSsh(
    String ip,
    DashboardSshFallbackScope capturedScope,
    String scopeKey,
  ) async {
    final result = <String, dynamic>{};
    final ssh = _sshService;
    if (ssh == null) return result;

    const delimiter = '===UCI_CONFIG_DELIMITER===';
    const cmd =
        'ubus call uci get \'{"config":"nextdns"}\' 2>/dev/null || cat /etc/config/nextdns 2>/dev/null; '
        'echo \'$delimiter\'; '
        'ubus call uci get \'{"config":"cloudflared"}\' 2>/dev/null || cat /etc/config/cloudflared 2>/dev/null; '
        'echo \'$delimiter\'; '
        'ubus call uci get \'{"config":"openvpn"}\' 2>/dev/null || cat /etc/config/openvpn 2>/dev/null; '
        'echo \'$delimiter\'; '
        'ubus call uci get \'{"config":"https-dns-proxy"}\' 2>/dev/null || cat /etc/config/https-dns-proxy 2>/dev/null; '
        'echo \'$delimiter\'; '
        'ubus call uci get \'{"config":"stubby"}\' 2>/dev/null || cat /etc/config/stubby 2>/dev/null; '
        'echo \'$delimiter\'; '
        'ubus call uci get \'{"config":"smartdns"}\' 2>/dev/null || cat /etc/config/smartdns 2>/dev/null; '
        'echo \'$delimiter\'; '
        'if [ -x /usr/sbin/tailscale ]; then /usr/sbin/tailscale status --json 2>/dev/null; '
        'elif command -v tailscale >/dev/null 2>&1; then tailscale status --json 2>/dev/null; '
        'elif [ -f /etc/config/tailscale ]; then cat /etc/config/tailscale 2>/dev/null; fi';

    String? resolvedScopeRouterId;
    int? resolvedScopeGen;

    bool isScopeCurrent() {
      final latestScope = _captureSshFallbackScope(ip);
      if (latestScope == null || latestScope != capturedScope) {
        return false;
      }
      final scopeRouterId = resolvedScopeRouterId;
      final scopeGen = resolvedScopeGen;
      if (scopeRouterId != null &&
          scopeGen != null &&
          _isSshResolutionCurrent != null &&
          !_isSshResolutionCurrent(scopeRouterId, scopeGen)) {
        return false;
      }
      return true;
    }

    try {
      final selected = _routerService?.selectedRouter;
      final SshCommandResult res;

      if (_resolveSshConnection != null) {
        if (selected == null ||
            selected.id != capturedScope.routerId ||
            selected.ipAddress.trim() != ip.trim()) {
          Logger.warning(
            'SSH fallback aborted: target $ip no longer matches active router',
          );
          return result;
        }
        final resolved = await _resolveSshConnection(routerId: selected.id);
        if (resolved == null ||
            resolved.isCancelled ||
            !resolved.hasValidSettings ||
            !isScopeCurrent()) {
          if (resolved != null && resolved.errorMessage != null) {
            Logger.warning('SSH fallback aborted: ${resolved.errorMessage}');
          }
          return result;
        }
        resolvedScopeRouterId = resolved.routerId;
        resolvedScopeGen = resolved.generation;
        if (!isScopeCurrent()) {
          return result;
        }
        final cfg = resolved.takeCredentialsSnapshot();
        if (cfg == null ||
            !cfg.canAttemptConnection(
              selected,
              isForegroundInteractive: false,
            )) {
          Logger.warning(
            'SSH fallback skipped for ${selected.ipAddress}: usable non-interactive SSH credentials unavailable',
          );
          return result;
        }
        final effectiveUser = cfg.effectiveUsername(selected);
        final effectivePass = cfg.effectivePassword(selected);

        res = await executeSshCommandWithAuthFallback(
          ssh,
          host: resolved.normalizedHost,
          username: effectiveUser,
          password: effectivePass,
          port: resolved.port,
          command: cmd,
          timeout: const Duration(seconds: 4),
          authOptions: SshAuthOptions(
            authMethod: cfg.authMethod,
            privateKeyPem: cfg.privateKeyPem,
            keyPassphrase: cfg.keyPassphrase,
            isForegroundInteractive: false,
          ),
        );
      } else {
        // Legacy standalone test seam when DashboardController is constructed directly.
        final allRouters = _routerService?.routers ?? [];
        final router = (selected?.ipAddress.trim() == ip.trim())
            ? selected
            : allRouters
                  .where((r) => r.ipAddress.trim() == ip.trim())
                  .firstOrNull;
        if (router == null || router.id != capturedScope.routerId) {
          Logger.warning(
            'SSH fallback aborted: no matching router profile for $ip',
          );
          return result;
        }

        final username = router.username;
        String? password = router.password;
        if (password.isEmpty) {
          final creds = await _secureStorageService.getCredentialsForHost(
            ip,
            router.useHttps,
          );
          if (!isScopeCurrent()) return result;
          if (creds['password'] != null && creds['password']!.isNotEmpty) {
            password = creds['password'];
          }
        }
        if (password == null || password.isEmpty) {
          final storedRouters = await _secureStorageService.getRouters();
          if (!isScopeCurrent()) return result;
          final match = storedRouters
              .where((r) => r.ipAddress.trim() == ip.trim())
              .firstOrNull;
          if (match != null && match.password.isNotEmpty) {
            password = match.password;
          }
        }
        if (password == null || password.isEmpty) {
          Logger.warning('SSH fallback aborted: no password found for $ip');
          return result;
        }

        final port = await _resolveStandaloneSshPort(
          router.id,
          ip,
          router.useHttps,
        );
        if (!isScopeCurrent()) return result;

        res = await ssh.executeCommand(
          host: SshTargetHelper.extractHost(ip),
          username: username,
          password: password,
          port: port,
          command: cmd,
          timeout: const Duration(seconds: 4),
        );
      }

      if (!isScopeCurrent()) {
        return result;
      }

      if (res.success && res.stdout.isNotEmpty) {
        final parts = res.stdout.split(delimiter);
        if (parts.isNotEmpty) {
          final nextdnsChunk = parts[0].trim();
          final nextdnsMap = _parseUciChunk(nextdnsChunk);
          if (nextdnsMap != null) {
            result['nextdns'] = nextdnsMap;
          }
        }
        if (parts.length > 1) {
          final cfChunk = parts[1].trim();
          final cfMap = _parseUciChunk(cfChunk);
          if (cfMap != null) {
            result['cloudflared'] = cfMap;
          }
        }
        if (parts.length > 2) {
          final openvpnChunk = parts[2].trim();
          final openvpnMap = _parseUciChunk(openvpnChunk);
          if (openvpnMap != null) {
            result['openvpn'] = openvpnMap;
          }
        }
        if (parts.length > 3) {
          final hdpChunk = parts[3].trim();
          final hdpMap = _parseUciChunk(hdpChunk);
          if (hdpMap != null) {
            result['https-dns-proxy'] = hdpMap;
          }
        }
        if (parts.length > 4) {
          final stubbyChunk = parts[4].trim();
          final stubbyMap = _parseUciChunk(stubbyChunk);
          if (stubbyMap != null) {
            result['stubby'] = stubbyMap;
          }
        }
        if (parts.length > 5) {
          final smartdnsChunk = parts[5].trim();
          final smartdnsMap = _parseUciChunk(smartdnsChunk);
          if (smartdnsMap != null) {
            result['smartdns'] = smartdnsMap;
          }
        }
        if (parts.length > 6) {
          final tsChunk = parts[6].trim();
          if (tsChunk.isNotEmpty) {
            if (tsChunk.startsWith('{')) {
              final tsMap = _parseUciChunk(tsChunk);
              if (tsMap != null) {
                result['tailscale_exec'] = {'stdout': jsonEncode(tsMap)};
              }
            } else if (tsChunk.contains('config ')) {
              final tsMap = _parseUciChunk(tsChunk);
              if (tsMap != null) {
                result['tailscale'] = tsMap;
              }
            } else if (!tsChunk.contains(' ')) {
              result['tailscale_exec'] = {'stdout': tsChunk};
            }
          }
        }
      }

      if (isScopeCurrent()) {
        _sshFallbackCache[scopeKey] = (DateTime.now(), result);
      }
    } catch (e) {
      Logger.warning('SSH fallback for UCI configs failed: $e');
      if (isScopeCurrent()) {
        _sshFallbackCache[scopeKey] = (DateTime.now(), result);
      }
    }
    return result;
  }

  @visibleForTesting
  Future<Map<String, dynamic>> fetchUciConfigsViaSshForTesting(
    String ip, {
    bool force = false,
  }) => _fetchUciConfigsViaSsh(ip, force: force);
}
