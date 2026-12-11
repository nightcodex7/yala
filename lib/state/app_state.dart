// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/config/app_config.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/services/throughput_service.dart';
import 'package:yet_another_luci_app/state/controllers/throughput_controller.dart';
import 'package:yet_another_luci_app/state/controllers/dashboard_controller.dart';
import 'package:yet_another_luci_app/state/controllers/package_controller.dart';
import 'package:yet_another_luci_app/state/controllers/network_actions_controller.dart';
import 'package:yet_another_luci_app/state/controllers/client_controller.dart';
import 'package:yet_another_luci_app/state/controllers/session_controller.dart';
import 'package:yet_another_luci_app/models/rpc_result.dart';
import 'package:yet_another_luci_app/models/client.dart';
import 'package:yet_another_luci_app/models/client_speed_limit.dart';
import 'package:yet_another_luci_app/modules/parental_controls/models/parental_profile.dart';
import 'package:yet_another_luci_app/modules/parental_controls/models/parental_controls_store.dart';
import 'package:yet_another_luci_app/modules/parental_controls/controllers/parental_controls_controller.dart';
import 'package:yet_another_luci_app/modules/adguard_home/controllers/adguard_controller.dart';
import 'package:yet_another_luci_app/modules/diagnostics/controllers/speed_test_controller.dart';
import 'package:yet_another_luci_app/modules/sqm/controllers/sqm_controller.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/dashboard_preferences.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/operation_queue.dart';
import 'package:yet_another_luci_app/services/service_factory.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';
import 'package:yet_another_luci_app/utils/logger.dart';
import 'package:yet_another_luci_app/utils/os_platform_integration.dart';
import 'package:yet_another_luci_app/modules/package_manager/models/package_info.dart';
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/models/network_topology.dart';
import 'package:yet_another_luci_app/models/network_access_policy.dart';
import 'package:yet_another_luci_app/modules/firewall_security/models/firewall_info.dart';
import 'package:yet_another_luci_app/modules/firewall_security/utils/firewall_validator.dart';
import 'package:yet_another_luci_app/modules/services_system/models/ddns_info.dart';
import 'package:yet_another_luci_app/modules/sqm/models/sqm_queue.dart';
import 'package:yet_another_luci_app/modules/wireless_management/models/wireless_info.dart';
import 'package:yet_another_luci_app/modules/dhcp_dns/models/dhcp_dns_info.dart';
import 'package:yet_another_luci_app/modules/diagnostics/models/flush_dns_result.dart';
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import 'package:yet_another_luci_app/utils/self_device_guard.dart';
import 'package:yet_another_luci_app/utils/ssh_connection_resolver.dart';
import 'package:yet_another_luci_app/modules/firewall_security/services/firewall_policy_translator.dart';
import 'package:yet_another_luci_app/services/client_policy_schedule_service.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/utils/client_naming_helper.dart';
import 'package:yet_another_luci_app/utils/ssh_foreground_diagnostics.dart';
import 'package:yet_another_luci_app/utils/ssh_target_helper.dart';

enum RouterConnectionStatus { connected, reconnecting, disconnected }

enum RpcRepairMethod { verifiedAlready, httpRpc, sshFallback, mock, none }

enum RpcRepairFailureReason {
  noRouter,
  missingPassword,
  sshDisabled,
  sshPasswordAuthDisabled,
  sshAuthFailed,
  sshConnectionRefused,
  sshTimedOut,
  localNetworkPermissionBlocked,
  sshUnreachable,
  aclWriteFailed,
  notRoot,
  notUhttpdServer,
  noPackageManager,
  readOnlyFilesystem,
  insufficientSpace,
  packageFeedUnreachable,
  packageNotFound,
  packageManagerLocked,
  packageInstallFailed,
  uhttpdConfigFailed,
  serviceRestartFailed,
  postRepairVerificationFailed,
  sshUncertainOutcome,
  unknown,
}

class RpcRepairResult {
  final bool success;
  final RpcRepairMethod method;
  final RpcRepairFailureReason? failureReason;
  final int? sshPort;
  final String? diagnosticMessage;
  final String? warningMessage;

  const RpcRepairResult({
    required this.success,
    required this.method,
    this.failureReason,
    this.sshPort,
    this.diagnosticMessage,
    this.warningMessage,
  });

  const RpcRepairResult.success(
    this.method, {
    this.sshPort,
    this.warningMessage,
  }) : success = true,
       failureReason = null,
       diagnosticMessage = null;

  const RpcRepairResult.failure(
    RpcRepairFailureReason this.failureReason,
    String this.diagnosticMessage, {
    this.method = RpcRepairMethod.none,
    this.sshPort,
  }) : success = false,
       warningMessage = null;
}

class _RouterCommand {
  final String command;
  final List<String> args;

  const _RouterCommand(this.command, this.args);
}

class _RepairExecutionScope {
  final model.Router? router;
  final IApiService? apiService;
  final IAuthService? authService;
  final int sessionEpoch;
  final int sshGeneration;
  final bool wasReviewerMode;

  const _RepairExecutionScope({
    required this.router,
    required this.apiService,
    required this.authService,
    required this.sessionEpoch,
    required this.sshGeneration,
    required this.wasReviewerMode,
  });

  String get routerId => router?.id ?? '_no_router_';
  String get dedupKey => '$routerId|$sessionEpoch|$sshGeneration';
}

class AppState extends ChangeNotifier {
  static AppState? _instance;

  late final SecureStorageService _secureStorageService;
  IApiService? _apiService;
  IAuthService? _authService;
  IBiometricAuthService? _biometricAuthService;
  ISshService? _sshService;
  RouterService? _routerService;
  int _lifecycleBackgroundEpoch = 0;

  ISshService? get sshService => _sshService;
  IBiometricAuthService? get biometricAuthService => _biometricAuthService;
  int get lifecycleBackgroundEpoch => _lifecycleBackgroundEpoch;

  @visibleForTesting
  void setSshServiceForTesting(ISshService service) {
    _sshService = service;
    _sshResolver.invalidateAll();
  }

  @visibleForTesting
  void setApiServiceForTesting(IApiService service) {
    _apiService = service;
    _sshResolver.invalidateAll();
  }

  @visibleForTesting
  void setAuthServiceForTesting(IAuthService service) {
    _authService = service;
    _sshResolver.invalidateAll();
  }

  @visibleForTesting
  void resetSshCachesForTesting() {
    _sshResolver.invalidateAll();
    _dashboardController?.clearSshFallbackCache();
  }

  @visibleForTesting
  void setBiometricAuthServiceForTesting(IBiometricAuthService service) =>
      _biometricAuthService = service;

  @visibleForTesting
  void setBiometricPreferencesForTesting(BiometricPreferences prefs) {
    _sessionController?.setBiometricPreferencesForTesting(prefs);
  }

  @visibleForTesting
  void setBiometricPreferencesHydratedForTesting(bool hydrated) {
    _sessionController?.setBiometricPreferencesHydratedForTesting(hydrated);
  }

  @visibleForTesting
  void resetBiometricLoginAttemptsForTesting() {
    _sessionController?.resetBiometricLoginAttemptsForTesting();
  }

  @visibleForTesting
  void setDashboardDataForTesting(Map<String, dynamic>? data) {
    _dashboardController?.setDashboardDataForTesting(data);
    notifyListeners();
  }

  @visibleForTesting
  void setIsDashboardLoadingForTesting(bool loading) {
    _dashboardController?.setIsDashboardLoadingForTesting(loading);
    notifyListeners();
  }

  @visibleForTesting
  DashboardController get dashboardControllerForTesting =>
      _dashboardController!;

  @visibleForTesting
  void setCapabilitiesForTesting(RouterCapabilities? capabilities) {
    _dashboardController?.setCapabilitiesForTesting(capabilities);
    notifyListeners();
  }

  @visibleForTesting
  void setDashboardPreferencesForTesting(DashboardPreferences prefs) {
    _sessionController?.setDashboardPreferencesForTesting(prefs);
    notifyListeners();
  }

  @visibleForTesting
  void setConnectionStatusForTesting(RouterConnectionStatus status) {
    _connectionStatus = status;
    notifyListeners();
  }

  @visibleForTesting
  void notifyRouterBackOnlineForTesting({required bool success}) {
    _notifyRouterBackOnline(success: success);
  }

  int? _freeDiskSpaceOverrideForTesting;
  bool _hasFreeDiskSpaceOverride = false;

  @visibleForTesting
  void setFreeDiskSpaceForTesting(int? bytes) {
    _hasFreeDiskSpaceOverride = true;
    _freeDiskSpaceOverrideForTesting = bytes;
  }

  @visibleForTesting
  void clearFreeDiskSpaceForTesting() {
    _hasFreeDiskSpaceOverride = false;
    _freeDiskSpaceOverrideForTesting = null;
  }

  ThroughputService? _throughputService;
  ThroughputController? _throughputController;
  SessionController? _sessionController;
  PackageController? _packageController;
  NetworkActionsController? _networkActionsController;
  AccessControlTimerLifecycleManager? _accessControlTimerLifecycleManager;
  ClientController? _clientController;
  DashboardController? _dashboardController;
  final HttpClientManager _httpClientManager = HttpClientManager();

  // Router Capabilities State
  RouterCapabilities? get capabilities => _dashboardController?.capabilities;
  bool get isMissingRpcPackages {
    final caps = capabilities;
    return caps != null &&
        !caps.probeFailed &&
        caps.ubusObjects.isNotEmpty &&
        (!caps.isRpcVerified) &&
        !reviewerModeEnabled;
  }

  /// Whether package-manager operations lack both stock `luci-app-package-manager`
  /// permissions and general `/bin/sh` execution permissions.
  bool get isMissingPackageManagerPermissions {
    final caps = capabilities;
    return caps != null &&
        !caps.probeFailed &&
        caps.ubusObjects.isNotEmpty &&
        (!caps.hasPackageManagerAccess) &&
        !reviewerModeEnabled;
  }

  // Reviewer mode state
  bool get reviewerModeEnabled =>
      _sessionController?.reviewerModeEnabled ?? false;

  bool _isLoading = false;
  String? _errorMessage;

  RouterConnectionStatus _connectionStatus = RouterConnectionStatus.connected;
  RouterConnectionStatus get connectionStatus => _connectionStatus;

  Timer? _throughputTimer;
  final int _throughputIntervalSeconds = 2;
  int get throughputIntervalSeconds =>
      _throughputController?.throughputIntervalSeconds ??
      _throughputIntervalSeconds;
  Timer? _pollingTimer;
  int _pollAttempts = 0;
  static const int _maxPollAttempts =
      40; // Max 40 attempts = ~5 minutes with backoff

  // Add rebooting state
  bool _isRebooting = false;
  bool get isRebooting => _isRebooting;

  // Wi-Fi Access Control auto-revert state
  bool get isAccessControlPendingConfirmation =>
      _networkActionsController?.isAccessControlPendingConfirmation ?? false;
  int get accessControlCountdownSeconds =>
      _networkActionsController?.accessControlCountdownSeconds ?? 25;

  // Appearance state
  AppAppearanceSettings get appearance =>
      _sessionController?.appearance ?? const AppAppearanceSettings();
  ThemeMode get themeMode => _sessionController?.themeMode ?? ThemeMode.system;
  AppThemePalette get themePalette =>
      _sessionController?.themePalette ?? AppThemePalette.amber;
  bool get useDynamicTheme => _sessionController?.useDynamicTheme ?? false;
  String? get customAccentHex => _sessionController?.customAccentHex;
  Color? get customAccentColor => _sessionController?.customAccentColor;
  bool get amoledPitchBlack => _sessionController?.amoledPitchBlack ?? false;

  bool get customAccentSaveInProgress =>
      _sessionController?.customAccentSaveInProgress ?? false;
  bool get lastCustomAccentSaveFailed =>
      _sessionController?.lastCustomAccentSaveFailed ?? false;
  String? get failedCustomAccentHex =>
      _sessionController?.failedCustomAccentHex;
  void clearCustomAccentSaveError() =>
      _sessionController?.clearCustomAccentSaveError();

  // Pre-hydrated Monet dynamic colors & availability
  DynamicColorPair get dynamicColorPair =>
      _sessionController?.dynamicColorPair ?? const DynamicColorPair();
  DynamicColorAvailability get dynamicColorAvailability =>
      _sessionController?.dynamicColorAvailability ??
      DynamicColorAvailability.unknown;
  ColorScheme? get preloadedLightDynamic =>
      _sessionController?.preloadedLightDynamic;
  ColorScheme? get preloadedDarkDynamic =>
      _sessionController?.preloadedDarkDynamic;

  @visibleForTesting
  SessionController? get sessionControllerForTesting => _sessionController;

  // Selected locale (null = System default)
  Locale? get locale => _sessionController?.locale;

  // Clients view mode (aggregate across routers)
  bool get clientsAggregateAllRouters =>
      _sessionController?.clientsAggregateAllRouters ?? true;

  // Dashboard preferences state
  DashboardPreferences get dashboardPreferences =>
      _sessionController?.dashboardPreferences ?? DashboardPreferences();

  // Biometric security preferences state
  static const int maxBiometricLoginAttempts =
      SessionController.maxBiometricLoginAttempts;
  BiometricPreferences get biometricPreferences =>
      _sessionController?.biometricPreferences ?? const BiometricPreferences();
  bool get isBiometricPreferencesHydrated =>
      _sessionController?.isBiometricPreferencesHydrated ?? false;
  int get biometricLoginFailureCount =>
      _sessionController?.biometricLoginFailureCount ?? 0;
  int get remainingBiometricLoginAttempts =>
      _sessionController?.remainingBiometricLoginAttempts ??
      maxBiometricLoginAttempts;
  bool get isBiometricLoginLockedForSession =>
      _sessionController?.isBiometricLoginLockedForSession ?? false;
  bool get osSecurityUnavailableForSession =>
      _sessionController?.osSecurityUnavailableForSession ?? false;
  bool get isBiometricOrDeviceLockBlockedForSession =>
      _sessionController?.isBiometricOrDeviceLockBlockedForSession ?? false;
  bool get pendingBiometricResetPopup =>
      _sessionController?.pendingBiometricResetPopup ?? false;
  bool consumePendingBiometricResetPopup() =>
      _sessionController?.consumePendingBiometricResetPopup() ?? false;
  void setOsSecurityUnavailableForSession(
    bool unavailable, {
    bool notify = true,
  }) => _sessionController?.setOsSecurityUnavailableForSession(
    unavailable,
    notify: notify,
  );
  Future<bool> resetBiometricProtectionsDueToMissingOsSecurity() =>
      _sessionController?.resetBiometricProtectionsDueToMissingOsSecurity() ??
      Future<bool>.value(false);
  bool recordBiometricLoginFailure() =>
      _sessionController?.recordBiometricLoginFailure() ?? false;
  void lockBiometricLoginForSession() =>
      _sessionController?.lockBiometricLoginForSession();
  void resetBiometricLoginFailureCount() =>
      _sessionController?.resetBiometricLoginFailureCount();

  model.Router? _selectedRouterForTesting;

  @visibleForTesting
  void setSelectedRouterForTesting(model.Router? router) {
    final prev = selectedRouter;
    _selectedRouterForTesting = router;
    if (prev?.id != router?.id ||
        prev?.ipAddress != router?.ipAddress ||
        prev?.username != router?.username ||
        prev?.useHttps != router?.useHttps) {
      _sessionEpoch++;
      _sshResolver.invalidateAll();
    }
    notifyListeners();
  }

  List<model.Router> get routers => _sessionController?.routers ?? [];
  model.Router? get selectedRouter =>
      _selectedRouterForTesting ?? _sessionController?.selectedRouter;
  String? get currentRouterIp => _sessionController?.currentRouterIp;
  RouterService? get routerService => _routerService;

  VoidCallback? onRouterBackOnline;
  final List<void Function(bool success)> _routerBackOnlineListeners = [];

  void addRouterBackOnlineListener(void Function(bool success) listener) {
    if (!_routerBackOnlineListeners.contains(listener)) {
      _routerBackOnlineListeners.add(listener);
    }
  }

  void removeRouterBackOnlineListener(void Function(bool success) listener) {
    _routerBackOnlineListeners.remove(listener);
  }

  void _notifyRouterBackOnline({required bool success}) {
    onRouterBackOnline?.call();
    for (final listener in List<void Function(bool success)>.from(
      _routerBackOnlineListeners,
    )) {
      try {
        listener(success);
      } catch (e) {
        // Safe dispatch against unhandled errors in listener
      }
    }
  }

  // Add requestedTab for programmatic tab switching
  int? requestedTab;
  String? requestedInterfaceToScroll;
  ClientCategoryFilter? requestedClientCategoryFilter;

  // Custom Guest WiFi section overrides & exclusions
  final Set<String> _customGuestSections = {};
  final Set<String> _excludedGuestSections = {};

  Set<String> get customGuestSections => Set.unmodifiable(_customGuestSections);
  Set<String> get excludedGuestSections =>
      Set.unmodifiable(_excludedGuestSections);

  bool isCustomGuestSection(String sectionName) =>
      _customGuestSections.contains(sectionName);
  bool isExcludedGuestSection(String sectionName) =>
      _excludedGuestSections.contains(sectionName);

  void markAsGuestSection(String sectionName) {
    _excludedGuestSections.remove(sectionName);
    _customGuestSections.add(sectionName);
    notifyListeners();
  }

  void markAsStandardSection(String sectionName) {
    _customGuestSections.remove(sectionName);
    _excludedGuestSections.add(sectionName);
    notifyListeners();
  }

  void resetGuestSectionOverride(String sectionName) {
    _customGuestSections.remove(sectionName);
    _excludedGuestSections.remove(sectionName);
    notifyListeners();
  }

  void requestTab(
    int index, {
    String? interfaceToScroll,
    ClientCategoryFilter? clientCategoryFilter,
  }) {
    requestedTab = index;
    requestedInterfaceToScroll = interfaceToScroll;
    requestedClientCategoryFilter = clientCategoryFilter;
    notifyListeners();
  }

  final Completer<void> _initCompleter = Completer<void>();
  bool get isInitialized => _initCompleter.isCompleted;
  Future<void> get initializationFuture =>
      _initCompleter.isCompleted ? Future<void>.value() : _initCompleter.future;

  AppState._() {
    _sshResolver = SshConnectionResolver(
      storageRef: () => _secureStorageService,
      activeRouterRef: () => selectedRouter,
      sysauthRef: () => sysauth,
      apiServiceRef: () => _apiService,
      reviewerModeRef: () => reviewerModeEnabled,
    );
    SecureStorageService.registerSshRevocationListener(
      _handleSshNamespaceRevoked,
    );
    _initialize();
  }

  late final SshConnectionResolver _sshResolver;

  void _handleSshNamespaceRevoked() {
    _sshResolver.invalidateAll();
    _dashboardController?.clearSshFallbackCache();
    _sshConfigRevision++;
  }

  int _sshConfigRevision = 0;

  /// Monotonically incremented whenever SSH profile configs or session scopes change.
  int get sshConfigRevision => _sshConfigRevision;

  SshProfileMetadata? getSshMetadata(String routerId) =>
      _sshResolver.getCachedMetadata(routerId);

  SshPortResolution? getLastSshPortResolution(String routerId) =>
      _sshResolver.getLastPortResolution(routerId);

  SshPortResolution? getLastAutoSshPortResolution(String routerId) =>
      _sshResolver.getLastAutoPortResolution(routerId);

  SshConnectionScope? captureSshScope({String? expectedRouterId}) =>
      _sshResolver.captureScope(expectedRouterId: expectedRouterId);

  bool isSshScopeCurrent(SshConnectionScope scope) =>
      _sshResolver.isScopeCurrent(scope);

  bool isSshResolutionCurrent(String routerId, int generation) =>
      _sshResolver.currentGeneration == generation &&
      selectedRouter?.id == routerId;

  Future<SshResolvedConnection> resolveSshConnection({
    String? expectedRouterId,
    SshConnectionScope? explicitScope,
    bool forceRefreshDiscovery = false,
    bool forceAutoDraftProbe = false,
    bool includeCredentials = true,
  }) {
    return _sshResolver.resolveConnection(
      expectedRouterId: expectedRouterId,
      explicitScope: explicitScope,
      forceRefreshDiscovery: forceRefreshDiscovery,
      forceAutoDraftProbe: forceAutoDraftProbe,
      includeCredentials: includeCredentials,
    );
  }

  Future<SshProfileStorageReadResult> readSshProfileConfig(String routerId) {
    return _secureStorageService.readSshProfileConfig(routerId);
  }

  Future<SshStorageWriteResult> saveSshProfileConfig(
    SshProfileConfig config, {
    int? expectedRevision,
    int? expectedStorageEpoch,
    bool allowOverwriteCorrupt = false,
  }) async {
    final res = await _secureStorageService.saveSshProfileConfig(
      config,
      expectedRevision: expectedRevision,
      expectedStorageEpoch: expectedStorageEpoch,
      allowOverwriteCorrupt: allowOverwriteCorrupt,
    );
    if (res.isOk) {
      _sshResolver.invalidateRouter(config.routerId);
      _dashboardController?.clearSshFallbackCache();
      _sshConfigRevision++;
      notifyListeners();
    }
    return res;
  }

  Future<void> resetSshProfileConfig(String routerId) async {
    await _secureStorageService.deleteSshProfileConfig(routerId);
    _sshResolver.invalidateRouter(routerId);
    _dashboardController?.clearSshFallbackCache();
    _sshConfigRevision++;
    notifyListeners();
  }

  void invalidateSshDiscovery({String? routerId}) {
    if (routerId != null && routerId.isNotEmpty) {
      _sshResolver.invalidateDiscoveryForRouter(routerId);
    } else {
      _sshResolver.invalidateAll();
    }
  }

  void seedSshDropbearFromDiagnostic(
    SshConnectionScope scope,
    DropbearSshConfig cfg,
  ) {
    _sshResolver.seedDropbearFromDiagnostic(scope, cfg);
  }

  static AppState get instance {
    return _instance ??= AppState._();
  }

  /// Synchronously or fast-asynchronously pre-hydrates user preferences
  /// (Theme Palette, Theme Mode, Locale, Dynamic Monet colors) before building Frame 1.
  static Future<void> preHydrate({SharedPreferences? prefs}) async {
    final app = AppState.instance;
    await app._sessionController?.preHydratePreferences(prefs: prefs);
  }

  Future<void> _initialize() async {
    try {
      // Configure default storage service first
      ServiceContainer.configure(reviewerMode: false);
      _secureStorageService = ServiceContainer.instance.factory
          .createSecureStorageService();
      _initializeServices();

      final storedReviewerMode = await _secureStorageService.readValue(
        AppConfig.reviewerModeKey,
      );
      if (storedReviewerMode == 'true') {
        await _sessionController?.setReviewerMode(true);
      }

      // Concurrently hydrate independent startup state without firing fragmented notifications
      await Future.wait([
        _sessionController?.ensureStartupPreferencesHydrated(notify: false) ??
            Future.value(),
        _sessionController?.loadLocale(notify: false) ?? Future.value(),
        loadRouters(notify: false),
        _sessionController?.loadClientsViewMode() ?? Future.value(),
        _sessionController?.loadBiometricPreferences(notify: false) ??
            Future.value(),
      ]);

      await _sessionController
          ?.migrateGlobalDashboardPreferencesIfNeeded(); // Proactively migrate legacy prefs
      await loadDashboardPreferences(); // Load prefs scoped to selected router
      await _loadPendingAccessControlState();

      // Dispatch single consolidated notification for entire startup hydration
      notifyListeners();
    } catch (e, stack) {
      Logger.exception('AppState initialization failed', e, stack);
    } finally {
      if (!_initCompleter.isCompleted) {
        _initCompleter.complete();
      }
    }
  }

  void _initializeServices() {
    _sshResolver.invalidateAll();
    final reviewerMode = _sessionController?.reviewerModeEnabled ?? false;
    // Configure the service container based on reviewer mode
    ServiceContainer.configure(reviewerMode: reviewerMode);

    // Create services using the factory
    final factory = ServiceContainer.instance.factory;
    _authService = factory.createAuthService();
    _apiService = factory.createApiService();
    _biometricAuthService = factory.createBiometricAuthService();
    _sshService = factory.createSshService();
    _routerService = factory.createRouterService();
    _throughputService = factory.createThroughputService();
    _throughputController = ThroughputController(
      throughputService: _throughputService!,
    );
    _dashboardController = DashboardController(
      apiServiceRef: () => _apiService,
      authServiceRef: () => _authService,
      sshServiceRef: () => _sshService,
      routerServiceRef: () => _routerService,
      secureStorageServiceRef: () => _secureStorageService,
      throughputControllerRef: () => _throughputController,
      dashboardPreferencesRef: () => dashboardPreferences,
      reviewerModeRef: () => reviewerModeEnabled,
      tryAutoLogin: tryAutoLogin,
      fetchPublicIps: fetchPublicIps,
      setPublicIps: (v4, v6) {
        _sessionController?.setPublicIps(v4, v6);
      },
      connectionStatusRef: () {
        switch (_connectionStatus) {
          case RouterConnectionStatus.connected:
            return DashboardConnectionStatus.connected;
          case RouterConnectionStatus.reconnecting:
            return DashboardConnectionStatus.reconnecting;
          case RouterConnectionStatus.disconnected:
            return DashboardConnectionStatus.disconnected;
        }
      },
      setConnectionStatus: (status) {
        final prev = _connectionStatus;
        switch (status) {
          case DashboardConnectionStatus.connected:
            _connectionStatus = RouterConnectionStatus.connected;
            break;
          case DashboardConnectionStatus.reconnecting:
            _connectionStatus = RouterConnectionStatus.reconnecting;
            break;
          case DashboardConnectionStatus.disconnected:
            _connectionStatus = RouterConnectionStatus.disconnected;
            break;
        }
        if (prev != _connectionStatus) {
          notifyListeners();
        }
      },
      startThroughputTimer: _startThroughputTimer,
      processDhcpLeases: _processDhcpLeases,
      notifyListeners: notifyListeners,
      resolveSshConnection: ({String? routerId, bool forceRefresh = false}) =>
          resolveSshConnection(
            expectedRouterId: routerId,
            forceRefreshDiscovery: forceRefresh,
          ),
      isSshResolutionCurrent: (routerId, generation) =>
          _sshResolver.currentGeneration == generation &&
          selectedRouter?.id == routerId,
      sshFallbackScopeRef: () {
        final router = selectedRouter;
        if (router == null) return null;
        return DashboardSshFallbackScope(
          routerId: router.id,
          targetIp: router.ipAddress.trim(),
          sessionEpoch: _sessionEpoch,
          sshGeneration: _sshResolver.currentGeneration,
          sshConfigRevision: _sshConfigRevision,
          discoveryRevision: _sshResolver.discoveryRevisionFor(router.id),
          storageEpoch: SecureStorageService.currentSshStorageEpoch,
        );
      },
    );
    _sessionController ??= SessionController(
      initialReviewerMode: reviewerMode,
      apiServiceRef: () => _apiService,
      authServiceRef: () => _authService,
      biometricAuthServiceRef: () => _biometricAuthService,
      routerServiceRef: () => _routerService,
      secureStorageServiceRef: () => _secureStorageService,
      httpClientManagerRef: () => _httpClientManager,
      dashboardControllerRef: () => _dashboardController,
      cancelThroughputTimer: _cancelThroughputTimer,
      startThroughputTimer: _startThroughputTimer,
      fetchDashboardData: fetchDashboardData,
      initializeServices: _initializeServices,
      setLoadingState: (loading) => _isLoading = loading,
      setErrorState: setError,
      notifyListeners: notifyListeners,
      onSessionReset: () {
        _activeCombinedFetchFuture = null;
        _activeCombinedFetchRouterId = null;
        _markSessionDataLoading();
        _customGuestSections.clear();
        _excludedGuestSections.clear();
        ParentalControlsController.instance.reset();
        _clientController?.resetState();
        _networkActionsController?.resetState();
        _throughputController?.cancelAndClear();
        invalidateStaticLeasesCache();
        _sshResolver.invalidateAll();
      },
      onInvalidateSshAll: () {
        _sshResolver.invalidateAll();
        _dashboardController?.clearSshFallbackCache();
        _sshConfigRevision++;
      },
      onInvalidateSshRouter: (routerId) {
        _sshResolver.invalidateRouter(routerId);
        _dashboardController?.clearSshFallbackCache();
        _sshConfigRevision++;
      },
    );
    _packageController = PackageController(
      apiServiceRef: () => _apiService,
      authServiceRef: () => _authService,
      routerServiceRef: () => _routerService,
      capabilitiesRef: () => capabilities,
      reviewerModeRef: () => reviewerModeEnabled,
      refreshDashboard: fetchDashboardData,
      redetectCapabilities: redetectCapabilities,
      clearOptionalUciCache: () =>
          _dashboardController?.clearOptionalUciCacheForActiveRouter(),
    );
    _networkActionsController = NetworkActionsController(
      apiServiceRef: () => _apiService,
      authServiceRef: () => _authService,
      routerServiceRef: () => _routerService,
      reviewerModeRef: () => reviewerModeEnabled,
      dashboardDataRef: () => dashboardData,
      refreshDashboard: fetchDashboardData,
      redetectCapabilities: redetectCapabilities,
      notifyListeners: notifyListeners,
    );
    _accessControlTimerLifecycleManager = AccessControlTimerLifecycleManager(
      controller: _networkActionsController!,
    );
    _clientController = ClientController(
      apiServiceRef: () => _apiService,
      authServiceRef: () => _authService,
      routerServiceRef: () => _routerService,
      reviewerModeRef: () => reviewerModeEnabled,
      dashboardDataRef: () => dashboardData,
      executeRouterCommandOutput: executeRouterCommandOutput,
      processDhcpLeases: _processDhcpLeases,
      onClientsUpdated: notifyListeners,
    );
  }

