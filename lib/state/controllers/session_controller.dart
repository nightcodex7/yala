// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/config/app_config.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/dashboard_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/services/auth_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/services/screen_security_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/services/service_factory.dart';
import 'package:yet_another_luci_app/state/controllers/dashboard_controller.dart';
import 'package:yet_another_luci_app/services/operation_queue.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';
import 'package:yet_another_luci_app/utils/logger.dart';
import 'package:yet_another_luci_app/utils/os_platform_integration.dart';
import 'package:yet_another_luci_app/utils/self_device_guard.dart';

/// Progress states during router password modification.
enum ChangePasswordStatus {
  idle,
  validating,
  requesting,
  reauthenticating,
  verifying,
  savingStorage,
  success,
  storageWarning,
  ambiguous,
  failed,
}

/// Result returned from [SessionController.changeRouterPassword].
class ChangePasswordResult {
  final ChangePasswordStatus status;
  final String? errorMessage;
  final bool isSuccess;

  const ChangePasswordResult.success()
    : status = ChangePasswordStatus.success,
      errorMessage = null,
      isSuccess = true;

  const ChangePasswordResult.storageWarning(this.errorMessage)
    : status = ChangePasswordStatus.storageWarning,
      isSuccess = true;

  const ChangePasswordResult.ambiguous(this.errorMessage)
    : status = ChangePasswordStatus.ambiguous,
      isSuccess = false;

  const ChangePasswordResult.failed(this.errorMessage)
    : status = ChangePasswordStatus.failed,
      isSuccess = false;
}

/// Encapsulates authentication session lifecycle, router profile selection,
/// preference storage, theme persistence, and reviewer mode configuration.
///
/// Extracted from [AppState] to enforce single-responsibility.
class SessionController {
  SessionController({
    bool initialReviewerMode = false,
    ThemeMode initialThemeMode = ThemeMode.system,
    AppThemePalette initialThemePalette = AppThemePalette.amber,
    String? initialCustomAccentHex,
    bool initialAmoledPitchBlack = false,
    Locale? initialLocale,
    bool initialClientsAggregateAllRouters = true,
    DashboardPreferences? initialDashboardPreferences,
    BiometricPreferences? initialBiometricPreferences,
    required IApiService? Function() apiServiceRef,
    required IAuthService? Function() authServiceRef,
    IBiometricAuthService? Function()? biometricAuthServiceRef,
    required RouterService? Function() routerServiceRef,
    required SecureStorageService Function() secureStorageServiceRef,
    required HttpClientManager Function() httpClientManagerRef,
    required DashboardController? Function() dashboardControllerRef,
    required void Function() cancelThroughputTimer,
    required void Function() startThroughputTimer,
    required Future<void> Function({bool force}) fetchDashboardData,
    required void Function() initializeServices,
    required void Function(bool isLoading) setLoadingState,
    required void Function(String? error) setErrorState,
    required VoidCallback notifyListeners,
    VoidCallback? onSessionReset,
    VoidCallback? onInvalidateSshAll,
    void Function(String routerId)? onInvalidateSshRouter,
  }) : _reviewerModeEnabled = initialReviewerMode,
       _appearance = AppAppearanceSettings(
         themeMode: initialThemeMode,
         palette: initialThemePalette,
         customAccentHex: AppearanceHexCodec.tryParseCanonical(
           initialCustomAccentHex,
         ),
         amoledPitchBlack: initialAmoledPitchBlack,
       ),
       _locale = initialLocale,
       _clientsAggregateAllRouters = initialClientsAggregateAllRouters,
       _dashboardPreferences =
           initialDashboardPreferences ?? DashboardPreferences(),
       _biometricPreferences =
           initialBiometricPreferences ?? const BiometricPreferences(),
       _apiServiceRef = apiServiceRef,
       _authServiceRef = authServiceRef,
       _biometricAuthServiceRef = biometricAuthServiceRef,
       _routerServiceRef = routerServiceRef,
       _secureStorageServiceRef = secureStorageServiceRef,
       _httpClientManagerRef = httpClientManagerRef,
       _dashboardControllerRef = dashboardControllerRef,
       _cancelThroughputTimer = cancelThroughputTimer,
       _startThroughputTimer = startThroughputTimer,
       _fetchDashboardData = fetchDashboardData,
       _initializeServices = initializeServices,
       _setLoadingState = setLoadingState,
       _setErrorState = setErrorState,
       _notifyListeners = notifyListeners,
       _onSessionReset = onSessionReset,
       _onInvalidateSshAll = onInvalidateSshAll,
       _onInvalidateSshRouter = onInvalidateSshRouter;

  final IApiService? Function() _apiServiceRef;
  final IAuthService? Function() _authServiceRef;
  final IBiometricAuthService? Function()? _biometricAuthServiceRef;
  final RouterService? Function() _routerServiceRef;
  final SecureStorageService Function() _secureStorageServiceRef;
  final HttpClientManager Function() _httpClientManagerRef;
  final DashboardController? Function() _dashboardControllerRef;
  final void Function() _cancelThroughputTimer;
  final void Function() _startThroughputTimer;
  final Future<void> Function({bool force}) _fetchDashboardData;
  final void Function() _initializeServices;
  final void Function(bool isLoading) _setLoadingState;
  final void Function(String? error) _setErrorState;
  final VoidCallback _notifyListeners;
  final VoidCallback? _onSessionReset;
  final VoidCallback? _onInvalidateSshAll;
  final void Function(String routerId)? _onInvalidateSshRouter;

  IApiService? get _apiService => _apiServiceRef();
  IAuthService? get _authService => _authServiceRef();
  IBiometricAuthService? get _biometricAuthService =>
      _biometricAuthServiceRef?.call();
  RouterService? get _routerService => _routerServiceRef();
  SecureStorageService get _secureStorageService => _secureStorageServiceRef();
  HttpClientManager get _httpClientManager => _httpClientManagerRef();
  DashboardController? get _dashboardController => _dashboardControllerRef();

  // Reviewer mode state
  bool _reviewerModeEnabled = false;
  bool get reviewerModeEnabled => _reviewerModeEnabled;

  AuthResult? _lastAuthResult;
  AuthResult? get lastAuthResult => _lastAuthResult;
  AuthStatus? get lastAuthStatus => _lastAuthResult?.status;

  void debugSetLastAuthResult(AuthResult? result) {
    _lastAuthResult = result;
    _notifyListeners();
  }

  void clearLastAuthResult() {
    _lastAuthResult = null;
  }

  @visibleForTesting
  static bool? isIosOverrideForTesting;

  static bool get _isIosPlatform =>
      !kIsWeb && (isIosOverrideForTesting ?? Platform.isIOS);

  static String? _formatSanitizedSuffix(AuthResult? result) {
    final detail = result?.sanitizedTechnicalDetail;
    return detail != null && detail.isNotEmpty ? ' ($detail)' : null;
  }

  /// Maps an explicit permission block or bridge failure to a localized message.
  static String resolvePermissionBlockedMessage({
    AppLocalizations? l10n,
    LocalNetworkPermissionOutcome? outcome,
  }) {
    if (outcome?.isBridgeError == true) {
      return 'Could not verify Android Local Network permission status. Please retry or check app permissions.';
    }
    if (_isIosPlatform) {
      return l10n?.localNetworkPermissionRequiredIos ??
          'Local network permission required. Please allow access in iOS Settings > Yet Another LuCI App.';
    }
    return l10n?.localNetworkPermissionRequiredAndroid ??
        'Local network permission required. Please allow access in Android Settings > Apps > Yet Another LuCI App > Permissions.';
  }

  /// Resolves an [AuthResult] (or `null` unknown failure) across every
  /// [AuthStatus] enum value into a sanitized localized diagnostic message.
  ///
  /// Strictly enforces Amendment 2: `"Local network permission required..."` is
  /// emitted **ONLY** when [LocalNetworkPermissionService.isGranted] returns
  /// `false`, while OS socket `errno` is used solely for non-permission hint text.
  static Future<String> resolveAuthFailureMessage(
    AuthResult? result,
    AppLocalizations? l10n,
  ) async {
    final status = result?.status ?? AuthStatus.unknownError;
    switch (status) {
      case AuthStatus.success:
        return '';
      case AuthStatus.missingUbusEndpoint:
        return result?.errorMessage ??
            'LuCI login succeeded, but no HTTP /ubus RPC endpoint was found. Install the "uhttpd-mod-ubus" package on the router.';
      case AuthStatus.invalidCredentials:
        return l10n?.loginInvalidCredentials ??
            'Login Failed: Invalid credentials or host unreachable.';
      case AuthStatus.tlsError:
        final String base = switch (result?.errorHint ?? AuthErrorHint.none) {
          AuthErrorHint.tlsCertificateUntrusted =>
            l10n?.loginErrorTlsCertificateRejected ??
                'The router HTTPS certificate was rejected or changed and requires approval before connecting.',
          AuthErrorHint.tlsUnsupportedCurve =>
            l10n?.loginErrorTlsCurveUnsupported ??
                'HTTPS TLS handshake failed because the router certificate curve or cipher is not supported by this device (for example ECDSA P-521).',
          AuthErrorHint.tlsKeyUsage =>
            l10n?.loginErrorTlsKeyUsage ??
                'HTTPS TLS handshake failed because the router certificate key usage flags are incompatible with TLS client verification.',
          _ =>
            result?.failureCause == AuthFailureCause.tlsCertificateRejected
                ? (l10n?.loginErrorTlsCertificateRejected ??
                      'The router HTTPS certificate was rejected or changed and requires approval before connecting.')
                : (l10n?.loginErrorTlsHandshake ??
                      'Secure HTTPS connection failed during the TLS handshake. Check router TLS settings or try HTTP on your local network.'),
        };
        final suffix = _formatSanitizedSuffix(result);
        return suffix != null ? '$base$suffix' : base;
      case AuthStatus.unreachable:
        final hasPermission = await LocalNetworkPermissionService.isGranted();
        if (!hasPermission) {
          if (_isIosPlatform) {
            return l10n?.localNetworkPermissionRequiredIos ??
                'Local network permission required. Please allow access in iOS Settings > Yet Another LuCI App.';
          }
          return l10n?.localNetworkPermissionRequiredAndroid ??
              'Local network permission required. Please allow access in Android Settings > Apps > Yet Another LuCI App > Permissions.';
        }

        final String unreachableBase = switch (result?.failureCause ??
            AuthFailureCause.hostUnreachable) {
          AuthFailureCause.httpsRequired =>
            l10n?.loginErrorHttpsRequired ??
                'Router requires HTTPS (HTTP redirected to HTTPS). Enable the HTTPS toggle under the Router IP field and try again.',
          AuthFailureCause.unsafeRedirect => switch (result?.errorHint ??
              AuthErrorHint.none) {
            AuthErrorHint.unsafeRedirectCrossHost =>
              l10n?.loginErrorRedirectCrossHost ??
                  'Login stopped safely because the router redirected to a different host.',
            AuthErrorHint.unsafeRedirectDowngrade =>
              l10n?.loginErrorRedirectDowngrade ??
                  'Login stopped safely because an insecure HTTPS-to-HTTP redirect was rejected.',
            AuthErrorHint.unsafeRedirectTooManyHops =>
              l10n?.loginErrorRedirectTooManyHops ??
                  'Login stopped because the router exceeded the maximum of 3 redirects.',
            _ =>
              l10n?.loginErrorUnsafeRedirect ??
                  'Login stopped safely due to an unsafe router redirect.',
          },
          AuthFailureCause.proxyError =>
            l10n?.loginErrorProxy ??
                'An HTTP proxy or intermediary blocked the connection to your router.',
          AuthFailureCause.serverError =>
            l10n?.loginErrorServer ??
                'The router returned an internal HTTP server error. Check uhttpd/rpcd status and try again.',
          AuthFailureCause.timeout =>
            l10n?.loginErrorTimeout ??
                'Connection timed out while contacting the router. Verify power, Wi-Fi/LAN link, and router address.',
          _ => switch (result?.errorHint ?? AuthErrorHint.none) {
            AuthErrorHint.connectionRefused =>
              l10n?.loginErrorConnectionRefused ??
                  'Router refused the connection. Check HTTP/HTTPS protocol and router port.',
            AuthErrorHint.permissionBlocked =>
              l10n?.loginErrorBlockedHint ??
                  'Connection to the router was blocked by the OS firewall, VPN routing, or local network policy.',
            _ =>
              l10n?.loginErrorHostUnreachable ??
                  'Router unreachable. Check your Wi-Fi or Ethernet connection and router address.',
          },
        };
        final suffix = _formatSanitizedSuffix(result);
        return suffix != null ? '$unreachableBase$suffix' : unreachableBase;
      case AuthStatus.unknownError:
        final rawMsg = result?.errorMessage?.trim();
        if (rawMsg != null && rawMsg.isNotEmpty) {
          return AuthDiagnosticsSanitizer.redactSensitiveText(rawMsg);
        }
        return l10n?.loginInvalidCredentials ??
            'Login Failed: Invalid credentials or host unreachable.';
    }
  }