  bool _hasShownReviewerNotice = false;
  bool get hasShownReviewerNotice => _hasShownReviewerNotice;

  void markReviewerNoticeShown() {
    _hasShownReviewerNotice = true;
  }

  void resetReviewerNoticeFlag() {
    _hasShownReviewerNotice = false;
  }

  Future<void> setReviewerMode(bool enabled, {BuildContext? context}) async {
    if (enabled) {
      _hasShownReviewerNotice = false;
    }
    _customGuestSections.clear();
    _excludedGuestSections.clear();
    ParentalControlsController.instance.reset();
    _clientController?.resetState();
    _networkActionsController?.resetState();
    _throughputController?.cancelAndClear();
    invalidateStaticLeasesCache();
    _sshResolver.invalidateAll();
    await _sessionController?.setReviewerMode(enabled, context: context);
    if (enabled) {
      _markSessionDataReady();
    } else {
      _markSessionDataLoading();
    }
  }

  /// Generic secure storage read — used by feature modules (e.g. Parental Controls).
  Future<String?> secureRead(String key) async {
    return _secureStorageService.readValue(key);
  }

  /// Generic secure storage write — used by feature modules (e.g. Parental Controls).
  Future<void> secureWrite(String key, String value) async {
    await _secureStorageService.writeValue(key, value);
  }

  Future<bool> setThemeMode(ThemeMode mode) =>
      _sessionController!.setThemeMode(mode);

  Future<bool> setThemePalette(AppThemePalette palette) =>
      _sessionController!.setThemePalette(palette);

  Future<bool> setDynamicTheme(bool enable) =>
      _sessionController!.setDynamicTheme(enable);

  Future<bool> setCustomAccentHex(String? hex) =>
      _sessionController!.setCustomAccentHex(hex);

  Future<bool> setCustomAccentColor(Color? color) =>
      _sessionController!.setCustomAccentColor(color);

  Future<bool> setAmoledPitchBlack(bool enabled) =>
      _sessionController!.setAmoledPitchBlack(enabled);

  Future<void> setLocale(Locale? locale) =>
      _sessionController!.setLocale(locale);

  Future<void> setClientsAggregateAllRouters(bool aggregate) =>
      _sessionController!.setClientsAggregateAllRouters(aggregate);

  Future<void> loadDashboardPreferences() =>
      _sessionController!.loadDashboardPreferences();

  Future<void> saveDashboardPreferences(DashboardPreferences prefs) =>
      _sessionController!.saveDashboardPreferences(prefs);

  Future<void> loadBiometricPreferences({bool notify = true}) =>
      _sessionController!.loadBiometricPreferences(notify: notify);

  Future<void> setBiometricPreferences(BiometricPreferences prefs) =>
      _sessionController!.setBiometricPreferences(prefs);

  Future<void> resetBiometricLockAndCredentials() async {
    _clearSessionCaches();
    await _sessionController!.resetBiometricLockAndCredentials();
    _markSessionDataReady();
  }

  String? get sysauth => _sessionController?.sysauth;
  bool get isAuthenticated => sysauth != null && sysauth!.isNotEmpty;
  bool get hasActiveSession => isAuthenticated || reviewerModeEnabled;
  IApiService? get apiService => _apiService;
  RouterScopedOperationQueue get operationQueue =>
      RouterScopedOperationQueue.instance;

  /// Apply UCI changes with rollback safety, serialized via the router-scoped operation queue.
  Future<bool> uciApply({
    String? ipAddress,
    String? sysauth,
    bool? useHttps,
    bool rollback = true,
    int timeout = 30,
  }) async {
    final router = selectedRouter;
    final targetIp = ipAddress ?? router?.ipAddress;
    final targetSysauth = sysauth ?? this.sysauth ?? '';
    final targetHttps = useHttps ?? router?.useHttps ?? false;

    if (targetIp == null || targetIp.isEmpty) {
      Logger.error('uciApply failed: no target IP address');
      return false;
    }

    final routerId = router?.id ?? targetIp;

    return operationQueue.runLocked(
      routerId: routerId,
      domain: 'uci',
      timeout: Duration(seconds: timeout + 15),
      action: () async {
        if (_apiService == null) return false;
        return await _apiService!.uciApply(
          targetIp,
          targetSysauth,
          targetHttps,
          rollback: rollback,
          timeout: timeout,
        );
      },
    );
  }

  /// Confirm UCI changes to prevent rollback, serialized via the router-scoped operation queue.
  Future<bool> uciConfirm({
    String? ipAddress,
    String? sysauth,
    bool? useHttps,
  }) async {
    final router = selectedRouter;
    final targetIp = ipAddress ?? router?.ipAddress;
    final targetSysauth = sysauth ?? this.sysauth ?? '';
    final targetHttps = useHttps ?? router?.useHttps ?? false;

    if (targetIp == null || targetIp.isEmpty) {
      Logger.error('uciConfirm failed: no target IP address');
      return false;
    }

    final routerId = router?.id ?? targetIp;

    return operationQueue.runLocked(
      routerId: routerId,
      domain: 'uci',
      action: () async {
        if (_apiService == null) return false;
        return await _apiService!.uciConfirm(
          targetIp,
          targetSysauth,
          targetHttps,
        );
      },
    );
  }

  /// Changes router password using the 10-state transactional flow in SessionController.
  Future<ChangePasswordResult> changeRouterPassword({
    required String currentPassword,
    required String newPassword,
    void Function(ChangePasswordStatus status)? onProgress,
  }) async {
    if (_sessionController == null) {
      return const ChangePasswordResult.failed(
        'Session controller unavailable',
      );
    }
    return await _sessionController!.changeRouterPassword(
      currentPassword: currentPassword,
      newPassword: newPassword,
      onProgress: onProgress,
    );
  }

  /// Retries saving new router credentials to storage after storage write failure.
  Future<bool> retrySaveRouterPassword(model.Router router) async {
    if (_sessionController == null) return false;
    return await _sessionController!.retrySaveRouterPassword(router);
  }

  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  AuthResult? get lastAuthResult => _sessionController?.lastAuthResult;
  AuthStatus? get lastAuthStatus => _sessionController?.lastAuthStatus;

  @visibleForTesting
  void setLastAuthResultForTesting(AuthResult? result) {
    _sessionController?.debugSetLastAuthResult(result);
  }

  void setError(String? error) {
    if (error == null || error.trim().isEmpty) {
      _errorMessage = null;
    } else {
      _errorMessage = error;
    }
    notifyListeners();
  }

  void clearLoginError() {
    if (_errorMessage == null && lastAuthResult == null) {
      return;
    }
    _errorMessage = null;
    _sessionController?.clearLastAuthResult();
    notifyListeners();
  }

  Map<String, dynamic>? get dashboardData =>
      _dashboardController?.dashboardData;
  List<double> get rxHistory => _throughputController?.rxHistory ?? [];
  List<double> get txHistory => _throughputController?.txHistory ?? [];
  double get currentRxRate => _throughputController?.currentRxRate ?? 0.0;
  double get currentTxRate => _throughputController?.currentTxRate ?? 0.0;
  bool get isDashboardLoading =>
      _dashboardController?.isDashboardLoading ?? false;
  String? get dashboardError => _dashboardController?.dashboardError;

  String? get publicIpv4 => _sessionController?.publicIpv4;
  String? get publicIpv6 => _sessionController?.publicIpv6;
  bool get isFetchingPublicIps =>
      _sessionController?.isFetchingPublicIps ?? false;

  Future<void> fetchPublicIps({BuildContext? context}) =>
      _sessionController!.fetchPublicIps(context: context);

  // Interface-specific throughput getters
  List<double> getRxHistoryForInterface(String interface) {
    final deviceName = getDeviceNameForInterface(interface);
    return _throughputController?.getRxHistoryForInterface(
          deviceName ?? interface,
        ) ??
        [];
  }

  List<double> getTxHistoryForInterface(String interface) {
    final deviceName = getDeviceNameForInterface(interface);
    return _throughputController?.getTxHistoryForInterface(
          deviceName ?? interface,
        ) ??
        [];
  }

  double getCurrentRxRateForInterface(String interface) {
    final deviceName = getDeviceNameForInterface(interface);
    return _throughputController?.getCurrentRxRateForInterface(
          deviceName ?? interface,
        ) ??
        0.0;
  }

  double getCurrentTxRateForInterface(String interface) {
    final deviceName = getDeviceNameForInterface(interface);
    return _throughputController?.getCurrentTxRateForInterface(
          deviceName ?? interface,
        ) ??
        0.0;
  }

  Future<void> loadRouters({bool notify = true}) =>
      _sessionController!.loadRouters(notify: notify);

  Future<void> addRouter(model.Router router) =>
      _sessionController!.addRouter(router);

  Future<void> removeRouter(String id) => _sessionController!.removeRouter(id);

  int _sessionEpoch = 0;

  /// Monotonically increments whenever the active router profile switches or
  /// session caches are reset (logout / biometric wipe).
  int get sessionEpoch => _sessionEpoch;

  /// Scope key identifying the active router session for session-scoped Riverpod providers.
  String get activeRouterSessionScope {
    final target = reviewerModeEnabled
        ? 'reviewer-mock-router'
        : (_routerService?.selectedRouter?.id.isNotEmpty == true
              ? _routerService!.selectedRouter!.id
              : (_routerService?.selectedRouter?.ipAddress ?? 'none'));
    return '$_sessionEpoch:$target';
  }

  Future<void> selectRouter(String id, {BuildContext? context}) async {
    final previousId = _sessionController?.selectedRouter?.id;
    _customGuestSections.clear();
    _excludedGuestSections.clear();
    _throttlingPrereqsByRouter.clear();
    _flowOffloadingProbeByRouter.clear();
    lastSpeedLimitError = null;
    _lastRepairResult = null;
    ParentalControlsController.instance.reset();
    _clientController?.resetState();
    _networkActionsController?.resetState();
    _throughputController?.cancelAndClear();
    invalidateStaticLeasesCache();
    if (previousId != id) {
      _sessionEpoch++;
    }
    await _sessionController!.selectRouter(id, context: context);
    await loadSpeedLimitsForRouter(id);
  }

  Future<void> updateRouter(model.Router router, {String? oldId}) =>
      _sessionController!.updateRouter(router, oldId: oldId);

  Future<void> updateRouterName(String id, String? name) =>
      _sessionController!.updateRouterName(id, name);

  Future<FileSaveResult?> exportRouterProfiles() =>
      _sessionController!.exportRouterProfiles();

  Future<RouterImportResult> importRouterProfilesFromFile() =>
      _sessionController!.importRouterProfilesFromFile();

  Future<RouterImportResult> importRoutersFromJson(String jsonContent) =>
      _sessionController!.importRoutersFromJson(jsonContent);

  Future<bool> login(
    String ip,
    String user,
    String pass,
    bool useHttps, {
    bool fromRouter = false,
    String? routerName,
    String? existingRouterId,
    bool createNewProfile = false,
    BuildContext? context,
  }) => _sessionController!.login(
    ip,
    user,
    pass,
    useHttps,
    fromRouter: fromRouter,
    routerName: routerName,
    existingRouterId: existingRouterId,
    createNewProfile: createNewProfile,
    context: context,
  );

  void _clearSessionCaches() {
    _sessionEpoch++;
    _activeCombinedFetchFuture = null;
    _activeCombinedFetchRouterId = null;
    _customGuestSections.clear();
    _excludedGuestSections.clear();
    _throttlingPrereqsByRouter.clear();
    _flowOffloadingProbeByRouter.clear();
    lastSpeedLimitError = null;
    _lastRepairResult = null;
    ParentalControlsController.instance.reset();
    SpeedTestController.clearCache();
    SqmController.clearSessionCache();
    AdGuardController.invalidateSessionCache();
    _clientController?.resetState();
    _networkActionsController?.resetState();
    _throughputController?.cancelAndClear();
    invalidateStaticLeasesCache();
    _sshResolver.invalidateAll();
  }

  Future<void> logout() async {
    _clearSessionCaches();
    await _sessionController!.logout();
    _markSessionDataReady();
  }

  /// Action to re-detect capabilities for the active router
  Future<void> redetectCapabilities() async {
    _throttlingPrereqsByRouter.clear();
    _flowOffloadingProbeByRouter.clear();
    await _dashboardController?.redetectCapabilities();
  }

  /// Clears in-memory and persistent 24h capability caches for [routerId] (or active router).
  Future<void> invalidateCapabilitiesCache({String? routerId}) async {
    _throttlingPrereqsByRouter.clear();
    _flowOffloadingProbeByRouter.clear();
    await _dashboardController?.invalidateCapabilitiesCache(routerId: routerId);
  }

  /// Update package engine dynamically if detected during package operations
  void updatePackageEngine(PackageManagerEngine engine) {
    _dashboardController?.updatePackageEngine(engine);
  }

  /// Probe and cache actual ubus objects, methods, package manager engine, firewall backend, and network model.
  Future<RouterCapabilities> probeRouterCapabilities({
    bool forceRefresh = false,
  }) async {
    return await _dashboardController?.probeRouterCapabilities(
          forceRefresh: forceRefresh,
        ) ??
        RouterCapabilities.conservative('unknown');
  }

  Completer<void>? _activeSessionDataCompleter;
  bool _isActiveSessionDataReady = false;
  Future<void>? _activeCombinedFetchFuture;
  String? _activeCombinedFetchRouterId;

  /// Whether the initial core session data (dashboard vitals, network interfaces,
  /// and selected router clients) has completed loading for the currently active router profile.
  bool get isActiveSessionDataReady => _isActiveSessionDataReady;