  SharedPreferences? _prefs;

  // Canonical dynamic color pair & availability
  DynamicColorPair _dynamicColorPair = const DynamicColorPair();
  DynamicColorPair get dynamicColorPair => _dynamicColorPair;
  DynamicColorAvailability get dynamicColorAvailability =>
      _dynamicColorPair.availability;
  ColorScheme? get preloadedLightDynamic => _dynamicColorPair.light;
  ColorScheme? get preloadedDarkDynamic => _dynamicColorPair.dark;

  int _dynamicLifecycleGeneration = 0;
  int _activeDynamicProbeGen = -1;
  Future<void>? _activeDynamicProbeFuture;
  final Set<Timer> _activeDynamicTimers = <Timer>{};

  @visibleForTesting
  Future<({ColorScheme light, ColorScheme dark})?> Function()?
  getCorePaletteOverrideForTesting;

  @visibleForTesting
  Future<Color?> Function()? getAccentColorOverrideForTesting;

  @visibleForTesting
  Duration dynamicColorFirstFrameWaitForTesting = const Duration(
    milliseconds: 120,
  );

  @visibleForTesting
  Duration dynamicColorProbeTimeoutForTesting = const Duration(seconds: 2);

  @visibleForTesting
  Future<SharedPreferences> Function()? sharedPreferencesGetterForTesting;

  @visibleForTesting
  void disposeDynamicColorTimersForTesting() {
    for (final timer in List<Timer>.of(_activeDynamicTimers)) {
      timer.cancel();
    }
    _activeDynamicTimers.clear();
  }

  @visibleForTesting
  void resetAppearanceForTesting() {
    disposeDynamicColorTimersForTesting();
    _prefs = null;
    _appearance = const AppAppearanceSettings();
    _dynamicColorPair = const DynamicColorPair();
    _dynamicLifecycleGeneration++;
    _activeDynamicProbeFuture = null;
    _activeDynamicProbeGen = -1;
    _appearanceMutationEpoch++;
    _startupReadSeq++;
    _unverifiedPrefKeys.clear();
    _hasCompletedInitialAppearanceRead = false;
    _inFlightStartupAppearanceRead = null;
    _inFlightStartupPrefsArg = null;
    _customAccentSaveInProgress = false;
    _lastCustomAccentSaveFailed = false;
    _failedCustomAccentHex = null;
  }

  void setPreloadedDynamicColorSchemes({
    ColorScheme? light,
    ColorScheme? dark,
    DynamicColorAvailability? availability,
  }) {
    final resolvedAvailability =
        availability ??
        ((light != null && dark != null)
            ? DynamicColorAvailability.available
            : DynamicColorAvailability.unknown);
    _dynamicColorPair = DynamicColorPair(
      light: light,
      dark: dark,
      availability: resolvedAvailability,
    );
  }

  // Canonical appearance settings and serialized write coordination
  static const String _themeModeKey = 'themeMode';
  static const String _themePaletteKey = 'appThemePalette';
  static const String _dynamicThemeKey = 'useDynamicTheme';
  static const String _customAccentHexKey = 'customAccentHex';
  static const String _amoledPitchBlackKey = 'amoledPitchBlack';
  static const Set<String> _retiredPaletteIds = <String>{
    'emerald',
    'teal',
    'indigo',
  };

  AppAppearanceSettings _appearance = const AppAppearanceSettings();
  AppAppearanceSettings get appearance => _appearance;

  ThemeMode get themeMode => _appearance.themeMode;
  AppThemePalette get themePalette => _appearance.palette;
  bool get useDynamicTheme => _appearance.useDynamicTheme;
  String? get customAccentHex => _appearance.customAccentHex;
  Color? get customAccentColor => _appearance.customAccentColor;
  bool get amoledPitchBlack => _appearance.amoledPitchBlack;

  // Custom accent save coordination when leaving picker mid-flight
  bool _customAccentSaveInProgress = false;
  bool _lastCustomAccentSaveFailed = false;
  String? _failedCustomAccentHex;
  bool get customAccentSaveInProgress => _customAccentSaveInProgress;
  bool get lastCustomAccentSaveFailed => _lastCustomAccentSaveFailed;
  String? get failedCustomAccentHex => _failedCustomAccentHex;

  void clearCustomAccentSaveError() {
    if (_lastCustomAccentSaveFailed || _failedCustomAccentHex != null) {
      _lastCustomAccentSaveFailed = false;
      _failedCustomAccentHex = null;
      _notifyListeners();
    }
  }

  int _appearanceMutationEpoch = 0;
  int _startupReadSeq = 0;
  bool _appearanceWriteLocked = false;
  final List<Completer<void>> _appearanceWriteWaiters = <Completer<void>>[];
  final Set<String> _unverifiedPrefKeys = <String>{};

  Future<void>? _inFlightStartupAppearanceRead;
  SharedPreferences? _inFlightStartupPrefsArg;
  bool _hasCompletedInitialAppearanceRead = false;

  Future<T> _serializeAppearanceWrite<T>(Future<T> Function() action) async {
    if (_appearanceWriteLocked) {
      final waiter = Completer<void>();
      _appearanceWriteWaiters.add(waiter);
      await waiter.future;
    }
    _appearanceWriteLocked = true;
    try {
      return await action();
    } finally {
      if (_appearanceWriteWaiters.isNotEmpty) {
        final next = _appearanceWriteWaiters.removeAt(0);
        if (!next.isCompleted) {
          next.complete();
        }
      } else {
        _appearanceWriteLocked = false;
      }
    }
  }

  Future<SharedPreferences?> _resolvePrefs({
    SharedPreferences? explicit,
  }) async {
    if (explicit != null) {
      _prefs = explicit;
      return explicit;
    }
    if (_prefs != null) {
      return _prefs;
    }
    final getter =
        sharedPreferencesGetterForTesting ?? SharedPreferences.getInstance;
    final obtained = await getter();
    _prefs = obtained;
    return obtained;
  }

  static ThemeMode? _parseThemeModeRaw(Object? raw) {
    if (raw is! String) return null;
    return switch (raw) {
      'system' => ThemeMode.system,
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => null,
    };
  }

  static AppThemePalette? _parseRecognizedPaletteRaw(Object? raw) {
    if (raw is! String) return null;
    for (final p in AppThemePalette.values) {
      if (p.name == raw) return p;
    }
    return null;
  }

  Object? _safePrefGet(SharedPreferences? prefs, String key) {
    if (prefs == null) return null;
    try {
      return prefs.get(key);
    } catch (e, stack) {
      Logger.exception('Failed reading preference key $key', e, stack);
      return null;
    }
  }

  ({bool ok, Object? value}) _safePrefReadWithError(
    SharedPreferences? prefs,
    String key,
  ) {
    if (prefs == null) return (ok: false, value: null);
    try {
      return (ok: true, value: prefs.get(key));
    } catch (e, stack) {
      Logger.exception('Failed reading preference key $key', e, stack);
      return (ok: false, value: null);
    }
  }