  /// Ensures that the active router's core session data and clients have finished loading
  /// before triggering any secondary or Dumb AP background queries.
  Future<void> ensureActiveSessionDataReady() {
    if (_isActiveSessionDataReady) {
      return Future.value();
    }
    if (_activeSessionDataCompleter != null) {
      return _activeSessionDataCompleter!.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () {
          _markSessionDataReady();
        },
      );
    }
    return fetchDashboardData();
  }

  void _markSessionDataLoading() {
    _isActiveSessionDataReady = false;
    if (_activeSessionDataCompleter == null ||
        _activeSessionDataCompleter!.isCompleted) {
      _activeSessionDataCompleter = Completer<void>();
    }
  }

  void _markSessionDataReady() {
    _isActiveSessionDataReady = true;
    if (_activeSessionDataCompleter != null &&
        !_activeSessionDataCompleter!.isCompleted) {
      _activeSessionDataCompleter!.complete();
    }
    _activeSessionDataCompleter = null;
  }

  Future<void> fetchDashboardData({bool force = false}) {
    final currentRouterId = _routerService?.selectedRouter?.id;
    if (!force &&
        _activeCombinedFetchFuture != null &&
        _activeCombinedFetchRouterId == currentRouterId) {
      return _activeCombinedFetchFuture!;
    }

    late final Future<void> runFuture;
    runFuture = () async {
      final completer = _activeSessionDataCompleter ?? Completer<void>();
      _activeSessionDataCompleter = completer;
      try {
        await _dashboardController?.fetchDashboardData(force: force);
        final selected = _routerService?.selectedRouter;
        if (selected != null) {
          await _syncSelfDeviceGuardContext(router: selected);
        }
        await fetchClientsForSelectedRouter();
      } finally {
        if (identical(_activeCombinedFetchFuture, runFuture)) {
          _activeCombinedFetchFuture = null;
          _activeCombinedFetchRouterId = null;
        }
        _markSessionDataReady();
      }
    }();
    _activeCombinedFetchFuture = runFuture;
    _activeCombinedFetchRouterId = currentRouterId;
    return runFuture;
  }

  /// Lazy capability-aware fetch returning a list of installed OpenWrtPackage objects
  Future<RpcResult<List<OpenWrtPackage>>> fetchInstalledPackages() =>
      _packageController!.fetchInstalledPackages();

  /// Capability-aware fetch for installed packages returning RpcResult
  Future<RpcResult<dynamic>> fetchPackagesDataResult() =>
      _packageController!.fetchPackagesDataResult();

  /// Capability-aware fetch for available packages returning list of OpenWrtPackage
  Future<RpcResult<List<OpenWrtPackage>>> fetchAvailablePackages() =>
      _packageController!.fetchAvailablePackages();

  /// Fetch complete LuCI-parity package overview (installed, available, upgradable, disk space)
  Future<RpcResult<PackageManagerOverview>> fetchPackageManagerOverview() =>
      _packageController!.fetchPackageManagerOverview();

  /// Capability-aware fetch for available packages returning RpcResult
  Future<RpcResult<dynamic>> fetchAvailablePackagesDataResult() =>
      _packageController!.fetchAvailablePackagesDataResult();

  /// Capability-aware fetch for network switch / VLAN topology returning `RpcResult<NetworkTopology>`
  Future<RpcResult<NetworkTopology>> fetchNetworkTopologyResult() async {
    final ip = _routerService?.selectedRouter?.ipAddress;
    if (ip == null || _authService?.sysauth == null) {
      return RpcResult.networkError('No active router session');
    }
    final useHttps = _routerService?.selectedRouter?.useHttps ?? false;

    final model = capabilities?.networkModel ?? NetworkModel.unknown;
    if (model == NetworkModel.unknown) {
      return RpcResult.methodNotFound(
        'Network model is unknown or in conservative fallback mode',
      );
    }

    try {
      final rawRpc = await _apiService!.call(
        ip,
        _authService!.sysauth!,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'network'},
      );

      final rpcRes = RpcResult.fromUbusResponse<NetworkTopology>(rawRpc, (
        data,
      ) {
        if (data is Map) {
          final map = Map<String, dynamic>.from(data);
          if (model == NetworkModel.dsa) {
            return DsaTopologyParser.parse(map, null);
          } else {
            return SwconfigTopologyParser.parse(
              map,
              null,
              boardJson:
                  dashboardData?['boardJson'] as Map<String, dynamic>? ??
                  capabilities?.boardJson,
            );
          }
        }
        return NetworkTopology.unavailable(
          model,
          'Invalid network config payload format',
        );
      });

      if (rpcRes.status == RpcCallStatus.methodNotFound) {
        Logger.warning(
          'Network topology fetch returned methodNotFound. Triggering background capability re-probe.',
        );
        unawaited(redetectCapabilities());
      }

      return rpcRes;
    } catch (e) {
      return RpcResult.networkError(
        'Network error fetching switch topology: $e',
      );
    }
  }

  /// Capability-aware fetch for firewall configuration returning `RpcResult<FirewallOverview>`
  Future<RpcResult<FirewallOverview>> fetchFirewallOverviewResult() async {
    final ip = _routerService?.selectedRouter?.ipAddress;
    if (ip == null || _authService?.sysauth == null) {
      return RpcResult.networkError('No active router session');
    }
    final useHttps = _routerService?.selectedRouter?.useHttps ?? false;
    final backend = capabilities?.firewallBackend ?? FirewallBackend.fw4;
    final routerId = _routerService?.selectedRouter?.id;

    // Discover management ports in background to keep safety guard cache fresh
    unawaited(
      _apiService!
          .discoverManagementPorts(ip, _authService!.sysauth!, useHttps)
          .then((ports) {
            if (routerId != null) {
              SelfDeviceGuard.setDiscoveredManagementPorts(routerId, ports);
            }
          })
          .catchError((_) {}),
    );

    try {
      final rawRpc = await _apiService!.call(
        ip,
        _authService!.sysauth!,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'firewall'},
      );

      final rpcRes = RpcResult.fromUbusResponse<FirewallOverview>(rawRpc, (
        data,
      ) {
        if (data is Map) {
          final map = Map<String, dynamic>.from(data);
          return FirewallOverview.fromUciData(
            map,
            backend: backend,
            isReviewerMode: reviewerModeEnabled,
          );
        }
        return FirewallOverview.unavailable(
          backend,
          'Invalid firewall config payload format',
        );
      });

      final selected = _routerService?.selectedRouter;
      if (rpcRes.isSuccess && rpcRes.data != null && selected != null) {
        unawaited(
          _syncSelfDeviceGuardContext(
            router: selected,
            firewallOverview: rpcRes.data,
          ),
        );
      }

      if (rpcRes.status == RpcCallStatus.methodNotFound) {
        Logger.warning(
          'Firewall config fetch returned methodNotFound. Triggering background capability re-probe.',
        );
        unawaited(redetectCapabilities());
      }

      return rpcRes;
    } catch (e) {
      return RpcResult.networkError(
        'Network error fetching firewall overview: $e',
      );
    }
  }

  /// Capability-aware fetch for wireless configuration returning `RpcResult<WirelessOverview>`
  Future<RpcResult<WirelessOverview>> fetchWirelessOverviewResult() async {
    final ip = _routerService?.selectedRouter?.ipAddress;
    if (ip == null || _authService?.sysauth == null) {
      return RpcResult.networkError('No active router session');
    }
    final useHttps = _routerService?.selectedRouter?.useHttps ?? false;

    try {
      final rawRpc = await _apiService!.call(
        ip,
        _authService!.sysauth!,
        useHttps,
        object: 'luci-rpc',
        method: 'getWirelessDevices',
        params: {},
      );

      final rpcRes = RpcResult.fromUbusResponse<WirelessOverview>(rawRpc, (
        data,
      ) {
        return WirelessOverview.fromDashboardData({
          'wireless': data,
        }, isReviewerMode: reviewerModeEnabled);
      });

      if (rpcRes.status == RpcCallStatus.methodNotFound) {
        Logger.warning(
          'Wireless devices fetch returned methodNotFound. Triggering background capability re-probe.',
        );
        unawaited(redetectCapabilities());
      }

      return rpcRes;
    } catch (e) {
      return RpcResult.networkError(
        'Network error fetching wireless overview: $e',
      );
    }
  }

  /// Manage software packages on OpenWrt (OPKG / APK) returning classified RpcResult
  Future<RpcResult<String>> managePackageResult({
    required String packageName,
    required String action,
  }) => _packageController!.managePackageResult(
    packageName: packageName,
    action: action,
  );

  /// Backward compatible wrapper for managePackage
  Future<bool> managePackage({
    required String packageName,
    required String action,
  }) => _packageController!.managePackage(
    packageName: packageName,
    action: action,
  );

  /// Query free disk space in bytes for package operations (/overlay or /)
  Future<int?> getFreeDiskSpace() {
    if (_hasFreeDiskSpaceOverride) {
      return Future.value(_freeDiskSpaceOverrideForTesting);
    }
    return _packageController?.getFreeDiskSpace() ?? Future.value(null);
  }

  /// Update package lists from feeds (/usr/libexec/package-manager-call update)
  Future<RpcResult<String>> updatePackageLists() =>
      _packageController!.updatePackageLists();

  /// Safely install single package by exact name
  Future<RpcResult<String>> installPackage(String packageName) =>
      _packageController!.installPackage(packageName);

  /// Safely remove single package by exact name
  Future<RpcResult<String>> removePackage(String packageName) =>
      _packageController!.removePackage(packageName);

  /// Safely upgrade single package by exact name
  Future<RpcResult<String>> upgradePackage(String packageName) =>
      _packageController!.upgradePackage(packageName);

  /// Safely upgrade single package returning full command/stdout/stderr details
  Future<PackageUpgradeExecutionResult> upgradePackageDetailed(
    String packageName, {
    bool refreshDashboardOnSuccess = false,
  }) => _packageController!.upgradePackageDetailed(
    packageName,
    refreshDashboardOnSuccess: refreshDashboardOnSuccess,
  );

  /// Sequentially upgrades [packages] (optionally skipping critical core packages)
  /// with live console progress snapshots.
  Future<PackageBulkUpgradeProgress> upgradePackagesBatch(
    List<OpenWrtPackage> packages, {
    bool includeCore = false,
    bool Function()? isCancelled,
    void Function(PackageBulkUpgradeProgress progress)? onProgress,
  }) {
    final controller = _packageController;
    if (controller == null) {
      const errProgress = PackageBulkUpgradeProgress(
        totalCount: 0,
        completedCount: 0,
        currentIndex: 0,
        consoleOutput: 'Package manager controller is unavailable.',
        isFinished: true,
        stoppedDueToFatalError: true,
      );
      onProgress?.call(errProgress);
      return Future.value(errProgress);
    }
    return controller.upgradePackagesBatch(
      packages,
      includeCore: includeCore,
      isCancelled: isCancelled,
      onProgress: onProgress,
    );
  }

  /// Install custom package from URL or custom name
  Future<RpcResult<String>> installCustomPackage(String target) =>
      _packageController!.installCustomPackage(target);

  /// Check and fetch upgradable packages returning classified RpcResult
  Future<RpcResult<List<OpenWrtPackage>>> fetchUpgradablePackagesResult() =>
      _packageController!.fetchUpgradablePackagesResult();

  /// Backward compatible wrapper for fetchUpgradablePackages
  Future<List<OpenWrtPackage>> fetchUpgradablePackages() =>
      _packageController!.fetchUpgradablePackages();

  /// Execute generic router shell command via file.exec RPC
  Future<dynamic> callRpc(
    String object,
    String method, [
    Map<String, dynamic>? params,
  ]) async {
    if (reviewerModeEnabled ||
        _apiService == null ||
        selectedRouter == null ||
        _authService?.sysauth == null) {
      return null;
    }
    return await _apiService!.call(
      selectedRouter!.ipAddress,
      _authService!.sysauth!,
      selectedRouter!.useHttps,
      object: object,
      method: method,
      params: params,
    );
  }

  Future<bool> executeRouterCommand(String command, List<String> args) async {
    final router = selectedRouter ?? _routerService?.selectedRouter;
    final ip = router?.ipAddress;
    final auth = _authService?.sysauth ?? sysauth;
    if (ip == null || auth == null) return false;
    final useHttps = router?.useHttps ?? false;

    final normalized = _normalizeRouterCommand(command, args);
    final execCommand = normalized.command;
    final execArgs = normalized.args;

    // Resilient service action interception:
    // Commands matching `/etc/init.d/<service>` with an action argument (e.g. restart, reload)
    // will be rejected with permission denied [6] by OpenWrt file.exec rpcd ACLs.
    // Route them through the native rc.init ubus service dispatcher instead.
    if (execCommand.startsWith('/etc/init.d/') && execArgs.isNotEmpty) {
      final serviceName = execCommand.replaceFirst('/etc/init.d/', '').trim();
      final action = execArgs[0].trim();
      if (serviceName.isNotEmpty && action.isNotEmpty) {
        final ok = await manageServiceAction(serviceName, action);
        if (ok) return true;
      }
    }

    final isShellCmd =
        execCommand == 'sh' ||
        execCommand == '/bin/sh' ||
        execCommand == 'ash' ||
        execCommand == '/bin/ash';
    final cmdStr = isShellCmd && execArgs.length >= 2 && execArgs[0] == '-c'
        ? execArgs[1]
        : ([execCommand, ...execArgs]).join(' ');

    try {
      final res = await _apiService!.call(
        ip,
        auth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {'command': execCommand, 'params': execArgs, 'args': execArgs},
      );
      if (_isSuccessResponse(res)) return true;
    } catch (e) {
      if (execCommand == '/sbin/firstboot' || execCommand == '/sbin/reboot') {
        Logger.info(
          'Router command $execCommand initiated reboot; connection terminated: $e',
        );
        return true;
      }
    }

    try {
      final res = await _apiService!.call(
        ip,
        auth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/bin/sh',
          'params': ['-c', cmdStr],
          'args': ['-c', cmdStr],
        },
      );
      if (_isSuccessResponse(res)) return true;
    } catch (e) {
      if (execCommand == '/sbin/firstboot' || execCommand == '/sbin/reboot') {
        return true;
      }
    }

    try {
      final res = await _apiService!.call(
        ip,
        auth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': 'sh',
          'params': ['-c', cmdStr],
          'args': ['-c', cmdStr],
        },
      );
      if (_isSuccessResponse(res)) return true;
    } catch (e) {
      if (execCommand == '/sbin/firstboot' || execCommand == '/sbin/reboot') {
        return true;
      }
    }

    if (_sshService != null &&
        (execCommand == '/sbin/firstboot' || execCommand == '/sbin/reboot')) {
      final scope = _sshResolver.captureScope(expectedRouterId: router?.id);
      if (scope == null) return false;

      final resolved = await _sshResolver.resolveConnection(
        expectedRouterId: router?.id,
        explicitScope: scope,
      );
      if (resolved.isCancelled ||
          !resolved.hasValidSettings ||
          !_sshResolver.isScopeCurrent(scope)) {
        return false;
      }

      final cfg = resolved.takeCredentialsSnapshot();
      if (cfg == null ||
          !cfg.canAttemptConnection(router, isForegroundInteractive: false)) {
        return false;
      }

      final cleanHost = resolved.normalizedHost;
      if (cleanHost.isEmpty) return false;
      final effectiveUser = cfg.effectiveUsername(router);
      final effectivePass = cfg.effectivePassword(router);
      final sshCmd = '$execCommand ${execArgs.join(' ')}'.trim();

      final sshRes = await executeSshCommandWithAuthFallback(
        _sshService!,
        host: cleanHost,
        username: effectiveUser,
        password: effectivePass,
        port: resolved.port,
        command: sshCmd,
        authOptions: SshAuthOptions(
          authMethod: cfg.authMethod,
          privateKeyPem: cfg.privateKeyPem,
          keyPassphrase: cfg.keyPassphrase,
          isForegroundInteractive: false,
        ),
      );

      if (sshRes.success) return true;
      if (sshRes.executionOutcome ==
          SshExecutionOutcome.disconnectedUncertain) {
        return true;
      }
      return false;
    }

    return false;
  }

  bool _isSuccessResponse(dynamic res) {
    return RpcResult.fromUbusResponse<dynamic>(res, (data) => data).isSuccess;
  }

  String? _extractStdout(dynamic res) {
    if (res == null) return null;
    if (res is String) return res;

    if (res is List) {
      if (res.isEmpty) return null;
      for (final item in res) {
        if (item is Map) {
          final out = item['stdout'] ?? item['data'] ?? item['out'];
          if (out != null) return out.toString();
        } else if (item is String && item.isNotEmpty && item != '0') {
          return item;
        }
      }
    } else if (res is Map) {
      final out = res['stdout'] ?? res['data'] ?? res['out'];
      if (out != null) return out.toString();
      final result = res['result'];
      if (result != null) return _extractStdout(result);
    }
    return null;
  }

  /// Execute generic router shell command via file.exec or file.read RPC and return output String
  Future<String?> executeRouterCommandOutput(
    String command,
    List<String> args,
  ) async {
    final ip = _routerService?.selectedRouter?.ipAddress;
    if (ip == null || _authService?.sysauth == null) return null;
    final useHttps = _routerService?.selectedRouter?.useHttps ?? false;

    final normalized = _normalizeRouterCommand(command, args);
    final execCommand = normalized.command;
    final execArgs = normalized.args;
    final isShellCmd =
        execCommand == 'sh' ||
        execCommand == '/bin/sh' ||
        execCommand == 'ash' ||
        execCommand == '/bin/ash';
    final cmdStr = isShellCmd && execArgs.length >= 2 && execArgs[0] == '-c'
        ? execArgs[1]
        : ([execCommand, ...execArgs]).join(' ');

    final readPath = _readPathForCommand(execCommand, execArgs);
    if (readPath != null) {
      try {
        final readRes = await _apiService!.call(
          ip,
          _authService!.sysauth!,
          useHttps,
          object: 'file',
          method: 'read',
          params: {'path': readPath},
        );
        final out = _extractStdout(readRes);
        if (out != null && out.trim().isNotEmpty) return out;
      } catch (_) {}
    }

    // 1. Direct exec
    try {
      final res = await _apiService!.call(
        ip,
        _authService!.sysauth!,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {'command': execCommand, 'params': execArgs, 'args': execArgs},
      );
      final out = _extractStdout(res);
      if (out != null && out.trim().isNotEmpty) return out;
    } catch (_) {}

    // 2. Shell exec fallbacks
    try {
      final res = await _apiService!.call(
        ip,
        _authService!.sysauth!,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/bin/sh',
          'params': ['-c', cmdStr],
          'args': ['-c', cmdStr],
        },
      );
      final out = _extractStdout(res);
      if (out != null && out.trim().isNotEmpty) return out;
    } catch (_) {}

    try {
      final res = await _apiService!.call(
        ip,
        _authService!.sysauth!,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': 'sh',
          'params': ['-c', cmdStr],
          'args': ['-c', cmdStr],
        },
      );
      final out = _extractStdout(res);
      if (out != null && out.trim().isNotEmpty) return out;
    } catch (_) {}

    // 3. File read fallback
    if (execCommand == 'cat' && execArgs.isNotEmpty) {
      try {
        final readRes = await _apiService!.call(
          ip,
          _authService!.sysauth!,
          useHttps,
          object: 'file',
          method: 'read',
          params: {'path': execArgs.last},
        );
        final out = _extractStdout(readRes);
        if (out != null && out.trim().isNotEmpty) return out;
      } catch (_) {}
    }

    return null;
  }

  _RouterCommand _normalizeRouterCommand(String command, List<String> args) {
    if (command == 'sh' || command == 'ash' || command == 'bash') {
      return _RouterCommand('/bin/sh', args);
    }
    if (command == 'cat') {
      return _RouterCommand('/bin/cat', args);
    }
    if (command == 'ip' || command == '/sbin/ip') {
      if (args.contains('-4') || args.contains('-6')) {
        return _RouterCommand('/sbin/ip', args);
      }
      if (args.isEmpty || args[0] == 'neigh') {
        final remaining = args.isNotEmpty ? args.sublist(1) : <String>[];
        return _RouterCommand('/sbin/ip', ['-4', 'neigh', ...remaining]);
      }
      return _RouterCommand('/sbin/ip', args);
    }
    if (command == 'bridge' || command == '/sbin/bridge') {
      return _RouterCommand('/sbin/bridge', args);
    }
    if (command == 'sysupgrade' || command == '/sbin/sysupgrade') {
      if (args.contains('-l') || args.contains('--list-backup')) {
        return const _RouterCommand('/sbin/sysupgrade', ['--list-backup']);
      }
      final normalizedArgs = args.map((a) {
        if (a == '-F') return '--force';
        if (a == '/tmp/sysupgrade_firmware.bin') return '/tmp/firmware.bin';
        return a;
      }).toList();
      return _RouterCommand('/sbin/sysupgrade', normalizedArgs);
    }
    if (command == 'wifi') {
      return _RouterCommand('/sbin/wifi', args);
    }
    if (command == 'reboot' || command == '/sbin/reboot') {
      return const _RouterCommand('/sbin/reboot', []);
    }
    if (command == 'firstboot' || command == '/sbin/firstboot') {
      return const _RouterCommand('/sbin/firstboot', ['-r', '-y']);
    }
    return _RouterCommand(command, args);
  }

  String? _readPathForCommand(String command, List<String> args) {
    if (args.isEmpty) return null;
    if (command == 'cat' || command == '/bin/cat') {
      return args.last;
    }
    return null;
  }

  Map<String, dynamic> _processDhcpLeases(Map<String, dynamic> rawDhcpData) {
    final rawStr =
        rawDhcpData['data']?.toString() ??
        rawDhcpData['stdout']?.toString() ??
        '';
    final leases = <Map<String, dynamic>>[];

    for (final line in rawStr.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;

      final parts = trimmed.split(RegExp(r'\s+'));
      if (parts.length >= 4) {
        final timestamp = int.tryParse(parts[0]) ?? 0;
        final macAddress = parts[1];
        final ipAddress = parts[2];
        final hostname = parts[3] == '*' ? 'Unknown' : parts[3];

        leases.add({
          'expires': timestamp,
          'macaddr': macAddress,
          'ipaddr': ipAddress,
          'hostname': hostname,
          'activetime': 0,
          'leasetime': timestamp,
        });
      }
    }

    return {'dhcp_leases': leases, 'leases': leases};
  }

  String? getDeviceNameForInterface(String interfaceName) =>
      _dashboardController?.getDeviceNameForInterface(interfaceName) ??
      interfaceName;

  void setThroughputInterval(int seconds) {
    final shouldRun = isThroughputPollingActive && hasActiveSession;
    _throughputController?.setInterval(
      seconds,
      isRebooting: _isRebooting || !shouldRun,
      onTick: _updateThroughputOnly,
      immediateTick: shouldRun,
    );
    if (!shouldRun) {
      _throughputController?.pauseTimer();
    }
    notifyListeners();
  }

  bool _isDashboardTabActive = true;
  int _realtimeTelemetryConsumers = 0;

  /// Returns true if the dashboard tab is currently active.
  bool get isDashboardTabActive => _isDashboardTabActive;

  /// Whether real-time throughput & system telemetry polling is actively required
  /// (either the Dashboard tab is active or a real-time monitor such as ChartingScreen is open).
  bool get isThroughputPollingActive =>
      _isDashboardTabActive || _realtimeTelemetryConsumers > 0;

  /// Increments active real-time telemetry consumer count and starts polling if not already running.
  void acquireRealtimeTelemetry() {
    _realtimeTelemetryConsumers++;
    if (_realtimeTelemetryConsumers == 1) {
      if (_throughputController?.isPaused ?? false) {
        resumeThroughputTimer(immediateTick: true);
      } else {
        _startThroughputTimer(immediateTick: true);
      }
    }
  }

  /// Decrements active real-time telemetry consumer count and pauses polling if no consumers remain.
  void releaseRealtimeTelemetry() {
    if (_realtimeTelemetryConsumers > 0) {
      _realtimeTelemetryConsumers--;
      if (_realtimeTelemetryConsumers == 0) {
        if (!_isDashboardTabActive) {
          pauseThroughputTimer();
        } else {
          // Returning to Dashboard tab: enforce the 2-second dashboard chart update interval
          setThroughputInterval(2);
        }
      }
    }
  }

  /// Updates whether the dashboard tab is active. Automatically pauses or resumes throughput polling.
  void setDashboardTabActive(bool active) {
    if (_isDashboardTabActive == active) return;
    _isDashboardTabActive = active;
    if (active) {
      if (_realtimeTelemetryConsumers == 0) {
        // Enforce the 2-second dashboard real-time network metric chart update interval
        setThroughputInterval(2);
      } else {
        resumeThroughputTimer(immediateTick: true);
      }
    } else if (_realtimeTelemetryConsumers == 0) {
      pauseThroughputTimer();
    }
  }

  void _startThroughputTimer({bool immediateTick = true}) {
    if (!isThroughputPollingActive || !hasActiveSession) return;
    if (_isDashboardTabActive && _realtimeTelemetryConsumers == 0) {
      _throughputController?.setInterval(
        2,
        isRebooting: _isRebooting,
        onTick: _updateThroughputOnly,
        immediateTick: false,
      );
    } else {
      _throughputController?.startTimer(
        isRebooting: _isRebooting,
        onTick: _updateThroughputOnly,
      );
    }
    if (immediateTick && !_isRebooting) {
      Future.microtask(_updateThroughputOnly);
    }
  }

  bool _isUserScrolling = false;
  bool _pendingNotificationWhileScrolling = false;

  /// Returns true if the user is actively scrolling a view in the app.
  bool get isUserScrolling => _isUserScrolling;

  /// Updates current user scroll state to pause/resume background UI updates during active gesture scrolling.
  void setScrollState(bool isScrolling) {
    if (_isUserScrolling == isScrolling) return;
    _isUserScrolling = isScrolling;
    if (!isScrolling && _pendingNotificationWhileScrolling) {
      _pendingNotificationWhileScrolling = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_isUserScrolling) {
          notifyListeners();
        }
      });
    }
  }

  /// Deferrable listener notification: avoids triggering frame rebuilds mid-scrolling to eliminate jitters
  /// and suppresses background throughput rebuilds when neither Dashboard tab nor Real-Time Metrics is viewing.
  void notifyListenersDeferrable() {
    if (_isUserScrolling) {
      _pendingNotificationWhileScrolling = true;
    } else if (isThroughputPollingActive) {
      _pendingNotificationWhileScrolling = false;
      notifyListeners();
    }
  }

  bool _isHeavyTaskRunning = false;
  bool get isHeavyTaskRunning => _isHeavyTaskRunning;
  void setHeavyTaskRunning(bool running) {
    _isHeavyTaskRunning = running;
  }

  bool _isUpdatingThroughput = false;

  /// Updates only throughput data without refetching the entire dashboard
  Future<void> _updateThroughputOnly() async {
    // Don't try to update throughput during reboot, heavy tasks, or concurrent updates
    if (_isRebooting || _isHeavyTaskRunning || _isUpdatingThroughput) {
      return;
    }
    _isUpdatingThroughput = true;
    try {
      if (reviewerModeEnabled) {
        // For reviewer mode, get network devices and system info
        try {
          final results = await Future.wait([
            _apiService!.callSimple('network', 'device', {}),
            _apiService!.callSimple('system', 'info', {}),
          ]);
          final rawNet = results[0][1];
          final networkData = rawNet is Map
              ? Map<String, dynamic>.from(rawNet)
              : null;
          final rawSys = results[1][1];
          final sysInfoData = rawSys is Map
              ? Map<String, dynamic>.from(rawSys)
              : null;
          if (sysInfoData != null) {
            _dashboardController?.updateSysInfo(sysInfoData);
          }

          final wanDeviceNames = {'eth0'}; // Mock WAN device

          // Resolve specific interface from preferences
          final specificInterface =
              ThroughputController.resolveSpecificInterface(
                dashboardPreferences,
                deviceNameResolver: (iface) => getDeviceNameForInterface(iface),
              );

          _throughputController?.updateThroughput(
            networkData,
            wanDeviceNames,
            specificInterface: specificInterface,
          );
          notifyListenersDeferrable();
        } catch (e) {
          // Don't log throughput update errors as they're non-critical
        }
        return;
      }

      if (_routerService?.selectedRouter == null ||
          _authService?.sysauth == null) {
        return;
      }

      final routerId = _routerService!.selectedRouter!.id;
      final ip = _routerService!.selectedRouter!.ipAddress;
      final useHttps = _routerService!.selectedRouter!.useHttps;
      final bool pollProcStat =
          _dashboardController?.shouldPollProcStat(
            routerId: routerId,
            forRealtimeCharting: _realtimeTelemetryConsumers > 0,
          ) ??
          false;

      try {
        // Fetch network devices, system info, and optional /proc/stat in parallel
        final results = await Future.wait([
          _apiService!.call(
            ip,
            _authService!.sysauth!,
            useHttps,
            object: 'luci-rpc',
            method: 'getNetworkDevices',
            params: {},
          ),
          _apiService!.call(
            ip,
            _authService!.sysauth!,
            useHttps,
            object: 'system',
            method: 'info',
            params: {},
          ),
          if (pollProcStat)
            _apiService!
                .call(
                  ip,
                  _authService!.sysauth!,
                  useHttps,
                  object: 'file',
                  method: 'read',
                  params: {'path': '/proc/stat'},
                )
                .then<dynamic>((v) => v, onError: (_) => null)
          else
            Future<dynamic>.value(null),
        ]);

        final netResult = results[0];
        final sysResult = results[1];
        final procStatResult = results[2];

        if (sysResult is List && sysResult.length > 1 && sysResult[0] == 0) {
          final rawSys = sysResult[1];
          final sysInfoData = rawSys is Map
              ? Map<String, dynamic>.from(rawSys)
              : null;
          if (sysInfoData != null) {
            if (pollProcStat) {
              _dashboardController?.recordProcStatResult(
                routerId,
                procStatResult,
                sysInfoData,
              );
            }
            _dashboardController?.updateSysInfo(sysInfoData);
          }
        }

        dynamic netDataResult = netResult;
        if (netDataResult is! List ||
            netDataResult.length <= 1 ||
            netDataResult[0] != 0) {
          try {
            netDataResult = await _apiService!.call(
              ip,
              _authService!.sysauth!,
              useHttps,
              object: 'network.device',
              method: 'status',
              params: {},
            );
          } catch (_) {}
        }

        final bool hadNetUpdate =
            netDataResult is List &&
            netDataResult.length > 1 &&
            netDataResult[0] == 0;
        final bool hadSysUpdate =
            sysResult is List && sysResult.length > 1 && sysResult[0] == 0;

        if (hadNetUpdate) {
          final rawNet = netDataResult[1];
          final networkData = rawNet is Map
              ? Map<String, dynamic>.from(rawNet)
              : null;

          if (networkData != null) {
            _dashboardController?.updateNetworkDevices(networkData);
          }

          final rawDump = dashboardData?['interfaceDump'];
          final interfaceDump = rawDump is Map
              ? Map<String, dynamic>.from(rawDump)
              : null;
          final wanDeviceNames =
              ThroughputController.resolveThroughputDeviceNames(interfaceDump);

          // Resolve specific interface from preferences
          final specificInterface =
              ThroughputController.resolveSpecificInterface(
                dashboardPreferences,
                deviceNameResolver: (iface) => getDeviceNameForInterface(iface),
              );

          _throughputController?.updateThroughput(
            networkData,
            wanDeviceNames,
            specificInterface: specificInterface,
          );
        }

        if (hadNetUpdate || hadSysUpdate) {
          notifyListenersDeferrable();
        }
      } catch (e) {
        // Don't log throughput update errors as they're non-critical
      }
    } finally {
      _isUpdatingThroughput = false;
    }
  }

  void startThroughputTimer() {
    _startThroughputTimer();
  }

  void cancelThroughputTimer() {
    _throughputController?.cancelAndClear();
  }

  /// Pauses periodic throughput polling without clearing accumulated rate history.
  void pauseThroughputTimer() {
    _throughputController?.pauseTimer();
  }

  /// Resumes periodic throughput polling if telemetry is active, a session is active, and not rebooting.
  void resumeThroughputTimer({bool immediateTick = false}) {
    if (isThroughputPollingActive && hasActiveSession && !_isRebooting) {
      if (_isDashboardTabActive && _realtimeTelemetryConsumers == 0) {
        _throughputController?.setInterval(
          2,
          isRebooting: _isRebooting,
          onTick: _updateThroughputOnly,
          immediateTick: immediateTick,
        );
      } else {
        _throughputController?.resumeTimer(
          isRebooting: _isRebooting,
          onTick: _updateThroughputOnly,
          immediateTick: immediateTick,
        );
      }
    }
  }

  void _cancelThroughputTimer() {
    cancelThroughputTimer();
  }

  Future<bool> reboot({BuildContext? context}) async {
    if (_authService?.sysauth == null || _authService?.ipAddress == null) {
      return false;
    }

    // Cancel throughput timer before starting reboot to prevent "client closed" errors
    _cancelThroughputTimer();

    _isRebooting = true;
    notifyListeners();

    try {
      final result = await _apiService!.reboot(
        _authService!.ipAddress!,
        _authService!.sysauth!,
        _authService!.useHttps,
      );
      // Wait 30 seconds before starting to poll for router availability
      // Some routers take longer to reboot
      Future.delayed(const Duration(seconds: 30), () {
        _pollRouterAvailability();
      });
      return result;
    } catch (e) {
      _isRebooting = false;
      notifyListeners();
      return false;
    }
  }

  void _pollRouterAvailability() {
    // Reset poll attempts
    _pollAttempts = 0;
    _pollingTimer?.cancel();

    // Start polling with exponential backoff
    _scheduleNextPoll();
  }

  void _scheduleNextPoll() {
    if (_pollAttempts >= _maxPollAttempts) {
      // Max attempts reached, stop polling
      _isRebooting = false;
      notifyListeners();
      // print('[Reboot] Timeout: Router did not come back online after $_maxPollAttempts attempts');

      // Notify UI that router reboot timed out
      _notifyRouterBackOnline(success: false);
      return;
    }

    // Calculate delay with exponential backoff: 3s, 3s, 5s, 8s, 12s, 18s, then 20s intervals
    int delaySeconds;
    if (_pollAttempts < 2) {
      delaySeconds = 3;
    } else if (_pollAttempts < 4) {
      delaySeconds = 5;
    } else if (_pollAttempts < 6) {
      delaySeconds = 8;
    } else if (_pollAttempts < 8) {
      delaySeconds = 12;
    } else if (_pollAttempts < 10) {
      delaySeconds = 18;
    } else {
      delaySeconds = 20; // Cap at 20 seconds for remaining attempts
    }

    _pollingTimer = Timer(Duration(seconds: delaySeconds), () async {
      _pollAttempts++;
      final available = await _pingRouter();

      if (available) {
        // Router is back online
        _pollingTimer?.cancel();
        _pollingTimer = null;
        _isRebooting = false;
        _pollAttempts = 0;
        notifyListeners();

        // Notify UI that router is back online
        _notifyRouterBackOnline(success: true);

        // Force relogin
        if (_routerService?.selectedRouter != null) {
          await login(
            _routerService!.selectedRouter!.ipAddress,
            _routerService!.selectedRouter!.username,
            _routerService!.selectedRouter!.password,
            _routerService!.selectedRouter!.useHttps,
          );
        }
      } else {
        // Schedule next poll
        _scheduleNextPoll();
      }
    });
  }

  Future<bool> _pingRouter() async {
    if (_authService?.ipAddress == null) return false;

    // Clear cached HTTP clients for this host to avoid stale connections
    if (_pollAttempts == 0) {
      _httpClientManager.disposeClient(
        _authService!.ipAddress!,
        _authService!.useHttps,
      );
    }

    final routerIp = _authService!.ipAddress!;
    final useHttps = _authService!.useHttps;
    final scheme = useHttps ? 'https' : 'http';
    final endpoints = [
      '/', // Root
      '/cgi-bin/luci/', // LuCI login page
      '/cgi-bin/luci/admin', // Admin page
    ];

    await _httpClientManager.ensureInitialized();

    // Create a single short-lived Dio probe per _pingRouter pass and close it deterministically
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 30),
        sendTimeout: const Duration(seconds: 30),
        followRedirects: false,
        validateStatus: (code) => code != null && code >= 200 && code < 500,
      ),
    );

    if (useHttps) {
      final targetHost = HttpClientManager.normalizeHost(
        routerIp.split('/').first,
      );
      final adapter = IOHttpClientAdapter();
      adapter.createHttpClient = () {
        final httpClient = HttpClient();
        httpClient.connectionTimeout = const Duration(seconds: 15);
        httpClient.badCertificateCallback = (cert, certHost, port) =>
            _httpClientManager.evaluateCertificate(
              targetHost: targetHost,
              cert: cert,
              certHost: certHost,
              port: port,
            );
        return httpClient;
      };
      dio.httpClientAdapter = adapter;
    }

    try {
      for (final endpoint in endpoints) {
        try {
          final url = '$scheme://$routerIp$endpoint';
          final response = await dio.get(url);

          // Accept various status codes as "alive"
          final isAlive =
              response.statusCode != null &&
              response.statusCode! >= 200 &&
              response.statusCode! < 500;

          if (isAlive) {
            if (_pollAttempts > 5) {
              // If we've been polling for a while and get a response,
              // wait a bit more to ensure services are fully started
              await Future.delayed(const Duration(seconds: 10));
            }
            return true;
          }
        } catch (_) {
          // Try next endpoint
        }
      }
    } finally {
      dio.close(force: true);
    }

    return false;
  }

  Future<bool> checkRouterAvailability() async {
    if (reviewerModeEnabled || _authService?.ipAddress == null) {
      return reviewerModeEnabled;
    }
    return await _authService!.checkRouterAvailability(
      _authService!.ipAddress!,
      _authService!.useHttps,
    );
  }

  Set<String> get pausedInternetMacs {
    final result = <String>{
      ...(_networkActionsController?.pausedInternetMacs ?? {}),
    };
    final rawFirewall = dashboardData?['uciFirewallConfig'];
    if (rawFirewall is Map) {
      final overview = FirewallOverview.fromUciData(
        Map<String, dynamic>.from(rawFirewall),
        backend: capabilities?.firewallBackend ?? FirewallBackend.fw4,
        isReviewerMode: reviewerModeEnabled,
      );
      for (final rule in overview.customRules) {
        if (!rule.enabled) continue;
        final target = rule.target.toUpperCase();
        if (target != 'DROP' && target != 'REJECT' && target != 'STOP') {
          continue;
        }
        for (final m in rule.srcMac) {
          final norm = ClientNamingHelper.normalizeMac(m);
          if (norm.isNotEmpty) {
            result.add(norm);
          }
        }
      }
    }
    for (final profile in ParentalControlsStore.instance.profiles) {
      if (ParentalControlsStore.instance.isProfileCurrentlyBlocked(profile)) {
        for (final m in profile.macAddresses) {
          final norm = ClientNamingHelper.normalizeMac(m);
          if (norm.isNotEmpty) {
            result.add(norm);
          }
        }
      }
    }
    return result;
  }

  Set<String> get bannedWirelessMacs =>
      _networkActionsController?.bannedWirelessMacs ?? {};

  bool isInternetPaused(String mac) =>
      getDeviceNetworkAccessPolicy(mac).isEffectivelyBlocked;

  bool isWirelessBanned(String mac) =>
      _networkActionsController?.isWirelessBanned(mac) ?? false;

  bool isRestrictedOrBanned(String mac) =>
      isInternetPaused(mac) || isWirelessBanned(mac);

  Future<bool> disconnectWirelessClient(
    String macAddress, {
    String? iface,
    int banTimeSeconds = 300,
    BuildContext? context,
  }) => _networkActionsController!.disconnectWirelessClient(
    macAddress,
    iface: iface,
    banTimeSeconds: banTimeSeconds,
    context: context,
  );

  Future<bool> pauseClientInternet(
    String macAddress, {
    required bool pause,
    BuildContext? context,
  }) {
    final normMac = ClientNamingHelper.normalizeMac(macAddress);
    final policy = pause
        ? NetworkAccessPolicy.blocked(normMac)
        : NetworkAccessPolicy.unrestricted(normMac);
    return setDeviceNetworkAccessPolicy(policy: policy, context: context);
  }

  Future<bool> applyParentalProfileDns({
    required String profileId,
    required List<String> macAddresses,
    required List<String>? dnsServers,
    BuildContext? context,
  }) => _networkActionsController!.applyParentalProfileDns(
    profileId: profileId,
    macAddresses: macAddresses,
    dnsServers: dnsServers,
    context: context,
  );

  Future<List<ParentalProfile>?> fetchParentalProfiles({
    BuildContext? context,
  }) => _networkActionsController!.fetchParentalProfiles(context: context);

  Future<bool> saveParentalProfile({
    required ParentalProfile profile,
    BuildContext? context,
  }) => _networkActionsController!.saveParentalProfile(
    profile: profile,
    context: context,
  );

  Future<bool> deleteParentalProfile({
    required String profileId,
    BuildContext? context,
  }) => _networkActionsController!.deleteParentalProfile(
    profileId: profileId,
    context: context,
  );

  Future<bool> addStaticLease({
    required String macAddress,
    required String targetIp,
    required String hostname,
    String? targetIp6,
    String? duid,
    String? leaseTime,
    BuildContext? context,
  }) async {
    final res = await _networkActionsController!.addStaticLease(
      macAddress: macAddress,
      targetIp: targetIp,
      hostname: hostname,
      targetIp6: targetIp6,
      duid: duid,
      leaseTime: leaseTime,
      context: context,
    );
    if (res) {
      invalidateStaticLeasesCache();
      // Refresh in background — do NOT await so the loading toast transitions
      // to success immediately rather than waiting for a full network round-trip.
      unawaited(fetchDashboardData());
      unawaited(fetchClientsForSelectedRouter());
    }
    return res;
  }

  Future<bool> deleteStaticLease({
    required String macAddress,
    String? targetIp,
    String? hostname,
    String? duid,
    BuildContext? context,
  }) async {
    invalidateStaticLeasesCache();
    final res = await _networkActionsController!.deleteStaticLease(
      macAddress: macAddress,
      targetIp: targetIp,
      hostname: hostname,
      duid: duid,
      context: context,
    );
    invalidateStaticLeasesCache();
    // Refresh data in background — do NOT await so the loading toast can be
    // replaced immediately by the success/error toast in the caller.
    if (res) {
      unawaited(fetchDashboardData());
      unawaited(fetchClientsForSelectedRouter());
    }
    return res;
  }

  Future<bool> forceRefreshDhcpLeases({BuildContext? context}) async {
    final res = await _networkActionsController!.forceRefreshDhcpLeases(
      context: context,
    );
    await fetchClientsForSelectedRouter();
    await fetchDashboardData();

    if (dashboardData != null) {
      dashboardData!['forcePurged'] = true;
      dashboardData!['forcePurgedAt'] = DateTime.now().millisecondsSinceEpoch;
      if (clients.isNotEmpty) {
        dashboardData!['clients'] = clients
            .map(
              (c) => {
                'macAddress': c.macAddress,
                'ipAddress': c.ipAddress,
                'hostname': c.hostname,
                'isConnected': c.isConnected,
                'isOnline': c.isConnected,
                'isStaticLease': c.isStaticLease,
              },
            )
            .toList();
      }
    }

    notifyListenersDeferrable();
    return res;
  }

  Future<bool> refreshClientConnection({
    required String macAddress,
    BuildContext? context,
  }) => _networkActionsController!.refreshClientConnection(
    macAddress: macAddress,
    context: context,
  );

  Future<bool> updateRouterHostname(
    String newHostname, {
    BuildContext? context,
  }) => _networkActionsController!.updateRouterHostname(
    newHostname,
    context: context,
  );

  Future<int> flushUnusedDhcpLeases({
    List<Client>? clients,
    List<String>? macsToFlush,
    BuildContext? context,
  }) => _networkActionsController!.flushUnusedDhcpLeases(
    clients: clients,
    macsToFlush: macsToFlush,
    context: context,
  );

  Future<bool> banWirelessClient(
    String macAddress, {
    String? iface,
    int banTimeSeconds = 300,
    BuildContext? context,
  }) => _networkActionsController!.banWirelessClient(
    macAddress,
    iface: iface,
    banTimeSeconds: banTimeSeconds,
    context: context,
  );

  Future<bool> unbanWirelessClient(
    String macAddress, {
    BuildContext? context,
  }) => _networkActionsController!.unbanWirelessClient(
    macAddress,
    context: context,
  );

  Future<Map<String, List<Map<String, dynamic>>>>
  fetchRestrictedAndBannedClientsLive({BuildContext? context}) async {
    if (reviewerModeEnabled) {
      return {
        'restricted': [
          {
            'mac': '11:22:33:44:55:66',
            'name': 'Restricted-Tablet',
            'ip': '192.168.1.150',
            'type': 'restricted',
          },
        ],
        'banned': [
          {
            'mac': '99:88:77:66:55:44',
            'name': 'Banned-Guest-Phone',
            'ip': 'N/A',
            'type': 'banned',
          },
        ],
      };
    }
    if (_authService?.sysauth == null || _authService?.ipAddress == null) {
      return {'restricted': [], 'banned': []};
    }
    final data = await _apiService!.fetchRestrictedAndBannedClientsLive(
      _authService!.ipAddress!,
      _authService!.sysauth!,
      _authService!.useHttps,
    );

    data['restricted'] ??= [];
    data['banned'] ??= [];

    // Ensure all locally tracked banned & paused MACs are included instantly
    final bannedSet = data['banned']!
        .map((e) => e['mac']?.toString().toUpperCase() ?? '')
        .where((m) => m.isNotEmpty)
        .toSet();

    for (final mac in bannedWirelessMacs) {
      if (!bannedSet.contains(mac)) {
        bannedSet.add(mac);
        data['banned']!.add({
          'mac': mac,
          'name': mac,
          'ip': 'N/A',
          'type': 'banned',
          'source': 'Wi-Fi Access Control (Banned)',
        });
      }
    }

    final restrictedSet = data['restricted']!
        .map((e) => e['mac']?.toString().toUpperCase() ?? '')
        .where((m) => m.isNotEmpty)
        .toSet();

    for (final mac in pausedInternetMacs) {
      if (!restrictedSet.contains(mac)) {
        restrictedSet.add(mac);
        data['restricted']!.add({
          'mac': mac,
          'name': mac,
          'ip': 'N/A',
          'type': 'restricted',
          'source': 'Internet Access Paused',
        });
      }
    }

    // Enrich names and IP addresses from clients list
    final clientMap = {
      for (final c in clients)
        c.macAddress.toUpperCase().replaceAll('-', ':'): c,
    };

    for (final listKey in ['restricted', 'banned']) {
      for (final item in data[listKey]!) {
        final mac =
            item['mac']?.toString().toUpperCase().replaceAll('-', ':') ?? '';
        final client = clientMap[mac];
        if (client != null) {
          if (item['name'] == null || item['name'] == mac) {
            item['name'] = client.displayName;
          }
          if (item['ip'] == null || item['ip'] == 'N/A') {
            item['ip'] = client.ipAddress;
          }
        }
      }
    }

    _networkActionsController?.updatePausedInternetMacs(restrictedSet);
    _networkActionsController?.updateBannedWirelessMacs(bannedSet);

    return data;
  }

  void _safeSetMapEntry(Map target, dynamic key, dynamic value) {
    try {
      target[key] = value;
    } catch (_) {
      try {
        if (value is bool) {
          target[key] = value ? '1' : '0';
        } else if (value is String) {
          if (value == '1') {
            target[key] = true;
          } else if (value == '0') {
            target[key] = false;
          }
        }
      } catch (_) {}
    }
  }

  void _mutateWirelessRadioInMemory(String radioName, bool enable) {
    if (dashboardData != null) {
      if (dashboardData!['uciWirelessConfig'] is Map) {
        final uci = dashboardData!['uciWirelessConfig'] as Map;
        final uciValues = (uci['values'] is Map) ? (uci['values'] as Map) : uci;
        if (uciValues[radioName] is Map) {
          _safeSetMapEntry(
            uciValues[radioName] as Map,
            'disabled',
            enable ? '0' : '1',
          );
        } else {
          uciValues[radioName] = {'disabled': enable ? '0' : '1'};
        }
      }
      if (dashboardData!['wireless'] is Map) {
        final wMap = dashboardData!['wireless'] as Map;
        if (wMap[radioName] is Map) {
          final r = wMap[radioName] as Map;
          _safeSetMapEntry(r, 'up', enable);
          _safeSetMapEntry(r, 'disabled', !enable);
          if (r['config'] is Map) {
            _safeSetMapEntry(r['config'] as Map, 'disabled', !enable);
          }
        }
      }
    }
  }

  void _mutateSsidInMemory(String ifaceSection, bool enabled) {
    if (dashboardData != null) {
      if (dashboardData!['uciWirelessConfig'] is Map) {
        final uci = dashboardData!['uciWirelessConfig'] as Map;
        final uciValues = (uci['values'] is Map) ? (uci['values'] as Map) : uci;
        if (uciValues[ifaceSection] is Map) {
          _safeSetMapEntry(
            uciValues[ifaceSection] as Map,
            'disabled',
            enabled ? '0' : '1',
          );
        } else {
          uciValues[ifaceSection] = {'disabled': enabled ? '0' : '1'};
        }
      }
      if (dashboardData!['wireless'] is Map) {
        final wMap = dashboardData!['wireless'] as Map;
        for (final r in wMap.values) {
          if (r is Map && r['interfaces'] is List) {
            for (final iface in (r['interfaces'] as List)) {
              if (iface is Map &&
                  (iface['section'] == ifaceSection ||
                      iface['ifname'] == ifaceSection)) {
                _safeSetMapEntry(iface, 'disabled', !enabled);
                _safeSetMapEntry(iface, 'up', enabled);
                if (iface['config'] is Map) {
                  _safeSetMapEntry(
                    iface['config'] as Map,
                    'disabled',
                    enabled ? '0' : '1',
                  );
                }
              }
            }
          }
        }
      }
    }
  }

  Future<bool> setSsidEnabled(
    String ifaceSection,
    bool enabled, {
    BuildContext? context,
  }) async {
    if (reviewerModeEnabled) {
      await Future.delayed(const Duration(milliseconds: 300));
      _mutateSsidInMemory(ifaceSection, enabled);
      invalidateInFlightDashboardFetches();
      notifyListeners();
      return true;
    }
    if (_authService?.sysauth == null || _authService?.ipAddress == null) {
      return false;
    }
    final res = await _apiService!.setSsidEnabled(
      _authService!.ipAddress!,
      _authService!.sysauth!,
      _authService!.useHttps,
      ifaceSection: ifaceSection,
      enabled: enabled,
    );
    if (res) {
      _mutateSsidInMemory(ifaceSection, enabled);
      invalidateInFlightDashboardFetches();
      notifyListeners();
      unawaited(fetchDashboardData());
    }
    return res;
  }

  Future<bool> toggleWirelessRadio(
    String radioName,
    bool enable, {
    BuildContext? context,
  }) async {
    if (reviewerModeEnabled) {
      await Future.delayed(const Duration(milliseconds: 300));
      _mutateWirelessRadioInMemory(radioName, enable);
      invalidateInFlightDashboardFetches();
      notifyListeners();
      return true;
    }
    if (_authService?.sysauth == null || _authService?.ipAddress == null) {
      return false;
    }
    final res = await _apiService!.toggleWirelessRadio(
      _authService!.ipAddress!,
      _authService!.sysauth!,
      _authService!.useHttps,
      radioName: radioName,
      enabled: enable,
    );
    if (res) {
      _mutateWirelessRadioInMemory(radioName, enable);
      invalidateInFlightDashboardFetches();
      notifyListeners();
      unawaited(fetchDashboardData());
    }
    return res;
  }

  static const String _wifiAccessControlPendingKey =
      'wifi_access_control_pending_revert';

  Future<void> _saveAccessControlPendingState(int startTimeMs) async {
    try {
      final payload = {
        'timestamp': startTimeMs,
        'priorMaclist': _networkActionsController?.priorMaclistSnapshot ?? {},
        'priorMacfilter':
            _networkActionsController?.priorMacfilterSnapshot ?? {},
      };
      await _secureStorageService.writeValue(
        _wifiAccessControlPendingKey,
        jsonEncode(payload),
      );
    } catch (e, stack) {
      Logger.exception('Failed to save access control pending state', e, stack);
    }
  }

  Future<void> _clearAccessControlPendingState() async {
    try {
      await _secureStorageService.deleteValue(_wifiAccessControlPendingKey);
    } catch (e, stack) {
      Logger.exception(
        'Failed to clear access control pending state',
        e,
        stack,
      );
    }
  }

  Future<void> _loadPendingAccessControlState() async {
    try {
      final jsonStr = await _secureStorageService.readValue(
        _wifiAccessControlPendingKey,
      );
      if (jsonStr == null || jsonStr.isEmpty) return;
      // Auto-revert timer removed per developer requirement.
      // Any previously unconfirmed access control state is cleared on app resume.
      await _clearAccessControlPendingState();
    } catch (e, stack) {
      Logger.exception('Failed to load pending access control state', e, stack);
    }
  }

  Future<bool> applyWifiAccessControl({
    required Map<String, List<String>> newMaclistByIface,
    required Map<String, String> newMacfilterByIface,
    required Map<String, List<String>> priorMaclistSnapshot,
    required Map<String, String> priorMacfilterSnapshot,
    BuildContext? context,
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final success = await _networkActionsController!.applyWifiAccessControl(
      newMaclistByIface: newMaclistByIface,
      newMacfilterByIface: newMacfilterByIface,
      priorMaclistSnapshot: priorMaclistSnapshot,
      priorMacfilterSnapshot: priorMacfilterSnapshot,
      context: context,
    );

    if (success) {
      await _saveAccessControlPendingState(nowMs);
    } else {
      await _clearAccessControlPendingState();
    }
    return success;
  }

  Future<bool> confirmWifiAccessControlChanges() async {
    await _clearAccessControlPendingState();
    return await _networkActionsController!.confirmWifiAccessControlChanges();
  }

  Future<bool> revertWifiAccessControlChanges({BuildContext? context}) async {
    await _clearAccessControlPendingState();
    return await _networkActionsController!.revertWifiAccessControlChanges(
      context: (context != null && context.mounted) ? context : null,
    );
  }

  RpcRepairResult? _lastRepairResult;
  RpcRepairResult? get lastRepairResult => _lastRepairResult;

  final Map<String, Future<RpcRepairResult>> _activeRepairFutures = {};

  _RepairExecutionScope _captureRepairScope() {
    final router = selectedRouter;
    return _RepairExecutionScope(
      router: router,
      apiService: _apiService,
      authService: _authService,
      sessionEpoch: _sessionEpoch,
      sshGeneration: _sshResolver.currentGeneration,
      wasReviewerMode: reviewerModeEnabled,
    );
  }

  bool _isRepairScopeCurrent(_RepairExecutionScope scope) {
    if (reviewerModeEnabled != scope.wasReviewerMode) {
      return false;
    }
    if (!identical(_apiService, scope.apiService) ||
        !identical(_authService, scope.authService) ||
        _sessionEpoch != scope.sessionEpoch ||
        _sshResolver.currentGeneration != scope.sshGeneration) {
      return false;
    }
    final capturedRouter = scope.router;
    final currentRouter = selectedRouter;
    if (capturedRouter == null) {
      return currentRouter == null;
    }
    if (currentRouter == null ||
        currentRouter.id != capturedRouter.id ||
        currentRouter.ipAddress != capturedRouter.ipAddress ||
        currentRouter.username != capturedRouter.username ||
        currentRouter.useHttps != capturedRouter.useHttps) {
      return false;
    }
    return true;
  }

  Future<bool> autoFixPermissions({
    BuildContext? context,
    bool forceRepair = false,
  }) async {
    final result = await autoFixPermissionsDetailed(
      context: context,
      forceRepair: forceRepair,
    );
    return result.success;
  }

  Future<RpcRepairResult> autoFixPermissionsDetailed({
    BuildContext? context,
    bool forceRepair = false,
  }) {
    final scope = _captureRepairScope();
    final repairKey = scope.dedupKey;
    final inFlight = _activeRepairFutures[repairKey];
    if (inFlight != null) {
      return inFlight;
    }

    late final Future<RpcRepairResult> future;
    future =
        _autoFixPermissionsInternal(
          scope: scope,
          context: context,
          forceRepair: forceRepair,
        ).whenComplete(() {
          if (identical(_activeRepairFutures[repairKey], future)) {
            _activeRepairFutures.remove(repairKey);
          }
        });
    _activeRepairFutures[repairKey] = future;
    return future;
  }

  Future<bool> _waitAndReauthenticateAfterRpcdRestart(
    _RepairExecutionScope scope, {
    String? luciUsername,
    String? passwordOverride,
    Duration initialWait = const Duration(milliseconds: 350),
  }) async {
    final router = scope.router;
    final api = scope.apiService;
    if (router == null || api == null || !_isRepairScopeCurrent(scope)) {
      return false;
    }
    final effectiveUser =
        (luciUsername != null && luciUsername.trim().isNotEmpty)
        ? luciUsername.trim()
        : (router.username.trim().isNotEmpty ? router.username.trim() : 'root');
    final effectivePass =
        (passwordOverride != null && passwordOverride.isNotEmpty)
        ? passwordOverride
        : router.password;

    if (initialWait > Duration.zero) {
      await Future<void>.delayed(initialWait);
    }
    if (!_isRepairScopeCurrent(scope)) {
      return false;
    }

    const delays = [
      Duration.zero,
      Duration(milliseconds: 450),
      Duration(milliseconds: 800),
      Duration(milliseconds: 1200),
      Duration(milliseconds: 1600),
    ];

    for (final delay in delays) {
      if (delay > Duration.zero) {
        await Future<void>.delayed(delay);
      }
      if (!_isRepairScopeCurrent(scope)) {
        return false;
      }
      try {
        final authRes = await api.authenticate(
          router.ipAddress,
          effectiveUser,
          effectivePass,
          router.useHttps,
        );
        if (!_isRepairScopeCurrent(scope)) {
          return false;
        }
        if (authRes.isSuccess &&
            authRes.token != null &&
            authRes.token!.isNotEmpty) {
          final candidateToken = authRes.token!;
          try {
            final acc = await api.call(
              router.ipAddress,
              candidateToken,
              authRes.actualUseHttps,
              object: 'session',
              method: 'access',
            );
            if (!_isRepairScopeCurrent(scope)) {
              return false;
            }
            if (acc is List && acc.isNotEmpty && acc[0] == 0) {
              scope.authService?.updateSessionToken(candidateToken);
              return true;
            }
          } catch (_) {
            // rpcd / ubusd still registering objects — continue retry
          }
        }
      } catch (e) {
        if (e is UnimplementedError || e is NoSuchMethodError) {
          return false;
        }
        // rpcd restarting — continue retry
      }
    }
    return false;
  }

  Future<RpcRepairResult?> _finalizeVerifiedRepair(
    _RepairExecutionScope scope, {
    required RpcRepairMethod method,
    required Duration initialWait,
    String? luciUsername,
    String? passwordOverride,
    int? sshPort,
  }) async {
    final router = scope.router;
    if (router == null || !_isRepairScopeCurrent(scope)) {
      return null;
    }
    await _waitAndReauthenticateAfterRpcdRestart(
      scope,
      luciUsername: luciUsername,
      passwordOverride: passwordOverride,
      initialWait: initialWait,
    );
    if (!_isRepairScopeCurrent(scope)) {
      return null;
    }
    await invalidateCapabilitiesCache(routerId: router.id);
    if (!_isRepairScopeCurrent(scope)) {
      return null;
    }
    final freshCaps = await probeRouterCapabilities(forceRefresh: true);
    if (!_isRepairScopeCurrent(scope)) {
      return null;
    }
    try {
      await fetchDashboardData(force: true);
    } catch (e) {
      Logger.warning('Post-repair fetchDashboardData failed: $e');
    }
    if (!_isRepairScopeCurrent(scope)) {
      return null;
    }

    if (freshCaps.isRpcVerified) {
      return RpcRepairResult.success(method, sshPort: sshPort);
    }
    return RpcRepairResult.failure(
      RpcRepairFailureReason.postRepairVerificationFailed,
      'Repair ran via ${method.name}, but live router verification (/bin/sh execution or RPC modules) still failed.',
      sshPort: sshPort,
    );
  }

  String? _extractMarkerDetail(String text, String marker) {
    for (final rawLine in text.split('\n')) {
      final idx = rawLine.indexOf(marker);
      if (idx == -1) continue;
      var detail = rawLine.substring(idx + marker.length).trim();
      if (detail.startsWith(':')) {
        detail = detail.substring(1).trim();
      }
      if (detail.isNotEmpty) {
        return detail;
      }
    }
    return null;
  }

  RpcRepairResult? _classifyRouterSetupMarkerFailure(
    String outputCombined,
    String cleanHost,
    int port,
  ) {
    if (outputCombined.contains('YALA_ACL_WRITE_FAILED')) {
      return RpcRepairResult.failure(
        RpcRepairFailureReason.aclWriteFailed,
        'Could not write /usr/share/rpcd/acl.d/yet-another-luci-app.json on $cleanHost (check flash space, read-only overlay, or root privileges).',
        sshPort: port,
      );
    }
    if (outputCombined.contains('YALA_NOT_ROOT')) {
      return RpcRepairResult.failure(
        RpcRepairFailureReason.notRoot,
        'SSH connected as a non-root user on $cleanHost:$port. Connect with root (UID 0) or run the manual SSH command as root.',
        sshPort: port,
      );
    }
    if (outputCombined.contains('YALA_WEB_SERVER_NOT_UHTTPD')) {
      return RpcRepairResult.failure(
        RpcRepairFailureReason.notUhttpdServer,
        'Router $cleanHost does not appear to use uhttpd (possibly nginx / custom web server). uhttpd-mod-ubus only applies to uhttpd.',
        sshPort: port,
      );
    }
    if (outputCombined.contains('YALA_NO_PKG_MANAGER')) {
      return RpcRepairResult.failure(
        RpcRepairFailureReason.noPackageManager,
        'Neither apk nor opkg package manager was found on $cleanHost. Firmware may be image-only without package management.',
        sshPort: port,
      );
    }
    if (outputCombined.contains('YALA_PKG_LOCKED')) {
      final detail = _extractMarkerDetail(outputCombined, 'YALA_PKG_LOCKED');
      return RpcRepairResult.failure(
        RpcRepairFailureReason.packageManagerLocked,
        'Router package manager on $cleanHost is currently locked by another process. Wait a few seconds and retry.${detail != null ? ' ($detail)' : ''}',
        sshPort: port,
      );
    }
    if (outputCombined.contains('YALA_READONLY_FS')) {
      final detail = _extractMarkerDetail(outputCombined, 'YALA_READONLY_FS');
      return RpcRepairResult.failure(
        RpcRepairFailureReason.readOnlyFilesystem,
        'Router filesystem on $cleanHost is mounted read-only (failsafe or exhausted overlay).${detail != null ? ' ($detail)' : ''}',
        sshPort: port,
      );
    }
    if (outputCombined.contains('YALA_NO_FREE_SPACE')) {
      final detail = _extractMarkerDetail(outputCombined, 'YALA_NO_FREE_SPACE');
      return RpcRepairResult.failure(
        RpcRepairFailureReason.insufficientSpace,
        'Insufficient free flash space on $cleanHost to install packages.${detail != null ? ' ($detail)' : ''}',
        sshPort: port,
      );
    }
    if (outputCombined.contains('YALA_PKG_FEED_UNREACHABLE')) {
      final detail = _extractMarkerDetail(
        outputCombined,
        'YALA_PKG_FEED_UNREACHABLE',
      );
      return RpcRepairResult.failure(
        RpcRepairFailureReason.packageFeedUnreachable,
        'Package feed update or download failed on $cleanHost (router offline, DNS failure, TLS/CA mismatch, or archived/404 release feed).${detail != null ? ' Details: $detail' : ''}',
        sshPort: port,
      );
    }
    if (outputCombined.contains('YALA_PKG_NOT_FOUND')) {
      final detail = _extractMarkerDetail(outputCombined, 'YALA_PKG_NOT_FOUND');
      return RpcRepairResult.failure(
        RpcRepairFailureReason.packageNotFound,
        'Package "uhttpd-mod-ubus" was not found in configured router feeds on $cleanHost (check /etc/opkg/distfeeds.conf or archive.openwrt.org).${detail != null ? ' Details: $detail' : ''}',
        sshPort: port,
      );
    }
    if (outputCombined.contains('YALA_PKG_INSTALL_FAILED')) {
      final detail = _extractMarkerDetail(
        outputCombined,
        'YALA_PKG_INSTALL_FAILED',
      );
      return RpcRepairResult.failure(
        RpcRepairFailureReason.packageInstallFailed,
        'Failed to install "uhttpd-mod-ubus" on $cleanHost.${detail != null ? ' Details: $detail' : ''}',
        sshPort: port,
      );
    }
    if (outputCombined.contains('YALA_UHTTPD_UBUS_SO_MISSING')) {
      return RpcRepairResult.failure(
        RpcRepairFailureReason.packageInstallFailed,
        'Package install returned success, but /usr/lib/uhttpd_ubus.so is still missing on $cleanHost.',
        sshPort: port,
      );
    }
    if (outputCombined.contains('YALA_UHTTPD_CONFIG_FAILED')) {
      return RpcRepairResult.failure(
        RpcRepairFailureReason.uhttpdConfigFailed,
        'Installed uhttpd-mod-ubus on $cleanHost, but failed to update/commit /etc/config/uhttpd ubus_prefix=/ubus.',
        sshPort: port,
      );
    }
    if (outputCombined.contains('YALA_RPCD_MISSING')) {
      return RpcRepairResult.failure(
        RpcRepairFailureReason.serviceRestartFailed,
        'uhttpd-mod-ubus was installed, but /etc/init.d/rpcd is missing on $cleanHost (rpcd service is required for LuCI ubus calls).',
        sshPort: port,
      );
    }
    if (outputCombined.contains('YALA_RPCD_RESTART_FAILED')) {
      final detail = _extractMarkerDetail(
        outputCombined,
        'YALA_RPCD_RESTART_FAILED',
      );
      return RpcRepairResult.failure(
        RpcRepairFailureReason.serviceRestartFailed,
        'Failed to restart rpcd on $cleanHost.${detail != null ? ' ($detail)' : ''}',
        sshPort: port,
      );
    }
    if (outputCombined.contains('YALA_UHTTPD_RESTART_FAILED')) {
      final detail = _extractMarkerDetail(
        outputCombined,
        'YALA_UHTTPD_RESTART_FAILED',
      );
      return RpcRepairResult.failure(
        RpcRepairFailureReason.serviceRestartFailed,
        'Failed to restart uhttpd on $cleanHost.${detail != null ? ' ($detail)' : ''}',
        sshPort: port,
      );
    }
    return null;
  }

  RpcRepairResult _classifySshFailure(
    SshCommandResult res,
    String cleanHost,
    String username,
    int port,
  ) {
    final errCombined =
        '${res.stderr}\n${res.stdout}\n${res.errorMessage ?? ''}'.trim();
    final markerFailure = _classifyRouterSetupMarkerFailure(
      errCombined,
      cleanHost,
      port,
    );
    if (markerFailure != null) {
      return markerFailure;
    }

    if (res.isUncertainExecution && !res.exitStatusConfirmed) {
      return RpcRepairResult.failure(
        RpcRepairFailureReason.sshUncertainOutcome,
        'SSH command on $cleanHost:$port may have started before the connection dropped or timed out. Verify router status or re-check permissions before retrying.',
        sshPort: port,
      );
    }

    switch (res.errorType) {
      case SshTransportErrorType.authenticationFailed:
      case SshTransportErrorType.authenticationAborted:
        return RpcRepairResult.failure(
          RpcRepairFailureReason.sshAuthFailed,
          'SSH authentication failed for $username@$cleanHost:$port. Verify your router password${username != 'root' ? ' or try root SSH access' : ' or Dropbear root login settings'}.',
          sshPort: port,
        );
      case SshTransportErrorType.handshakeFailed:
        return RpcRepairResult.failure(
          RpcRepairFailureReason.sshUnreachable,
          'SSH handshake or algorithm negotiation failed on $cleanHost:$port${errCombined.isNotEmpty ? ': $errCombined' : '.'}',
          sshPort: port,
        );
      case SshTransportErrorType.permissionDenied:
      case SshTransportErrorType.localNetworkDenied:
        return RpcRepairResult.failure(
          RpcRepairFailureReason.localNetworkPermissionBlocked,
          res.errorMessage?.isNotEmpty == true
              ? res.errorMessage!
              : 'Local network permission is required to connect to SSH on $cleanHost:$port.',
          sshPort: port,
        );
      case SshTransportErrorType.connectionRefused:
        return RpcRepairResult.failure(
          RpcRepairFailureReason.sshConnectionRefused,
          'SSH connection refused on $cleanHost:$port. Ensure Dropbear SSH is enabled on LAN and verify the SSH port.',
          sshPort: port,
        );
      case SshTransportErrorType.connectionTimeout:
      case SshTransportErrorType.commandTimeout:
        return RpcRepairResult.failure(
          RpcRepairFailureReason.sshTimedOut,
          'SSH command timed out on $cleanHost:$port. Check router internet access or run the manual command in SSH.',
          sshPort: port,
        );
      case SshTransportErrorType.vpnRoutingFailure:
        return RpcRepairResult.failure(
          RpcRepairFailureReason.sshUnreachable,
          res.errorMessage?.isNotEmpty == true
              ? res.errorMessage!
              : 'Active VPN routing prevented reaching SSH on $cleanHost:$port.',
          sshPort: port,
        );
      case SshTransportErrorType.hostUnreachable:
        return RpcRepairResult.failure(
          RpcRepairFailureReason.sshUnreachable,
          'Router SSH port $port on $cleanHost is unreachable. Check Wi-Fi/Ethernet link and router IP.',
          sshPort: port,
        );
      case SshTransportErrorType.unsupportedAuthMethod:
        return RpcRepairResult.failure(
          RpcRepairFailureReason.sshAuthFailed,
          'Configured SSH authentication method is unsupported for automated repair on $cleanHost:$port.',
          sshPort: port,
        );
      case SshTransportErrorType.interactiveInputRequired:
        return RpcRepairResult.failure(
          RpcRepairFailureReason.sshAuthFailed,
          'Configured SSH credentials require interactive passphrase or challenge entry. Open SSH Console or Configure to unlock or update credentials.',
          sshPort: port,
        );
      case SshTransportErrorType.unknown:
      case null:
        final detail = errCombined.isNotEmpty
            ? errCombined
            : 'exit code ${res.exitCode}';
        return RpcRepairResult.failure(
          RpcRepairFailureReason.unknown,
          'SSH setup failed ($detail). Please run the manual SSH script.',
          sshPort: port,
        );
    }
  }

  Future<RpcRepairResult> _autoFixPermissionsInternal({
    required _RepairExecutionScope scope,
    BuildContext? context,
    required bool forceRepair,
  }) async {
    RpcRepairResult recordIfCurrent(RpcRepairResult result) {
      if (!_isRepairScopeCurrent(scope)) {
        return const RpcRepairResult.failure(
          RpcRepairFailureReason.unknown,
          'Router session changed while repairing permissions.',
        );
      }
      _lastRepairResult = result;
      notifyListeners();
      return result;
    }

    RpcRepairResult discardStale() => const RpcRepairResult.failure(
      RpcRepairFailureReason.unknown,
      'Router session changed while repairing permissions.',
    );

    if (scope.wasReviewerMode || scope.apiService is MockApiService) {
      if (scope.wasReviewerMode ||
          (scope.router != null && scope.authService?.sysauth != null)) {
        await redetectCapabilities();
      }
      if (!_isRepairScopeCurrent(scope)) {
        return discardStale();
      }
      return recordIfCurrent(
        const RpcRepairResult.success(RpcRepairMethod.mock),
      );
    }

    final startLifecycleEpoch = _lifecycleBackgroundEpoch;
    final router = scope.router;
    if (router == null || router.ipAddress.trim().isEmpty) {
      return recordIfCurrent(
        const RpcRepairResult.failure(
          RpcRepairFailureReason.noRouter,
          'No active router selected.',
        ),
      );
    }

    if (!forceRepair) {
      await invalidateCapabilitiesCache(routerId: router.id);
      if (!_isRepairScopeCurrent(scope)) {
        return discardStale();
      }
      final currentSysauth = scope.authService?.sysauth;
      if (currentSysauth != null && currentSysauth.isNotEmpty) {
        final freshCaps = await probeRouterCapabilities(forceRefresh: true);
        if (!_isRepairScopeCurrent(scope)) {
          return discardStale();
        }
        if (freshCaps.isRpcVerified && freshCaps.hasYalaAclGroup) {
          Logger.info(
            'autoFixPermissions: Router permissions, YALA ACLs, and RPC packages are already verified. Skipping redundant fix script.',
          );
          return recordIfCurrent(
            const RpcRepairResult.success(RpcRepairMethod.verifiedAlready),
          );
        }
      }
    }

    final rawIp = router.ipAddress;
    final cleanHost = SshTargetHelper.extractHost(rawIp);
    final luciUsername = router.username.trim().isNotEmpty
        ? router.username.trim()
        : 'root';
    String? luciPassword = router.password;
    if (luciPassword.isEmpty) {
      final creds = await _secureStorageService.getCredentialsForHost(
        rawIp,
        router.useHttps,
      );
      if (!_isRepairScopeCurrent(scope)) {
        return discardStale();
      }
      if (creds['password'] != null && creds['password']!.isNotEmpty) {
        luciPassword = creds['password'];
      }
    }

    // If HTTP session is missing but router credentials exist, refresh HTTP token first.
    final preRepairSysauth = scope.authService?.sysauth;
    if ((preRepairSysauth == null || preRepairSysauth.isEmpty) &&
        luciPassword != null &&
        luciPassword.isNotEmpty &&
        scope.authService != null) {
      try {
        await scope.authService!.login(
          rawIp,
          luciUsername,
          luciPassword,
          router.useHttps,
          context: (context != null && context.mounted) ? context : null,
        );
      } catch (_) {}
      if (!_isRepairScopeCurrent(scope)) {
        return discardStale();
      }
    }

    // Attempt 1: Native HTTP RPC `file.exec` repair
    final activeSysauth = scope.authService?.sysauth;
    if (activeSysauth != null &&
        activeSysauth.isNotEmpty &&
        _networkActionsController != null) {
      final rpcSuccess = await _networkActionsController!.autoFixPermissions(
        context: (context != null && context.mounted) ? context : null,
        redetectOnSuccess: false,
      );
      if (!_isRepairScopeCurrent(scope)) {
        return discardStale();
      }
      if (rpcSuccess) {
        _sshResolver.invalidateDiscoveryForRouter(router.id);
        final finalized = await _finalizeVerifiedRepair(
          scope,
          method: RpcRepairMethod.httpRpc,
          luciUsername: luciUsername,
          passwordOverride: luciPassword,
          initialWait: const Duration(milliseconds: 1400),
        );
        if (finalized == null || !_isRepairScopeCurrent(scope)) {
          return discardStale();
        }
        if (finalized.success) {
          return recordIfCurrent(finalized);
        }
        Logger.warning(
          'HTTP RPC repair did not verify cleanly; falling back to SSH if available.',
        );
      }
    }

    // Attempt 2: Automated SSH fallback
    final ssh = _sshService;
    if (ssh == null || cleanHost.isEmpty) {
      return recordIfCurrent(
        const RpcRepairResult.failure(
          RpcRepairFailureReason.unknown,
          'HTTP RPC is restricted and SSH fallback is unavailable for this target.',
        ),
      );
    }

    if (!_isRepairScopeCurrent(scope)) {
      return discardStale();
    }

    final repairScope = _sshResolver.captureScope(expectedRouterId: router.id);
    if (repairScope == null || !_isRepairScopeCurrent(scope)) {
      return discardStale();
    }

    final resolved = await _sshResolver.resolveConnection(
      expectedRouterId: router.id,
      explicitScope: repairScope,
      forceRefreshDiscovery: forceRepair,
    );
    if (!_isRepairScopeCurrent(scope) || resolved.isCancelled) {
      return discardStale();
    }

    if (!resolved.hasValidSettings) {
      return recordIfCurrent(
        RpcRepairResult.failure(
          RpcRepairFailureReason.unknown,
          resolved.errorMessage ??
              'Stored SSH configuration for this router is invalid.',
          sshPort: resolved.port,
        ),
      );
    }

    final cfg =
        resolved.takeCredentialsSnapshot() ??
        SshProfileConfig.defaults(router.id);
    final sshUsername = cfg.effectiveUsername(router);
    var sshPassword = cfg.effectivePassword(router);
    if (!cfg.hasPasswordOverride &&
        sshPassword.isEmpty &&
        luciPassword != null &&
        luciPassword.isNotEmpty) {
      sshPassword = luciPassword;
    }

    final dropbearCfg = resolved.portResolution.dropbearConfig;
    final matchesDiscoveredListener =
        resolved.portResolution.source != SshPortResolutionSource.custom &&
        dropbearCfg != null &&
        dropbearCfg.configFound;

    if (matchesDiscoveredListener) {
      if (dropbearCfg.isExplicitlyDisabled) {
        return recordIfCurrent(
          RpcRepairResult.failure(
            RpcRepairFailureReason.sshDisabled,
            'Dropbear SSH is disabled on this router. Enable SSH or run the manual script.',
            sshPort: resolved.port,
          ),
        );
      }

      if (cfg.authMethod == SshAuthMethod.password &&
          !dropbearCfg.allowsPasswordLoginFor(sshUsername)) {
        return recordIfCurrent(
          RpcRepairResult.failure(
            RpcRepairFailureReason.sshPasswordAuthDisabled,
            'SSH password authentication for $sshUsername is disabled in router Dropbear settings.',
            sshPort: resolved.port,
          ),
        );
      }
    }

    if (cfg.authMethod == SshAuthMethod.keyboardInteractive ||
        resolved.metadata.requiresKeyPassphrasePrompt) {
      return recordIfCurrent(
        RpcRepairResult.failure(
          RpcRepairFailureReason.sshAuthFailed,
          'Configured SSH authentication requires interactive input. Open SSH Console or Configure to authenticate.',
          sshPort: resolved.port,
        ),
      );
    }

    final hasKey =
        (cfg.authMethod == SshAuthMethod.publicKey ||
            cfg.authMethod == SshAuthMethod.publicKeyWithPasswordFallback) &&
        cfg.hasPrivateKey;
    if (!hasKey && sshPassword.isEmpty) {
      return recordIfCurrent(
        RpcRepairResult.failure(
          RpcRepairFailureReason.missingPassword,
          'Router password is required for automated SSH fallback.',
          sshPort: resolved.port,
        ),
      );
    }

    final access =
        await LocalNetworkPermissionService.ensureForegroundAccessForTarget(
          host: cleanHost,
          context: (context != null && context.mounted) ? context : null,
          allowPrompt: context != null && context.mounted,
        );
    if (!_isRepairScopeCurrent(scope)) {
      return discardStale();
    }
    if (!access.isAllowed) {
      return recordIfCurrent(
        RpcRepairResult.failure(
          RpcRepairFailureReason.localNetworkPermissionBlocked,
          access.permissionOutcome.isBridgeError
              ? 'Could not verify Android Local Network permission state for SSH fallback.'
              : 'Local Network permission is required on Android for SSH fallback.',
          sshPort: resolved.port,
        ),
      );
    }

    if (!_isRepairScopeCurrent(scope) ||
        startLifecycleEpoch != _lifecycleBackgroundEpoch) {
      return discardStale();
    }

    Logger.info(
      'HTTP RPC autoFixPermissions restricted. Falling back to SSH for $sshUsername@$cleanHost:${resolved.port}...',
    );
    final fixScript = ApiService.getPermissionsFixScript();
    const totalTimeout = Duration(seconds: 90);
    final sw = Stopwatch()..start();
    var activePort = resolved.port;
    final authOptions = SshAuthOptions(
      authMethod: cfg.authMethod,
      privateKeyPem: cfg.privateKeyPem,
      keyPassphrase: cfg.keyPassphrase,
      isForegroundInteractive: false,
    );

    if (startLifecycleEpoch != _lifecycleBackgroundEpoch) {
      return discardStale();
    }

    Future<SshCommandResult> runRepairSshAttempt(int port, Duration budget) {
      Future<SshCommandResult> invoke(Duration attemptBudget) =>
          executeSshCommandWithAuthFallback(
            ssh,
            host: cleanHost,
            username: sshUsername,
            password: sshPassword,
            port: port,
            command: fixScript,
            timeout: attemptBudget,
            authOptions: authOptions,
          );
      if (context == null) {
        return invoke(budget);
      }
      return SshForegroundDiagnostics.executeCommandWithRecovery(
        host: cleanHost,
        port: port,
        timeout: budget,
        minRetryBudget: const Duration(seconds: 2),
        isScopeValid: () =>
            _isRepairScopeCurrent(scope) &&
            startLifecycleEpoch == _lifecycleBackgroundEpoch,
        allowRecoveryRetry: true,
        runAttemptWithBudget: invoke,
      );
    }

    var res = await runRepairSshAttempt(activePort, totalTimeout);

    if (!_isRepairScopeCurrent(scope)) {
      return discardStale();
    }

    final remaining = totalTimeout - sw.elapsed;
    final canRetryPort22 =
        SshForegroundDiagnostics.canRetryCommandFailure(
          res,
          isScopeValid:
              _isRepairScopeCurrent(scope) &&
              startLifecycleEpoch == _lifecycleBackgroundEpoch,
          remainingBudget: remaining,
          minRemainingBudget: const Duration(seconds: 2),
        ) &&
        resolved.portResolution.source == SshPortResolutionSource.detected &&
        activePort != 22 &&
        res.errorType == SshTransportErrorType.connectionRefused;

    if (canRetryPort22) {
      Logger.info(
        'SSH refused on Auto-detected port $activePort; retrying fallback port 22...',
      );
      activePort = 22;
      res = await runRepairSshAttempt(22, remaining);
      if (!_isRepairScopeCurrent(scope)) {
        return discardStale();
      }
    }

    if (res.success) {
      if (startLifecycleEpoch != _lifecycleBackgroundEpoch) {
        return const RpcRepairResult.failure(
          RpcRepairFailureReason.unknown,
          'App moved to background while SSH repair completed; skipping automatic re-verification.',
        );
      }
      Logger.info(
        'Automated SSH autoFixPermissions script succeeded on $cleanHost:$activePort',
      );
      _sshResolver.invalidateDiscoveryForRouter(router.id);
      final finalized = await _finalizeVerifiedRepair(
        scope,
        method: RpcRepairMethod.sshFallback,
        luciUsername: luciUsername,
        passwordOverride: luciPassword,
        sshPort: activePort,
        initialWait: const Duration(milliseconds: 350),
      );
      if (finalized == null || !_isRepairScopeCurrent(scope)) {
        return discardStale();
      }
      return recordIfCurrent(finalized);
    }

    if (startLifecycleEpoch != _lifecycleBackgroundEpoch) {
      return _classifySshFailure(res, cleanHost, sshUsername, activePort);
    }

    return recordIfCurrent(
      _classifySshFailure(res, cleanHost, sshUsername, activePort),
    );
  }

  /// Installs `uhttpd-mod-ubus` (and optionally full YALA ACL + recommended packages)
  /// over SSH when LuCI login succeeds but `/ubus` endpoints return 404/405, then
  /// re-verifies HTTP/HTTPS authentication after `uhttpd` restarts.
  Future<RpcRepairResult> installUhttpdModUbusViaSsh({
    required String ipAddress,
    required String username,
    required String password,
    required bool useHttps,
    required bool includeFullPermissionsAndPackages,
    int sshPort = 22,
    String? luciUsername,
    BuildContext? context,
  }) async {
    final startRouterId = _routerService?.selectedRouter?.id;
    final startApiService = _apiService;
    final startAuthService = _authService;
    final startSshService = _sshService;
    final startSessionEpoch = _sessionEpoch;
    final startLifecycleEpoch = _lifecycleBackgroundEpoch;

    bool isSetupScopeCurrent() =>
        _routerService?.selectedRouter?.id == startRouterId &&
        identical(_apiService, startApiService) &&
        identical(_authService, startAuthService) &&
        identical(_sshService, startSshService) &&
        _sessionEpoch == startSessionEpoch &&
        _lifecycleBackgroundEpoch == startLifecycleEpoch;

    RpcRepairResult record(RpcRepairResult result) {
      if (!isSetupScopeCurrent()) {
        return const RpcRepairResult.failure(
          RpcRepairFailureReason.unknown,
          'Router session or app state changed during setup.',
        );
      }
      _lastRepairResult = result;
      notifyListeners();
      return result;
    }

    RpcRepairResult discardStaleSetup() => const RpcRepairResult.failure(
      RpcRepairFailureReason.unknown,
      'Router session or app state changed during setup.',
    );

    if (reviewerModeEnabled || _apiService is MockApiService) {
      return record(
        RpcRepairResult.success(RpcRepairMethod.mock, sshPort: sshPort),
      );
    }

    final cleanHost = SshTargetHelper.extractHost(ipAddress);
    final effectiveUser = username.trim().isEmpty ? 'root' : username.trim();

    if (cleanHost.isEmpty) {
      return record(
        RpcRepairResult.failure(
          RpcRepairFailureReason.sshUnreachable,
          'Router host/IP address is empty or invalid.',
          sshPort: sshPort,
        ),
      );
    }

    if (sshPort < 1 || sshPort > 65535) {
      return record(
        RpcRepairResult.failure(
          RpcRepairFailureReason.unknown,
          'Invalid SSH port ($sshPort). Enter a port between 1 and 65535.',
          sshPort: sshPort,
        ),
      );
    }

    if (password.isEmpty) {
      return record(
        RpcRepairResult.failure(
          RpcRepairFailureReason.missingPassword,
          'Router password is required to install uhttpd-mod-ubus via SSH.',
          sshPort: sshPort,
        ),
      );
    }

    if (_sshService == null) {
      return record(
        RpcRepairResult.failure(
          RpcRepairFailureReason.unknown,
          'SSH client service is unavailable on this device.',
          sshPort: sshPort,
        ),
      );
    }

    final access =
        await LocalNetworkPermissionService.ensureForegroundAccessForTarget(
          host: cleanHost,
          context: (context != null && context.mounted) ? context : null,
          allowPrompt: context != null && context.mounted,
        );
    if (!isSetupScopeCurrent()) {
      return discardStaleSetup();
    }
    if (!access.isAllowed) {
      return record(
        RpcRepairResult.failure(
          RpcRepairFailureReason.localNetworkPermissionBlocked,
          access.permissionOutcome.isBridgeError
              ? 'Could not verify Android Local Network permission state for SSH setup.'
              : 'Local Network permission is required on Android to connect via SSH.',
          sshPort: sshPort,
        ),
      );
    }

    if (!isSetupScopeCurrent()) {
      return discardStaleSetup();
    }

    Logger.info(
      'Installing uhttpd-mod-ubus (full=$includeFullPermissionsAndPackages) via SSH on $effectiveUser@$cleanHost:$sshPort...',
    );
    final script = ApiService.getUhttpdModUbusSetupScript(
      includeFullPermissionsAndPackages: includeFullPermissionsAndPackages,
    );
    const setupTimeout = Duration(seconds: 120);
    final SshCommandResult res;
    if (context != null) {
      res = await SshForegroundDiagnostics.executeCommandWithRecovery(
        host: cleanHost,
        port: sshPort,
        timeout: setupTimeout,
        minRetryBudget: const Duration(seconds: 2),
        isScopeValid: isSetupScopeCurrent,
        allowRecoveryRetry: true,
        runAttemptWithBudget: (budget) => executeSshCommandWithAuthFallback(
          _sshService!,
          host: cleanHost,
          username: effectiveUser,
          password: password,
          port: sshPort,
          command: script,
          timeout: budget,
        ),
      );
    } else {
      res = await executeSshCommandWithAuthFallback(
        _sshService!,
        host: cleanHost,
        username: effectiveUser,
        password: password,
        port: sshPort,
        command: script,
        timeout: setupTimeout,
      );
    }

    if (!isSetupScopeCurrent()) {
      return discardStaleSetup();
    }

    final combinedOutput =
        '${res.stderr}\n${res.stdout}\n${res.errorMessage ?? ''}'.trim();
    final markerFailure = _classifyRouterSetupMarkerFailure(
      combinedOutput,
      cleanHost,
      sshPort,
    );
    if (markerFailure != null) {
      return record(markerFailure);
    }

    if (!res.success) {
      return record(
        _classifySshFailure(res, cleanHost, effectiveUser, sshPort),
      );
    }

    String? extraPkgWarning;
    final skippedPkgs = _extractMarkerDetail(
      combinedOutput,
      'YALA_WARN_EXTRA_PKGS',
    );
    if (skippedPkgs != null && skippedPkgs.isNotEmpty) {
      extraPkgWarning =
          'uhttpd-mod-ubus is installed, but optional package(s) could not be installed ($skippedPkgs). You can install them later inside YALA.';
    }

    if (_apiService != null) {
      final verifyUser =
          (luciUsername != null && luciUsername.trim().isNotEmpty)
          ? luciUsername.trim()
          : effectiveUser;
      const retryDelays = [
        Duration.zero,
        Duration(milliseconds: 500),
        Duration(milliseconds: 1000),
      ];
      AuthResult? lastVerifyResult;
      Object? lastVerifyError;

      for (int attempt = 0; attempt < retryDelays.length; attempt++) {
        if (!isSetupScopeCurrent()) {
          return discardStaleSetup();
        }
        if (retryDelays[attempt] > Duration.zero) {
          await Future.delayed(retryDelays[attempt]);
          if (!isSetupScopeCurrent()) {
            return discardStaleSetup();
          }
        }
        try {
          final authRes = await _apiService!.authenticate(
            ipAddress,
            verifyUser,
            password,
            useHttps,
          );
          if (!isSetupScopeCurrent()) {
            return discardStaleSetup();
          }
          lastVerifyResult = authRes;
          lastVerifyError = null;
          if (authRes.isSuccess) {
            Logger.info(
              'Verified /ubus endpoint on $cleanHost after uhttpd-mod-ubus setup (attempt ${attempt + 1})',
            );
            return record(
              RpcRepairResult.success(
                RpcRepairMethod.sshFallback,
                sshPort: sshPort,
                warningMessage: extraPkgWarning,
              ),
            );
          }
          if (authRes.status == AuthStatus.invalidCredentials) {
            break;
          }
        } catch (e) {
          lastVerifyError = e;
        }
      }

      if (!isSetupScopeCurrent()) {
        return discardStaleSetup();
      }
      return describePostRepairVerifyFailure(
        lastVerifyResult: lastVerifyResult,
        lastVerifyError: lastVerifyError,
        ipAddress: ipAddress,
        cleanHost: cleanHost,
        sshPort: sshPort,
        onRecord: record,
      );
    }

    return record(
      RpcRepairResult.success(
        RpcRepairMethod.sshFallback,
        sshPort: sshPort,
        warningMessage: extraPkgWarning,
      ),
    );
  }

  /// Exhaustively maps every [AuthStatus] outcome during post-SSH `/ubus`
  /// verification so `AuthStatus.tlsError` and other explicit statuses never
  /// fall through to an unintended generic error.
  @visibleForTesting
  static RpcRepairResult describePostRepairVerifyFailure({
    required AuthResult? lastVerifyResult,
    required Object? lastVerifyError,
    required String ipAddress,
    required String cleanHost,
    required int sshPort,
    RpcRepairResult Function(RpcRepairResult)? onRecord,
  }) {
    final recordFn = onRecord ?? (RpcRepairResult r) => r;
    final status = lastVerifyResult?.status;
    switch (status) {
      case AuthStatus.missingUbusEndpoint:
        return recordFn(
          RpcRepairResult.failure(
            RpcRepairFailureReason.postRepairVerificationFailed,
            'uhttpd-mod-ubus setup finished via SSH, but $cleanHost still returned HTTP 404/405 for /ubus. Check /etc/config/uhttpd (ubus_prefix \'/ubus\') and run "/etc/init.d/uhttpd restart".',
            sshPort: sshPort,
          ),
        );
      case AuthStatus.invalidCredentials:
        return recordFn(
          RpcRepairResult.failure(
            RpcRepairFailureReason.postRepairVerificationFailed,
            'uhttpd-mod-ubus setup succeeded over SSH, but LuCI rejected your username or password during re-verification.',
            sshPort: sshPort,
          ),
        );
      case AuthStatus.tlsError:
        final detail = lastVerifyResult?.sanitizedTechnicalDetail;
        final suffix = detail != null ? ' ($detail)' : '';
        return recordFn(
          RpcRepairResult.failure(
            RpcRepairFailureReason.postRepairVerificationFailed,
            'uhttpd-mod-ubus setup succeeded over SSH, but HTTPS TLS verification failed while re-verifying LuCI$suffix. Check router TLS certificate settings or try HTTP on your local network.',
            sshPort: sshPort,
          ),
        );
      case AuthStatus.unreachable:
        if (lastVerifyResult?.failureCause == AuthFailureCause.httpsRequired) {
          return recordFn(
            RpcRepairResult.failure(
              RpcRepairFailureReason.postRepairVerificationFailed,
              'uhttpd-mod-ubus setup succeeded over SSH, but $cleanHost redirects HTTP requests to HTTPS. Enable HTTPS and try connecting again.',
              sshPort: sshPort,
            ),
          );
        }
        return recordFn(
          RpcRepairResult.failure(
            RpcRepairFailureReason.postRepairVerificationFailed,
            'uhttpd-mod-ubus setup succeeded over SSH, but $ipAddress was unreachable while re-verifying LuCI after restarting uhttpd. Check router HTTP/HTTPS access and try connecting.',
            sshPort: sshPort,
          ),
        );
      case AuthStatus.success:
      case AuthStatus.unknownError:
      case null:
        final sanitizedErr = lastVerifyError != null
            ? AuthDiagnosticsSanitizer.redactSensitiveText('$lastVerifyError')
            : null;
        return recordFn(
          RpcRepairResult.failure(
            RpcRepairFailureReason.postRepairVerificationFailed,
            'uhttpd-mod-ubus setup succeeded over SSH, but HTTP /ubus verification failed${sanitizedErr != null ? ' ($sanitizedErr)' : ''}.',
            sshPort: sshPort,
          ),
        );
    }
  }

  Future<bool> installNativeTemperatureHandler({BuildContext? context}) async {
    final ip = selectedRouter?.ipAddress;
    final auth = sysauth;
    final useHttps = selectedRouter?.useHttps ?? false;
    if (ip == null) return false;

    // 1. Try native OpenWrt HTTP ubus RPC first (if firmware permissions allow it)
    if (auth != null) {
      try {
        final rpcSuccess = await _apiService!.installNativeTemperatureHandler(
          ip,
          auth,
          useHttps,
        );
        if (rpcSuccess) {
          await fetchDashboardData(force: true);
          return true;
        }
      } catch (e) {
        Logger.warning('HTTP RPC install attempt failed: $e');
      }
    }

    // 2. Fall back to SSH installation using captured profile credentials
    final router = selectedRouter;
    if (router == null || _sshService == null) return false;
    final scope = _sshResolver.captureScope(expectedRouterId: router.id);
    if (scope == null) return false;

    final resolved = await _sshResolver.resolveConnection(
      expectedRouterId: router.id,
      explicitScope: scope,
    );
    if (resolved.isCancelled ||
        !resolved.hasValidSettings ||
        !_sshResolver.isScopeCurrent(scope)) {
      if (resolved.errorMessage != null) {
        Logger.warning(
          'Automated SSH temperature installation aborted: ${resolved.errorMessage}',
        );
      }
      return false;
    }

    final cfg = resolved.takeCredentialsSnapshot();
    if (cfg == null ||
        !cfg.canAttemptConnection(router, isForegroundInteractive: false)) {
      Logger.warning(
        'Automated SSH temperature installation aborted: usable non-interactive SSH credentials unavailable',
      );
      return false;
    }

    final username = cfg.effectiveUsername(router);
    final password = cfg.effectivePassword(router);

    Logger.info(
      'HTTP RPC installation was restricted. Falling back to SSH installation for $username@$ip:${resolved.port}...',
    );
    final installScript = ApiService.getNativeTemperatureHandlerScript();

    final cleanHost = resolved.normalizedHost;
    final res = await executeSshCommandWithAuthFallback(
      _sshService!,
      host: cleanHost.isNotEmpty ? cleanHost : ip,
      username: username,
      password: password,
      port: resolved.port,
      command: installScript,
      authOptions: SshAuthOptions(
        authMethod: cfg.authMethod,
        privateKeyPem: cfg.privateKeyPem,
        keyPassphrase: cfg.keyPassphrase,
        isForegroundInteractive: false,
      ),
    );

    if (res.success) {
      Logger.info('Automated SSH temperature installation succeeded on $ip');
      if (_sshResolver.isScopeCurrent(scope)) {
        await fetchDashboardData(force: true);
      }
      return true;
    } else {
      Logger.warning(
        'Automated SSH temperature installation failed: ${res.errorMessage ?? res.stderr}',
      );
    }

    return false;
  }

  Future<bool> manageServiceAction(
    String serviceName,
    String action, {
    BuildContext? context,
  }) => _networkActionsController!.manageServiceAction(
    serviceName,
    action,
    context: context,
  );

  Future<bool> saveCronJobs(
    List<String> cronLines, {
    BuildContext? context,
  }) async {
    if (reviewerModeEnabled) {
      if (dashboardData != null) {
        dashboardData!['cronJobs'] = List<String>.from(cronLines);
      }
      notifyListeners();
      return true;
    }

    final ip = selectedRouter?.ipAddress;
    if (ip == null || sysauth == null) return false;
    final useHttps = selectedRouter?.useHttps ?? false;

    final success = await _apiService!.saveCronJobs(
      ip,
      sysauth!,
      useHttps,
      cronLines: cronLines,
    );

    if (success) {
      if (dashboardData != null) {
        dashboardData!['cronJobs'] = List<String>.from(cronLines);
      }
      notifyListeners();
    }

    return success;
  }

  Future<bool> saveDdnsInstance(
    DdnsInstance instance, {
    BuildContext? context,
  }) async {
    if (reviewerModeEnabled) {
      if (dashboardData != null) {
        final overview = DdnsOverview.fromDashboardData(
          dashboardData,
          isReviewerMode: true,
        );
        final list = List<DdnsInstance>.from(overview.instances);
        final existingIdx = list.indexWhere((i) => i.name == instance.name);
        if (existingIdx >= 0) {
          list[existingIdx] = instance;
        } else {
          list.add(instance);
        }
        dashboardData!['ddns'] = {
          'global': {'is_enabled': '1'},
          for (final item in list)
            item.name: item.toUciParams()..['.type'] = 'service',
        };
      }
      notifyListeners();
      return true;
    }

    final ip = selectedRouter?.ipAddress;
    if (ip == null || sysauth == null) return false;
    final useHttps = selectedRouter?.useHttps ?? false;

    final success = await _apiService!.saveDdnsInstance(
      ip,
      sysauth!,
      useHttps,
      instance: instance,
    );

    if (success) {
      if (dashboardData != null && dashboardData!['ddns'] is Map) {
        dashboardData!['ddns'][instance.name] = instance.toUciParams()
          ..['.type'] = 'service';
      }
      notifyListeners();
      unawaited(fetchDashboardData());
    }

    return success;
  }

  Future<bool> deleteDdnsInstance(
    String instanceName, {
    BuildContext? context,
  }) async {
    if (reviewerModeEnabled) {
      if (dashboardData != null && dashboardData!['ddns'] is Map) {
        (dashboardData!['ddns'] as Map).remove(instanceName);
      }
      notifyListeners();
      return true;
    }

    final ip = selectedRouter?.ipAddress;
    if (ip == null || sysauth == null) return false;
    final useHttps = selectedRouter?.useHttps ?? false;

    final success = await _apiService!.deleteDdnsInstance(
      ip,
      sysauth!,
      useHttps,
      instanceName: instanceName,
    );

    if (success) {
      if (dashboardData != null && dashboardData!['ddns'] is Map) {
        (dashboardData!['ddns'] as Map).remove(instanceName);
      }
      notifyListeners();
      unawaited(fetchDashboardData());
    }

    return success;
  }

  Future<DdnsValidationResult> testDdnsConfiguration(
    DdnsInstance instance, {
    BuildContext? context,
  }) async {
    if (reviewerModeEnabled) {
      return _apiService!.testDdnsConfiguration(
        '',
        '',
        false,
        instance: instance,
      );
    }

    final ip = selectedRouter?.ipAddress;
    if (ip == null || sysauth == null) {
      return const DdnsValidationResult(
        isValid: false,
        errorMessage: 'No active router session',
      );
    }
    final useHttps = selectedRouter?.useHttps ?? false;

    return _apiService!.testDdnsConfiguration(
      ip,
      sysauth!,
      useHttps,
      instance: instance,
    );
  }

  Future<bool> toggleGlobalDdns(bool enable, {BuildContext? context}) async {
    if (reviewerModeEnabled) {
      if (dashboardData != null) {
        dashboardData!['ddns'] ??= {};
        dashboardData!['ddns']['global'] = {'is_enabled': enable ? '1' : '0'};
      }
      notifyListeners();
      return true;
    }

    final ip = selectedRouter?.ipAddress;
    if (ip == null || sysauth == null) return false;
    final useHttps = selectedRouter?.useHttps ?? false;

    final success = await _apiService!.toggleGlobalDdns(
      ip,
      sysauth!,
      useHttps,
      enable: enable,
    );

    if (success) {
      invalidateInFlightDashboardFetches();
      if (dashboardData != null) {
        dashboardData!['ddns'] ??= {};
        dashboardData!['ddns']['global'] = {'is_enabled': enable ? '1' : '0'};
      }
      notifyListeners();
      unawaited(fetchDashboardData());
    }

    return success;
  }

  /// Invalidates any in-flight background dashboard fetch to prevent stale overrides.
  void invalidateInFlightDashboardFetches() {
    _dashboardController?.invalidateInFlightFetches();
  }

  Future<bool> saveSqmQueue(SqmQueue queue, {BuildContext? context}) async {
    if (reviewerModeEnabled) {
      if (dashboardData != null) {
        dashboardData!['sqm'] ??= {};
        dashboardData!['sqm'][queue.name] = queue.toUciParams();
      }
      notifyListeners();
      return true;
    }

    final ip = selectedRouter?.ipAddress;
    if (ip == null || sysauth == null) return false;
    final useHttps = selectedRouter?.useHttps ?? false;

    final success = await _apiService!.saveSqmQueue(
      ip,
      sysauth!,
      useHttps,
      queue: queue,
    );

    if (success) {
      unawaited(fetchDashboardData());
    }

    return success;
  }

  Future<bool> deleteSqmQueue(
    String sectionName, {
    BuildContext? context,
  }) async {
    if (reviewerModeEnabled) {
      if (dashboardData != null && dashboardData!['sqm'] is Map) {
        (dashboardData!['sqm'] as Map).remove(sectionName);
      }
      notifyListeners();
      return true;
    }

    final ip = selectedRouter?.ipAddress;
    if (ip == null || sysauth == null) return false;
    final useHttps = selectedRouter?.useHttps ?? false;

    final success = await _apiService!.deleteSqmQueue(
      ip,
      sysauth!,
      useHttps,
      sectionName: sectionName,
    );

    if (success) {
      unawaited(fetchDashboardData());
    }

    return success;
  }

  Future<bool> toggleSqmService(bool enable, {BuildContext? context}) async {
    if (reviewerModeEnabled) {
      if (dashboardData != null) {
        dashboardData!['initScripts'] ??= {};
        dashboardData!['initScripts']['sqm'] = {
          'enabled': enable,
          'running': enable,
        };
      }
      notifyListeners();
      return true;
    }

    final ip = selectedRouter?.ipAddress;
    if (ip == null || sysauth == null) return false;
    final useHttps = selectedRouter?.useHttps ?? false;

    final success = await _apiService!.toggleSqmService(
      ip,
      sysauth!,
      useHttps,
      enable: enable,
    );

    if (success) {
      unawaited(fetchDashboardData());
    }

    return success;
  }

  Future<FlushDnsResult> flushDns({BuildContext? context}) async {
    if (reviewerModeEnabled) {
      return FlushDnsResult.success(
        flushedResolvers: const ['dnsmasq'],
        message: 'DNS cache flushed successfully (simulated).',
      );
    }

    final ip = selectedRouter?.ipAddress;
    if (ip == null || sysauth == null || _apiService == null) {
      return FlushDnsResult.failure('No active router session');
    }
    final useHttps = selectedRouter?.useHttps ?? false;

    return _apiService!.flushDns(ip, sysauth!, useHttps);
  }

  Future<bool> updateFirewallCustomRuleStatus(
    String sectionKey,
    bool enabled, {
    BuildContext? context,
  }) => _networkActionsController!.updateFirewallCustomRuleStatus(
    sectionKey,
    enabled,
    context: context,
  );

  Future<bool> updateFirewallFlowOffloading({
    required bool software,
    required bool hardware,
    String sectionKey = '@defaults[0]',
    BuildContext? context,
  }) async {
    final success = await _networkActionsController!
        .updateFirewallFlowOffloading(
          software: software,
          hardware: hardware,
          sectionKey: sectionKey,
          context: context,
        );
    if (success) {
      // Invalidate throttling & flow-offload runtime caches so next probe reflects updated state
      _throttlingPrereqsByRouter.clear();
      _flowOffloadingProbeByRouter.clear();
    }
    return success;
  }

  Future<void> refreshFirewallState() async {
    final ip =
        _routerService?.selectedRouter?.ipAddress ??
        (reviewerModeEnabled || _apiService is MockApiService
            ? '192.168.1.1'
            : null);
    final token =
        _authService?.sysauth ??
        (reviewerModeEnabled || _apiService is MockApiService
            ? 'mock_sysauth'
            : null);
    if (ip == null || token == null || _apiService == null) return;
    final useHttps = _routerService?.selectedRouter?.useHttps ?? false;
    try {
      final rawRpc = await _apiService!.call(
        ip,
        token,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'firewall'},
      );
      if (rawRpc is List && rawRpc.length > 1 && rawRpc[1] is Map) {
        if (dashboardData != null) {
          dashboardData!['uciFirewallConfig'] =
              rawRpc[1]['values'] ?? rawRpc[1];
        }
        notifyListeners();
      }
      await probeFlowOffloadingRuntime(forceRefresh: true);
    } catch (e, stack) {
      Logger.exception('refreshFirewallState failed', e, stack);
    }
  }

  Future<bool> addFirewallPortForward(
    FirewallPortForwarding portForward, {
    BuildContext? context,
  }) async {
    final ip = _routerService?.selectedRouter?.ipAddress;
    final token = _authService?.sysauth;
    if (ip == null || token == null || _apiService == null) return false;
    final useHttps = _routerService?.selectedRouter?.useHttps ?? false;
    final success = await _apiService!.addFirewallPortForward(
      ip,
      token,
      useHttps,
      portForward: portForward,
    );
    if (success) {
      await refreshFirewallState();
    }
    return success;
  }

  Future<bool> updateFirewallPortForward(
    FirewallPortForwarding portForward, {
    BuildContext? context,
  }) async {
    final ip = _routerService?.selectedRouter?.ipAddress;
    final token = _authService?.sysauth;
    if (ip == null || token == null || _apiService == null) return false;
    final useHttps = _routerService?.selectedRouter?.useHttps ?? false;
    final success = await _apiService!.updateFirewallPortForward(
      ip,
      token,
      useHttps,
      portForward: portForward,
    );
    if (success) {
      await refreshFirewallState();
    }
    return success;
  }

  Future<bool> deleteFirewallPortForward(
    String sectionKey, {
    BuildContext? context,
  }) async {
    final ip = _routerService?.selectedRouter?.ipAddress;
    final token = _authService?.sysauth;
    if (ip == null || token == null || _apiService == null) return false;
    final useHttps = _routerService?.selectedRouter?.useHttps ?? false;
    final success = await _apiService!.deleteFirewallPortForward(
      ip,
      token,
      useHttps,
      sectionKey: sectionKey,
    );
    if (success) {
      await refreshFirewallState();
    }
    return success;
  }

  Future<bool> addFirewallCustomRule(
    FirewallCustomRule rule, {
    BuildContext? context,
  }) async {
    final ip = _routerService?.selectedRouter?.ipAddress;
    final token = _authService?.sysauth;
    if (ip == null || token == null || _apiService == null) return false;
    final useHttps = _routerService?.selectedRouter?.useHttps ?? false;
    final success = await _apiService!.addFirewallCustomRule(
      ip,
      token,
      useHttps,
      rule: rule,
    );
    if (success) {
      await refreshFirewallState();
    }
    return success;
  }

  Future<bool> updateFirewallCustomRule(
    FirewallCustomRule rule, {
    BuildContext? context,
  }) async {
    final ip = _routerService?.selectedRouter?.ipAddress;
    final token = _authService?.sysauth;
    if (ip == null || token == null || _apiService == null) return false;
    final useHttps = _routerService?.selectedRouter?.useHttps ?? false;
    final success = await _apiService!.updateFirewallCustomRule(
      ip,
      token,
      useHttps,
      rule: rule,
    );
    if (success) {
      await refreshFirewallState();
    }
    return success;
  }

  Future<bool> deleteFirewallCustomRule(
    String sectionKey, {
    BuildContext? context,
  }) async {
    final ip = _routerService?.selectedRouter?.ipAddress;
    final token = _authService?.sysauth;
    if (ip == null || token == null || _apiService == null) return false;
    final useHttps = _routerService?.selectedRouter?.useHttps ?? false;
    final success = await _apiService!.deleteFirewallCustomRule(
      ip,
      token,
      useHttps,
      sectionKey: sectionKey,
    );
    if (success) {
      await refreshFirewallState();
    }
    return success;
  }

  Future<bool> reorderFirewallCustomRules({
    required String targetSectionKey,
    required String siblingSectionKey,
    required List<String> expectedRuleOrder,
    BuildContext? context,
  }) async {
    final ip = _routerService?.selectedRouter?.ipAddress;
    final token = _authService?.sysauth;
    if (ip == null || token == null || _apiService == null) return false;
    final useHttps = _routerService?.selectedRouter?.useHttps ?? false;
    final success = await _apiService!.reorderFirewallCustomRules(
      ip,
      token,
      useHttps,
      targetSectionKey: targetSectionKey,
      siblingSectionKey: siblingSectionKey,
      expectedRuleOrder: expectedRuleOrder,
    );
    if (success) {
      await refreshFirewallState();
    }
    return success;
  }

  Future<bool> applyPerDeviceNetworkAccessPolicy({
    required NetworkAccessPolicy policy,
    BuildContext? context,
  }) async {
    final ip =
        _routerService?.selectedRouter?.ipAddress ??
        (reviewerModeEnabled || _apiService is MockApiService
            ? '192.168.1.1'
            : null);
    final token =
        _authService?.sysauth ??
        (reviewerModeEnabled || _apiService is MockApiService
            ? 'mock_sysauth'
            : null);
    final caps =
        capabilities ??
        (reviewerModeEnabled || _apiService is MockApiService
            ? RouterCapabilities.mock()
            : null);
    if (ip == null || token == null || caps == null || _apiService == null) {
      return false;
    }
    final useHttps = _routerService?.selectedRouter?.useHttps ?? false;
    final success = await _apiService!.applyPerDeviceNetworkAccessPolicy(
      ip,
      token,
      useHttps,
      policy: policy,
      capabilities: caps,
    );
    if (success) {
      await refreshFirewallState();
    }
    return success;
  }

  NetworkAccessPolicy getDeviceNetworkAccessPolicy(String mac) {
    final normMac = ClientNamingHelper.normalizeMac(mac);
    final expiry = ClientPolicyScheduleService.instance.getExpiry(normMac);

    if (expiry != null && DateTime.now().isAfter(expiry)) {
      return NetworkAccessPolicy.unrestricted(normMac);
    }

    if (reviewerModeEnabled || _apiService is MockApiService) {
      final mockP = MockApiService.getMockPolicy(normMac);
      if (mockP != null) {
        return mockP.copyWith(scheduleExpiry: expiry);
      }
    }

    final rawFirewall = dashboardData?['uciFirewallConfig'];
    if (rawFirewall is Map) {
      final overview = FirewallOverview.fromUciData(
        Map<String, dynamic>.from(rawFirewall),
        backend: capabilities?.firewallBackend ?? FirewallBackend.fw4,
        isReviewerMode: reviewerModeEnabled,
      );
      final recognized = FirewallPolicyTranslator.recognizePolicy(
        targetMac: normMac,
        rules: overview.customRules,
      );
      if (recognized.hasActiveBlock) {
        return recognized.policy.copyWith(scheduleExpiry: expiry);
      }
    }

    if (_networkActionsController?.isInternetPaused(normMac) ?? false) {
      return NetworkAccessPolicy.blocked(normMac, scheduleExpiry: expiry);
    }

    if (ParentalControlsStore.instance.isMacPaused(normMac)) {
      return NetworkAccessPolicy.blocked(normMac, scheduleExpiry: expiry);
    }

    return NetworkAccessPolicy.unrestricted(normMac);
  }

  Future<bool> setDeviceNetworkAccessPolicy({
    required NetworkAccessPolicy policy,
    BuildContext? context,
  }) async {
    final normMac = ClientNamingHelper.normalizeMac(policy.targetMac);
    final normalizedPolicy = policy.copyWith(targetMac: normMac);

    if (normalizedPolicy.isEffectivelyBlocked) {
      final matchedIp = findClientByMac(normMac)?.ipAddress;
      final routerId = _routerService?.selectedRouter?.id;
      if (context != null && context.mounted) {
        final safe = await SelfDeviceGuard.checkSelfActionGuardrail(
          context,
          actionName: 'Block Internet Access',
          targetMac: normMac,
          targetIp: matchedIp,
          routerId: routerId,
        );
        if (!safe) return false;
      } else {
        final isSelf = await SelfDeviceGuard.isSelfDevice(
          normMac,
          matchedIp,
          routerId,
        );
        if (isSelf) {
          Logger.warning(
            'SelfDeviceGuard aborted: cannot block managing device ($normMac)',
          );
          return false;
        }
      }
    }

    final success = await applyPerDeviceNetworkAccessPolicy(
      policy: normalizedPolicy,
    );

    if (success) {
      if (normalizedPolicy.scheduleExpiry != null &&
          normalizedPolicy.isEffectivelyBlocked) {
        await ClientPolicyScheduleService.instance.saveSchedule(
          policy: normalizedPolicy,
        );
      } else {
        await ClientPolicyScheduleService.instance.clearSchedule(normMac);
      }

      _networkActionsController?.setInternetPausedLocally(
        normMac,
        normalizedPolicy.isEffectivelyBlocked,
      );

      if (!normalizedPolicy.isEffectivelyBlocked) {
        final parentalProfiles = ParentalControlsStore.instance.profilesForMac(
          normMac,
        );
        for (final p in parentalProfiles) {
          if (p.isPaused) {
            await ParentalControlsController.instance.resumeProfile(
              p,
              appState: this,
            );
          } else if (ParentalControlsStore.instance.isProfileCurrentlyBlocked(
            p,
          )) {
            ParentalControlsStore.instance.toggleProfileEnabled(
              p.id,
              enabled: false,
            );
            await saveParentalProfile(profile: p.copyWith(isEnabled: false));
          }
        }
      }

      notifyListeners();
    }
    return success;
  }

  Future<void> checkExpiredDevicePolicies() async {
    final expiredSchedules = ClientPolicyScheduleService.instance
        .getExpiredSchedules();
    if (expiredSchedules.isEmpty) return;

    for (final schedule in expiredSchedules) {
      final normMac = schedule.targetMac;
      final currentExpiry = ClientPolicyScheduleService.instance.getExpiry(
        normMac,
      );
      if (currentExpiry == null || currentExpiry != schedule.scheduleExpiry) {
        continue;
      }

      Logger.info('Expiring scheduled network block for $normMac');
      await setDeviceNetworkAccessPolicy(
        policy: NetworkAccessPolicy.unrestricted(normMac),
      );
      await ClientPolicyScheduleService.instance.clearSchedule(normMac);
    }
    notifyListeners();
  }

  final Map<String, Map<String, ClientSpeedLimit>> _speedLimitsByRouter = {};

  /// Per-router cache of [BandwidthThrottlingPrerequisites].
  /// Cleared on router switch, capability re-detect, package install, and
  /// firewall flow-offloading updates.
  final Map<String, BandwidthThrottlingPrerequisites>
  _throttlingPrereqsByRouter = {};

  /// Per-router cache of read-only [FlowOffloadingRuntimeProbe] results.
  final Map<String, FlowOffloadingRuntimeProbe> _flowOffloadingProbeByRouter =
      {};

  /// Returns cached [FlowOffloadingRuntimeProbe] for [routerId], if any.
  FlowOffloadingRuntimeProbe? getCachedFlowOffloadingProbe({String? routerId}) {
    final rKey = _getEffectiveSpeedLimitRouterKey(routerId);
    if (_flowOffloadingProbeByRouter.containsKey(rKey)) {
      return _flowOffloadingProbeByRouter[rKey];
    }
    if (reviewerModeEnabled) {
      return const FlowOffloadingRuntimeProbe.mockFull();
    }
    return null;
  }

  /// Sets cached flow offloading runtime probe for unit/widget tests.
  @visibleForTesting
  void setFlowOffloadingProbeForTesting(
    FlowOffloadingRuntimeProbe? probe, {
    String? routerId,
  }) {
    final rKey = _getEffectiveSpeedLimitRouterKey(routerId);
    if (probe == null) {
      _flowOffloadingProbeByRouter.remove(rKey);
    } else {
      _flowOffloadingProbeByRouter[rKey] = probe;
    }
    notifyListeners();
  }

  /// Probes router hardware/runtime flow offloading status (read-only) and caches
  /// per router. Returns cached value unless [forceRefresh] is true.
  Future<FlowOffloadingRuntimeProbe?> probeFlowOffloadingRuntime({
    String? routerId,
    bool forceRefresh = false,
  }) async {
    final rKey = _getEffectiveSpeedLimitRouterKey(routerId);
    if (!forceRefresh && _flowOffloadingProbeByRouter.containsKey(rKey)) {
      return _flowOffloadingProbeByRouter[rKey];
    }
    if (reviewerModeEnabled && _apiService == null) {
      const mock = FlowOffloadingRuntimeProbe.mockFull();
      _flowOffloadingProbeByRouter[rKey] = mock;
      return mock;
    }

    final router = selectedRouter;
    final ip =
        router?.ipAddress ??
        ((reviewerModeEnabled || _apiService is MockApiService)
            ? '192.168.1.1'
            : null);
    final token =
        _authService?.sysauth ??
        ((reviewerModeEnabled || _apiService is MockApiService)
            ? 'mock_sysauth'
            : null);
    final useHttps = router?.useHttps ?? false;

    if (_apiService == null || ip == null || token == null) {
      return _flowOffloadingProbeByRouter[rKey];
    }

    try {
      final probe = await _apiService!.probeFlowOffloadingRuntime(
        ip,
        token,
        useHttps,
      );
      _flowOffloadingProbeByRouter[rKey] = probe;
      notifyListeners();
      return probe;
    } catch (e) {
      Logger.warning('probeFlowOffloadingRuntime error: $e');
      return _flowOffloadingProbeByRouter[rKey];
    }
  }

  /// Last error message from [setClientSpeedLimit] / [removeClientSpeedLimit].
  /// Surfaced in UI toasts when the router rejects the QoS apply.
  String? lastSpeedLimitError;

  String _getEffectiveSpeedLimitRouterKey(String? routerId) {
    return routerId ?? selectedRouter?.id ?? 'default';
  }

  ClientSpeedLimit? getClientSpeedLimit(String mac, {String? routerId}) {
    final rKey = _getEffectiveSpeedLimitRouterKey(routerId);
    final normMac = ClientNamingHelper.normalizeMac(mac);

    if (_speedLimitsByRouter.containsKey(rKey)) {
      return _speedLimitsByRouter[rKey]?[normMac];
    }

    if (reviewerModeEnabled || _apiService is MockApiService) {
      final mock = MockApiService.getMockSpeedLimit(normMac, routerId: rKey);
      if (mock != null) return mock;
    }

    return null;
  }

  List<ClientSpeedLimit> getActiveSpeedLimitsForRouter({String? routerId}) {
    final rKey = _getEffectiveSpeedLimitRouterKey(routerId);

    if (_speedLimitsByRouter.containsKey(rKey)) {
      final limits = _speedLimitsByRouter[rKey]?.values.toList() ?? [];
      return limits.where((l) => l.isEffectivelyRestricted).toList();
    }

    if (reviewerModeEnabled || _apiService is MockApiService) {
      final mockLimits = MockApiService.getMockSpeedLimitsForRouter(rKey);
      if (mockLimits.isNotEmpty) {
        return mockLimits.values
            .where((l) => l.isEffectivelyRestricted)
            .toList();
      }
      return MockApiService.allMockSpeedLimits.values
          .where((l) => l.isEffectivelyRestricted)
          .toList();
    }

    return [];
  }

  Future<void> loadSpeedLimitsForRouter(String routerId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('router_${routerId}_speed_limits');
      final map = <String, ClientSpeedLimit>{};
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        decoded.forEach((key, val) {
          if (val is Map<String, dynamic>) {
            map[ClientNamingHelper.normalizeMac(key)] =
                ClientSpeedLimit.fromJson(val);
          }
        });
      }
      _speedLimitsByRouter[routerId] = map;
      notifyListeners();
    } catch (e) {
      Logger.warning('loadSpeedLimitsForRouter error: $e');
    }
  }

  Future<void> _persistSpeedLimitsForRouter(String routerId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final map = _speedLimitsByRouter[routerId] ?? {};
      final jsonMap = <String, dynamic>{};
      map.forEach((k, v) => jsonMap[k] = v.toJson());
      await prefs.setString(
        'router_${routerId}_speed_limits',
        jsonEncode(jsonMap),
      );
    } catch (e) {
      Logger.warning('_persistSpeedLimitsForRouter error: $e');
    }
  }

  /// Returns the cached [BandwidthThrottlingPrerequisites] for [routerId], if any.
  BandwidthThrottlingPrerequisites? getCachedThrottlingPrerequisites({
    String? routerId,
  }) {
    if (reviewerModeEnabled) {
      return const BandwidthThrottlingPrerequisites.allCapable();
    }
    final rKey = _getEffectiveSpeedLimitRouterKey(routerId);
    return _throttlingPrereqsByRouter[rKey];
  }

  /// Sets cached throttling prerequisites for unit/widget tests.
  @visibleForTesting
  void setThrottlingPrerequisitesForTesting(
    BandwidthThrottlingPrerequisites? prereqs, {
    String? routerId,
  }) {
    final rKey = _getEffectiveSpeedLimitRouterKey(routerId);
    if (prereqs == null) {
      _throttlingPrereqsByRouter.remove(rKey);
    } else {
      _throttlingPrereqsByRouter[rKey] = prereqs;
    }
    notifyListeners();
  }

  /// Returns the cached (or freshly probed) [BandwidthThrottlingPrerequisites]
  /// for the active router.
  ///
  /// In Reviewer Mode, always returns [BandwidthThrottlingPrerequisites.allCapable].
  Future<BandwidthThrottlingPrerequisites>
  checkBandwidthThrottlingPrerequisites({
    String? routerId,
    bool forceRefresh = false,
  }) async {
    final rKey = _getEffectiveSpeedLimitRouterKey(routerId);

    if (reviewerModeEnabled) {
      return const BandwidthThrottlingPrerequisites.allCapable();
    }

    if (!forceRefresh && _throttlingPrereqsByRouter.containsKey(rKey)) {
      return _throttlingPrereqsByRouter[rKey]!;
    }

    final router = selectedRouter;
    final ip =
        router?.ipAddress ??
        (_apiService is MockApiService ? '192.168.1.1' : null);
    final token =
        _authService?.sysauth ??
        (_apiService is MockApiService ? 'mock_sysauth' : null);
    final useHttps = router?.useHttps ?? false;

    if (_apiService == null || ip == null || token == null) {
      return const BandwidthThrottlingPrerequisites.failed();
    }

    try {
      final prereqs = await _apiService!.checkBandwidthThrottlingPrerequisites(
        ip,
        token,
        useHttps,
      );
      _throttlingPrereqsByRouter[rKey] = prereqs;
      return prereqs;
    } catch (e) {
      Logger.warning('checkBandwidthThrottlingPrerequisites error: $e');
      return const BandwidthThrottlingPrerequisites.failed();
    }
  }

  /// Installs the missing bandwidth throttling packages on the active router.
  ///
  /// Follows the same pattern as [BandwidthMonitorController.installNlbwmonPackage]:
  /// - Protected by a [RouterScopedOperationQueue] lock.
  /// - Automatically updates package lists once if the local index is stale.
  /// - Attempts `tc-tiny` first; falls back to `tc` for legacy OpenWrt 19.07 `opkg`.
  /// - After `tc` succeeds, re-probes and installs `kmod-sched-core` or
  ///   `kmod-sched-act-police` if still missing.
  /// - Clears [_throttlingPrereqsByRouter] and calls [redetectCapabilities] on success.
  ///
  /// Returns the [RpcResult] of the final install step (or update if that failed).
  Future<RpcResult<String>> installBandwidthThrottlingPackages({
    String? routerId,
    VoidCallback? onUpdatingPackageLists,
    VoidCallback? onInstallingPackage,
    @visibleForTesting
    Future<RpcResult<String>> Function(String pkg)? packageInstallerOverride,
    @visibleForTesting
    Future<RpcResult<String>> Function()? packageListUpdaterOverride,
  }) async {
    final rKey = _getEffectiveSpeedLimitRouterKey(routerId);

    if (reviewerModeEnabled) {
      _throttlingPrereqsByRouter[rKey] =
          const BandwidthThrottlingPrerequisites.allCapable();
      return RpcResult.success('');
    }

    Future<RpcResult<String>> runInstall(String pkgName) {
      if (packageInstallerOverride != null) {
        return packageInstallerOverride(pkgName);
      }
      return installPackage(pkgName);
    }

    Future<RpcResult<String>> runUpdate() {
      if (packageListUpdaterOverride != null) {
        return packageListUpdaterOverride();
      }
      return updatePackageLists();
    }

    return await RouterScopedOperationQueue.instance
        .runLocked<RpcResult<String>>(
          routerId: rKey,
          domain: '*',
          timeout: const Duration(seconds: 15),
          action: () async {
            // Step 1: Probe current state to determine what to install
            final prereqs = await checkBandwidthThrottlingPrerequisites(
              routerId: routerId,
              forceRefresh: packageInstallerOverride == null,
            );

            if (prereqs.probeFailed && packageInstallerOverride == null) {
              return RpcResult.failed(
                'Unable to verify router package state before installation.',
              );
            }

            if (!prereqs.probeFailed && !prereqs.hasMissingRequiredPackages) {
              return RpcResult.success('');
            }

            final primaryPkg = prereqs.probeFailed
                ? 'tc-tiny'
                : prereqs.primaryPackageToInstall;
            onInstallingPackage?.call();
            var res = await runInstall(primaryPkg);

            // If stale package index, update and retry once
            if (res.shouldRetryAfterFeedUpdate) {
              onUpdatingPackageLists?.call();
              final updateRes = await runUpdate();
              if (!updateRes.isSuccess) return updateRes;
              onInstallingPackage?.call();
              res = await runInstall(primaryPkg);
            }

            // Legacy 19.07 fallback: if 'tc-tiny' unknown, try 'tc'
            if (!res.isSuccess &&
                primaryPkg == 'tc-tiny' &&
                res.shouldRetryAfterFeedUpdate) {
              onInstallingPackage?.call();
              res = await runInstall('tc');
            }

            if (!res.isSuccess) return res;

            // Step 2: Re-probe and install remaining missing modules if needed
            if (packageInstallerOverride == null) {
              final postInstallPrereqs =
                  await checkBandwidthThrottlingPrerequisites(
                    routerId: routerId,
                    forceRefresh: true,
                  );

              if (!postInstallPrereqs.probeFailed) {
                if (!postInstallPrereqs.schedModulesAvailable) {
                  onInstallingPackage?.call();
                  final schedRes = await runInstall('kmod-sched-core');
                  if (!schedRes.isSuccess) return schedRes;
                }

                if (!postInstallPrereqs.nftAvailable &&
                    !postInstallPrereqs.actPoliceAvailable) {
                  onInstallingPackage?.call();
                  final policeRes = await runInstall('kmod-sched-act-police');
                  if (!policeRes.isSuccess) return policeRes;
                }
              }
            }

            // Refresh capabilities and update prereq cache
            _throttlingPrereqsByRouter.remove(rKey);
            try {
              await redetectCapabilities();
            } catch (_) {}
            if (packageInstallerOverride == null) {
              await checkBandwidthThrottlingPrerequisites(
                routerId: routerId,
                forceRefresh: true,
              );
            } else {
              _throttlingPrereqsByRouter[rKey] =
                  const BandwidthThrottlingPrerequisites.allCapable();
            }
            notifyListeners();

            return res;
          },
        );
  }

  Future<RpcResult<String>> _applyLimitsListForRouter(
    List<ClientSpeedLimit> allLimits, {
    BuildContext? context,
  }) async {
    final router = selectedRouter;
    final ip =
        router?.ipAddress ??
        (reviewerModeEnabled || _apiService is MockApiService
            ? '192.168.1.1'
            : null);
    final token =
        _authService?.sysauth ??
        (reviewerModeEnabled || _apiService is MockApiService
            ? 'mock_sysauth'
            : null);
    final caps =
        capabilities ??
        (reviewerModeEnabled || _apiService is MockApiService
            ? RouterCapabilities.mock()
            : null);
    final useHttps = router?.useHttps ?? false;

    if (_apiService != null && ip != null && token != null && caps != null) {
      return await _apiService!.applyClientSpeedLimitsDetailed(
        ip,
        token,
        useHttps,
        limits: allLimits,
        capabilities: caps,
      );
    }
    return RpcResult.success('');
  }

  /// Re-applies currently configured speed limits on the active router (if any).
  ///
  /// Used after installing missing QoS packages (`tc-tiny`) or disabling
  /// firewall flow offloading so existing rules immediately take effect.
  Future<bool> reapplyClientSpeedLimits({
    String? routerId,
    BuildContext? context,
  }) async {
    final rKey = _getEffectiveSpeedLimitRouterKey(routerId);
    final activeLimits = getActiveSpeedLimitsForRouter(routerId: rKey);
    if (activeLimits.isEmpty) return true;

    final result = await _applyLimitsListForRouter(
      activeLimits,
      context: context,
    );
    if (!result.isSuccess) {
      lastSpeedLimitError =
          (result.errorMessage != null &&
              result.errorMessage!.trim().isNotEmpty)
          ? result.errorMessage
          : result.userFriendlyActionError;
      return false;
    }
    lastSpeedLimitError = null;
    return true;
  }

  Future<bool> setClientSpeedLimit({
    required ClientSpeedLimit speedLimit,
    String? routerId,
    BuildContext? context,
  }) async {
    final rKey = _getEffectiveSpeedLimitRouterKey(routerId);
    final normMac = ClientNamingHelper.normalizeMac(speedLimit.targetMac);
    final normalizedLimit = speedLimit.copyWith(targetMac: normMac);

    if (!_speedLimitsByRouter.containsKey(rKey)) {
      _speedLimitsByRouter[rKey] = {};
    }

    // Snapshot previous entry for rollback on API failure
    final previousEntry = _speedLimitsByRouter[rKey]![normMac];

    if (normalizedLimit.isEffectivelyRestricted) {
      _speedLimitsByRouter[rKey]![normMac] = normalizedLimit;
    } else {
      _speedLimitsByRouter[rKey]!.remove(normMac);
    }

    final allLimits = _speedLimitsByRouter[rKey]!.values.toList();
    final result = await _applyLimitsListForRouter(allLimits, context: context);

    if (!result.isSuccess) {
      // Rollback in-memory state to avoid phantom 'Throttled' entries
      if (previousEntry != null) {
        _speedLimitsByRouter[rKey]![normMac] = previousEntry;
      } else {
        _speedLimitsByRouter[rKey]!.remove(normMac);
      }
      lastSpeedLimitError =
          (result.errorMessage != null &&
              result.errorMessage!.trim().isNotEmpty)
          ? result.errorMessage
          : result.userFriendlyActionError;
      return false;
    }

    lastSpeedLimitError = null;
    await _persistSpeedLimitsForRouter(rKey);
    notifyListeners();
    return true;
  }

  Future<bool> removeClientSpeedLimit(
    String mac, {
    String? routerId,
    BuildContext? context,
  }) async {
    final rKey = _getEffectiveSpeedLimitRouterKey(routerId);
    final normMac = ClientNamingHelper.normalizeMac(mac);

    if (!_speedLimitsByRouter.containsKey(rKey) ||
        !_speedLimitsByRouter[rKey]!.containsKey(normMac)) {
      return true;
    }

    // Snapshot for rollback on API failure
    final previousEntry = _speedLimitsByRouter[rKey]![normMac];

    _speedLimitsByRouter[rKey]!.remove(normMac);
    final allLimits = _speedLimitsByRouter[rKey]!.values.toList();
    final result = await _applyLimitsListForRouter(allLimits, context: context);

    if (!result.isSuccess) {
      // Rollback: restore the removed entry to avoid phantom 'Unrestricted' state
      if (previousEntry != null) {
        _speedLimitsByRouter[rKey]![normMac] = previousEntry;
      }
      lastSpeedLimitError =
          (result.errorMessage != null &&
              result.errorMessage!.trim().isNotEmpty)
          ? result.errorMessage
          : result.userFriendlyActionError;
      return false;
    }

    lastSpeedLimitError = null;
    await _persistSpeedLimitsForRouter(rKey);
    notifyListeners();
    return true;
  }

  /// Dynamically fetches and matches throttled clients for the specified router profile.
  Future<List<Map<String, dynamic>>> fetchThrottledClients({
    String? routerId,
  }) async {
    final rKey = _getEffectiveSpeedLimitRouterKey(routerId);
    if (!_speedLimitsByRouter.containsKey(rKey)) {
      await loadSpeedLimitsForRouter(rKey);
    }

    final activeLimits = getActiveSpeedLimitsForRouter(routerId: rKey);
    if (activeLimits.isEmpty) return [];

    List<Client> currentClients = [];
    try {
      currentClients = await fetchClientsForSelectedRouter();
    } catch (_) {
      currentClients = List<Client>.from(clients);
    }

    final clientByMac = <String, Client>{};
    for (final c in currentClients) {
      clientByMac[ClientNamingHelper.normalizeMac(c.macAddress)] = c;
    }

    final result = <Map<String, dynamic>>[];
    for (final limit in activeLimits) {
      final mac = ClientNamingHelper.normalizeMac(limit.targetMac);
      final client = clientByMac[mac];
      result.add({
        'limit': limit,
        'client': client,
        'targetMac': mac,
        'displayName': client?.displayName ?? limit.hostname ?? mac,
        'ipAddress': client?.ipAddress ?? limit.ipAddress,
        'isConnected': client?.isConnected ?? false,
        'connectionType': client?.connectionType ?? ConnectionType.unknown,
      });
    }

    return result;
  }

  Future<bool> updateWiredInterfaceStatus(
    String interfaceName,
    bool enabled, {
    BuildContext? context,
  }) => _networkActionsController!.updateWiredInterfaceStatus(
    interfaceName,
    enabled,
    context: context,
  );

  Future<bool> updateWirelessInterfaceStatus(
    String sectionKey,
    bool enabled, {
    BuildContext? context,
  }) => _networkActionsController!.updateWirelessInterfaceStatus(
    sectionKey,
    enabled,
    context: context,
  );

  Future<bool> restartWiredInterface(
    String interfaceName, {
    BuildContext? context,
  }) async {
    if (reviewerModeEnabled) {
      await Future.delayed(const Duration(milliseconds: 500));
      return true;
    }
    if (_authService?.sysauth == null || _authService?.ipAddress == null) {
      return false;
    }

    try {
      final ip = _authService!.ipAddress!;
      final sysauth = _authService!.sysauth!;
      final useHttps = _authService!.useHttps;

      bool success = false;

      // 1. Direct binary exec via rpcd: /sbin/ifdown and /sbin/ifup
      try {
        final downRes = await _apiService!.call(
          ip,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: {
            'command': '/sbin/ifdown',
            'params': [interfaceName],
          },
        );
        await Future.delayed(const Duration(milliseconds: 400));
        final upRes = await _apiService!.call(
          ip,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: {
            'command': '/sbin/ifup',
            'params': [interfaceName],
          },
        );
        if (_apiService!.execSucceeded(upRes) ||
            _apiService!.execSucceeded(downRes)) {
          success = true;
        }
      } catch (_) {}

      // 2. ubus network.interface down & up
      if (!success) {
        try {
          final downRes = await _apiService!.call(
            ip,
            sysauth,
            useHttps,
            object: 'network.interface.$interfaceName',
            method: 'down',
            params: {},
          );
          await Future.delayed(const Duration(milliseconds: 400));
          final upRes = await _apiService!.call(
            ip,
            sysauth,
            useHttps,
            object: 'network.interface.$interfaceName',
            method: 'up',
            params: {},
          );
          if ((downRes is List && downRes.isNotEmpty && downRes[0] == 0) ||
              (upRes is List && upRes.isNotEmpty && upRes[0] == 0)) {
            success = true;
          }
        } catch (_) {}
      }

      // 3. Shell fallback
      if (!success) {
        final execRes = await _apiService!.systemExec(
          ip,
          sysauth,
          useHttps,
          command:
              'ifdown $interfaceName 2>/dev/null; sleep 1; ifup $interfaceName 2>/dev/null',
        );
        if (_apiService!.execSucceeded(execRes)) {
          success = true;
        }
      }

      return success;
    } catch (e, stack) {
      Logger.exception(
        'restartWiredInterface failed for $interfaceName',
        e,
        stack,
      );
      return false;
    }
  }

  Future<bool> restartWirelessInterface(
    String sectionKey, {
    String? radioName,
    BuildContext? context,
  }) async {
    if (reviewerModeEnabled) {
      await Future.delayed(const Duration(milliseconds: 500));
      return true;
    }
    if (_authService?.sysauth == null || _authService?.ipAddress == null) {
      return false;
    }

    try {
      final ip = _authService!.ipAddress!;
      final sysauth = _authService!.sysauth!;
      final useHttps = _authService!.useHttps;

      bool success = false;

      // 1. Direct binary exec via rpcd: /sbin/wifi reload [radioName]
      final wifiReloadArgs = (radioName != null && radioName.isNotEmpty)
          ? ['reload', radioName]
          : ['reload'];
      try {
        final reloadRes = await _apiService!.call(
          ip,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: {'command': '/sbin/wifi', 'params': wifiReloadArgs},
        );
        if (_apiService!.execSucceeded(reloadRes)) {
          success = true;
        }
      } catch (e) {
        final errStr = e.toString().toLowerCase();
        if (errStr.contains('socket') ||
            errStr.contains('connection reset') ||
            errStr.contains('broken pipe') ||
            errStr.contains('connection closed') ||
            errStr.contains('clientexception')) {
          success = true;
        }
      }

      // 2. Direct binary exec via rpcd: /sbin/wifi down [radioName] && /sbin/wifi up [radioName]
      if (!success) {
        final wifiDownArgs = (radioName != null && radioName.isNotEmpty)
            ? ['down', radioName]
            : ['down'];
        final wifiUpArgs = (radioName != null && radioName.isNotEmpty)
            ? ['up', radioName]
            : ['up'];
        try {
          await _apiService!.call(
            ip,
            sysauth,
            useHttps,
            object: 'file',
            method: 'exec',
            params: {'command': '/sbin/wifi', 'params': wifiDownArgs},
          );
          await Future.delayed(const Duration(milliseconds: 500));
          final upRes = await _apiService!.call(
            ip,
            sysauth,
            useHttps,
            object: 'file',
            method: 'exec',
            params: {'command': '/sbin/wifi', 'params': wifiUpArgs},
          );
          if (_apiService!.execSucceeded(upRes)) {
            success = true;
          }
        } catch (_) {}
      }

      // 3. ubus network.wireless down/up if radioName is available
      if (!success && radioName != null && radioName.isNotEmpty) {
        try {
          final downRes = await _apiService!.call(
            ip,
            sysauth,
            useHttps,
            object: 'network.wireless',
            method: 'down',
            params: {'device': radioName},
          );
          await Future.delayed(const Duration(milliseconds: 400));
          final upRes = await _apiService!.call(
            ip,
            sysauth,
            useHttps,
            object: 'network.wireless',
            method: 'up',
            params: {'device': radioName},
          );
          if ((downRes is List && downRes.isNotEmpty && downRes[0] == 0) ||
              (upRes is List && upRes.isNotEmpty && upRes[0] == 0)) {
            success = true;
          }
        } catch (_) {}
      }

      // 4. Shell fallback via systemExec
      if (!success) {
        final rName = (radioName != null && radioName.isNotEmpty)
            ? radioName
            : '';
        final cmd = rName.isNotEmpty
            ? 'wifi reload $rName 2>/dev/null || (wifi down $rName 2>/dev/null; sleep 1; wifi up $rName 2>/dev/null) || wifi reload'
            : 'wifi reload 2>/dev/null || (wifi down 2>/dev/null; sleep 1; wifi up 2>/dev/null)';

        final execRes = await _apiService!.systemExec(
          ip,
          sysauth,
          useHttps,
          command: cmd,
        );
        if (_apiService!.execSucceeded(execRes)) {
          success = true;
        }
      }

      return success;
    } catch (e, stack) {
      Logger.exception(
        'restartWirelessInterface failed for $sectionKey',
        e,
        stack,
      );
      return false;
    }
  }

  Future<bool> setWirelessRadioState(
    String device,
    bool enabled, {
    BuildContext? context,
  }) async {
    if (reviewerModeEnabled) {
      // Simulate operation for reviewer mode
      await Future.delayed(const Duration(milliseconds: 500));
      await fetchDashboardData();
      return true;
    }

    if (_authService?.sysauth == null || _authService?.ipAddress == null) {
      return false;
    }

    try {
      // 1. Set the disabled state
      await _apiService!.uciSet(
        _authService!.ipAddress!,
        _authService!.sysauth!,
        _authService!.useHttps,
        config: 'wireless',
        section: device,
        values: {'disabled': enabled ? '0' : '1'},
      );

      // 2. Commit the changes
      await _apiService!.uciCommit(
        _authService!.ipAddress!,
        _authService!.sysauth!,
        _authService!.useHttps,
        config: 'wireless',
      );

      // 3. Reload wifi to apply changes
      await _apiService!.systemExec(
        _authService!.ipAddress!,
        _authService!.sysauth!,
        _authService!.useHttps,
        command: 'wifi reload',
      );

      // Refresh dashboard data to reflect the change
      await fetchDashboardData();

      return true;
    } catch (e) {
      _errorMessage = 'Failed to toggle Wi-Fi: $e';
      notifyListeners();
      return false;
    }
  }

  /// Fetches live configuration for a specific wireless section from router UCI
  Future<Map<String, dynamic>?> fetchWirelessSectionConfig(
    String sectionName,
  ) async {
    if (reviewerModeEnabled ||
        _apiService == null ||
        _authService?.sysauth == null ||
        _authService?.ipAddress == null) {
      return null;
    }
    try {
      final rawRpc = await _apiService!.call(
        _authService!.ipAddress!,
        _authService!.sysauth!,
        _authService!.useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'wireless', 'section': sectionName},
      );
      if (rawRpc is List && rawRpc.length > 1 && rawRpc[0] == 0) {
        final values = rawRpc[1];
        if (values is Map<String, dynamic>) {
          final valuesMap = values['values'] ?? values;
          if (valuesMap is Map) {
            return Map<String, dynamic>.from(valuesMap);
          }
        }
      }
    } catch (e) {
      Logger.debug(
        'fetchWirelessSectionConfig failed for section $sectionName: $e',
      );
    }
    return null;
  }

  /// Auto-migrates anonymous `cfg######` wifi-iface sections to named `wifinet#` identifiers.
  /// Returns the number of sections that were renamed (0 means nothing needed fixing).
  /// This prevents the "Wireless configuration migration" dialog in the LuCI web UI.
  Future<int> migrateAnonymousWirelessSections() async {
    if (reviewerModeEnabled ||
        _apiService == null ||
        _authService?.sysauth == null ||
        _authService?.ipAddress == null) {
      return 0;
    }
    return _apiService!.migrateAnonymousWirelessSections(
      _authService!.ipAddress!,
      _authService!.sysauth!,
      _authService!.useHttps,
    );
  }

  /// Fetches hardware-supported encryptions and ciphers directly from iwinfo/ubus for a specific wireless section
  Future<Map<String, List<Map<String, String>>>>
  fetchWirelessHardwareCapabilities({
    required String sectionName,
    String? radioName,
    BuildContext? context,
  }) async {
    if (reviewerModeEnabled ||
        _apiService == null ||
        _authService?.sysauth == null ||
        _authService?.ipAddress == null) {
      return _fallbackHardwareCapabilities();
    }

    return _apiService!.fetchWirelessHardwareCapabilities(
      sectionName: sectionName,
      radioName: radioName,
      ipAddress: _authService!.ipAddress!,
      sysauth: _authService!.sysauth!,
      useHttps: _authService!.useHttps,
    );
  }

  Future<Map<String, dynamic>> fetchWirelessRadioCapabilities({
    required String radioName,
    BuildContext? context,
  }) async {
    if (_apiService == null ||
        _authService?.sysauth == null ||
        _authService?.ipAddress == null) {
      return {};
    }

    return _apiService!.fetchWirelessRadioCapabilities(
      radioName: radioName,
      ipAddress: _authService!.ipAddress!,
      sysauth: _authService!.sysauth!,
      useHttps: _authService!.useHttps,
    );
  }

  Map<String, List<Map<String, String>>> _fallbackHardwareCapabilities() {
    return {'encryptions': fallbackEncryptions, 'ciphers': fallbackCiphers};
  }

  List<Map<String, String>> get fallbackEncryptions => [
    {'value': 'sae', 'label': 'WPA3-SAE (Personal / Strict)'},
    {'value': 'sae-mixed', 'label': 'WPA2/WPA3 Mixed (Transitional)'},
    {'value': 'psk2', 'label': 'WPA2-PSK (CCMP / AES)'},
    {'value': 'psk', 'label': 'WPA-PSK (Legacy / WPA1)'},
    {'value': 'owe', 'label': 'Enhanced Open (OWE)'},
    {'value': 'none', 'label': 'Open / No Encryption'},
  ];

  List<Map<String, String>> get fallbackCiphers => [
    {'value': 'auto', 'label': 'Auto (Hardware Default)'},
    {'value': 'ccmp', 'label': 'CCMP (AES)'},
    {'value': 'gcmp256', 'label': 'GCMP-256 (High Security)'},
    {'value': 'gcmp128', 'label': 'GCMP-128'},
    {'value': 'tkip', 'label': 'TKIP (Legacy)'},
  ];

  Future<bool> tryAutoLogin({
    bool force = false,
    bool fetchDashboard = true,
    BuildContext? context,
  }) => _sessionController!.tryAutoLogin(
    force: force,
    fetchDashboard: fetchDashboard,
    context: context,
  );

  /// Handles true backgrounding / screen lock without clearing read-only state
  /// while ensuring pre-suspension router change commands never replay on resume.
  void handleAppBackground() {
    _lifecycleBackgroundEpoch++;
    pauseThroughputTimer();
  }

  /// Handles app resumption when screen turns on or app returns from background
  Future<void> handleAppResume() async {
    LocalNetworkPermissionService.notifyAppResumed();
    await _sessionController?.handleAppResume();
    if (!reviewerModeEnabled && selectedRouter != null) {
      unawaited(fetchPublicIps());
    }
  }

  /// Refreshes extracted Material You dynamic color schemes from Android Monet / OS.
  Future<void> refreshDynamicColors({bool isStartup = false}) async {
    await _sessionController?.refreshDynamicColors(isStartup: isStartup);
  }

  /// Fetch all associated wireless MAC addresses from all wireless interfaces
  Future<Set<String>> fetchAllAssociatedWirelessMacs() async {
    if (reviewerModeEnabled) {
      // Use the interface method for mock/reviewer mode
      final stationsMap = await _apiService!.fetchAssociatedStations();
      final macs = <String>{};
      stationsMap.forEach((_, stations) {
        macs.addAll(stations.map((m) => m.toLowerCase()));
      });
      return macs;
    } else {
      // Use the context-aware method for real API calls
      if (_routerService?.selectedRouter == null ||
          _authService?.sysauth == null) {
        return {};
      }

      final ip = _routerService!.selectedRouter!.ipAddress;
      final useHttps = _routerService!.selectedRouter!.useHttps;

      final stationsMap = await _apiService!
          .fetchAllAssociatedWirelessMacsWithContext(
            ipAddress: ip,
            sysauth: _authService!.sysauth!,
            useHttps: useHttps,
          );
      final macs = <String>{};
      stationsMap.forEach((_, stations) {
        macs.addAll(stations.map((m) => m.toLowerCase()));
      });

      // Also include configured wireless maclist entries from dashboard data
      final wirelessConfig =
          dashboardData?['uciWirelessConfig'] ?? dashboardData?['wireless'];
      if (wirelessConfig is Map<String, dynamic>) {
        wirelessConfig.forEach((k, v) {
          if (v is Map<String, dynamic>) {
            final maclist = v['maclist'] ?? v['config']?['maclist'];
            if (maclist is List) {
              for (final item in maclist) {
                if (item != null && item.toString().isNotEmpty) {
                  macs.add(item.toString().toLowerCase());
                }
              }
            }
          }
        });
      }

      return macs;
    }
  }

  @override
  void dispose() {
    if (identical(this, _instance)) {
      return;
    }
    _throughputController?.dispose();
    _networkActionsController?.dispose();
    _accessControlTimerLifecycleManager?.dispose();
    _throughputTimer?.cancel();
    _pollingTimer?.cancel();
    _pollAttempts = 0;
    _isRebooting = false;
    super.dispose();
  }

  /// Aggregates DHCP leases across all configured routers and classifies clients
  /// as wireless if their MAC appears in any router's associated stations list.
  ///
  /// Guarantees top priority to the currently logged in router session:
  /// if the active router session data is still loading, it awaits its completion
  /// before initiating secondary router / Dumb AP queries.
  Future<List<Client>> fetchAggregatedClients({
    void Function(List<Client> clients)? onIncrementalUpdate,
  }) async {
    if (!_isActiveSessionDataReady) {
      await ensureActiveSessionDataReady();
    }
    final result =
        await (_clientController?.fetchAggregatedClients(
              onIncrementalUpdate: onIncrementalUpdate,
            ) ??
            Future.value(<Client>[]));
    final selected = _routerService?.selectedRouter;
    if (selected != null) {
      _syncSelfDeviceGuardBindings(selected, result);
    }
    return result;
  }

  bool get isClientsLoading => _clientController?.isFetchingClients ?? false;
  bool get hasFetchedClients => _clientController?.hasFetchedClients ?? false;

  /// Whether a Dumb AP is detected or present in the current setup
  bool get hasDumbAp =>
      (_clientController?.hasDumbAp ?? false) ||
      clients.any((c) => c.isDumbApClient) ||
      routers.length > 1;

  /// Clients associated with / connected via a Dumb AP
  List<Client> get dumbApClients =>
      clients.where((c) => c.isDumbApClient).toList();

  int get dumbApClientsCount => dumbApClients.length;

  /// Returns clients for the currently selected router only
  Future<List<Client>> fetchClientsForSelectedRouter() async {
    final result = await _clientController!.fetchClientsForSelectedRouter();
    final selected = _routerService?.selectedRouter;
    if (selected != null) {
      _syncSelfDeviceGuardBindings(selected, result);
    }
    return result;
  }

  void _syncSelfDeviceGuardBindings(
    model.Router router,
    List<Client> clientList,
  ) {
    final bindings = <String, String>{};
    void bind(String? ip, String? mac) {
      if (ip == null || mac == null) return;
      final cleanIp = ip.trim();
      final cleanMac = mac.trim();
      if (cleanIp.isEmpty ||
          cleanIp.toUpperCase() == 'N/A' ||
          cleanMac.isEmpty ||
          cleanMac.toUpperCase() == 'N/A') {
        return;
      }
      bindings[cleanIp] = cleanMac;
    }

    for (final c in clientList) {
      bind(c.ipAddress, c.macAddress);
      final v6List = c.ipv6Addresses;
      if (v6List != null) {
        for (final ip6 in v6List) {
          bind(ip6, c.macAddress);
        }
      }
    }

    final data = dashboardData;
    final rawLeases =
        data?['dhcpLeases'] ?? data?['dhcp_leases'] ?? data?['leases'];
    final leaseList = rawLeases is List
        ? rawLeases
        : (rawLeases is Map ? rawLeases['dhcp_leases'] as List? : null);
    if (leaseList != null) {
      for (final item in leaseList) {
        if (item is Map) {
          bind(
            item['ipaddr']?.toString() ?? item['ip']?.toString(),
            item['macaddr']?.toString() ?? item['mac']?.toString(),
          );
        }
      }
    }

    final rawHints = data?['hostHints'];
    if (rawHints is Map) {
      rawHints.forEach((macKey, info) {
        if (info is Map) {
          final ipAddrs = info['ipaddrs'];
          if (ipAddrs is List) {
            for (final ip in ipAddrs) {
              bind(ip?.toString(), macKey?.toString());
            }
          }
          final ip6Addrs = info['ip6addrs'];
          if (ip6Addrs is List) {
            for (final ip6 in ip6Addrs) {
              bind(ip6?.toString(), macKey?.toString());
            }
          }
        }
      });
    }

    if (bindings.isNotEmpty) {
      final endpointKey =
          '${router.useHttps ? "https" : "http"}://${router.ipAddress}';
      SelfDeviceGuard.updateRouterIpMacBindings(
        router.id,
        bindings,
        setAsActive: true,
      );
      SelfDeviceGuard.updateRouterIpMacBindings(endpointKey, bindings);
    }
  }

  Future<void> _syncSelfDeviceGuardContext({
    required model.Router router,
    FirewallOverview? firewallOverview,
    List<Client>? clientList,
  }) async {
    SelfDeviceGuard.setActiveRouterId(router.id);
    if (clientList != null) {
      _syncSelfDeviceGuardBindings(router, clientList);
    } else if (clients.isNotEmpty) {
      _syncSelfDeviceGuardBindings(router, clients);
    }

    final data = dashboardData;
    final interfaceDump = data?['interfaceDump'] as Map?;
    final rawFwConfig = data?['uciFirewallConfig'];
    FirewallOverview? effectiveOverview = firewallOverview;
    if (effectiveOverview == null && rawFwConfig is Map) {
      effectiveOverview = FirewallOverview.fromUciData(
        Map<String, dynamic>.from(rawFwConfig),
        backend: capabilities?.firewallBackend ?? FirewallBackend.fw4,
        isReviewerMode: reviewerModeEnabled,
      );
    }

    final routerIps = <String>{};
    final hostNormalized = HttpClientManager.normalizeHost(router.ipAddress);
    if (hostNormalized.isNotEmpty) {
      routerIps.add(hostNormalized);
    }

    final netV4Cidrs = <String, List<String>>{};
    final netV6Cidrs = <String, List<String>>{};
    final netIps = <String, Set<String>>{};

    final ifaceList = interfaceDump?['interface'];
    if (ifaceList is List) {
      for (final item in ifaceList) {
        if (item is! Map) continue;
        final netName =
            item['interface']?.toString().trim().toLowerCase() ?? '';
        if (netName.isEmpty) continue;
        final ipsForNet = netIps.putIfAbsent(netName, () => <String>{});

        final v4List = item['ipv4-address'];
        if (v4List is List) {
          for (final addr in v4List) {
            if (addr is Map && addr['address'] != null) {
              final ip = addr['address'].toString().trim().toLowerCase();
              if (ip.isNotEmpty) {
                routerIps.add(ip);
                ipsForNet.add(ip);
                final mask = addr['mask'];
                if (mask != null) {
                  netV4Cidrs
                      .putIfAbsent(netName, () => <String>[])
                      .add('$ip/$mask');
                }
              }
            }
          }
        }

        final v6List = item['ipv6-address'];
        if (v6List is List) {
          for (final addr in v6List) {
            if (addr is Map && addr['address'] != null) {
              final ip6 = addr['address'].toString().trim().toLowerCase();
              if (ip6.isNotEmpty) {
                routerIps.add(ip6);
                ipsForNet.add(ip6);
                final mask = addr['mask'];
                if (mask != null) {
                  netV6Cidrs
                      .putIfAbsent(netName, () => <String>[])
                      .add('$ip6/$mask');
                }
              }
            }
          }
        }

        final pdList = item['ipv6-prefix-assignment'];
        if (pdList is List) {
          for (final pd in pdList) {
            if (pd is Map && pd['local-address'] is Map) {
              final localAddr = pd['local-address'] as Map;
              final ip6 = localAddr['address']?.toString().trim().toLowerCase();
              if (ip6 != null && ip6.isNotEmpty) {
                routerIps.add(ip6);
                ipsForNet.add(ip6);
                final mask = localAddr['mask'];
                if (mask != null) {
                  netV6Cidrs
                      .putIfAbsent(netName, () => <String>[])
                      .add('$ip6/$mask');
                }
              }
            }
          }
        }
      }
    }

    final managementSrcZones = <String>{};
    final managementDestZones = <String>{};
    if (effectiveOverview != null && effectiveOverview.zones.isNotEmpty) {
      final localIps = await SelfDeviceGuard.getLocalDeviceAddresses();
      final srcNetworks = <String>{};
      final destNetworks = <String>{};

      netIps.forEach((netName, ips) {
        if (hostNormalized.isNotEmpty && ips.contains(hostNormalized)) {
          destNetworks.add(netName);
        }
      });

      for (final localRaw in localIps) {
        final localIp = localRaw.split('%').first.trim().toLowerCase();
        if (localIp.isEmpty) continue;
        netV4Cidrs.forEach((netName, cidrs) {
          for (final cidr in cidrs) {
            if (Ipv4CidrUtil.containsCidr(cidr, localIp)) {
              srcNetworks.add(netName);
            }
          }
        });
        final localBytes = Ipv6AddressUtil.tryParse(localIp);
        if (localBytes != null) {
          netV6Cidrs.forEach((netName, cidrs) {
            for (final cidr in cidrs) {
              final parts = cidr.split('/');
              if (parts.length == 2) {
                final prefix = int.tryParse(parts[1]);
                final netBytes = Ipv6AddressUtil.tryParse(parts[0]);
                if (prefix != null &&
                    netBytes != null &&
                    Ipv6AddressUtil.containsIp(netBytes, localBytes, prefix)) {
                  srcNetworks.add(netName);
                }
              }
            }
          });
        }
      }

      for (final zone in effectiveOverview.zones) {
        final zName = zone.name.trim().toLowerCase();
        if (zName.isEmpty) continue;
        final zoneNets = zone.networks
            .map((n) => n.trim().toLowerCase())
            .toSet();
        if (zoneNets.any(srcNetworks.contains)) {
          managementSrcZones.add(zName);
        }
        if (zoneNets.any(destNetworks.contains)) {
          managementDestZones.add(zName);
        }
      }

      if (managementSrcZones.isEmpty && managementDestZones.isNotEmpty) {
        managementSrcZones.addAll(managementDestZones);
      }
    }

    bool? activeSessionIsIpv6;
    if (hostNormalized.isNotEmpty) {
      try {
        Uri.parseIPv6Address(hostNormalized);
        activeSessionIsIpv6 = true;
      } catch (_) {
        try {
          Uri.parseIPv4Address(hostNormalized);
          activeSessionIsIpv6 = false;
        } catch (_) {}
      }
    }

    final topology = RouterSelfGuardTopology(
      routerIps: routerIps,
      managementSrcZones: managementSrcZones,
      managementDestZones: managementDestZones,
      activeSessionIsIpv6: activeSessionIsIpv6,
    );
    final endpointKey =
        '${router.useHttps ? "https" : "http"}://${router.ipAddress}';
    SelfDeviceGuard.updateRouterTopologyContext(
      router.id,
      topology,
      setAsActive: true,
    );
    SelfDeviceGuard.updateRouterTopologyContext(endpointKey, topology);
  }

  @visibleForTesting
  set clientControllerForTesting(ClientController? controller) {
    _clientController = controller;
  }

  @visibleForTesting
  ClientController? get clientControllerForTesting => _clientController;

  set clients(List<Client> clientList) {
    _clientController?.lastFetchedClients = clientList;
  }

  List<Client> get clients {
    if (_clientController?.lastFetchedClients != null &&
        _clientController!.lastFetchedClients!.isNotEmpty) {
      return _clientController!.lastFetchedClients!;
    }

    final clientList = <Client>[];
    final data = dashboardData;
    final rawHostHints = data?['hostHints'];
    final hostHints = rawHostHints is Map
        ? Map<String, dynamic>.from(rawHostHints)
        : const <String, dynamic>{};

    // Extract raw leases supporting dhcpLeases (camelCase), dhcp_leases (snake_case), and leases
    dynamic rawLeases =
        data?['dhcpLeases'] ?? data?['dhcp_leases'] ?? data?['leases'];
    if (rawLeases is Map && rawLeases['dhcp_leases'] is List) {
      rawLeases = rawLeases['dhcp_leases'];
    }

    // Extract wireless MACs from wirelessStations map or knownWirelessMacs
    final rawStations = data?['wirelessStations'];
    final wirelessStations = rawStations is Map
        ? Map<String, dynamic>.from(rawStations)
        : const <String, dynamic>{};
    final wirelessMacs = <String>{
      ...(_clientController?.knownWirelessMacs.keys ?? {}),
    };
    wirelessStations.forEach((iface, list) {
      if (list is List) {
        for (final item in list) {
          if (item is Map && item['mac'] != null) {
            wirelessMacs.add(
              item['mac'].toString().toUpperCase().replaceAll('-', ':'),
            );
          } else if (item is String) {
            wirelessMacs.add(item.toUpperCase().replaceAll('-', ':'));
          }
        }
      }
    });

    if (rawLeases is List) {
      for (final l in rawLeases) {
        if (l is Map) {
          final c = Client.fromLease(l.cast<String, dynamic>());
          final normMac = c.macAddress.toUpperCase().replaceAll('-', ':');
          final isWireless = wirelessMacs.contains(normMac);
          final hint = hostHints[normMac];
          final staticName = hint?['staticLeaseName']?.toString();
          final isStatic = hint?['isStaticLease'] == true;

          clientList.add(
            c.copyWith(
              connectionType: isWireless
                  ? ConnectionType.wireless
                  : (c.connectionType == ConnectionType.unknown
                        ? ConnectionType.wired
                        : c.connectionType),
              isConnected: true,
              staticLeaseName: staticName,
              isStaticLease: isStatic,
            ),
          );
        }
      }
    }

    hostHints.forEach((mac, info) {
      final normMac = mac.toUpperCase().replaceAll('-', ':');
      if (!clientList.any(
        (c) => c.macAddress.toUpperCase().replaceAll('-', ':') == normMac,
      )) {
        final hintName =
            info['name']?.toString() ??
            info['staticLeaseName']?.toString() ??
            normMac;
        final ipaddrs = info['ipaddrs'] as List?;
        final ip = (ipaddrs != null && ipaddrs.isNotEmpty)
            ? ipaddrs.first.toString()
            : (info['staticLeaseIp']?.toString() ?? 'N/A');
        final isStatic = info['isStaticLease'] == true;
        final isWireless = wirelessMacs.contains(normMac);
        clientList.add(
          Client(
            ipAddress: ip,
            macAddress: normMac,
            hostname: hintName,
            isConnected: isWireless,
            connectionType: isWireless
                ? ConnectionType.wireless
                : ConnectionType.unknown,
            isStaticLease: isStatic,
            staticLeaseName: info['staticLeaseName']?.toString(),
          ),
        );
      }
    });

    return clientList;
  }

  /// Finds a matching Client model by MAC address (case-insensitive & colon-normalized).
  Client? findClientByMac(String macAddress) {
    if (macAddress.trim().isEmpty) return null;
    final norm = macAddress
        .toUpperCase()
        .replaceAll('-', ':')
        .split(':')
        .map((b) => b.length == 1 ? '0$b' : b)
        .join(':');
    for (final c in clients) {
      final cNorm = c.macAddress
          .toUpperCase()
          .replaceAll('-', ':')
          .split(':')
          .map((b) => b.length == 1 ? '0$b' : b)
          .join(':');
      if (cNorm == norm) return c;
    }
    return null;
  }

  Map<String, dynamic>? _lastDashboardDataForStaticLeases;
  Map<String, DhcpStaticMapping>? _cachedStaticMappingsByMac;
  Set<String>? _cachedStaticLeaseMacs;

  void _ensureStaticLeasesCache() {
    final currentData = dashboardData;
    if (_cachedStaticMappingsByMac != null &&
        identical(_lastDashboardDataForStaticLeases, currentData)) {
      return;
    }
    _lastDashboardDataForStaticLeases = currentData;
    final mappingMap = <String, DhcpStaticMapping>{};
    final macSet = <String>{};

    if (currentData != null) {
      final dhcpOverview = DhcpDnsOverview.fromDashboardData(
        currentData,
        isReviewerMode: reviewerModeEnabled,
      );
      for (final mapping in dhcpOverview.staticMappings) {
        final macs = mapping.macAddress
            .toUpperCase()
            .replaceAll('-', ':')
            .split(',')
            .map((m) => m.trim())
            .map(
              (b) => b
                  .split(':')
                  .map((part) => part.length == 1 ? '0$part' : part)
                  .join(':'),
            );
        for (final m in macs) {
          if (m.isNotEmpty) {
            mappingMap[m] = mapping;
            macSet.add(m);
          }
        }
      }
    }
    _cachedStaticMappingsByMac = mappingMap;
    _cachedStaticLeaseMacs = macSet;
  }

  /// Invalidates cached static lease mappings to force recomputation on next access.
  void invalidateStaticLeasesCache() {
    _cachedStaticMappingsByMac = null;
    _cachedStaticLeaseMacs = null;
    _lastDashboardDataForStaticLeases = null;
    notifyListenersDeferrable();
  }

  /// Configured static lease MAC addresses for fast O(1) membership checks.
  Set<String> get configuredStaticLeaseMacs {
    _ensureStaticLeasesCache();
    return _cachedStaticLeaseMacs ?? const {};
  }

  /// Finds a static DHCP lease mapping for the given MAC address, if configured on the router.
  DhcpStaticMapping? findStaticLeaseByMac(String macAddress) {
    if (macAddress.trim().isEmpty) return null;
    final normMac = macAddress
        .toUpperCase()
        .replaceAll('-', ':')
        .split(':')
        .map((b) => b.length == 1 ? '0$b' : b)
        .join(':');

    _ensureStaticLeasesCache();
    return _cachedStaticMappingsByMac?[normMac];
  }

  /// Returns a union set of associated wireless MAC addresses across all routers
  Future<Set<String>> fetchAllAssociatedWirelessMacsAggregated() =>
      _clientController!.fetchAllAssociatedWirelessMacsAggregated();

  /// Returns a combined list of DHCP lease maps from all routers
  Future<List<Map<String, dynamic>>> fetchAggregatedDhcpLeases() =>
      _clientController!.fetchAggregatedDhcpLeases();

  // --- VPN & Secure Tunnels Management Actions ---

  /// Toggle an OpenVPN instance enabled state and manage service action
  Future<bool> toggleOpenVpnInstance(String name, bool enable) =>
      _networkActionsController!.toggleOpenVpnInstance(name, enable);

  /// Toggle Tailscale mesh daemon enabled state
  Future<bool> toggleTailscale(bool enable) =>
      _networkActionsController!.toggleTailscale(enable);

  /// Toggle NextDNS encrypted DNS daemon state
  Future<bool> toggleNextDns(bool enable) =>
      _networkActionsController!.toggleNextDns(enable);

  /// Toggle Cloudflared tunnel daemon enabled state
  Future<bool> toggleCloudflared(bool enable) =>
      _networkActionsController!.toggleCloudflared(enable);

  /// Bring WireGuard interface up or down
  Future<bool> toggleWireguardInterface(String ifaceName, bool bringUp) =>
      _networkActionsController!.toggleWireguardInterface(ifaceName, bringUp);

  /// Restart a VPN service daemon by service name
  Future<bool> restartVpnService(String serviceName) =>
      _networkActionsController!.restartVpnService(serviceName);

  String? get pendingSectionName =>
      _networkActionsController?.pendingSectionName;
  String? get pendingTargetType => _networkActionsController?.pendingTargetType;
  dynamic get pendingTargetRadio =>
      _networkActionsController?.pendingTargetRadio;
  dynamic get pendingTargetInterface =>
      _networkActionsController?.pendingTargetInterface;

  /// Apply wireless interface configuration updates with staged rollback protection
  Future<bool> applyWirelessInterfaceConfig({
    required String sectionName,
    required Map<String, String> newValues,
    required Map<String, String> priorValuesSnapshot,
    List<String>? deleteOptions,
    dynamic targetRadio,
    dynamic targetInterface,
    BuildContext? context,
  }) => _networkActionsController!.applyWirelessInterfaceConfig(
    sectionName: sectionName,
    newValues: newValues,
    priorValuesSnapshot: priorValuesSnapshot,
    deleteOptions: deleteOptions,
    targetRadio: targetRadio,
    targetInterface: targetInterface,
    context: context,
  );

  /// Apply physical wireless radio configuration updates with staged rollback protection
  Future<bool> applyWirelessRadioConfig({
    required String sectionName,
    required Map<String, String> newValues,
    required Map<String, String> priorValuesSnapshot,
    List<String>? deleteOptions,
    dynamic targetRadio,
    BuildContext? context,
  }) => _networkActionsController!.applyWirelessRadioConfig(
    sectionName: sectionName,
    newValues: newValues,
    priorValuesSnapshot: priorValuesSnapshot,
    deleteOptions: deleteOptions,
    targetRadio: targetRadio,
    context: context,
  );

  /// Provision a new virtual SSID interface under a physical wireless radio
  Future<bool> addWirelessInterface({
    required String radioName,
    required String ssid,
    required String encryption,
    required String key,
    required String network,
    Map<String, String>? extraOptions,
    BuildContext? context,
  }) => _networkActionsController!.addWirelessInterface(
    radioName: radioName,
    ssid: ssid,
    encryption: encryption,
    key: key,
    network: network,
    extraOptions: extraOptions,
    context: context,
  );

  /// Delete a virtual SSID interface section from wireless configuration
  Future<bool> deleteWirelessInterface({
    required String sectionName,
    BuildContext? context,
  }) => _networkActionsController!.deleteWirelessInterface(
    sectionName: sectionName,
    context: context,
  );

  /// Update interface-level DHCP configuration
  Future<bool> updateInterfaceDhcpConfig({
    required String interface,
    required Map<String, dynamic> values,
    BuildContext? context,
  }) => _networkActionsController!.updateInterfaceDhcpConfig(
    interface: interface,
    values: values,
    context: context,
  );

  /// Provision isolated Guest Network spanning network, dhcp, firewall, and wireless configs
  Future<bool> provisionGuestNetwork({
    required String radioName,
    required String ssid,
    required String encryption,
    required String key,
    String guestIp = '192.168.2.1',
    bool isolateClients = true,
    String network = 'guest',
    // Advanced radio settings
    String? country,
    String? channel,
    String? htMode,
    String? txPower,
    // Fast roaming (802.11r/k/v)
    bool ieee80211r = false,
    bool ftOverDs = false,
    bool ftPskGenerateLocal = false,
    String? mobilityDomain,
    // Wireless advanced settings
    bool wmm = true,
    bool hidden = false,
    int? dtimPeriod,
    int? gtkRekey,
    int? inactivityLimit,
    int? maxListenInterval,
    bool disassocLowAck = true,
    bool multicastToUnicast = false,
    bool wds = false,
    // MAC filtering
    String? macfilter,
    List<String>? maclist,
    BuildContext? context,
  }) => _networkActionsController!.provisionGuestNetwork(
    radioName: radioName,
    ssid: ssid,
    encryption: encryption,
    key: key,
    guestIp: guestIp,
    isolateClients: isolateClients,
    network: network,
    country: country,
    channel: channel,
    htMode: htMode,
    txPower: txPower,
    ieee80211r: ieee80211r,
    ftOverDs: ftOverDs,
    ftPskGenerateLocal: ftPskGenerateLocal,
    mobilityDomain: mobilityDomain,
    wmm: wmm,
    hidden: hidden,
    dtimPeriod: dtimPeriod,
    gtkRekey: gtkRekey,
    inactivityLimit: inactivityLimit,
    maxListenInterval: maxListenInterval,
    disassocLowAck: disassocLowAck,
    multicastToUnicast: multicastToUnicast,
    wds: wds,
    macfilter: macfilter,
    maclist: maclist,
    context: context,
  );

  Future<List<String>> fetchNetworkInterfaces({BuildContext? context}) =>
      _networkActionsController!.fetchNetworkInterfaces(context: context);

  /// Active session username (e.g. 'root')
  String get sessionUsername =>
      _routerService?.selectedRouter?.username ?? 'root';

  /// Returns true if logged in user has administrative privileges
  bool get isAdministrativeUser {
    final caps = capabilities;
    if (caps != null) {
      return caps.hasUciWriteAccess;
    }
    final user = sessionUsername.trim().toLowerCase();
    return user == 'root' || user == 'admin' || user.isNotEmpty;
  }
}