  Future<
    ({
      AppAppearanceSettings settings,
      bool backfillSpPalette,
      bool backfillSpDynamic,
      bool backfillSpMode,
    })
  >
  _readAppearanceFromStores(SharedPreferences? prefs) async {
    // 1. Palette resolution
    var palette = AppThemePalette.amber;
    var backfillSpPalette = false;
    var backfillSpDynamic = false;

    final spPaletteRead = _safePrefReadWithError(prefs, _themePaletteKey);
    if (spPaletteRead.ok && spPaletteRead.value != null) {
      final spRaw = spPaletteRead.value;
      final recognized = _parseRecognizedPaletteRaw(spRaw);
      if (recognized != null) {
        palette = recognized;
      } else if (spRaw is String && _retiredPaletteIds.contains(spRaw)) {
        palette = AppThemePalette.amber;
        backfillSpPalette = true;
        backfillSpDynamic = true;
      } else {
        // Malformed, wrong-type, or unrecognized future ID in SP:
        // preserve raw value and do not fall back to lower-priority storage.
        palette = AppThemePalette.amber;
      }
    } else if (spPaletteRead.ok && spPaletteRead.value == null) {
      final secPalette = await _secureStorageService.readValueWithStatus(
        _themePaletteKey,
      );
      if (secPalette.status == SecureStorageReadStatus.found) {
        final rawSec = secPalette.value!;
        final recognized = _parseRecognizedPaletteRaw(rawSec);
        if (recognized != null) {
          palette = recognized;
          backfillSpPalette = true;
          backfillSpDynamic = true;
        } else if (_retiredPaletteIds.contains(rawSec)) {
          palette = AppThemePalette.amber;
          backfillSpPalette = true;
          backfillSpDynamic = true;
        } else {
          // Unknown/malformed secure value: fall back in memory, leave SP empty,
          // and preserve raw secure key.
          palette = AppThemePalette.amber;
        }
      } else if (secPalette.status == SecureStorageReadStatus.missing) {
        // Both explicit palettes absent: consult legacy dynamic flag (SP ahead of secure).
        final spDynRead = _safePrefReadWithError(prefs, _dynamicThemeKey);
        if (spDynRead.ok && spDynRead.value != null) {
          final spDynRaw = spDynRead.value;
          if (spDynRaw is bool) {
            palette = spDynRaw
                ? AppThemePalette.dynamicTheme
                : AppThemePalette.amber;
            backfillSpPalette = true;
          } else {
            palette = AppThemePalette.amber;
          }
        } else if (spDynRead.ok && spDynRead.value == null) {
          final secDyn = await _secureStorageService.readValueWithStatus(
            _dynamicThemeKey,
          );
          if (secDyn.status == SecureStorageReadStatus.found) {
            if (secDyn.value == 'true') {
              palette = AppThemePalette.dynamicTheme;
              backfillSpPalette = true;
              backfillSpDynamic = true;
            } else if (secDyn.value == 'false') {
              palette = AppThemePalette.amber;
              backfillSpPalette = true;
              backfillSpDynamic = true;
            } else {
              palette = AppThemePalette.amber;
            }
          }
        }
      }
    }

    // 2. Theme mode resolution
    var mode = ThemeMode.system;
    var backfillSpMode = false;
    final spModeRead = _safePrefReadWithError(prefs, _themeModeKey);
    if (spModeRead.ok && spModeRead.value != null) {
      mode = _parseThemeModeRaw(spModeRead.value) ?? ThemeMode.system;
    } else if (spModeRead.ok && spModeRead.value == null) {
      final secMode = await _secureStorageService.readValueWithStatus(
        _themeModeKey,
      );
      if (secMode.status == SecureStorageReadStatus.found) {
        final parsed = _parseThemeModeRaw(secMode.value);
        if (parsed != null) {
          mode = parsed;
          backfillSpMode = true;
        }
      }
    }

    // 3. Custom accent hex resolution (SharedPreferences only)
    String? accentHex;
    final spAccentRead = _safePrefReadWithError(prefs, _customAccentHexKey);
    if (spAccentRead.ok && spAccentRead.value is String) {
      accentHex = AppearanceHexCodec.tryParseCanonical(
        spAccentRead.value as String,
      );
    }

    // 4. AMOLED pitch-black resolution (SharedPreferences only)
    var amoled = false;
    final spAmoledRead = _safePrefReadWithError(prefs, _amoledPitchBlackKey);
    if (spAmoledRead.ok && spAmoledRead.value is bool) {
      amoled = spAmoledRead.value as bool;
    }

    return (
      settings: AppAppearanceSettings(
        themeMode: mode,
        palette: palette,
        customAccentHex: accentHex,
        amoledPitchBlack: amoled,
      ),
      backfillSpPalette: backfillSpPalette,
      backfillSpDynamic: backfillSpDynamic,
      backfillSpMode: backfillSpMode,
    );
  }

  Future<void> _runStartupAppearanceRead({SharedPreferences? prefs}) async {
    if (_inFlightStartupAppearanceRead != null &&
        (prefs == null || identical(_inFlightStartupPrefsArg, prefs))) {
      await _inFlightStartupAppearanceRead;
      return;
    }
    if (prefs == null && _hasCompletedInitialAppearanceRead) {
      return;
    }

    final readSeq = ++_startupReadSeq;
    final completer = Completer<void>();
    _inFlightStartupAppearanceRead = completer.future;
    _inFlightStartupPrefsArg = prefs;

    try {
      SharedPreferences? resolvedPrefs;
      try {
        resolvedPrefs = await _resolvePrefs(explicit: prefs);
      } catch (e, stack) {
        Logger.exception('Failed resolving SharedPreferences', e, stack);
      }

      final readEpoch = _appearanceMutationEpoch;
      final readOutcome = await _readAppearanceFromStores(resolvedPrefs);

      await _serializeAppearanceWrite(() async {
        if (_appearanceMutationEpoch != readEpoch ||
            _startupReadSeq != readSeq) {
          return;
        }
        _appearance = readOutcome.settings;
        _hasCompletedInitialAppearanceRead = true;
        final prefsToUse = resolvedPrefs;
        if (prefsToUse != null) {
          _prefs = prefsToUse;
          if (readOutcome.backfillSpPalette) {
            try {
              await prefsToUse.setString(
                _themePaletteKey,
                readOutcome.settings.palette.name,
              );
            } catch (_) {}
          }
          if (readOutcome.backfillSpDynamic) {
            try {
              await prefsToUse.setBool(
                _dynamicThemeKey,
                readOutcome.settings.useDynamicTheme,
              );
            } catch (_) {}
          }
          if (readOutcome.backfillSpMode) {
            try {
              await prefsToUse.setString(
                _themeModeKey,
                readOutcome.settings.themeMode.name,
              );
            } catch (_) {}
          }
        }
      });
    } finally {
      if (!completer.isCompleted) {
        completer.complete();
      }
      if (identical(_inFlightStartupAppearanceRead, completer.future)) {
        _inFlightStartupAppearanceRead = null;
        _inFlightStartupPrefsArg = null;
      }
    }
  }

  /// Ensures appearance preferences are hydrated once across pre-hydration and
  /// controller initialization paths without overriding newer user writes.
  Future<void> ensureStartupPreferencesHydrated({bool notify = false}) async {
    await _runStartupAppearanceRead();
    if (notify) {
      _notifyListeners();
    }
  }

  // Locale state (null = System default)
  Locale? _locale;
  Locale? get locale => _locale;
  static const String _localeKey = 'app_locale';

  static Locale? _parseLocale(String? stored) {
    if (stored == null || stored.isEmpty || stored == 'system') {
      return null;
    } else if (stored.contains('_') || stored.contains('-')) {
      final parts = stored.replaceAll('-', '_').split('_');
      return Locale(parts[0], parts.length > 1 ? parts[1] : null);
    } else {
      return Locale(stored);
    }
  }

  /// Pre-hydrates user UI preferences (Appearance, Locale, Biometrics, and bounded
  /// Dynamic Color lookup) prior to Frame 1 so splash/login match immediately.
  Future<void> preHydratePreferences({SharedPreferences? prefs}) async {
    // 1. Appearance Preferences (force fresh read when explicit prefs are provided)
    try {
      await _runStartupAppearanceRead(prefs: prefs);
    } catch (e, stack) {
      Logger.exception(
        'SessionController.preHydratePreferences appearance read failed',
        e,
        stack,
      );
    }

    // 2. Locale Pre-Hydration (isolated from appearance/plugin errors)
    try {
      final resolvedPrefs = await _resolvePrefs(explicit: prefs);
      final cachedLocale = _safePrefGet(resolvedPrefs, _localeKey);
      if (cachedLocale is String) {
        _locale = _parseLocale(cachedLocale);
      } else if (cachedLocale == null) {
        final stored = await _secureStorageService.readValue(_localeKey);
        _locale = _parseLocale(stored);
        if (stored != null) {
          try {
            await resolvedPrefs?.setString(_localeKey, stored);
          } catch (_) {}
        }
      }
    } catch (e, stack) {
      Logger.exception(
        'SessionController.preHydratePreferences locale read failed',
        e,
        stack,
      );
    }

    // 3. Biometric Preferences Pre-Hydration (isolated)
    try {
      _biometricPreferences = await _secureStorageService
          .getBiometricPreferences();
      _biometricPreferencesHydrated = true;
      unawaited(
        ScreenSecurityService.setFlagSecureEnabled(
          _biometricPreferences.preventScreenshots,
        ),
      );
    } catch (e, stack) {
      Logger.exception(
        'SessionController.preHydratePreferences biometric read failed',
        e,
        stack,
      );
    }

    // 4. Bounded Material You Startup Probe (does not block appearance preferences)
    try {
      await refreshDynamicColors(
        isStartup: true,
        waitLimit: dynamicColorFirstFrameWaitForTesting,
      );
    } catch (e, stack) {
      Logger.exception(
        'SessionController.preHydratePreferences dynamic colors failed',
        e,
        stack,
      );
    }
  }

  // Clients view mode (aggregate across routers)
  bool _clientsAggregateAllRouters = true;
  static const String _clientsAggregateKey = 'clients_aggregate_all';
  bool get clientsAggregateAllRouters => _clientsAggregateAllRouters;

  // Dashboard preferences state
  DashboardPreferences _dashboardPreferences = DashboardPreferences();
  DashboardPreferences get dashboardPreferences => _dashboardPreferences;

  // Biometric security preferences state
  BiometricPreferences _biometricPreferences = const BiometricPreferences();
  bool _biometricPreferencesHydrated = false;
  static const int maxBiometricLoginAttempts = 5;
  int _biometricLoginFailureCount = 0;
  bool _osSecurityUnavailableForSession = false;
  bool _pendingBiometricResetPopup = false;

  BiometricPreferences get biometricPreferences => _biometricPreferences;
  bool get isBiometricPreferencesHydrated => _biometricPreferencesHydrated;
  int get biometricLoginFailureCount => _biometricLoginFailureCount;
  int get remainingBiometricLoginAttempts =>
      (maxBiometricLoginAttempts - _biometricLoginFailureCount).clamp(
        0,
        maxBiometricLoginAttempts,
      );
  bool get isBiometricLoginLockedForSession =>
      _biometricLoginFailureCount >= maxBiometricLoginAttempts;
  bool get osSecurityUnavailableForSession => _osSecurityUnavailableForSession;
  bool get isBiometricOrDeviceLockBlockedForSession =>
      isBiometricLoginLockedForSession || _osSecurityUnavailableForSession;
  bool get pendingBiometricResetPopup => _pendingBiometricResetPopup;

  /// Records a failed profile-login biometric attempt for the current app
  /// process and returns `true` once the 5-attempt session limit is reached.
  bool recordBiometricLoginFailure() {
    if (_biometricLoginFailureCount < maxBiometricLoginAttempts) {
      _biometricLoginFailureCount++;
      _notifyListeners();
    }
    return isBiometricLoginLockedForSession;
  }

  /// Locks biometric profile login for the remainder of this app session
  /// (e.g., when the OS reports biometric lockout after failed attempts).
  void lockBiometricLoginForSession() {
    if (_biometricLoginFailureCount < maxBiometricLoginAttempts) {
      _biometricLoginFailureCount = maxBiometricLoginAttempts;
      _notifyListeners();
    }
  }

  /// Clears failed login attempt counter after a valid biometric login before
  /// hitting the session lockout threshold.
  void resetBiometricLoginFailureCount() {
    if (_biometricLoginFailureCount != 0) {
      _biometricLoginFailureCount = 0;
      _notifyListeners();
    }
  }

  void resetBiometricLoginAttemptsForTesting() {
    _biometricLoginFailureCount = 0;
    _osSecurityUnavailableForSession = false;
    _pendingBiometricResetPopup = false;
    _notifyListeners();
  }

  bool consumePendingBiometricResetPopup() {
    if (!_pendingBiometricResetPopup) return false;
    _pendingBiometricResetPopup = false;
    _notifyListeners();
    return true;
  }

  void setOsSecurityUnavailableForSession(
    bool unavailable, {
    bool notify = true,
  }) {
    if (_osSecurityUnavailableForSession == unavailable) return;
    _osSecurityUnavailableForSession = unavailable;
    if (unavailable) {
      _biometricAuthService?.clearScopedGrants();
    }
    if (notify) {
      _notifyListeners();
    }
  }

  /// Resets all biometric protection guardrails after OS security (biometrics
  /// and device lockscreen credentials) has been completely disabled.
  ///
  /// Returns `true` if any active biometric protections were cleared so the UI
  /// can show a one-time setup warning popup after profile login.
  Future<bool> resetBiometricProtectionsDueToMissingOsSecurity() async {
    final hadAny = _biometricPreferences.anyEnabled;
    _biometricLoginFailureCount = 0;
    _osSecurityUnavailableForSession = false;
    _biometricAuthService?.clearScopedGrants();
    if (!hadAny) {
      _notifyListeners();
      return false;
    }
    _pendingBiometricResetPopup = true;
    await setBiometricPreferences(
      _biometricPreferences.withAllProtections(false),
    );
    return true;
  }

  Future<void> loadBiometricPreferences({bool notify = true}) async {
    _biometricPreferences = await _secureStorageService
        .getBiometricPreferences();
    _biometricPreferencesHydrated = true;
    await ScreenSecurityService.setFlagSecureEnabled(
      _biometricPreferences.preventScreenshots,
    );
    if (notify) {
      _notifyListeners();
    }
  }

  Future<void> setBiometricPreferences(BiometricPreferences prefs) async {
    _biometricPreferences = prefs;
    _biometricPreferencesHydrated = true;
    if (!prefs.anyEnabled) {
      _osSecurityUnavailableForSession = false;
    }
    if (_reviewerModeEnabled ||
        RouterService.isMockRouter(_routerService?.selectedRouter)) {
      await ScreenSecurityService.setFlagSecureEnabled(
        prefs.preventScreenshots,
      );
      _notifyListeners();
      return;
    }
    await _secureStorageService.saveBiometricPreferences(prefs);
    await ScreenSecurityService.setFlagSecureEnabled(prefs.preventScreenshots);
    _notifyListeners();
  }

  void setBiometricPreferencesForTesting(BiometricPreferences prefs) {
    _biometricPreferences = prefs;
    _biometricPreferencesHydrated = true;
    if (!prefs.anyEnabled) {
      _osSecurityUnavailableForSession = false;
    }
    _notifyListeners();
  }

  void setBiometricPreferencesHydratedForTesting(bool hydrated) {
    _biometricPreferencesHydrated = hydrated;
    _notifyListeners();
  }

  /// Destructive recovery path: clears all stored credentials, AdGuard secrets,
  /// scoped biometric grants, active sessions, and resets biometric preferences
  /// to defaults so inaccessible biometrics never cause silent credential leaks.
  Future<void> resetBiometricLockAndCredentials() async {
    _cancelThroughputTimer();
    _lastAuthResult = null;
    _biometricLoginFailureCount = 0;
    _osSecurityUnavailableForSession = false;
    _biometricAuthService?.clearScopedGrants();
    _httpClientManager.disposeAll(forceCloseAdapter: true);
    await _httpClientManager.clearAcceptedCertificates();
    await _authService?.logout();
    SelfDeviceGuard.clearRouterContext();

    await _secureStorageService.clearAllSecretsForBiometricRecovery();
    _routerService?.clearAllRoutersInMemory();
    _biometricPreferences = const BiometricPreferences();
    _biometricPreferencesHydrated = true;
    await ScreenSecurityService.setFlagSecureEnabled(false);

    _dashboardController?.resetState();
    _onSessionReset?.call();
    _publicIpv4 = null;
    _publicIpv6 = null;
    _setErrorState(null);
    _notifyListeners();
  }

  // Public IP state
  String? _publicIpv4;
  String? _publicIpv6;
  bool _isFetchingPublicIps = false;

  String? get publicIpv4 => _publicIpv4;
  String? get publicIpv6 => _publicIpv6;
  bool get isFetchingPublicIps => _isFetchingPublicIps;

  String? get sysauth => _authService?.sysauth;

  List<model.Router> get routers => _routerService?.routers ?? [];
  model.Router? get selectedRouter => _routerService?.selectedRouter;
  String? get currentRouterIp => selectedRouter?.ipAddress;

  /// Explicit setter for public IPs (e.g. from DashboardController reviewer mode)
  void setPublicIps(String v4, String v6) {
    _publicIpv4 = v4;
    _publicIpv6 = v6;
  }

  Future<void> loadReviewerMode(SecureStorageService defaultStorage) async {
    final stored = await defaultStorage.readValue(AppConfig.reviewerModeKey);
    _reviewerModeEnabled = stored == 'true';
  }

  Future<void> setReviewerMode(bool enabled, {BuildContext? context}) async {
    _cancelThroughputTimer();
    _setLoadingState(true);
    _setErrorState(null);

    // Invalidate active auth session token to prevent real router context bleed into reviewer mode or vice versa
    _biometricAuthService?.clearScopedGrants();
    await _authService?.logout();
    SecureStorageService.clearReviewerSshConfigs();
    _dashboardController?.resetState();
    _onSessionReset?.call();
    _onInvalidateSshAll?.call();

    _reviewerModeEnabled = enabled;
    await _secureStorageService.writeValue(
      AppConfig.reviewerModeKey,
      enabled.toString(),
    );

    ServiceContainer.configure(reviewerMode: enabled);
    _initializeServices();

    if (enabled) {
      setPublicIps('203.0.113.195', '2001:db8:85a3::8a2e:0370:7334');
      await tryAutoLogin(
        context: (context != null && context.mounted) ? context : null,
      );
    } else {
      _publicIpv4 = null;
      _publicIpv6 = null;
      await _routerService?.loadRouters();
      await loadBiometricPreferences(notify: false);
    }
    _setLoadingState(false);
    _notifyListeners();
  }

  Future<void> loadThemeMode({bool notify = true}) async {
    final readEpoch = _appearanceMutationEpoch;
    final prefs = await _resolvePrefs();
    final readOutcome = await _readAppearanceFromStores(prefs);
    if (_appearanceMutationEpoch != readEpoch) return;
    _appearance = _appearance.copyWith(
      themeMode: readOutcome.settings.themeMode,
    );
    if (notify) {
      _notifyListeners();
    }
  }

  Future<bool> setThemeMode(ThemeMode mode) {
    return _serializeAppearanceWrite(() async {
      SharedPreferences prefs;
      try {
        prefs = (await _resolvePrefs())!;
      } catch (e, stack) {
        Logger.exception(
          'Failed resolving SharedPreferences for themeMode',
          e,
          stack,
        );
        return false;
      }

      if (_appearance.themeMode == mode &&
          !_unverifiedPrefKeys.contains(_themeModeKey) &&
          _safePrefGet(prefs, _themeModeKey) == mode.name) {
        return true;
      }

      final ok = await _writeCanonicalPref(
        prefs: prefs,
        key: _themeModeKey,
        value: mode.name,
      );
      if (!ok) return false;

      _appearanceMutationEpoch++;
      _appearance = _appearance.copyWith(themeMode: mode);
      _notifyListeners();

      try {
        await _secureStorageService.writeValue(_themeModeKey, mode.name);
      } catch (e, stack) {
        Logger.warning('Secure storage mirror write failed for themeMode: $e');
        Logger.exception('Secure storage themeMode mirror error', e, stack);
      }
      return true;
    });
  }

  Future<void> loadDynamicTheme({bool notify = true}) async {
    final readEpoch = _appearanceMutationEpoch;
    final prefs = await _resolvePrefs();
    final readOutcome = await _readAppearanceFromStores(prefs);
    if (_appearanceMutationEpoch != readEpoch) return;
    _appearance = _appearance.copyWith(palette: readOutcome.settings.palette);
    if (notify) {
      _notifyListeners();
    }
  }

  Future<bool> setThemePalette(AppThemePalette palette) {
    return _serializeAppearanceWrite(() => _writeThemePalette(palette));
  }