/// Normalizes a MAC address string to uppercase colon-separated format
/// with zero-padded octets (e.g. '0a:1B:2c:3d:4E:5f' → '0A:1B:2C:3D:4E:5F').
String normalizeMac(String mac) => mac
    .trim()
    .toUpperCase()
    .replaceAll('-', ':')
    .split(':')
    .map((b) => b.length == 1 ? '0$b' : b)
    .join(':');

/// Minimum interval between active NUD ping sweeps to prevent router CPU load.
const Duration kNeighborProbeInterval = Duration(seconds: 30);

/// Maximum number of target IP addresses probed per NUD ping sweep batch.
const int kNeighborProbeMaxBatch = 10;

/// Pure function to extract non-wireless wired client IPs from DHCP leases that are currently
/// absent from `ip neigh show` or marked INCOMPLETE/FAILED, capped at `maxBatch`.
List<String> selectNeighborProbeTargets(
  List<Map<String, dynamic>> dhcp4Leases,
  Set<String> normalizedWireless,
  List<Map<String, dynamic>> neighClients, {
  String routerIp = '',
  int maxBatch = kNeighborProbeMaxBatch,
}) {
  String normMac(String mac) => normalizeMac(mac);

  final normWireless = normalizedWireless.map(normMac).toSet();

  final candidateIps = <String>{};
  for (final l in dhcp4Leases) {
    final macRaw = l['macaddr']?.toString() ?? l['mac']?.toString() ?? '';
    final ipRaw = l['ipaddr']?.toString() ?? l['ip']?.toString() ?? '';
    final macN = normMac(macRaw);
    if (macN.isNotEmpty &&
        !normWireless.contains(macN) &&
        ipRaw.isNotEmpty &&
        ipRaw != 'N/A' &&
        ipRaw != routerIp) {
      candidateIps.add(ipRaw);
    }
  }

  final missingWiredIps = candidateIps.where((ip) {
    final Map<String, dynamic>? entry = neighClients
        .cast<Map<String, dynamic>?>()
        .firstWhere((n) => n?['ipaddr'] == ip, orElse: () => null);
    if (entry == null) return true;
    final nud = (entry['nud_state']?.toString() ?? '').toUpperCase();
    return nud == 'INCOMPLETE' || nud == 'FAILED';
  }).toList();

  return missingWiredIps.take(maxBatch).toList();
}