  Future<bool> _writeThemePalette(AppThemePalette palette) async {
    SharedPreferences prefs;
    try {
      prefs = (await _resolvePrefs())!;
    } catch (e, stack) {
      Logger.exception(
        'Failed resolving SharedPreferences for palette',
        e,
        stack,
      );
      return false;
    }

    if (_appearance.palette == palette &&
        !_unverifiedPrefKeys.contains(_themePaletteKey) &&
        _safePrefGet(prefs, _themePaletteKey) == palette.name) {
      return true;
    }

    final ok = await _writeCanonicalPref(
      prefs: prefs,
      key: _themePaletteKey,
      value: palette.name,
    );
    if (!ok) return false;

    _appearanceMutationEpoch++;
    _appearance = _appearance.copyWith(palette: palette);
    _notifyListeners();

    final isDynamic = palette == AppThemePalette.dynamicTheme;
    try {
      await prefs.setBool(_dynamicThemeKey, isDynamic);
    } catch (e, stack) {
      Logger.warning('Legacy useDynamicTheme pref mirror write failed: $e');
      Logger.exception('Legacy useDynamicTheme pref mirror error', e, stack);
    }
    try {
      await _secureStorageService.writeValue(_themePaletteKey, palette.name);
      await _secureStorageService.writeValue(
        _dynamicThemeKey,
        isDynamic.toString(),
      );
    } catch (e, stack) {
      Logger.warning('Secure storage mirror write failed for palette: $e');
      Logger.exception('Secure storage palette mirror error', e, stack);
    }
    return true;
  }

  Future<bool> setDynamicTheme(bool enable) {
    return _serializeAppearanceWrite(() async {
      if (enable) {
        return _writeThemePalette(AppThemePalette.dynamicTheme);
      }
      if (_appearance.palette == AppThemePalette.dynamicTheme) {
        return _writeThemePalette(AppThemePalette.amber);
      }
      return true;
    });
  }

  Future<bool> setCustomAccentHex(String? hex) {
    final String? canonical;
    if (hex == null) {
      canonical = null;
    } else {
      canonical = AppearanceHexCodec.tryParseCanonical(hex);
      if (canonical == null) {
        return Future<bool>.value(false);
      }
    }

    _customAccentSaveInProgress = true;
    _lastCustomAccentSaveFailed = false;
    _failedCustomAccentHex = null;
    _notifyListeners();

    return _serializeAppearanceWrite(() async {
      try {
        SharedPreferences prefs;
        try {
          prefs = (await _resolvePrefs())!;
        } catch (e, stack) {
          Logger.exception(
            'Failed resolving SharedPreferences for customAccentHex',
            e,
            stack,
          );
          _lastCustomAccentSaveFailed = true;
          _failedCustomAccentHex = canonical;
          return false;
        }

        final stored = _safePrefGet(prefs, _customAccentHexKey);
        final storageMatches = canonical == null
            ? stored == null
            : stored == canonical;
        if (_appearance.customAccentHex == canonical &&
            !_unverifiedPrefKeys.contains(_customAccentHexKey) &&
            storageMatches) {
          return true;
        }

        final ok = await _writeCanonicalPref(
          prefs: prefs,
          key: _customAccentHexKey,
          value: canonical,
        );
        if (!ok) {
          _lastCustomAccentSaveFailed = true;
          _failedCustomAccentHex = canonical;
          return false;
        }

        _appearanceMutationEpoch++;
        _appearance = canonical == null
            ? _appearance.copyWith(clearCustomAccent: true)
            : _appearance.copyWith(customAccentHex: canonical);
        _lastCustomAccentSaveFailed = false;
        _failedCustomAccentHex = null;
        return true;
      } finally {
        _customAccentSaveInProgress = false;
        _notifyListeners();
      }
    });
  }

  Future<bool> setCustomAccentColor(Color? color) {
    return setCustomAccentHex(
      color == null ? null : AppearanceHexCodec.format(color),
    );
  }

  Future<bool> setAmoledPitchBlack(bool enabled) {
    return _serializeAppearanceWrite(() async {
      SharedPreferences prefs;
      try {
        prefs = (await _resolvePrefs())!;
      } catch (e, stack) {
        Logger.exception(
          'Failed resolving SharedPreferences for amoledPitchBlack',
          e,
          stack,
        );
        return false;
      }

      if (_appearance.amoledPitchBlack == enabled &&
          !_unverifiedPrefKeys.contains(_amoledPitchBlackKey) &&
          _safePrefGet(prefs, _amoledPitchBlackKey) == enabled) {
        return true;
      }

      final ok = await _writeCanonicalPref(
        prefs: prefs,
        key: _amoledPitchBlackKey,
        value: enabled,
      );
      if (!ok) return false;

      _appearanceMutationEpoch++;
      _appearance = _appearance.copyWith(amoledPitchBlack: enabled);
      _notifyListeners();
      return true;
    });
  }

  Future<bool> _writeCanonicalPref({
    required SharedPreferences prefs,
    required String key,
    required Object? value,
  }) async {
    if (_unverifiedPrefKeys.isNotEmpty) {
      try {
        await prefs.reload();
        _unverifiedPrefKeys.clear();
      } catch (e, stack) {
        Logger.exception('Failed reloading prefs cache before write', e, stack);
      }
    }

    var wrote = false;
    try {
      if (value == null) {
        wrote = await prefs.remove(key);
      } else if (value is String) {
        wrote = await prefs.setString(key, value);
      } else if (value is bool) {
        wrote = await prefs.setBool(key, value);
      }
    } catch (e, stack) {
      Logger.exception(
        'Failed writing canonical appearance key $key',
        e,
        stack,
      );
      wrote = false;
    }

    if (wrote) {
      _unverifiedPrefKeys.remove(key);
      return true;
    }

    try {
      await prefs.reload();
      _unverifiedPrefKeys.remove(key);
      final actual = _safePrefGet(prefs, key);
      final matches = value == null ? actual == null : actual == value;
      if (matches) {
        return true;
      }
    } catch (e, stack) {
      Logger.exception(
        'Failed reloading prefs cache after failed write for $key',
        e,
        stack,
      );
      _unverifiedPrefKeys.add(key);
    }
    return false;
  }

  Future<void> loadLocale({bool notify = true}) async {
    final cached = _prefs?.getString(_localeKey);
    final stored = cached ?? await _secureStorageService.readValue(_localeKey);
    _locale = _parseLocale(stored);
    if (notify) {
      _notifyListeners();
    }
  }

  Future<void> setLocale(Locale? locale) async {
    _locale = locale;
    final code = locale == null
        ? 'system'
        : (locale.countryCode != null && locale.countryCode!.isNotEmpty
              ? '${locale.languageCode}_${locale.countryCode}'
              : locale.languageCode);
    try {
      final prefs = _prefs ?? await SharedPreferences.getInstance();
      _prefs = prefs;
      await prefs.setString(_localeKey, code);
    } catch (_) {}
    await _secureStorageService.writeValue(_localeKey, code);
    _notifyListeners();
  }

  Future<void> loadClientsViewMode() async {
    final stored = await _secureStorageService.readValue(_clientsAggregateKey);
    if (stored == 'true') {
      _clientsAggregateAllRouters = true;
    } else if (stored == 'false') {
      _clientsAggregateAllRouters = false;
    }
  }

  Future<void> setClientsAggregateAllRouters(bool aggregate) async {
    _clientsAggregateAllRouters = aggregate;
    await _secureStorageService.writeValue(
      _clientsAggregateKey,
      aggregate.toString(),
    );
    _notifyListeners();
  }

  Future<void> loadDashboardPreferences() async {
    try {
      final routerId = _routerService?.selectedRouter?.id;
      final key = routerId != null
          ? 'dashboard_preferences:$routerId'
          : 'dashboard_preferences';

      String? jsonStr = await _secureStorageService.readValue(key);
      if ((jsonStr == null || jsonStr.isEmpty) && routerId != null) {
        jsonStr = await _secureStorageService.readValue(
          'dashboard_preferences',
        );
      }
      if (jsonStr != null && jsonStr.isNotEmpty) {
        _dashboardPreferences = DashboardPreferences.fromJson(
          jsonDecode(jsonStr),
        );
        _notifyListeners();
      }
    } catch (e, stack) {
      Logger.exception('Failed to load dashboard preferences', e, stack);
      _dashboardPreferences = DashboardPreferences();
    }
  }

  Future<void> saveDashboardPreferences(DashboardPreferences prefs) async {
    try {
      _dashboardPreferences = prefs;
      if (_reviewerModeEnabled ||
          RouterService.isMockRouter(_routerService?.selectedRouter)) {
        _notifyListeners();
        return;
      }
      final routerId = _routerService?.selectedRouter?.id;
      final key = routerId != null
          ? 'dashboard_preferences:$routerId'
          : 'dashboard_preferences';
      await _secureStorageService.writeValue(key, jsonEncode(prefs.toJson()));
      _notifyListeners();
    } catch (e, stack) {
      Logger.exception('Failed to save dashboard preferences', e, stack);
      rethrow;
    }
  }

  void setDashboardPreferencesForTesting(DashboardPreferences prefs) {
    _dashboardPreferences = prefs;
    _notifyListeners();
  }

  /// One-time migration: if a global 'dashboard_preferences' exists,
  /// copy it to each router-specific key that doesn't already have prefs.
  Future<void> migrateGlobalDashboardPreferencesIfNeeded() async {
    try {
      const globalKey = 'dashboard_preferences';
      final globalJson = await _secureStorageService.readValue(globalKey);
      if (globalJson == null || globalJson.isEmpty) return;

      final currentRouters = _routerService?.routers ?? const <model.Router>[];
      if (currentRouters.isEmpty) return;

      try {
        jsonDecode(globalJson);
      } catch (_) {
        return; // Not valid JSON; skip migration
      }

      for (final router in currentRouters) {
        final key = 'dashboard_preferences:${router.id}';
        final existing = await _secureStorageService.readValue(key);
        if (existing == null || existing.isEmpty) {
          await _secureStorageService.writeValue(key, globalJson);
        }
      }

      var allHavePrefs = true;
      for (final router in currentRouters) {
        final key = 'dashboard_preferences:${router.id}';
        final v = await _secureStorageService.readValue(key);
        if (v == null || v.isEmpty) {
          allHavePrefs = false;
          break;
        }
      }
      if (allHavePrefs) {
        await _secureStorageService.deleteValue(globalKey);
      }
    } catch (e, stack) {
      Logger.exception(
        'Failed migrating global dashboard preferences',
        e,
        stack,
      );
    }
  }

  Future<void> fetchPublicIps({BuildContext? context}) async {
    if (_reviewerModeEnabled) {
      _publicIpv4 = '203.0.113.195';
      _publicIpv6 = '2001:db8:85a3::8a2e:0370:7334';
      _notifyListeners();
      return;
    }

    final selected = selectedRouter;
    final sys = sysauth;
    if (selected == null || sys == null || _apiService == null) return;

    _isFetchingPublicIps = true;
    try {
      final res = await _apiService!.fetchPublicIps(
        selected.ipAddress,
        sys,
        selected.useHttps,
      );
      _publicIpv4 = res['ipv4'];
      _publicIpv6 = res['ipv6'];
    } catch (e) {
      Logger.warning('fetchPublicIps failed in SessionController: $e');
    } finally {
      _isFetchingPublicIps = false;
      _notifyListeners();
    }
  }

  Future<void> loadRouters({bool notify = true}) async {
    await _routerService?.loadRouters();
    if (notify) {
      _notifyListeners();
    }
  }

  Future<void> addRouter(model.Router router) async {
    await _routerService?.addRouter(router);
    _notifyListeners();
  }

  Future<void> removeRouter(String id) async {
    if (_routerService == null) return;

    final router = _routerService!.routers.firstWhere(
      (r) => r.id == id,
      orElse: () => throw Exception('Router not found'),
    );

    await _httpClientManager.clearCertificatesForHost(router.ipAddress);
    SelfDeviceGuard.clearRouterContext(router.id);
    SelfDeviceGuard.clearRouterContext(
      '${router.useHttps ? "https" : "http"}://${router.ipAddress}',
    );
    SelfDeviceGuard.clearRouterContext(router.ipAddress);
    _onInvalidateSshRouter?.call(id);

    final needsSwitch = await _routerService!.removeRouter(id);
    if (needsSwitch && _routerService!.routers.isNotEmpty) {
      if (_authService?.isAuthenticated == true || _reviewerModeEnabled) {
        await selectRouter(_routerService!.routers.first.id);
      } else {
        _notifyListeners();
      }
    } else if (_routerService!.selectedRouter == null) {
      if (_authService?.isAuthenticated == true || _reviewerModeEnabled) {
        await logout();
      } else {
        _dashboardController?.resetState();
        _notifyListeners();
      }
    } else {
      _notifyListeners();
    }
  }

  int _switchEpoch = 0;

  Future<void> selectRouter(String id, {BuildContext? context}) async {
    if (_routerService == null || _routerService!.routers.isEmpty) return;

    // Fast-path: if already connected to this router and session is valid, no need to re-login from scratch
    if (_routerService?.selectedRouter?.id == id &&
        _authService?.isAuthenticated == true &&
        _dashboardController?.dashboardData != null) {
      _setLoadingState(false);
      return;
    }

    final candidate = _routerService!.routers
        .where((r) => r.id == id)
        .firstOrNull;
    if (candidate == null) return;

    // Pre-mutation route-aware LAN permission gate: validate BEFORE tearing down
    // the active router's session, HTTP clients, SSH sessions, or dashboard data.
    if (!RouterService.isMockRouter(candidate)) {
      final hasContext = context != null && context.mounted;
      final access =
          await LocalNetworkPermissionService.ensureForegroundAccessForTarget(
            host: candidate.ipAddress,
            context: hasContext ? context : null,
            allowPrompt: hasContext,
          );
      if (!access.isAllowed) {
        final l10n = (context != null && context.mounted)
            ? AppLocalizations.of(context)
            : null;
        _setErrorState(
          resolvePermissionBlockedMessage(
            l10n: l10n,
            outcome: access.permissionOutcome,
          ),
        );
        _setLoadingState(false);
        _notifyListeners();
        return;
      }

      if (!_isIosPlatform) {
        final legacyAllowed =
            await LocalNetworkPermissionService.checkTargetAllowedNoPrompt(
              host: candidate.ipAddress,
            );
        if (!legacyAllowed) {
          final l10n = (context != null && context.mounted)
              ? AppLocalizations.of(context)
              : null;
          _setErrorState(resolvePermissionBlockedMessage(l10n: l10n));
          _setLoadingState(false);
          _notifyListeners();
          return;
        }
      }
    }

    final currentEpoch = ++_switchEpoch;
    _onInvalidateSshAll?.call();

    final found = await _routerService!.selectRouter(id);
    if (found == null || currentEpoch != _switchEpoch) return;

    _biometricLoginFailureCount = 0;
    _setLoadingState(true);
    _setErrorState(null);
    _cancelThroughputTimer();

    try {
      // Context-aware guardrail: Ensure previous socket connections and auth token
      // are completely cleared before initializing a session for the newly selected router profile
      _httpClientManager.disposeAll(forceCloseAdapter: true);
      await _authService?.logout();
      if (currentEpoch != _switchEpoch) return;

      SelfDeviceGuard.setActiveRouterId(found.id);
      _dashboardController?.resetState();
      _onSessionReset?.call();

      await loadDashboardPreferences();
      if (currentEpoch != _switchEpoch) return;

      _notifyListeners();
      final loginSuccess = await login(
        found.ipAddress,
        found.username,
        found.password,
        found.useHttps,
        fromRouter: true,
        context: (context != null && context.mounted) ? context : null,
      );
      if (currentEpoch != _switchEpoch) return;

      if (loginSuccess) {
        await _fetchDashboardData(force: true);
        if (currentEpoch != _switchEpoch) return;
        _startThroughputTimer();
      } else {
        // Guardrail: Reset dashboard state if connection fails to avoid displaying stale data under new profile label
        _dashboardController?.resetState();
        final status = _lastAuthResult?.status;
        final hasSpecificDiagnostic =
            status == AuthStatus.missingUbusEndpoint ||
            status == AuthStatus.tlsError ||
            status == AuthStatus.invalidCredentials ||
            status == AuthStatus.unreachable;
        if (!hasSpecificDiagnostic) {
          final routerLabel = found.lastKnownHostname ?? found.ipAddress;
          final target =
              found.lastKnownHostname != null &&
                  found.lastKnownHostname != found.ipAddress
              ? '$routerLabel (${found.ipAddress})'
              : found.ipAddress;
          final l10n = (context != null && context.mounted)
              ? AppLocalizations.of(context)
              : null;
          _setErrorState(
            l10n?.loginFailedSession(target) ??
                'Failed to establish session with $target.',
          );
        }
      }
    } finally {
      if (currentEpoch == _switchEpoch) {
        _setLoadingState(false);
        _notifyListeners();
      }
    }
  }

  Future<void> updateRouter(model.Router router, {String? oldId}) async {
    if (oldId != null) {
      _onInvalidateSshRouter?.call(oldId);
    }
    _onInvalidateSshRouter?.call(router.id);
    await _routerService?.updateRouter(router, oldId: oldId);
    if (oldId != null && oldId != router.id) {
      _dashboardController?.migrateRouterCache(oldId, router.id);
      SelfDeviceGuard.migrateRouterContext(oldId, router.id);
      _onInvalidateSshRouter?.call(oldId);
    }
    _onInvalidateSshRouter?.call(router.id);
    _notifyListeners();
  }

  Future<void> updateRouterName(String id, String? name) async {
    await _routerService?.updateRouterName(id, name);
    _notifyListeners();
  }

  Future<FileSaveResult?> exportRouterProfiles() async {
    final jsonString = _routerService?.exportRoutersAsJson();
    if (jsonString == null || _routerService!.routers.isEmpty) {
      return null;
    }
    final now = DateTime.now();
    final timestamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
    final fileName = 'yala_router_profiles_$timestamp.json';
    final bytes = Uint8List.fromList(utf8.encode(jsonString));
    return await OsPlatformIntegration.saveDownloadedFileWithResult(
      bytes: bytes,
      fileName: fileName,
    );
  }

  Future<RouterImportResult> importRoutersFromJson(String jsonContent) async {
    if (_routerService == null) {
      return const RouterImportResult(
        success: false,
        errorMessage: 'Router service not initialized.',
      );
    }
    final result = await _routerService!.importRoutersFromJson(jsonContent);
    if (result.success) {
      _notifyListeners();
    }
    return result;
  }

  Future<RouterImportResult> importRouterProfilesFromFile() async {
    if (_routerService == null) {
      return const RouterImportResult(
        success: false,
        errorMessage: 'Router service not initialized.',
      );
    }

    PlatformFile? pickedFile;
    bool pickerAttempted = false;
    try {
      pickedFile = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      pickerAttempted = true;
    } catch (e, stack) {
      Logger.warning('Custom JSON file picker failed: $e');
      Logger.exception('FilePicker custom extension failed', e, stack);
    }

    if (!pickerAttempted) {
      try {
        pickedFile = await FilePicker.pickFile(type: FileType.any);
      } catch (e, stack) {
        Logger.exception('FilePicker any fallback failed', e, stack);
        return RouterImportResult(
          success: false,
          errorMessage: 'Could not open file picker: $e',
        );
      }
    }

    if (pickedFile == null) {
      return const RouterImportResult(
        success: false,
        errorMessage: 'No file selected.',
      );
    }

    final fileName = pickedFile.name.toLowerCase();

    // Strict validation: Reject if not .json
    if (!fileName.endsWith('.json')) {
      return const RouterImportResult(
        success: false,
        errorMessage: 'Invalid file type. Only .json files are accepted.',
      );
    }

    String jsonContent;
    try {
      final bytes = await pickedFile.readAsBytes();
      if (bytes.isNotEmpty) {
        jsonContent = utf8.decode(bytes);
      } else {
        throw Exception('Empty byte buffer');
      }
    } catch (_) {
      try {
        jsonContent = await pickedFile.xFile.readAsString();
      } catch (e) {
        if (pickedFile.path != null && pickedFile.path!.isNotEmpty) {
          final f = File(pickedFile.path!);
          if (await f.exists()) {
            jsonContent = await f.readAsString();
          } else {
            return const RouterImportResult(
              success: false,
              errorMessage: 'The selected file could not be found.',
            );
          }
        } else {
          return RouterImportResult(
            success: false,
            errorMessage: 'Failed to read file: $e',
          );
        }
      }
    }

    if (jsonContent.trim().isEmpty) {
      return const RouterImportResult(
        success: false,
        errorMessage: 'The selected file is empty.',
      );
    }

    return await importRoutersFromJson(jsonContent);
  }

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
  }) async {
    _setLoadingState(true);
    _setErrorState(null);
    _lastAuthResult = null;
    if (!fromRouter) {
      _onInvalidateSshAll?.call();
    }

    _cancelThroughputTimer();
    _notifyListeners();

    try {
      await _authService!.login(ip, user, pass, useHttps, context: context);

      if (!_authService!.isAuthenticated &&
          context != null &&
          context.mounted &&
          _httpClientManager.hasPendingUntrustedCertificate(ip)) {
        final accepted = await _httpClientManager
            .promptForCertificateAcceptance(
              context: context,
              hostWithPort: ip,
              useHttps: true,
            );
        if (accepted && context.mounted) {
          await _authService!.login(ip, user, pass, true, context: context);
        } else {
          _httpClientManager.clearPendingUntrustedCertificate(ip);
        }
      }

      _lastAuthResult = _authService is RealAuthService
          ? (_authService as RealAuthService).lastAuthResult
          : null;

      if (_authService!.isAuthenticated) {
        _biometricLoginFailureCount = 0;
        final actualUseHttps = _authService!.useHttps;
        SelfDeviceGuard.setActiveRouterId(
          _routerService?.selectedRouter?.id ??
              RouterService.generateId(ip, user, actualUseHttps),
        );

        if (!fromRouter) {
          if (_routerService != null) {
            final targetId = RouterService.generateId(ip, user, actualUseHttps);
            final nonMockRouters = _routerService!.routers
                .where((r) => !RouterService.isMockRouter(r))
                .toList();

            model.Router? existing;
            if (createNewProfile) {
              // "+ New Router" / "Add Router": only update an exact ID match;
              // never merge or overwrite another scheme/port profile.
              existing = nonMockRouters
                  .where((r) => r.id == targetId)
                  .firstOrNull;
            } else {
              if (existingRouterId != null) {
                existing = nonMockRouters
                    .where((r) => r.id == existingRouterId)
                    .firstOrNull;
              }
              existing ??= nonMockRouters
                  .where((r) => r.id == targetId)
                  .firstOrNull;
              if (existing == null) {
                final candidates = nonMockRouters
                    .where((r) => r.ipAddress == ip && r.username == user)
                    .toList();
                // Ambiguous (>1) matches must create a separate profile rather
                // than guessing which scheme/profile to overwrite.
                if (candidates.length == 1) {
                  existing = candidates.single;
                }
              }
            }

            final collidingTarget = existing != null && existing.id != targetId
                ? nonMockRouters.where((r) => r.id == targetId).firstOrNull
                : null;
            final targetProfile = collidingTarget ?? existing;
            final effectiveName = collidingTarget != null
                ? collidingTarget.name
                : ((routerName != null && routerName.trim().isNotEmpty)
                      ? routerName.trim()
                      : targetProfile?.name);

            final router = _routerService!.createRouter(
              ip,
              user,
              pass,
              actualUseHttps,
              name: effectiveName,
              lastKnownHostname: targetProfile?.lastKnownHostname,
            );
            if (collidingTarget != null) {
              // Preserve the old profile untouched on ID collision.
              await updateRouter(router);
              if (_routerService!.selectedRouter?.id != router.id) {
                await _routerService!.selectRouter(router.id);
              }
            } else if (existing != null) {
              await updateRouter(router, oldId: existing.id);
              if (_routerService!.selectedRouter?.id != router.id) {
                await _routerService!.selectRouter(router.id);
              }
            } else {
              await addRouter(router);
            }
            SelfDeviceGuard.setActiveRouterId(router.id);
            _onInvalidateSshAll?.call();
          }
          _setLoadingState(false);
          _notifyListeners();
          // Trigger dashboard data fetching asynchronously so UI transitions immediately to MainScreen,
          // and start periodic throughput polling only once the initial fetch settles.
          unawaited(
            _fetchDashboardData().whenComplete(() {
              if (_authService?.isAuthenticated == true) {
                _startThroughputTimer();
              }
            }),
          );
        } else if (_routerService != null) {
          final router = _routerService!.selectedRouter;
          if (router != null && router.useHttps != actualUseHttps) {
            final updatedRouter = router.copyWith(useHttps: actualUseHttps);
            await updateRouter(updatedRouter);
            Logger.info(
              'Updated router protocol from ${router.useHttps ? "HTTPS" : "HTTP"} to ${actualUseHttps ? "HTTPS" : "HTTP"}',
            );
          }
        }
        return true;
      } else {
        final l10n = (context != null && context.mounted)
            ? AppLocalizations.of(context)
            : null;
        final resolvedError = await resolveAuthFailureMessage(
          _lastAuthResult,
          l10n,
        );
        _setErrorState(resolvedError);
        _setLoadingState(false);
        _notifyListeners();
        return false;
      }
    } catch (e) {
      final l10n = (context != null && context.mounted)
          ? AppLocalizations.of(context)
          : null;
      final hasPerm = await LocalNetworkPermissionService.isGranted();
      if (!hasPerm) {
        if (_isIosPlatform) {
          _setErrorState(
            l10n?.localNetworkPermissionRequiredIos ??
                'Local network permission required. Please allow access in iOS Settings > Yet Another LuCI App.',
          );
        } else {
          _setErrorState(
            l10n?.localNetworkPermissionRequiredAndroid ??
                'Local network permission required. Please allow access in Android Settings > Apps > Yet Another LuCI App > Permissions.',
          );
        }
      } else {
        final sanitized = AuthDiagnosticsSanitizer.redactSensitiveText('$e');
        _setErrorState('An error occurred: $sanitized');
      }
      _setLoadingState(false);
      _notifyListeners();
      return false;
    }
  }

  Future<void> logout() async {
    _cancelThroughputTimer();
    _lastAuthResult = null;
    _biometricLoginFailureCount = 0;
    _osSecurityUnavailableForSession = false;
    _biometricAuthService?.clearScopedGrants();
    await _authService?.logout();
    SelfDeviceGuard.clearRouterContext();
    final wasReviewer = _reviewerModeEnabled;
    _reviewerModeEnabled = false;
    await _secureStorageService.writeValue(AppConfig.reviewerModeKey, 'false');

    // Guarantee that service container is restored to production factory!
    ServiceContainer.configure(reviewerMode: false);
    _initializeServices();

    // Reset all controller states to prevent ANY data leakage
    SecureStorageService.clearReviewerSshConfigs();
    _dashboardController?.resetState();
    _onSessionReset?.call();
    _onInvalidateSshAll?.call();
    _publicIpv4 = null;
    _publicIpv6 = null;
    _setErrorState(null);

    // If was in reviewer mode, reload real production routers cleanly
    if (wasReviewer) {
      await _routerService?.loadRouters();
    }
    _notifyListeners();
  }

  Future<bool> tryAutoLogin({
    bool force = false,
    bool fetchDashboard = true,
    BuildContext? context,
  }) async {
    if (_routerService?.selectedRouter == null) {
      await loadRouters();
    }
    final selected = _routerService?.selectedRouter;
    String? candidateHost = selected?.ipAddress;
    if ((candidateHost == null || candidateHost.trim().isEmpty) &&
        !_reviewerModeEnabled) {
      final stored = await _secureStorageService.getCredentials();
      candidateHost = stored['ipAddress'];
    }
    if (candidateHost != null &&
        candidateHost.trim().isNotEmpty &&
        !RouterService.isMockRouter(selected)) {
      final access =
          await LocalNetworkPermissionService.evaluateDestinationAccessNoPrompt(
            host: candidateHost,
          );
      if (!access.isAllowed) {
        _lastAuthResult = const AuthResult(
          status: AuthStatus.unreachable,
          failureCause: AuthFailureCause.hostUnreachable,
          errorHint: AuthErrorHint.permissionBlocked,
          technicalDetail: 'LOCAL_NETWORK_DENIED',
        );
        final l10n = (context != null && context.mounted)
            ? AppLocalizations.of(context)
            : null;
        _setErrorState(
          resolvePermissionBlockedMessage(
            l10n: l10n,
            outcome: access.permissionOutcome,
          ),
        );
        _notifyListeners();
        return false;
      }
    }
    final success =
        await _authService?.tryAutoLogin(
          selected?.ipAddress,
          selected?.username,
          selected?.password,
          selected?.useHttps,
          force: force,
          context: (context != null && context.mounted) ? context : null,
        ) ??
        false;
    if (success) {
      await loadRouters();
      _onInvalidateSshAll?.call();
      if (fetchDashboard) {
        await _fetchDashboardData();
      }
      if (!_reviewerModeEnabled) {
        _startThroughputTimer();
      }
      _notifyListeners();
    }
    return success;
  }

  /// Refreshes extracted Material You dynamic color schemes and availability.
  ///
  /// Duplicate probes in the same lifecycle generation coalesce, while a resume
  /// probe (`isStartup: false`) advances the generation so it supersedes any
  /// older or stalled probe. When [waitLimit] is supplied (e.g. startup frame-1
  /// budget), returns after [waitLimit] while letting the underlying probe run
  /// until its probe deadline.
  Future<void> refreshDynamicColors({
    bool isStartup = false,
    Duration? waitLimit,
  }) async {
    if (!isStartup) {
      _dynamicLifecycleGeneration++;
    }
    final gen = _dynamicLifecycleGeneration;

    late final Future<void> probeFuture;
    if (_activeDynamicProbeFuture != null && _activeDynamicProbeGen == gen) {
      probeFuture = _activeDynamicProbeFuture!;
    } else {
      probeFuture = _runDynamicColorProbe(gen);
      _activeDynamicProbeGen = gen;
      _activeDynamicProbeFuture = probeFuture;
      unawaited(
        probeFuture.whenComplete(() {
          if (identical(_activeDynamicProbeFuture, probeFuture)) {
            _activeDynamicProbeFuture = null;
          }
        }),
      );
    }

    if (waitLimit == null) {
      await probeFuture;
      return;
    }

    if (waitLimit <= Duration.zero) {
      return;
    }

    final gate = Completer<void>();
    late final Timer waitTimer;
    waitTimer = Timer(waitLimit, () {
      _activeDynamicTimers.remove(waitTimer);
      if (!gate.isCompleted) {
        gate.complete();
      }
    });
    _activeDynamicTimers.add(waitTimer);

    unawaited(
      probeFuture.whenComplete(() {
        if (waitTimer.isActive) {
          waitTimer.cancel();
        }
        _activeDynamicTimers.remove(waitTimer);
        if (!gate.isCompleted) {
          gate.complete();
        }
      }),
    );

    await gate.future;
  }

  Future<void> _runDynamicColorProbe(int gen) async {
    final deadlineCompleter = Completer<bool>();
    var timedOut = false;
    late final Timer deadlineTimer;
    deadlineTimer = Timer(dynamicColorProbeTimeoutForTesting, () {
      _activeDynamicTimers.remove(deadlineTimer);
      timedOut = true;
      if (!deadlineCompleter.isCompleted) {
        deadlineCompleter.complete(false);
      }
    });
    _activeDynamicTimers.add(deadlineTimer);

    try {
      final resultFuture = _queryPlatformDynamicColors();
      unawaited(
        resultFuture.then(
          (_) {
            if (!deadlineCompleter.isCompleted) {
              deadlineCompleter.complete(true);
            }
          },
          onError: (_) {
            if (!deadlineCompleter.isCompleted) {
              deadlineCompleter.complete(true);
            }
          },
        ),
      );

      final completedInTime = await deadlineCompleter.future;
      if (!completedInTime || timedOut || gen != _dynamicLifecycleGeneration) {
        return;
      }

      final nextPair = await resultFuture;
      if (gen != _dynamicLifecycleGeneration || nextPair == null) {
        return;
      }

      if (_dynamicColorPair != nextPair) {
        _dynamicColorPair = nextPair;
        _notifyListeners();
      }
    } catch (e, stack) {
      Logger.warning('Dynamic color probe failed: $e');
      Logger.exception('Dynamic color probe exception', e, stack);
    } finally {
      if (deadlineTimer.isActive) {
        deadlineTimer.cancel();
      }
      _activeDynamicTimers.remove(deadlineTimer);
    }
  }

  Future<DynamicColorPair?> _queryPlatformDynamicColors() async {
    var corePaletteFailed = false;
    try {
      if (getCorePaletteOverrideForTesting != null) {
        final pair = await getCorePaletteOverrideForTesting!();
        if (pair != null) {
          return DynamicColorPair(
            light: pair.light,
            dark: pair.dark,
            availability: DynamicColorAvailability.available,
          );
        }
      } else {
        final corePalette = await DynamicColorPlugin.getCorePalette();
        if (corePalette != null) {
          return DynamicColorPair(
            light: corePalette.toColorScheme(brightness: Brightness.light),
            dark: corePalette.toColorScheme(brightness: Brightness.dark),
            availability: DynamicColorAvailability.available,
          );
        }
      }
    } catch (e, stack) {
      corePaletteFailed = true;
      Logger.warning('Platform core palette read error: $e');
      Logger.exception('Platform core palette exception', e, stack);
    }

    try {
      final accentColor = getAccentColorOverrideForTesting != null
          ? await getAccentColorOverrideForTesting!()
          : await DynamicColorPlugin.getAccentColor();
      if (accentColor != null) {
        return DynamicColorPair(
          light: ColorScheme.fromSeed(
            seedColor: accentColor,
            brightness: Brightness.light,
          ),
          dark: ColorScheme.fromSeed(
            seedColor: accentColor,
            brightness: Brightness.dark,
          ),
          availability: DynamicColorAvailability.available,
        );
      }
    } catch (e, stack) {
      Logger.warning('Platform accent color read error: $e');
      Logger.exception('Platform accent color exception', e, stack);
      return null;
    }

    if (corePaletteFailed) {
      return null;
    }

    return const DynamicColorPair(
      light: null,
      dark: null,
      availability: DynamicColorAvailability.unavailable,
    );
  }

  /// Handles app resumption when screen turns on or app returns from background.
  Future<void> handleAppResume() async {
    if (!_reviewerModeEnabled) {
      _startThroughputTimer();
    }

    if (_reviewerModeEnabled) {
      return;
    }

    // Flush stale HTTP client sockets from memory on app resume to ensure immediate fresh TCP connections
    _httpClientManager.disposeAll(forceCloseAdapter: false);

    // Refresh dashboard data upon resuming from background if authenticated
    if (selectedRouter != null && _authService?.isAuthenticated == true) {
      unawaited(_fetchDashboardData());
      return;
    }

    // If a prior connection/auto-login attempt was blocked solely by Android/iOS
    // Local Network permission, re-check quietly on resume and recover cleanly
    // (skipping automatic retry when biometric protection is enabled).
    final blockedRouter = selectedRouter;
    if (blockedRouter != null &&
        _authService?.isAuthenticated != true &&
        !_biometricPreferences.anyEnabled &&
        _lastAuthResult?.errorHint == AuthErrorHint.permissionBlocked) {
      final access =
          await LocalNetworkPermissionService.evaluateDestinationAccessNoPrompt(
            host: blockedRouter.ipAddress,
          );
      final legacyAllowed = _isIosPlatform
          ? true
          : await LocalNetworkPermissionService.checkTargetAllowedNoPrompt(
              host: blockedRouter.ipAddress,
            );
      if (access.isAllowed && legacyAllowed) {
        _lastAuthResult = null;
        _setErrorState(null);
        _notifyListeners();
        unawaited(tryAutoLogin());
      }
    }
  }

  /// Changes the active router root/admin password following the 10-state transactional flow.
  Future<ChangePasswordResult> changeRouterPassword({
    required String currentPassword,
    required String newPassword,
    void Function(ChangePasswordStatus status)? onProgress,
  }) async {
    final router = selectedRouter;
    if (router == null) {
      return const ChangePasswordResult.failed('No router selected');
    }

    if (currentPassword != router.password) {
      return const ChangePasswordResult.failed(
        'Current password does not match saved password',
      );
    }

    if (newPassword.isEmpty) {
      return const ChangePasswordResult.failed('New password cannot be empty');
    }

    if (newPassword == currentPassword) {
      return const ChangePasswordResult.failed(
        'New password must be different from current password',
      );
    }

    final apiService = _apiService;
    final authService = _authService;
    if (apiService == null || authService == null) {
      return const ChangePasswordResult.failed(
        'Authentication service is unavailable',
      );
    }

    final routerId = router.id;

    // Acquire router-exclusive '*' queue lock
    return await RouterScopedOperationQueue.instance.runLocked(
      routerId: routerId,
      domain: '*',
      timeout: const Duration(seconds: 60),
      action: () async {
        // State 4: Advance auth epoch & engage renewal barrier
        authService.startPasswordTransition();

        try {
          // State 5: Execute password change RPC
          onProgress?.call(ChangePasswordStatus.requesting);
          final oldSysauth = authService.sysauth ?? '';
          final rpcRes = await apiService.setRouterPassword(
            router.ipAddress,
            oldSysauth,
            router.useHttps,
            username: router.username,
            newPassword: newPassword,
          );

          if (rpcRes.isRejected) {
            authService.cancelPasswordTransition();
            return ChangePasswordResult.failed(
              rpcRes.message ?? 'Password change was rejected by router',
            );
          }

          // State 6: Destroy old session (best effort)
          onProgress?.call(ChangePasswordStatus.reauthenticating);
          try {
            await apiService.call(
              router.ipAddress,
              oldSysauth,
              router.useHttps,
              object: 'session',
              method: 'destroy',
            );
          } catch (_) {}
          authService.updateSessionToken(null);

          // State 7: Reauthenticate with new password
          final newAuthResult = await apiService.authenticate(
            router.ipAddress,
            router.username,
            newPassword,
            router.useHttps,
          );

          if (!newAuthResult.isSuccess || newAuthResult.token == null) {
            // New password authentication failed. Disambiguate by testing old password.
            final oldAuthResult = await apiService.authenticate(
              router.ipAddress,
              router.username,
              currentPassword,
              router.useHttps,
            );

            if (oldAuthResult.isSuccess && oldAuthResult.token != null) {
              // Old password still works: change was rejected router-side
              authService.completePasswordTransition(
                newToken: oldAuthResult.token!,
                newPassword: currentPassword,
                ipAddress: router.ipAddress,
                useHttps: oldAuthResult.actualUseHttps,
              );
              return const ChangePasswordResult.failed(
                'Password change was not applied by router',
              );
            } else {
              // Both failed or network dropped: ambiguous recovery
              authService.cancelPasswordTransition();
              return const ChangePasswordResult.ambiguous(
                'Unable to verify password change. Credentials unchanged.',
              );
            }
          }

          // State 8: Harmless RPC verification (system.board)
          onProgress?.call(ChangePasswordStatus.verifying);
          final newToken = newAuthResult.token!;
          bool boardVerified = false;
          try {
            final boardRes = await apiService.call(
              router.ipAddress,
              newToken,
              newAuthResult.actualUseHttps,
              object: 'system',
              method: 'board',
            );
            boardVerified =
                (boardRes is List && boardRes.isNotEmpty && boardRes[0] == 0) ||
                (boardRes is Map && boardRes['result'] != null);
          } catch (_) {
            boardVerified = false;
          }

          if (!boardVerified) {
            // Verification with new token failed. Disambiguate with old password.
            final oldAuthResult = await apiService.authenticate(
              router.ipAddress,
              router.username,
              currentPassword,
              router.useHttps,
            );

            if (oldAuthResult.isSuccess && oldAuthResult.token != null) {
              authService.completePasswordTransition(
                newToken: oldAuthResult.token!,
                newPassword: currentPassword,
                ipAddress: router.ipAddress,
                useHttps: oldAuthResult.actualUseHttps,
              );
              return const ChangePasswordResult.failed(
                'Password change verification failed',
              );
            } else {
              authService.cancelPasswordTransition();
              return const ChangePasswordResult.ambiguous(
                'Password change verification inconclusive',
              );
            }
          }

          // State 9: Update secure storage (dual-write)
          onProgress?.call(ChangePasswordStatus.savingStorage);
          final updatedRouter = router.copyWith(
            password: newPassword,
            useHttps: newAuthResult.actualUseHttps,
          );

          // Update in-memory state first so any follow-up actions use new credentials
          _routerService?.updateRouterInMemory(updatedRouter);
          authService.completePasswordTransition(
            newToken: newToken,
            newPassword: newPassword,
            ipAddress: router.ipAddress,
            useHttps: newAuthResult.actualUseHttps,
          );

          bool storageSaved = false;
          try {
            await _routerService?.persistRouterCredentials(updatedRouter);
            storageSaved = true;
          } catch (storageErr) {
            Logger.error('Failed to persist router credentials: $storageErr');
          }

          // State 10: Complete transition
          _notifyListeners();

          if (!storageSaved) {
            return const ChangePasswordResult.storageWarning(
              'Password changed on router, but saving to device secure storage failed.',
            );
          }

          return const ChangePasswordResult.success();
        } catch (e, stack) {
          Logger.exception('Unexpected error during password change', e, stack);
          authService.cancelPasswordTransition();
          return ChangePasswordResult.failed(
            'Unexpected error occurred: ${e.toString()}',
          );
        }
      },
    );
  }

  /// Retries persisting newly set router credentials to secure storage
  /// without re-invoking router password change RPC.
  Future<bool> retrySaveRouterPassword(model.Router router) async {
    try {
      await _routerService?.persistRouterCredentials(router);
      _notifyListeners();
      return true;
    } catch (e) {
      Logger.error('retrySaveRouterPassword failed: $e');
      return false;
    }
  }
}
