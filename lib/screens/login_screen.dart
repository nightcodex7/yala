// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:yet_another_luci_app/config/app_config.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/utils/gateway_utils.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';
import 'package:yet_another_luci_app/utils/router_address_formatter.dart';
import 'package:yet_another_luci_app/utils/url_parser.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';
import 'package:yet_another_luci_app/widgets/router_address_field.dart';
import 'package:yet_another_luci_app/widgets/router_discovery_sheet.dart';
import 'package:yet_another_luci_app/widgets/theme_router_logo.dart';
import 'package:yet_another_luci_app/widgets/luci_smooth_spinner.dart';
import 'package:yet_another_luci_app/screens/main_screen.dart';
import 'package:yet_another_luci_app/screens/manage_routers_screen.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/utils/os_platform_integration.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/widgets/biometric_gate_helper.dart';
import 'package:yet_another_luci_app/widgets/language_picker_dialog.dart';
import 'package:yet_another_luci_app/widgets/uhttpd_ubus_setup_dialog.dart';

class LoginScreen extends ConsumerStatefulWidget {
  final String? initialIp;
  final String? initialUsername;
  final String? initialPassword;
  final bool autoPromptBiometrics;

  const LoginScreen({
    super.key,
    this.initialIp,
    this.initialUsername,
    this.initialPassword,
    this.autoPromptBiometrics = false,
  });

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  final _formKey = GlobalKey<FormState>();
  final _ipController = TextEditingController();
  final _profileNameController = TextEditingController();
  final _usernameController = TextEditingController(text: 'root');
  final _passwordController = TextEditingController();
  final _confirmationController = TextEditingController();

  final _ipFocusNode = FocusNode();
  final _usernameFocusNode = FocusNode();
  final _passwordFocusNode = FocusNode();
  final _scrollController = ScrollController();

  String? _selectedProfileId;
  bool _isNewRouterMode = false;
  bool _isProfileNameExpanded = false;
  bool _useHttps = false;
  bool _isHttpsExpanded = false;
  bool _isProgrammaticIpUpdate = false;
  bool _savedPasswordLocked = false;
  bool _useManualPassword = false;
  bool _didRunAutoPrompt = false;
  bool _isProgrammaticPasswordUpdate = false;
  bool _iosUsesFaceId = false;

  bool _isConnecting = false;
  bool _passwordVisible = false;
  bool _detectingGatewayIp = false;
  bool _suppressFocusActivity = false;
  late AnimationController _logoAnimController;
  late AnimationController _progressAnimController;
  bool _isActivatingReviewerMode = false;

  bool _showAutoFillHint = false;
  bool _hasDismissedAutoFillHint = false;
  String? _autoFilledIp;
  Timer? _autoFillHintTimer;

  Future<void> _dismissAutoFillHint() async {
    _autoFillHintTimer?.cancel();
    _autoFillHintTimer = null;
    if (mounted) {
      setState(() {
        _showAutoFillHint = false;
        _hasDismissedAutoFillHint = true;
      });
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('hint_dismissed_login_autofill_ip', true);
    } catch (_) {
      // Guardrail: ignore storage failure
    }
  }

  Future<void> _detectGatewayIp({bool isOnInit = false}) async {
    if (_detectingGatewayIp) return;
    if (!isOnInit && mounted) {
      setState(() {
        _detectingGatewayIp = true;
      });
    }

    String? foundGateway;
    bool isMobileData = false;

    try {
      final detected = await GatewayUtils.detectNetworkInfo();
      foundGateway = detected.gatewayIp;
      isMobileData = detected.isCellularActive && detected.localIp == null;

      if (mounted) {
        final l10n = AppLocalizations.of(context);
        bool nextShowHint = _showAutoFillHint;
        if (isMobileData) {
          nextShowHint = false;
          if (!isOnInit) {
            context.showToastInfo(
              l10n?.loginMobileDataActive ?? 'Mobile Data Active',
              subtitle:
                  l10n?.loginMobileDataSubtitle ??
                  'Router IP prefill skipped on cellular connection.',
              showProgressBar: false,
            );
          }
        } else if (foundGateway != null) {
          final parsedGateway = RouterAddressFormatter.parseInitialAddress(
            foundGateway,
          );
          final cleanGateway = parsedGateway.cleanAddress;
          _autoFilledIp = cleanGateway;
          // When triggered manually (!isOnInit) or if field is empty, update the input field
          if (!isOnInit || _ipController.text.trim().isEmpty) {
            _setIpTextProgrammatically(cleanGateway);
            if (parsedGateway.explicitUseHttps != null || !isOnInit) {
              setState(() {
                _useHttps = parsedGateway.explicitUseHttps ?? false;
              });
            }
          }
          if (!_hasDismissedAutoFillHint) {
            nextShowHint = true;
            _autoFillHintTimer?.cancel();
            _autoFillHintTimer = null;
          } else {
            nextShowHint = false;
          }
          if (!isOnInit) {
            context.showToastSuccess(
              l10n?.loginGatewayDetected ?? 'Gateway IP Detected',
              subtitle: cleanGateway,
              showProgressBar: false,
            );
          }
        } else {
          nextShowHint = false;
          if (!isOnInit) {
            context.showToastInfo(
              l10n?.loginNoGateway ?? 'No Local Gateway Detected',
              subtitle:
                  l10n?.loginNoGatewaySubtitle ??
                  'Please check your Wi-Fi or Ethernet connection.',
              showProgressBar: false,
            );
          }
        }

        if (_showAutoFillHint != nextShowHint) {
          setState(() {
            _showAutoFillHint = nextShowHint;
          });
        }
      }
    } catch (_) {
      // Fail silently without clearing inputs
    } finally {
      if (mounted && !isOnInit) {
        setState(() {
          _detectingGatewayIp = false;
        });
      }
    }
  }

  void _onOtherFieldActivity() {
    final appState = ref.read(appStateProvider);
    if (appState.errorMessage != null || appState.lastAuthStatus != null) {
      appState.clearLoginError();
    }
    if (_showAutoFillHint && _autoFillHintTimer == null) {
      _startHintTimeout();
    }
  }

  void _clearActiveLoginError() {
    final appState = ref.read(appStateProvider);
    appState.clearLoginError();
    LuciToastManager.dismissAll();
  }

  void _onPasswordTextChanged() {
    if (_isProgrammaticPasswordUpdate) return;
    if (_savedPasswordLocked && _passwordController.text.isNotEmpty) {
      setState(() {
        _savedPasswordLocked = false;
        _useManualPassword = true;
      });
    }
  }

  void _setIpTextProgrammatically(String value) {
    _isProgrammaticIpUpdate = true;
    try {
      _ipController.text = value;
    } finally {
      _isProgrammaticIpUpdate = false;
    }
  }

  void _clearIpProgrammatically() {
    _isProgrammaticIpUpdate = true;
    try {
      _ipController.clear();
    } finally {
      _isProgrammaticIpUpdate = false;
    }
  }

  void _setPasswordTextProgrammatically(String value) {
    _isProgrammaticPasswordUpdate = true;
    try {
      _passwordController.text = value;
    } finally {
      _isProgrammaticPasswordUpdate = false;
    }
  }

  void _clearPasswordProgrammatically() {
    _isProgrammaticPasswordUpdate = true;
    try {
      _passwordController.clear();
    } finally {
      _isProgrammaticPasswordUpdate = false;
    }
  }

  void _startHintTimeout() {
    _autoFillHintTimer?.cancel();
    _autoFillHintTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) {
        _dismissAutoFillHint();
      }
    });
  }

  Future<void> _initializeLoginScreenState() async {
    final appState = ref.read(appStateProvider);
    if (!appState.isBiometricPreferencesHydrated) {
      try {
        await appState.initializationFuture;
      } catch (_) {
        // Proceed fail-closed with default checks below.
      }
      if (!mounted) return;
      _syncLockStateAfterHydration();
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final hintDismissed =
          prefs.getBool('hint_dismissed_login_autofill_ip') ?? false;

      if (!mounted) return;

      _hasDismissedAutoFillHint = hintDismissed;
      if (_autoFilledIp == null) {
        unawaited(_detectGatewayIp(isOnInit: true));
      }
    } catch (_) {
      // Guardrail: ignore storage failure
    }

    if (!mounted) return;
    await _syncOsSecurityAvailabilityOnLogin();
    if (!mounted) return;
    _maybeTriggerAutoBiometricPrompt();
  }

  Future<void> _syncOsSecurityAvailabilityOnLogin() async {
    if (!mounted) return;
    final appState = ref.read(appStateProvider);
    final service = appState.biometricAuthService;
    if (service == null) return;
    final availability = await service.checkAvailability();
    if (!mounted) return;
    final iosFaceId =
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        availability.availableBiometrics.contains(BiometricType.face) &&
        !availability.availableBiometrics.contains(BiometricType.fingerprint);
    if (_iosUsesFaceId != iosFaceId) {
      setState(() {
        _iosUsesFaceId = iosFaceId;
      });
    }
    final hasOsSecurity = availability.canAuthenticate(biometricOnly: false);
    if (appState.biometricPreferences.anyEnabled && !hasOsSecurity) {
      appState.setOsSecurityUnavailableForSession(true);
      _syncLockStateAfterHydration();
    } else if (appState.osSecurityUnavailableForSession && hasOsSecurity) {
      appState.setOsSecurityUnavailableForSession(false);
      _syncLockStateAfterHydration();
    }
  }

  model.Router? _resolveSelectedRouter(AppState appState) {
    final profileId = _selectedProfileId;
    if (profileId == null || profileId.isEmpty) return null;
    return appState.routers
        .where((r) => !RouterService.isMockRouter(r) && r.id == profileId)
        .firstOrNull;
  }

  String? _resolveCandidateSavedPassword(AppState appState) {
    if (_isNewRouterMode) return null;
    final selected = _resolveSelectedRouter(appState);
    if (selected != null && selected.password.isNotEmpty) {
      return selected.password;
    }
    if (widget.initialPassword != null && widget.initialPassword!.isNotEmpty) {
      return widget.initialPassword;
    }
    return null;
  }

  void _syncLockStateAfterHydration() {
    final appState = ref.read(appStateProvider);
    final prefs = appState.biometricPreferences;
    final candidatePassword = _resolveCandidateSavedPassword(appState);
    final hasSaved = candidatePassword != null && candidatePassword.isNotEmpty;
    final isSessionLocked = appState.isBiometricOrDeviceLockBlockedForSession;

    setState(() {
      if (isSessionLocked && hasSaved) {
        _useManualPassword = true;
        _savedPasswordLocked = false;
        _passwordVisible = false;
        _clearPasswordProgrammatically();
      } else if (!appState.isBiometricPreferencesHydrated ||
          prefs.protectsLoginScreenSavedCredentials) {
        _savedPasswordLocked = hasSaved && !_useManualPassword;
        if (!_useManualPassword) {
          _clearPasswordProgrammatically();
          _passwordVisible = false;
        }
      } else {
        _savedPasswordLocked = false;
        if (!_useManualPassword &&
            _passwordController.text.isEmpty &&
            hasSaved) {
          _setPasswordTextProgrammatically(candidatePassword);
        }
      }
    });
  }

  void _maybeTriggerAutoBiometricPrompt() {
    if (_didRunAutoPrompt || _isConnecting) return;
    final appState = ref.read(appStateProvider);
    final prefs = appState.biometricPreferences;
    if (!appState.isBiometricPreferencesHydrated) return;
    if (appState.isBiometricOrDeviceLockBlockedForSession) return;
    if (!widget.autoPromptBiometrics ||
        !prefs.requireForProfileLogin ||
        !prefs.autoPromptOnLaunch) {
      return;
    }
    if (_isNewRouterMode || _useManualPassword || _selectedProfileId == null) {
      return;
    }
    final candidatePassword = _resolveCandidateSavedPassword(appState);
    if (candidatePassword == null || candidatePassword.isEmpty) return;

    _didRunAutoPrompt = true;
    unawaited(_connect());
  }

  void _enterManualPasswordMode() {
    if (!mounted) return;
    setState(() {
      _useManualPassword = true;
      _savedPasswordLocked = false;
      _passwordVisible = false;
      _clearPasswordProgrammatically();
    });
    _passwordFocusNode.requestFocus();
  }

  void _enterBiometricLoginMode() {
    if (!mounted) return;
    final appState = ref.read(appStateProvider);
    if (appState.isBiometricOrDeviceLockBlockedForSession ||
        !appState.biometricPreferences.requireForProfileLogin ||
        _isNewRouterMode) {
      return;
    }
    final candidatePassword = _resolveCandidateSavedPassword(appState);
    if (candidatePassword == null || candidatePassword.isEmpty) return;

    _passwordFocusNode.unfocus();
    setState(() {
      _useManualPassword = false;
      _savedPasswordLocked = true;
      _passwordVisible = false;
      _clearPasswordProgrammatically();
    });
  }

  void _relockSavedPasswordIfProtected() {
    if (!mounted) return;
    final appState = ref.read(appStateProvider);
    if (BiometricGateHelper.isAuthenticating(appState)) return;
    appState.biometricAuthService?.clearScopedGrants();

    if (appState.isBiometricOrDeviceLockBlockedForSession) {
      if (!_useManualPassword || _savedPasswordLocked) {
        setState(() {
          _useManualPassword = true;
          _savedPasswordLocked = false;
          _passwordVisible = false;
          _clearPasswordProgrammatically();
        });
      }
      return;
    }

    final prefs = appState.biometricPreferences;
    final candidatePassword = _resolveCandidateSavedPassword(appState);
    final hasSaved = candidatePassword != null && candidatePassword.isNotEmpty;

    if (prefs.protectsLoginScreenSavedCredentials &&
        hasSaved &&
        !_useManualPassword) {
      setState(() {
        _passwordVisible = false;
        _savedPasswordLocked = true;
        _clearPasswordProgrammatically();
      });
    } else if (_passwordVisible && prefs.requireForRouterPasswords) {
      setState(() {
        _passwordVisible = false;
        if (!_useManualPassword && hasSaved) {
          _savedPasswordLocked = true;
          _clearPasswordProgrammatically();
        }
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _relockSavedPasswordIfProtected();
    } else if (state == AppLifecycleState.resumed) {
      unawaited(_syncOsSecurityAvailabilityOnLogin());
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    // 1. Pre-fill form fields synchronously from constructor arguments or selectedRouter BEFORE adding listeners
    final appState = ref.read(appStateProvider);
    final rawRouter = appState.selectedRouter;
    final isMock =
        RouterService.isMockRouter(rawRouter) || appState.reviewerModeEnabled;
    final currentRouter = isMock ? null : rawRouter;
    _selectedProfileId = currentRouter?.id;
    if (currentRouter?.name != null && currentRouter!.name!.isNotEmpty) {
      _profileNameController.text = currentRouter.name!;
    }
    final ip = widget.initialIp ?? currentRouter?.ipAddress;
    final user = widget.initialUsername ?? currentRouter?.username;
    final pass = widget.initialPassword ?? currentRouter?.password;

    final initialAddressParsed = (ip != null && ip.isNotEmpty)
        ? RouterAddressFormatter.parseInitialAddress(ip)
        : null;
    if (initialAddressParsed != null) {
      _setIpTextProgrammatically(initialAddressParsed.cleanAddress);
    }
    if (user != null && user.isNotEmpty) {
      _usernameController.text = user;
    } else {
      _usernameController.text = 'root';
    }

    // Resolve profile ID from allRouters if not already matched
    model.Router? matchedInitialRouter = currentRouter;
    if (_selectedProfileId == null && ip != null) {
      final cleanIp =
          (initialAddressParsed?.cleanAddress ??
                  RouterAddressFormatter.stripSchemeKeepPort(ip))
              .replaceAll('/', '')
              .trim();
      final allRouters = appState.routers;
      final match = allRouters
          .where(
            (r) =>
                !RouterService.isMockRouter(r) &&
                (r.ipAddress == ip || r.ipAddress == cleanIp),
          )
          .firstOrNull;
      if (match != null) {
        matchedInitialRouter = match;
        _selectedProfileId = match.id;
        if (_profileNameController.text.isEmpty && match.name != null) {
          _profileNameController.text = match.name!;
        }
      }
    }

    _useHttps =
        initialAddressParsed?.explicitUseHttps ??
        matchedInitialRouter?.useHttps ??
        false;

    _isNewRouterMode = _selectedProfileId == null;
    _isProfileNameExpanded = _isNewRouterMode;

    // Never populate saved/initial passwords before BiometricPreferences hydrate
    // or while login/password protection is active.
    final resolvedPass = !_isNewRouterMode
        ? (_resolveSelectedRouter(appState)?.password ?? pass)
        : pass;
    final hasSavedPass = resolvedPass != null && resolvedPass.isNotEmpty;
    final shouldMask =
        !appState.isBiometricPreferencesHydrated ||
        appState.biometricPreferences.protectsLoginScreenSavedCredentials;

    if (appState.isBiometricOrDeviceLockBlockedForSession &&
        !_isNewRouterMode &&
        hasSavedPass) {
      _useManualPassword = true;
      _savedPasswordLocked = false;
      _clearPasswordProgrammatically();
    } else if (shouldMask) {
      _savedPasswordLocked = !_isNewRouterMode && hasSavedPass;
      _clearPasswordProgrammatically();
    } else if (hasSavedPass) {
      _savedPasswordLocked = false;
      _setPasswordTextProgrammatically(resolvedPass);
    }

    // 2. Attach focus & controller listeners after initial controller text assignment
    _ipController.addListener(_onIpChanged);
    _ipFocusNode.addListener(() => _handleFieldFocus(_ipFocusNode));
    _usernameFocusNode.addListener(() => _handleFieldFocus(_usernameFocusNode));
    _passwordFocusNode.addListener(() => _handleFieldFocus(_passwordFocusNode));
    _usernameController.addListener(_onOtherFieldActivity);
    _passwordController.addListener(_onOtherFieldActivity);
    _passwordController.addListener(_onPasswordTextChanged);

    _logoAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    );
    _progressAnimController = AnimationController(
      vsync: this,
      duration: AppConfig.reviewerModeActivationDuration,
    );

    // 3. Defer secondary async checks post-frame to keep screen transition fluid
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _initializeLoginScreenState();
    });
  }

  void _applySelectedProfile(model.Router router) {
    if (RouterService.isMockRouter(router)) return;
    _clearActiveLoginError();
    final appState = ref.read(appStateProvider);
    final isSessionLocked = appState.isBiometricOrDeviceLockBlockedForSession;
    final shouldMask =
        !appState.isBiometricPreferencesHydrated ||
        appState.biometricPreferences.protectsLoginScreenSavedCredentials;

    setState(() {
      _isNewRouterMode = false;
      _isProfileNameExpanded = false;
      _isHttpsExpanded = false;
      _useManualPassword = isSessionLocked && router.password.isNotEmpty;
      _passwordVisible = false;
      _selectedProfileId = router.id;
      _useHttps = router.useHttps;
      _profileNameController.text = router.name ?? '';
      _setIpTextProgrammatically(
        RouterAddressFormatter.stripSchemeKeepPort(router.ipAddress),
      );
      _usernameController.text = router.username;
      if (isSessionLocked && router.password.isNotEmpty) {
        _savedPasswordLocked = false;
        _clearPasswordProgrammatically();
      } else if (shouldMask && router.password.isNotEmpty) {
        _savedPasswordLocked = true;
        _clearPasswordProgrammatically();
      } else {
        _savedPasswordLocked = false;
        _setPasswordTextProgrammatically(router.password);
      }
    });
    appState.routerService?.selectRouter(router.id);
  }

  void _onProfileChipSelected(model.Router router) {
    if (RouterService.isMockRouter(router) || _isConnecting) {
      return;
    }
    _clearActiveLoginError();
    if (!_isNewRouterMode && _selectedProfileId == router.id) {
      return;
    }

    _applySelectedProfile(router);
  }

  void _setupNewRouterProfile() {
    _clearActiveLoginError();
    setState(() {
      _isNewRouterMode = true;
      _isProfileNameExpanded = true;
      _isHttpsExpanded = false;
      _selectedProfileId = null;
      _savedPasswordLocked = false;
      _useManualPassword = false;
      _passwordVisible = false;
      _profileNameController.clear();
      _clearPasswordProgrammatically();
      _usernameController.text = 'root';
      if (_autoFilledIp != null && _autoFilledIp!.isNotEmpty) {
        final parsedAuto = RouterAddressFormatter.parseInitialAddress(
          _autoFilledIp!,
        );
        _useHttps = parsedAuto.explicitUseHttps ?? false;
        _setIpTextProgrammatically(parsedAuto.cleanAddress);
      } else {
        _useHttps = false;
        _clearIpProgrammatically();
      }
    });
    _detectGatewayIp();
  }

  Future<void> _openManageRouters() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => const ManageRoutersScreen(isFromLogin: true),
      ),
    );
    if (!mounted) return;
    final appState = ref.read(appStateProvider);
    if (appState.hasActiveSession) {
      _navigateToMainScreen(context);
      return;
    }
    await appState.loadRouters();
    if (!mounted) return;
    if (appState.hasActiveSession) {
      _navigateToMainScreen(context);
      return;
    }
    final activeRouter =
        appState.selectedRouter != null &&
            !RouterService.isMockRouter(appState.selectedRouter)
        ? appState.selectedRouter
        : appState.routers
              .where((r) => !RouterService.isMockRouter(r))
              .firstOrNull;
    if (activeRouter != null) {
      _applySelectedProfile(activeRouter);
    } else {
      _setupNewRouterProfile();
    }
  }

  void _onIpChanged() {
    if (_isProgrammaticIpUpdate || !mounted) return;

    bool? extractedHttps;
    _isProgrammaticIpUpdate = true;
    try {
      extractedHttps = RouterAddressField.syncControllerScheme(_ipController);
    } finally {
      _isProgrammaticIpUpdate = false;
    }
    if (extractedHttps != null &&
        (_useHttps != extractedHttps || extractedHttps)) {
      setState(() {
        _useHttps = extractedHttps!;
        if (extractedHttps) {
          _isHttpsExpanded = true;
        }
      });
    }

    final appState = ref.read(appStateProvider);
    if (appState.errorMessage != null || appState.lastAuthStatus != null) {
      appState.clearLoginError();
    }
    if (_isNewRouterMode) {
      return;
    }
    final input = _ipController.text.trim();
    final cleanInput = RouterAddressFormatter.stripSchemeKeepPort(
      input,
    ).replaceAll('/', '').trim();
    final matchingCandidates = appState.routers
        .where(
          (r) =>
              !RouterService.isMockRouter(r) &&
              (r.ipAddress == input || r.ipAddress == cleanInput),
        )
        .toList();
    final matchingRouter =
        matchingCandidates
            .where((r) => r.id == _selectedProfileId || r.useHttps == _useHttps)
            .firstOrNull ??
        (matchingCandidates.length == 1 ? matchingCandidates.single : null);
    if (matchingRouter != null) {
      final allowIpProfileAutoSelect =
          _selectedProfileId == matchingRouter.id ||
          !appState.biometricPreferences.requireForProfileSwitch;
      if (allowIpProfileAutoSelect && _selectedProfileId != matchingRouter.id) {
        final isSessionLocked =
            appState.isBiometricOrDeviceLockBlockedForSession;
        final shouldMask =
            !appState.isBiometricPreferencesHydrated ||
            appState.biometricPreferences.protectsLoginScreenSavedCredentials;
        setState(() {
          _selectedProfileId = matchingRouter.id;
          if (extractedHttps == null) {
            _useHttps = matchingRouter.useHttps;
            _isHttpsExpanded = false;
          }
          _profileNameController.text = matchingRouter.name ?? '';
          _isProfileNameExpanded = false;
          _useManualPassword =
              isSessionLocked && matchingRouter.password.isNotEmpty;
          _passwordVisible = false;
          if (isSessionLocked && matchingRouter.password.isNotEmpty) {
            _savedPasswordLocked = false;
            _clearPasswordProgrammatically();
          } else if (shouldMask && matchingRouter.password.isNotEmpty) {
            _savedPasswordLocked = true;
            _clearPasswordProgrammatically();
          } else {
            _savedPasswordLocked = false;
            _setPasswordTextProgrammatically(matchingRouter.password);
          }
        });
      } else if (!allowIpProfileAutoSelect && _selectedProfileId != null) {
        setState(() {
          _selectedProfileId = null;
          _savedPasswordLocked = false;
          _useManualPassword = false;
          _passwordVisible = false;
          _clearPasswordProgrammatically();
        });
      }
    } else if (_selectedProfileId != null) {
      setState(() {
        _selectedProfileId = null;
        _savedPasswordLocked = false;
        _useManualPassword = false;
        _passwordVisible = false;
        _clearPasswordProgrammatically();
      });
    }
  }

  void _navigateToMainScreen(BuildContext context) {
    if (!mounted) return;
    final appState = ref.read(appStateProvider);
    if (!appState.hasActiveSession) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (context) => const MainScreen()),
      (route) => false,
    );
  }

  void _startReviewerModeActivation() {
    setState(() {
      _isActivatingReviewerMode = true;
    });

    // Start progress animation
    _progressAnimController.forward();

    // Start a timer to check if the user has held for 5 seconds
    Future.delayed(AppConfig.reviewerModeActivationDuration, () {
      if (_isActivatingReviewerMode && mounted) {
        _showReviewerModeDialog();
      }
    });
  }

  void _cancelReviewerModeActivation() {
    setState(() {
      _isActivatingReviewerMode = false;
    });
    // Reset progress animation
    _progressAnimController.reset();
  }

  void _showReviewerModeDialog() {
    final l10n = AppLocalizations.of(context);
    _confirmationController.clear();
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          actionsOverflowButtonSpacing: 8,
          actionsOverflowDirection: VerticalDirection.down,
          title: Text(
            l10n?.loginActivateReviewerTitle ?? 'Activate Reviewer Mode?',
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n?.loginActivateReviewerContent ??
                      'This will enable reviewer mode which bypasses authentication '
                          'and provides mock data for app demonstration purposes.',
                ),
                const SizedBox(height: 16),
                Text(
                  l10n?.loginActivateReviewerConfirm ??
                      'To confirm, type "REVIEWER" below:',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _confirmationController,
                  textCapitalization: TextCapitalization.characters,
                  inputFormatters: [
                    TextInputFormatter.withFunction(
                      (oldValue, newValue) => TextEditingValue(
                        text: newValue.text.toUpperCase(),
                        selection: newValue.selection,
                      ),
                    ),
                  ],
                  decoration: InputDecoration(
                    hintText:
                        l10n?.loginActivateReviewerHint ?? 'Type REVIEWER',
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (_) => setDialogState(() {}),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n?.actionCancel ?? 'Cancel'),
            ),
            FilledButton(
              onPressed:
                  _confirmationController.text.trim().toUpperCase() ==
                      'REVIEWER'
                  ? () {
                      Navigator.of(context).pop();
                      _activateReviewerMode();
                    }
                  : null,
              child: Text(l10n?.loginActivateBtn ?? 'Activate'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _activateReviewerMode() async {
    final appState = ref.read(appStateProvider);
    await appState.setReviewerMode(true);

    if (mounted) {
      _navigateToMainScreen(context);
    }
  }

  void _handleFieldFocus(FocusNode focusNode) {
    if (focusNode.hasFocus) {
      if (!_suppressFocusActivity) {
        _onOtherFieldActivity();
      }
      final targetContext = focusNode.context;
      if (targetContext == null) return;
      Future.delayed(const Duration(milliseconds: 180), () {
        if (!mounted || !targetContext.mounted) return;
        Scrollable.ensureVisible(
          targetContext,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOutCubic,
          alignment: 0.5,
        );
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _autoFillHintTimer?.cancel();
    _usernameController.removeListener(_onOtherFieldActivity);
    _passwordController.removeListener(_onOtherFieldActivity);
    _passwordController.removeListener(_onPasswordTextChanged);
    _ipController.removeListener(_onIpChanged);
    _passwordVisible = false;
    _clearPasswordProgrammatically();
    _ipController.dispose();
    _profileNameController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _confirmationController.dispose();
    _ipFocusNode.dispose();
    _usernameFocusNode.dispose();
    _passwordFocusNode.dispose();
    _scrollController.dispose();
    _logoAnimController.dispose();
    _progressAnimController.dispose();
    super.dispose();
  }

  Future<void> _openRouterDiscovery() async {
    final selected = await RouterDiscoverySheet.show(context);
    if (selected == null || !mounted) return;
    _autoFillHintTimer?.cancel();
    _autoFillHintTimer = null;
    setState(() {
      if (_showAutoFillHint) {
        _showAutoFillHint = false;
      }
      _useHttps = selected.useHttps;
      _isHttpsExpanded = selected.useHttps;
    });
    _setIpTextProgrammatically(
      RouterAddressFormatter.stripSchemeKeepPort(selected.formattedAddress),
    );
    _clearActiveLoginError();
    if (_passwordController.text.isEmpty) {
      _passwordFocusNode.requestFocus();
    }
  }

  Future<void> _connect() async {
    if (_formKey.currentState!.validate()) {
      final rawInput = _ipController.text.trim();
      final preflightEndpoint = RouterAddressFormatter.resolveEndpoint(
        rawInput,
        useHttps: _useHttps,
      );
      if (!preflightEndpoint.isValid) {
        ref
            .read(appStateProvider)
            .setError(preflightEndpoint.error ?? 'Invalid address format');
        return;
      }

      final access =
          await LocalNetworkPermissionService.ensureForegroundAccessForTarget(
            host: preflightEndpoint.host,
            context: context,
            allowPrompt: true,
          );
      if (!mounted) return;
      if (!access.isAllowed) {
        final l10nBlocked = AppLocalizations.of(context);
        if (access.permissionOutcome.isBridgeError) {
          context.showToastError(
            l10nBlocked?.loginConnectionFailed ?? 'Connection Blocked',
            subtitle:
                'Could not verify Android Local Network permission state. Please retry.',
          );
        }
        return;
      }

      final appState = ref.read(appStateProvider);
      if (!appState.isBiometricPreferencesHydrated) {
        try {
          await appState.initializationFuture;
        } catch (_) {
          // Proceed fail-closed below.
        }
        if (!mounted) return;
      }

      final prefs = appState.biometricPreferences;
      final selectedRouter = _resolveSelectedRouter(appState);
      final savedPassword = _resolveCandidateSavedPassword(appState);
      final bool usingSavedLockedPassword =
          _passwordController.text.isEmpty &&
          _savedPasswordLocked &&
          !_useManualPassword &&
          savedPassword != null &&
          savedPassword.isNotEmpty;
      final bool usingSavedRevealedPassword =
          !usingSavedLockedPassword &&
          !_useManualPassword &&
          selectedRouter != null &&
          selectedRouter.password.isNotEmpty &&
          _passwordController.text == selectedRouter.password;

      final l10n = AppLocalizations.of(context);
      if ((usingSavedLockedPassword || usingSavedRevealedPassword) &&
          prefs.requireForProfileLogin) {
        if (appState.isBiometricOrDeviceLockBlockedForSession) {
          _enterManualPasswordMode();
          return;
        }
        final gate = await BiometricGateHelper.verify(
          context,
          appState: appState,
          localizedReason:
              l10n?.biometricPromptReasonLogin ??
              'Authenticate to log into saved router profile',
          allowManualPasswordFallback: true,
          trackProfileLoginAttempts: true,
          scopedRouterId: selectedRouter?.id ?? _selectedProfileId,
          scopedOperation: BiometricScopedOperation.profileLogin,
        );
        if (!mounted) return;
        if (gate.isManualFallback) {
          _enterManualPasswordMode();
          return;
        }
        if (gate.wasWiped) {
          _setupNewRouterProfile();
          return;
        }
        if (!gate.isVerified) {
          return;
        }
      }

      if (mounted) {
        setState(() {
          _isConnecting = true;
        });
      }
      final input = _ipController.text.trim();
      final user = _usernameController.text.trim();
      final pass = usingSavedLockedPassword
          ? savedPassword
          : _passwordController.text;

      // Resolve host, port, and explicit HTTPS toggle state
      final endpoint = RouterAddressFormatter.resolveEndpoint(
        input,
        useHttps: _useHttps,
      );

      if (!endpoint.isValid) {
        appState.setError(endpoint.error ?? 'Invalid address format');
        if (mounted) {
          setState(() {
            _isConnecting = false;
          });
        }
        return;
      }

      if (!mounted) return;
      FocusScope.of(context).unfocus();

      const actionKey = 'login_connecting';
      context.showToastLoading(
        l10n?.loginConnecting ?? 'Connecting',
        subtitle:
            l10n?.loginConnectingSubtitle(endpoint.displayUrl) ??
            'Attempting connection to ${endpoint.displayUrl}...',
        actionKey: actionKey,
      );

      try {
        final customName = _profileNameController.text.trim().isEmpty
            ? null
            : _profileNameController.text.trim();
        final success = await appState.login(
          endpoint.hostWithPort,
          user,
          pass,
          endpoint.useHttps,
          fromRouter: false,
          routerName: customName,
          existingRouterId: !_isNewRouterMode ? _selectedProfileId : null,
          createNewProfile: _isNewRouterMode,
          context: mounted ? context : null,
        );

        if (success && mounted) {
          LuciToastManager.dismissAllLoading();
          if (!usingSavedLockedPassword) {
            TextInput.finishAutofillContext(shouldSave: true);
          }
          _navigateToMainScreen(context);
        } else if (mounted) {
          LuciToastManager.dismissAllLoading();
          if (appState.lastAuthStatus == AuthStatus.missingUbusEndpoint) {
            await _showUhttpdModUbusSetupDialog(
              appState: appState,
              ipAddress: endpoint.hostWithPort,
              username: user,
              password: pass,
              useHttps:
                  appState.lastAuthResult?.actualUseHttps ?? endpoint.useHttps,
              routerName: customName,
            );
            return;
          }
          final errorMsg =
              appState.errorMessage ??
              'Connection failed to ${endpoint.displayUrl}. Please check host reachability, username, and password.';
          context.showToastError(
            l10n?.loginConnectionFailed ?? 'Connection Failed',
            subtitle: errorMsg,
          );
        }
      } catch (err) {
        if (mounted) {
          LuciToastManager.dismissAllLoading();
          context.showToastError(
            l10n?.loginConnectionError ?? 'Connection Error',
            subtitle: LuciToastManager.parseErrorReason(err),
          );
        }
      } finally {
        if (mounted) {
          setState(() {
            _isConnecting = false;
          });
        }
        // Guarantee loading toast cleanup even if context was unmounted during route push
        LuciToastManager.dismissAllLoading();
      }
    }
  }

  Future<void> _showUhttpdModUbusSetupDialog({
    required AppState appState,
    required String ipAddress,
    required String username,
    required String password,
    required bool useHttps,
    String? routerName,
  }) async {
    await UhttpdModUbusSetupDialog.show(
      context,
      appState: appState,
      ipAddress: ipAddress,
      username: username,
      password: password,
      useHttps: useHttps,
      routerName: routerName,
      onConnected: () {
        if (!mounted) return;
        TextInput.finishAutofillContext(shouldSave: true);
        _navigateToMainScreen(context);
      },
    );
  }

  bool _canOfferSwitchToHttp(AuthResult? lastAuthResult) {
    if (!_useHttps) return false;
    final status = lastAuthResult?.status;
    final bool isHttpsFailure =
        status == AuthStatus.tlsError ||
        (status == AuthStatus.unreachable &&
            lastAuthResult?.failureCause != AuthFailureCause.httpsRequired &&
            lastAuthResult?.failureCause != AuthFailureCause.unsafeRedirect);
    if (!isHttpsFailure) return false;

    final endpoint = RouterAddressFormatter.resolveEndpoint(
      _ipController.text.trim(),
      useHttps: true,
    );
    return endpoint.isValid &&
        HttpClientManager.isLocalOrPrivateHost(endpoint.host);
  }

  Future<void> _promptSwitchToHttp(
    AppState appState,
    AppLocalizations? l10n,
  ) async {
    final endpoint = RouterAddressFormatter.resolveEndpoint(
      _ipController.text.trim(),
      useHttps: true,
    );
    if (!endpoint.isValid ||
        !HttpClientManager.isLocalOrPrivateHost(endpoint.host)) {
      return;
    }

    FocusScope.of(context).unfocus();
    _suppressFocusActivity = true;
    final bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) {
          final dialogL10n = AppLocalizations.of(dialogContext) ?? l10n;
          return AlertDialog(
            key: const ValueKey('switch_to_http_confirm_dialog'),
            icon: Icon(
              Icons.warning_amber_rounded,
              color: Theme.of(dialogContext).colorScheme.error,
            ),
            title: Text(
              dialogL10n?.loginSwitchToHttpDialogTitle ?? 'Switch to HTTP?',
            ),
            content: Text(
              dialogL10n?.loginSwitchToHttpDialogMessage ??
                  'Switching to HTTP sends your router username and password unencrypted over the network. Only continue on a trusted local network.',
            ),
            actions: [
              TextButton(
                key: const ValueKey('switch_to_http_cancel_btn'),
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(dialogL10n?.actionCancel ?? 'Cancel'),
              ),
              FilledButton(
                key: const ValueKey('switch_to_http_confirm_btn'),
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(
                  dialogL10n?.loginSwitchToHttpBtn ?? 'Switch to HTTP',
                ),
              ),
            ],
          );
        },
      );
    } finally {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _suppressFocusActivity = false;
      });
    }

    if (confirmed == true && mounted) {
      setState(() {
        _useHttps = false;
        _isHttpsExpanded = true;
      });
      appState.clearLoginError();
    }
  }

  Future<void> _openUhttpdSetupFromErrorBanner(AppState appState) async {
    final endpoint = RouterAddressFormatter.resolveEndpoint(
      _ipController.text.trim(),
      useHttps: _useHttps,
    );
    if (!endpoint.isValid) {
      final errL10n = AppLocalizations.of(context);
      context.showToastError(
        errL10n?.loginInvalidAddressTitle ?? 'Invalid Router Address',
        subtitle:
            endpoint.error ??
            errL10n?.loginInvalidAddressSubtitle ??
            'Enter a valid router IP or hostname.',
      );
      return;
    }
    final savedPassword = _resolveCandidateSavedPassword(appState);
    final bool usingSavedLocked =
        _passwordController.text.isEmpty &&
        _savedPasswordLocked &&
        !_useManualPassword &&
        savedPassword != null &&
        savedPassword.isNotEmpty;
    if (usingSavedLocked &&
        appState.biometricPreferences.requireForProfileLogin) {
      if (appState.isBiometricOrDeviceLockBlockedForSession) {
        _enterManualPasswordMode();
        return;
      }
      final l10n = AppLocalizations.of(context);
      final gate = await BiometricGateHelper.verify(
        context,
        appState: appState,
        localizedReason:
            l10n?.biometricPromptReasonLogin ??
            'Authenticate to log into saved router profile',
        allowManualPasswordFallback: true,
        trackProfileLoginAttempts: true,
        scopedRouterId: _selectedProfileId,
        scopedOperation: BiometricScopedOperation.profileLogin,
      );
      if (!mounted) return;
      if (gate.isManualFallback) {
        _enterManualPasswordMode();
        return;
      }
      if (gate.wasWiped) {
        _setupNewRouterProfile();
        return;
      }
      if (!gate.isVerified) return;
    }
    final effectivePassword = usingSavedLocked
        ? savedPassword
        : _passwordController.text;
    final customName = _profileNameController.text.trim().isEmpty
        ? null
        : _profileNameController.text.trim();
    unawaited(
      _showUhttpdModUbusSetupDialog(
        appState: appState,
        ipAddress: endpoint.hostWithPort,
        username: _usernameController.text.trim(),
        password: effectivePassword,
        useHttps: appState.lastAuthResult?.actualUseHttps ?? endpoint.useHttps,
        routerName: customName,
      ),
    );
  }

  Future<void> _togglePasswordVisibility() async {
    final appState = ref.read(appStateProvider);
    final prefs = appState.biometricPreferences;
    final l10n = AppLocalizations.of(context);
    final savedPassword = _resolveCandidateSavedPassword(appState);
    final hasSavedPassword =
        !_isNewRouterMode && savedPassword != null && savedPassword.isNotEmpty;

    if (!_passwordVisible) {
      if (prefs.requireForRouterPasswords &&
          hasSavedPassword &&
          !_useManualPassword &&
          (_savedPasswordLocked || _passwordController.text == savedPassword)) {
        final gate = await BiometricGateHelper.verify(
          context,
          appState: appState,
          localizedReason:
              l10n?.biometricPromptReasonRouterPassword ??
              'Authenticate to reveal saved router password',
          allowManualPasswordFallback: true,
        );
        if (!mounted) return;
        if (gate.isManualFallback) {
          _enterManualPasswordMode();
          return;
        }
        if (gate.wasWiped) {
          _setupNewRouterProfile();
          return;
        }
        if (!gate.isVerified) {
          return;
        }
        setState(() {
          _savedPasswordLocked = false;
          _setPasswordTextProgrammatically(savedPassword);
          _passwordVisible = true;
        });
        return;
      }

      setState(() => _passwordVisible = true);
    } else {
      setState(() {
        _passwordVisible = false;
        if (prefs.protectsLoginScreenSavedCredentials &&
            hasSavedPassword &&
            !_useManualPassword &&
            _passwordController.text == savedPassword) {
          _savedPasswordLocked = true;
          _clearPasswordProgrammatically();
        }
      });
    }
  }

  Future<void> _openGitHubIssues() async {
    const url = AppConfig.githubIssuesUrl;
    final success = await launchUrlString(
      url,
      mode: LaunchMode.externalApplication,
    );
    if (!success && mounted) {
      final l10n = AppLocalizations.of(context);
      context.showToastError(
        l10n?.loginGithubError ?? 'GitHub Error',
        subtitle:
            l10n?.loginGithubErrorSubtitle ??
            'Could not open GitHub issues link.',
      );
    }
  }

  void _showHelpBottomSheet(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.help_outline_rounded, color: colorScheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      l10n?.loginHelpTitle ?? 'Login Troubleshooting Guide',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _buildHelpItem(
                context,
                icon: Icons.wifi_find_rounded,
                title:
                    l10n?.loginHelpStep1Title ??
                    'Connect to Router Wi-Fi / Network',
                description:
                    l10n?.loginHelpStep1Desc ??
                    'Ensure your device is directly connected to your router\'s Wi-Fi network or local subnet.',
              ),
              const SizedBox(height: 12),
              _buildHelpItem(
                context,
                icon: Icons.lan_rounded,
                title: l10n?.loginHelpStep2Title ?? 'Verify Gateway IP Address',
                description:
                    l10n?.loginHelpStep2Desc ??
                    'Most OpenWrt routers use 192.168.1.1 or 192.168.0.1. Check your network settings if custom subnets are used.',
              ),
              const SizedBox(height: 12),
              _buildHelpItem(
                context,
                icon: Icons.lock_person_rounded,
                title: l10n?.loginHelpStep3Title ?? 'LuCI Admin Credentials',
                description:
                    l10n?.loginHelpStep3Desc ??
                    'Use the same username (default: root) and password as your standard LuCI browser web interface.',
              ),
              const SizedBox(height: 12),
              _buildHelpItem(
                context,
                icon: Icons.https_rounded,
                title:
                    l10n?.loginHelpStep4Title ??
                    'Self-Signed SSL / HTTPS Settings',
                description:
                    l10n?.loginHelpStep4Desc ??
                    'If your router uses HTTPS with self-signed SSL certificates, open Advanced Options and toggle "Use HTTPS".',
              ),
              const SizedBox(height: 12),
              _buildHelpItem(
                context,
                icon: Icons.extension_rounded,
                title: 'OpenWrt 19.07 & Missing /ubus Package',
                description:
                    'OpenWrt 19.07 and minimal builds require uhttpd-mod-ubus (plus rpcd-mod-luci). When detected during login, YALA offers a one-click SSH installer — or run: opkg update && opkg install uhttpd-mod-ubus && /etc/init.d/uhttpd restart',
              ),
              const SizedBox(height: 20),
              LayoutBuilder(
                builder: (context, constraints) {
                  final textScale = MediaQuery.textScalerOf(context).scale(1);
                  final shouldStack =
                      constraints.maxWidth < 320 || textScale > 1.15;
                  if (shouldStack) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () {
                            Navigator.pop(ctx);
                            _openGitHubIssues();
                          },
                          icon: const Icon(Icons.bug_report_rounded, size: 18),
                          label: Text(
                            l10n?.loginHelpGithubIssues ?? 'GitHub Issues',
                          ),
                        ),
                        const SizedBox(height: 8),
                        FilledButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: Text(l10n?.loginHelpGotIt ?? 'Got It'),
                        ),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Navigator.pop(ctx);
                            _openGitHubIssues();
                          },
                          icon: const Icon(Icons.bug_report_rounded, size: 18),
                          label: Text(
                            l10n?.loginHelpGithubIssues ?? 'GitHub Issues',
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: Text(l10n?.loginHelpGotIt ?? 'Got It'),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHelpItem(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String description,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: colorScheme.primaryContainer.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, size: 20, color: colorScheme.primary),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                description,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<bool?> _showExitConfirmationDialog(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        actionsOverflowButtonSpacing: 8,
        actionsOverflowDirection: VerticalDirection.down,
        icon: Icon(
          Icons.exit_to_app_rounded,
          color: colorScheme.primary,
          size: 28,
        ),
        title: Text(
          l10n?.exitDialogTitle ?? 'Exit Yala?',
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        content: SingleChildScrollView(
          child: Text(
            l10n?.exitDialogMessage ??
                'Are you sure you want to exit the application?',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n?.actionCancel ?? 'Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n?.actionExit ?? 'Exit'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(appStateProvider.select((s) => s.hasActiveSession), (
      previous,
      next,
    ) {
      if (next && mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _navigateToMainScreen(context);
          }
        });
      }
    });

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final tokens = theme.extension<LuciAppearanceTokens>();
    final isAmoled = tokens?.isAmoled ?? false;
    final scaffoldBg = theme.scaffoldBackgroundColor;

    final meshColor = isDark
        ? Colors.white.withValues(alpha: 0.05)
        : Colors.black.withValues(alpha: 0.04);

    final overlayStyle = LuciTheme.overlayStyleForBackground(
      topBackground: scaffoldBg,
      bottomBackground: scaffoldBg,
    );

    final meshLayer = RepaintBoundary(
      child: CustomPaint(
        painter: _NetworkTopologyMeshPainter(meshColor: meshColor),
      ),
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) async {
          if (didPop) return;
          final shouldExit = await _showExitConfirmationDialog(context);
          if (shouldExit == true && context.mounted) {
            await OsPlatformIntegration.exitApp(context: context);
          }
        },
        child: Scaffold(
          backgroundColor: scaffoldBg,
          body: GestureDetector(
            onTap: () => FocusScope.of(context).unfocus(),
            behavior: HitTestBehavior.translucent,
            child: Stack(
              children: [
                // Bounded inside SafeArea on AMOLED so top/bottom inset bars remain #000000
                Positioned.fill(
                  child: isAmoled ? SafeArea(child: meshLayer) : meshLayer,
                ),

                SafeArea(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final isWide =
                          constraints.maxWidth >= 768 &&
                          constraints.maxHeight >= 480;

                      return SingleChildScrollView(
                        controller: _scrollController,
                        physics: const AlwaysScrollableScrollPhysics(),
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: EdgeInsets.symmetric(
                          horizontal: isWide ? 32 : 20,
                          vertical: 18,
                        ),
                        child: Align(
                          alignment: isWide
                              ? Alignment.center
                              : Alignment.topCenter,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: (constraints.maxHeight - 36).clamp(
                                0.0,
                                double.infinity,
                              ),
                              maxWidth: isWide ? 920 : 460,
                            ),
                            child: Column(
                              children: [
                                // Integrated top-right language selector (part of the screen content, not floating)
                                const Align(
                                  alignment: AlignmentDirectional.topEnd,
                                  child: LanguageSelectorBadge(),
                                ),
                                const SizedBox(height: 8),
                                isWide
                                    ? Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.center,
                                        children: [
                                          // Left Pane: Hero Brand & Footers
                                          Expanded(
                                            flex: 5,
                                            child: Column(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.center,
                                              children: [
                                                _buildHeaderLockup(
                                                  context,
                                                  isWide: true,
                                                ),
                                                const SizedBox(height: 20),
                                                _buildFooterLinks(context),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 32),
                                          // Right Pane: Router Endpoint Console Form
                                          Expanded(
                                            flex: 6,
                                            child: Center(
                                              child: _buildFormCard(context),
                                            ),
                                          ),
                                        ],
                                      )
                                    : Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.center,
                                        children: [
                                          _buildHeaderLockup(context),
                                          const SizedBox(height: 18),
                                          _buildFormCard(context),
                                          const SizedBox(height: 20),
                                          _buildFooterLinks(context),
                                        ],
                                      ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderLockup(BuildContext context, {bool isWide = false}) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final primaryColor = colorScheme.primary;
    final l10n = AppLocalizations.of(context);

    return GestureDetector(
      onLongPress: _startReviewerModeActivation,
      onLongPressUp: _cancelReviewerModeActivation,
      child: Column(
        children: [
          Container(
            padding: EdgeInsets.all(isWide ? 20 : 16),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainer,
              borderRadius: BorderRadius.circular(24),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: ThemeRouterLogo(
              width: isWide ? 80 : 68,
              height: isWide ? 80 : 68,
              showShadow: false,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            l10n?.appTitle ?? 'Yet Another LuCI App',
            style:
                (isWide
                        ? theme.textTheme.headlineLarge
                        : theme.textTheme.headlineMedium)
                    ?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: colorScheme.onSurface,
                      letterSpacing: 0.3,
                    ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 4),
          Text(
            l10n?.appDescription ?? 'OpenWrt Router Console',
            style: theme.textTheme.titleSmall?.copyWith(
              color: colorScheme.onSurfaceVariant.withValues(alpha: 0.85),
              fontWeight: FontWeight.w600,
            ),
            textAlign: TextAlign.center,
          ),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: _isActivatingReviewerMode
                ? Padding(
                    key: const ValueKey('progress'),
                    padding: const EdgeInsets.only(top: 14),
                    child: AnimatedBuilder(
                      animation: _progressAnimController,
                      builder: (context, child) {
                        return Column(
                          children: [
                            Text(
                              l10n?.loginHoldForReviewer ??
                                  'Hold to activate reviewer mode...',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: primaryColor,
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Container(
                              width: 240,
                              height: 5,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(10),
                                color: colorScheme.surfaceContainerHighest,
                                border: Border.all(
                                  color: colorScheme.outlineVariant.withValues(
                                    alpha: 0.4,
                                  ),
                                  width: 0.5,
                                ),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: LinearProgressIndicator(
                                  value: _progressAnimController.value,
                                  backgroundColor: Colors.transparent,
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                    primaryColor,
                                  ),
                                  minHeight: 5,
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  )
                : const SizedBox(key: ValueKey('empty'), height: 0),
          ),
        ],
      ),
    );
  }

  Color _resolvedLoginFieldOutline(ThemeData theme) {
    final tokens = theme.extension<LuciAppearanceTokens>();
    if (tokens != null && tokens.isEnhancedPath) {
      return tokens.controlOutline;
    }
    return LuciTheme.withVerifiedControlOutlines(theme).colorScheme.outline;
  }

  Widget _buildFormCard(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final primaryColor = colorScheme.primary;
    final fieldOutlineColor = _resolvedLoginFieldOutline(theme);
    final l10n = AppLocalizations.of(context);

    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.6),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.all(18.0),
      child: AutofillGroup(
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              // Router Profiles Selector
              _buildRouterProfilesSelector(context),

              // Network Target Endpoint Banner
              Row(
                children: [
                  Icon(Icons.lan_outlined, size: 15, color: primaryColor),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      l10n?.loginTargetEndpoint ?? 'TARGET ROUTER ENDPOINT',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.6,
                        color: colorScheme.onSurfaceVariant.withValues(
                          alpha: 0.8,
                        ),
                      ),
                      maxLines: 2,
                      softWrap: true,
                    ),
                  ),
                  const SizedBox(width: 8),
                  InkWell(
                    key: const ValueKey('login_find_routers_btn'),
                    onTap: _openRouterDiscovery,
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.wifi_find_rounded,
                            size: 14,
                            color: primaryColor,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            l10n?.loginFindRouters ?? 'Find Routers',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: primaryColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Profile Name Section (Collapsible)
              AnimatedCrossFade(
                firstChild: InkWell(
                  key: const ValueKey('login_profile_name_toggle'),
                  onTap: () {
                    setState(() {
                      _isProfileNameExpanded = true;
                    });
                  },
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      vertical: 8,
                      horizontal: 12,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.surfaceContainerHighest.withValues(
                        alpha: 0.25,
                      ),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: colorScheme.outlineVariant.withValues(
                          alpha: 0.35,
                        ),
                        width: 1,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.label_outline_rounded,
                          size: 16,
                          color: primaryColor,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text:
                                      l10n?.loginProfileNameOptional ??
                                      'Profile Name (Optional)',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                                if (_profileNameController.text
                                    .trim()
                                    .isNotEmpty) ...[
                                  TextSpan(
                                    text:
                                        ' • ${_profileNameController.text.trim()}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                      color: primaryColor,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 18,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
                secondChild: Padding(
                  padding: const EdgeInsets.only(top: 8.0, bottom: 2.0),
                  child: ExcludeFocus(
                    excluding: !_isProfileNameExpanded,
                    child: TextFormField(
                      key: const ValueKey('login_profile_name_field'),
                      controller: _profileNameController,
                      style: TextStyle(color: colorScheme.onSurface),
                      textInputAction: TextInputAction.next,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        label: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            l10n?.loginProfileNameOptional ??
                                'Profile Name (Optional)',
                          ),
                        ),
                        hintText:
                            l10n?.loginProfileNameHint ??
                            'e.g. Home Lab, Living Room, Travel Router',
                        filled: true,
                        fillColor: colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.35),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: fieldOutlineColor),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: fieldOutlineColor),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(
                            color: primaryColor,
                            width: 1.5,
                          ),
                        ),
                        prefixIcon: Icon(
                          Icons.label_outline_rounded,
                          color: primaryColor,
                        ),
                        suffixIcon: IconButton(
                          key: const ValueKey(
                            'login_profile_name_collapse_btn',
                          ),
                          icon: Icon(
                            Icons.keyboard_arrow_up_rounded,
                            color: colorScheme.onSurfaceVariant,
                          ),
                          tooltip:
                              l10n?.loginProfileNameOptional ??
                              'Profile Name (Optional)',
                          onPressed: () {
                            setState(() {
                              _isProfileNameExpanded = false;
                            });
                          },
                        ),
                        helperText:
                            l10n?.loginProfileNameHelper ??
                            'A custom nickname to identify this router',
                        helperMaxLines: 3,
                        errorMaxLines: 2,
                      ),
                    ),
                  ),
                ),
                crossFadeState: _isProfileNameExpanded
                    ? CrossFadeState.showSecond
                    : CrossFadeState.showFirst,
                duration: const Duration(milliseconds: 200),
              ),
              const SizedBox(height: 16),

              // Router Address Field + Collapsible Attached HTTPS Toggle
              RouterAddressField(
                fieldKey: const ValueKey('login_ip_field'),
                toggleRowKey: const ValueKey('login_https_toggle_row'),
                expandToggleKey: const ValueKey('login_https_expand_toggle'),
                collapseToggleKey: const ValueKey('login_https_collapse_btn'),
                toggleKey: const ValueKey('login_https_toggle'),
                controller: _ipController,
                focusNode: _ipFocusNode,
                useHttps: _useHttps,
                isExpanded: _isHttpsExpanded,
                onExpandedChanged: (expanded) {
                  setState(() {
                    _isHttpsExpanded = expanded;
                  });
                },
                enabled: !_isConnecting,
                fitLabelToWidth: true,
                tooltipMessage:
                    l10n?.loginRouterAddressTooltip ??
                    'Enter the IP address, hostname, or full URL of your router',
                labelText: l10n?.routerAddressLabel ?? 'Router Address',
                helperText:
                    l10n?.loginRouterAddressHelper ??
                    'e.g. 192.168.1.1, router.local:8080',
                fillColor: colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.35,
                ),
                borderColor: fieldOutlineColor,
                focusedBorderColor: primaryColor,
                activeAccentColor: primaryColor,
                scrollPadding: const EdgeInsets.only(bottom: 100.0, top: 20.0),
                textInputAction: TextInputAction.next,
                suffixIcon: IconButton(
                  icon: _detectingGatewayIp
                      ? LuciSmoothSpinner(
                          size: 18,
                          strokeWidth: 2,
                          color: primaryColor,
                        )
                      : Icon(Icons.my_location_rounded, color: primaryColor),
                  tooltip:
                      l10n?.loginAutoDetectGatewayTooltip ??
                      'Auto-detect Wi-Fi Gateway IP',
                  onPressed: () => _detectGatewayIp(),
                ),
                onHttpsChanged: (value) {
                  setState(() {
                    _useHttps = value;
                  });
                  _clearActiveLoginError();
                },
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return l10n?.loginRequiredField ?? 'This field is required';
                  }
                  final parsed = UrlParser.parse(value);
                  if (!parsed.isValid) {
                    return parsed.error ??
                        l10n?.loginInvalidAddress ??
                        'Invalid address format';
                  }
                  return null;
                },
              ),

              // Auto-fill hint banner
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                transitionBuilder: (child, animation) => SizeTransition(
                  sizeFactor: animation,
                  child: FadeTransition(opacity: animation, child: child),
                ),
                child: (_showAutoFillHint && _autoFilledIp != null)
                    ? Container(
                        key: const ValueKey('autofill_floating_hint'),
                        margin: const EdgeInsets.only(top: 8, bottom: 4),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.surfaceContainerHighest.withValues(
                            alpha: 0.6,
                          ),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: primaryColor.withValues(alpha: 0.4),
                            width: 1.0,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.auto_awesome_rounded,
                              size: 14,
                              color: primaryColor,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                l10n?.loginAutofillActiveNetwork(
                                      _autoFilledIp!,
                                    ) ??
                                    'Auto-filled $_autoFilledIp from active network',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: colorScheme.onSurface,
                                ),
                              ),
                            ),
                            InkWell(
                              onTap: _dismissAutoFillHint,
                              borderRadius: BorderRadius.circular(12),
                              child: Padding(
                                padding: const EdgeInsets.all(3.0),
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 15,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : const SizedBox(
                        key: ValueKey('no_autofill_hint'),
                        height: 8,
                      ),
              ),

              const SizedBox(height: 10),

              // Username Field
              Tooltip(
                message:
                    l10n?.loginUsernameTooltip ?? 'Enter your router username',
                child: TextFormField(
                  key: const ValueKey('login_user_field'),
                  controller: _usernameController,
                  focusNode: _usernameFocusNode,
                  style: TextStyle(color: colorScheme.onSurface),
                  keyboardType: TextInputType.text,
                  scrollPadding: const EdgeInsets.only(
                    bottom: 100.0,
                    top: 20.0,
                  ),
                  autofillHints: const [
                    AutofillHints.username,
                    AutofillHints.email,
                  ],
                  decoration: InputDecoration(
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(l10n?.usernameLabel ?? 'Username'),
                    ),
                    filled: true,
                    fillColor: colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.35,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: fieldOutlineColor),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: fieldOutlineColor),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: primaryColor, width: 1.5),
                    ),
                    prefixIcon: Icon(
                      Icons.person_outlined,
                      color: primaryColor,
                    ),
                    helperText:
                        l10n?.loginUsernameHelper ?? 'Default is usually root',
                    helperMaxLines: 3,
                    errorMaxLines: 2,
                  ),
                  textInputAction: TextInputAction.next,
                  validator: (value) {
                    if (value == null || value.isEmpty) {
                      return l10n?.loginRequiredField ??
                          'This field is required';
                    }
                    return null;
                  },
                ),
              ),

              const SizedBox(height: 10),

              // Password Field
              Tooltip(
                message:
                    l10n?.loginPasswordTooltip ?? 'Enter your router password',
                child: TextFormField(
                  key: const ValueKey('login_pass_field'),
                  controller: _passwordController,
                  focusNode: _passwordFocusNode,
                  style: TextStyle(color: colorScheme.onSurface),
                  obscureText: !_passwordVisible,
                  keyboardType: TextInputType.visiblePassword,
                  scrollPadding: const EdgeInsets.only(
                    bottom: 100.0,
                    top: 20.0,
                  ),
                  autofillHints: (_savedPasswordLocked && !_useManualPassword)
                      ? null
                      : const [AutofillHints.password],
                  decoration: InputDecoration(
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(l10n?.passwordLabel ?? 'Password'),
                    ),
                    filled: true,
                    fillColor: colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.35,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: fieldOutlineColor),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: fieldOutlineColor),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: primaryColor, width: 1.5),
                    ),
                    prefixIcon: Icon(Icons.lock_outlined, color: primaryColor),
                    floatingLabelBehavior:
                        (_savedPasswordLocked && !_useManualPassword)
                        ? FloatingLabelBehavior.always
                        : null,
                    hintText: (_savedPasswordLocked && !_useManualPassword)
                        ? '**************'
                        : null,
                    hintStyle: (_savedPasswordLocked && !_useManualPassword)
                        ? TextStyle(
                            color: colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 1.0,
                          )
                        : null,
                    helperText: (_savedPasswordLocked && !_useManualPassword)
                        ? (l10n?.biometricLoginLockedHelper ??
                              'Saved profile password is locked behind biometrics')
                        : (ref.watch(
                                appStateProvider.select(
                                  (s) => s.osSecurityUnavailableForSession,
                                ),
                              ) &&
                              !_isNewRouterMode)
                        ? (l10n?.biometricOsSecurityDisabledHelper ??
                              'Device lock disabled • Enter your router password to sign in')
                        : (l10n?.loginPasswordHelper ?? 'Your router password'),
                    helperMaxLines: 3,
                    errorMaxLines: 2,
                    suffixIcon: IconButton(
                      key: const ValueKey('login_pass_visibility_btn'),
                      icon: Icon(
                        _passwordVisible
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        color: colorScheme.onSurfaceVariant,
                      ),
                      onPressed: _togglePasswordVisibility,
                      tooltip: _passwordVisible
                          ? (l10n?.loginHidePassword ?? 'Hide password')
                          : (l10n?.loginShowPassword ?? 'Show password'),
                    ),
                  ),
                  textInputAction: TextInputAction.done,
                ),
              ),

              // Error Message Banner
              Consumer(
                builder: (context, ref, child) {
                  final errorMessage = ref.watch(
                    appStateProvider.select((s) => s.errorMessage),
                  );
                  final isMissingUbus = ref.watch(
                    appStateProvider.select(
                      (s) => s.lastAuthStatus == AuthStatus.missingUbusEndpoint,
                    ),
                  );
                  final lastAuthResult = ref.watch(
                    appStateProvider.select((s) => s.lastAuthResult),
                  );
                  final canSwitchToHttp = _canOfferSwitchToHttp(lastAuthResult);
                  final hasError =
                      errorMessage != null && errorMessage.trim().isNotEmpty;
                  return AnimatedSwitcher(
                    duration: const Duration(milliseconds: 300),
                    child: hasError
                        ? Padding(
                            key: const ValueKey('error'),
                            padding: const EdgeInsets.only(top: 14.0),
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: colorScheme.errorContainer,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: colorScheme.error.withValues(
                                    alpha: 0.3,
                                  ),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.error_outline_rounded,
                                        color: colorScheme.onErrorContainer,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          _localizeErrorMessage(
                                            errorMessage,
                                            l10n,
                                          ),
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(
                                                color: colorScheme
                                                    .onErrorContainer,
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (isMissingUbus) ...[
                                    const SizedBox(height: 8),
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: FilledButton.tonalIcon(
                                        onPressed: () =>
                                            _openUhttpdSetupFromErrorBanner(
                                              ref.read(appStateProvider),
                                            ),
                                        icon: const Icon(
                                          Icons.download_for_offline_rounded,
                                          size: 16,
                                        ),
                                        label: const Text(
                                          'Install uhttpd-mod-ubus',
                                        ),
                                      ),
                                    ),
                                  ],
                                  if (canSwitchToHttp) ...[
                                    const SizedBox(height: 8),
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: FilledButton.tonalIcon(
                                        key: const ValueKey(
                                          'login_switch_to_http_btn',
                                        ),
                                        onPressed: () => _promptSwitchToHttp(
                                          ref.read(appStateProvider),
                                          l10n,
                                        ),
                                        icon: const Icon(
                                          Icons.lock_open_rounded,
                                          size: 16,
                                        ),
                                        label: Text(
                                          l10n?.loginSwitchToHttpBtn ??
                                              'Switch to HTTP',
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  );
                },
              ),

              const SizedBox(height: 18),

              // Matte Tactile Connect Action Button
              Consumer(
                builder: (context, ref, child) {
                  final isLoading = ref.watch(
                    appStateProvider.select((s) => s.isLoading),
                  );
                  final requireBiometricLogin = ref.watch(
                    appStateProvider.select(
                      (s) => s.biometricPreferences.requireForProfileLogin,
                    ),
                  );
                  final isBiometricSessionLocked = ref.watch(
                    appStateProvider.select(
                      (s) => s.isBiometricOrDeviceLockBlockedForSession,
                    ),
                  );
                  final showBiometricOverlay =
                      requireBiometricLogin &&
                      !isBiometricSessionLocked &&
                      _savedPasswordLocked &&
                      !_useManualPassword;

                  return TweenAnimationBuilder<double>(
                    duration: const Duration(milliseconds: 100),
                    tween: Tween<double>(begin: 1, end: isLoading ? 0.98 : 1),
                    builder: (context, scale, child) {
                      return Transform.scale(scale: scale, child: child);
                    },
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          SizedBox(
                            width: double.infinity,
                            child: Semantics(
                              hint: showBiometricOverlay
                                  ? (l10n?.biometricUnlockAndConnectBtn ??
                                        'Unlock & Connect with Biometrics')
                                  : null,
                              child: FilledButton(
                                key: const ValueKey('login_connect_btn'),
                                onPressed: (isLoading || _isConnecting)
                                    ? null
                                    : _connect,
                                style: FilledButton.styleFrom(
                                  padding: EdgeInsets.symmetric(
                                    vertical: 16,
                                    horizontal: showBiometricOverlay ? 52 : 16,
                                  ),
                                  backgroundColor: primaryColor,
                                  foregroundColor: colorScheme.onPrimary,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  elevation: 0,
                                ),
                                child: isLoading
                                    ? LuciSmoothSpinner(
                                        size: 22,
                                        strokeWidth: 2.5,
                                        color: colorScheme.onPrimary,
                                      )
                                    : FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            const Icon(
                                              Icons.arrow_forward_rounded,
                                              size: 18,
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              (l10n?.loginButton ??
                                                      'CONNECT TO ROUTER')
                                                  .toUpperCase(),
                                              style: const TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.bold,
                                                letterSpacing: 0.6,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                              ),
                            ),
                          ),
                          if (showBiometricOverlay && !isLoading)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: Container(
                                  key: const ValueKey(
                                    'login_biometric_overlay',
                                  ),
                                  alignment: AlignmentDirectional.centerEnd,
                                  padding: const EdgeInsetsDirectional.only(
                                    end: 14,
                                  ),
                                  child: Container(
                                    padding: const EdgeInsets.all(6),
                                    decoration: BoxDecoration(
                                      color: colorScheme.onPrimary.withValues(
                                        alpha: _isConnecting ? 0.08 : 0.14,
                                      ),
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(
                                      _iosUsesFaceId
                                          ? Icons.face_rounded
                                          : Icons.fingerprint_rounded,
                                      size: 22,
                                      color: colorScheme.onPrimary.withValues(
                                        alpha: _isConnecting ? 0.38 : 1.0,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),

              if (_savedPasswordLocked && !_useManualPassword) ...[
                const SizedBox(height: 10),
                Center(
                  child: TextButton.icon(
                    key: const ValueKey('login_manual_password_btn'),
                    onPressed: _isConnecting ? null : _enterManualPasswordMode,
                    icon: const Icon(Icons.password_rounded, size: 18),
                    label: Text(
                      l10n?.biometricUseManualPasswordBtn ??
                          'Enter Password Manually',
                    ),
                  ),
                ),
              ] else if (_useManualPassword && !_isNewRouterMode) ...[
                Consumer(
                  builder: (context, ref, _) {
                    final requireBiometricLogin = ref.watch(
                      appStateProvider.select(
                        (s) => s.biometricPreferences.requireForProfileLogin,
                      ),
                    );
                    final isBiometricSessionLocked = ref.watch(
                      appStateProvider.select(
                        (s) => s.isBiometricOrDeviceLockBlockedForSession,
                      ),
                    );
                    final savedPassword = _resolveCandidateSavedPassword(
                      ref.read(appStateProvider),
                    );
                    final canReturnToBiometrics =
                        requireBiometricLogin &&
                        !isBiometricSessionLocked &&
                        savedPassword != null &&
                        savedPassword.isNotEmpty;
                    if (!canReturnToBiometrics) {
                      return const SizedBox.shrink();
                    }
                    return Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Center(
                        child: TextButton.icon(
                          key: const ValueKey('login_use_biometrics_btn'),
                          onPressed: _isConnecting
                              ? null
                              : _enterBiometricLoginMode,
                          icon: Icon(
                            _iosUsesFaceId
                                ? Icons.face_rounded
                                : Icons.fingerprint_rounded,
                            size: 18,
                          ),
                          label: Text(
                            l10n?.biometricUseBiometricsLoginBtn ??
                                'Login using Biometrics',
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRouterProfilesSelector(BuildContext context) {
    final allRouters = ref.watch(appStateProvider.select((s) => s.routers));
    final routers = allRouters
        .where((r) => !RouterService.isMockRouter(r))
        .toList();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final primaryColor = colorScheme.primary;
    final l10n = AppLocalizations.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Row(
                children: [
                  Icon(Icons.router_outlined, size: 15, color: primaryColor),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      routers.isEmpty
                          ? (l10n?.loginRouterProfilesHeader ??
                                'ROUTER PROFILES')
                          : (l10n?.loginRouterProfilesCount(routers.length) ??
                                'ROUTER PROFILES (${routers.length})'),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.6,
                        color: colorScheme.onSurfaceVariant.withValues(
                          alpha: 0.8,
                        ),
                      ),
                      maxLines: 2,
                      softWrap: true,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            InkWell(
              onTap: _openManageRouters,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.tune_rounded, size: 14, color: primaryColor),
                    const SizedBox(width: 4),
                    Text(
                      l10n?.loginManageProfiles ?? 'Manage',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: primaryColor,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (routers.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (int index = 0; index < routers.length; index++) ...[
                Builder(
                  builder: (context) {
                    final router = routers[index];
                    final isSelected =
                        !_isNewRouterMode && _selectedProfileId == router.id;
                    final displayName = router.displayName;

                    return ChoiceChip(
                      avatar: isSelected
                          ? Icon(
                              Icons.check_circle_rounded,
                              size: 15,
                              color: colorScheme.onPrimary,
                            )
                          : Icon(
                              Icons.dns_outlined,
                              size: 15,
                              color: colorScheme.onSurfaceVariant,
                            ),
                      label: Text(
                        displayName,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: isSelected
                              ? FontWeight.bold
                              : FontWeight.w500,
                          color: isSelected
                              ? colorScheme.onPrimary
                              : colorScheme.onSurface,
                        ),
                      ),
                      selected: isSelected,
                      selectedColor: primaryColor,
                      backgroundColor: colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.35),
                      side: BorderSide(
                        color: isSelected
                            ? primaryColor
                            : colorScheme.outlineVariant.withValues(alpha: 0.4),
                        width: 1,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      showCheckmark: false,
                      onSelected: (selected) {
                        _clearActiveLoginError();
                        if (selected) {
                          _onProfileChipSelected(router);
                        }
                      },
                    );
                  },
                ),
              ],
              Builder(
                builder: (context) {
                  final isNewRouterSelected =
                      _isNewRouterMode || _selectedProfileId == null;
                  return ActionChip(
                    key: const ValueKey('login_new_router_chip'),
                    avatar: Icon(
                      Icons.add_rounded,
                      size: 16,
                      color: isNewRouterSelected
                          ? colorScheme.onPrimaryContainer
                          : colorScheme.onSurfaceVariant,
                    ),
                    label: Text(
                      l10n?.loginNewRouterChip ?? 'New Router',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: isNewRouterSelected
                            ? FontWeight.bold
                            : FontWeight.w500,
                        color: isNewRouterSelected
                            ? colorScheme.onPrimaryContainer
                            : colorScheme.onSurfaceVariant,
                      ),
                    ),
                    backgroundColor: isNewRouterSelected
                        ? colorScheme.primaryContainer
                        : colorScheme.surfaceContainerHighest.withValues(
                            alpha: 0.4,
                          ),
                    side: BorderSide(
                      color: isNewRouterSelected
                          ? primaryColor.withValues(alpha: 0.5)
                          : colorScheme.outlineVariant.withValues(alpha: 0.4),
                      width: 1,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    onPressed: _setupNewRouterProfile,
                  );
                },
              ),
            ],
          )
        else
          InkWell(
            onTap: _openManageRouters,
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.25,
                ),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: colorScheme.outlineVariant.withValues(alpha: 0.3),
                  width: 1,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.add_circle_outline_rounded,
                    size: 16,
                    color: primaryColor,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n?.loginNoProfilesPrompt ??
                          'No routers saved. Setup multiple routers or connect below.',
                      style: TextStyle(
                        fontSize: 12,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 14),
      ],
    );
  }

  Widget _buildFooterLinks(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final primaryColor = colorScheme.primary;
    final l10n = AppLocalizations.of(context);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Need Help Link
        Tooltip(
          message: l10n?.loginNeedHelpTooltip ?? 'Open troubleshooting guide',
          child: TextButton(
            onPressed: () => _showHelpBottomSheet(context),
            style: TextButton.styleFrom(
              foregroundColor: primaryColor,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            ),
            child: Text(
              l10n?.loginNeedHelp ?? 'Need help?',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
          ),
        ),
        // Version & Legal Footer Links
        FutureBuilder<PackageInfo>(
          future: PackageInfo.fromPlatform(),
          builder: (context, snapshot) {
            final versionText = snapshot.hasData
                ? 'Version ${snapshot.data!.version}'
                : 'Version 1.0.0';
            return Padding(
              padding: const EdgeInsets.only(bottom: 8.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    versionText,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.6,
                      ),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      InkWell(
                        onTap: () => launchUrlString(
                          AppConfig.privacyPolicyUrl,
                          mode: LaunchMode.externalApplication,
                        ),
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Text(
                            l10n?.privacyPolicyTitle ?? 'Privacy Policy',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: colorScheme.primary.withValues(
                                alpha: 0.85,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Text(
                        '•',
                        style: TextStyle(
                          fontSize: 11,
                          color: colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.5,
                          ),
                        ),
                      ),
                      InkWell(
                        onTap: () => launchUrlString(
                          AppConfig.termsAndConditionsUrl,
                          mode: LaunchMode.externalApplication,
                        ),
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Text(
                            l10n?.termsAndConditionsTitle ??
                                'Terms & Conditions',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: colorScheme.primary.withValues(
                                alpha: 0.85,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  String _localizeErrorMessage(String error, AppLocalizations? l10n) {
    if (l10n == null) return error;
    final sessionMatch = RegExp(
      r'^Failed to establish session with (.+?)\.?$',
    ).firstMatch(error);
    if (sessionMatch != null) {
      final target = sessionMatch.group(1)!;
      return l10n.loginFailedSession(target);
    }
    if (error == 'Login Failed: Invalid credentials or host unreachable.') {
      return l10n.loginInvalidCredentials;
    }
    return error;
  }
}

/// Attractive Network Topology Mesh Background Graphic
class _NetworkTopologyMeshPainter extends CustomPainter {
  final Color meshColor;

  _NetworkTopologyMeshPainter({required this.meshColor});

  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()
      ..color = meshColor
      ..strokeWidth = 1.0;

    final nodePaint = Paint()
      ..color = meshColor.withValues(alpha: (meshColor.a * 1.8).clamp(0.0, 1.0))
      ..style = PaintingStyle.fill;

    const double spacing = 64.0;
    final int cols = (size.width / spacing).ceil() + 1;
    final int rows = (size.height / spacing).ceil() + 1;

    // Generate deterministic grid node offsets for an architectural isometric mesh
    final List<List<Offset>> grid = [];

    for (int r = 0; r < rows; r++) {
      final List<Offset> row = [];
      for (int c = 0; c < cols; c++) {
        final double x = c * spacing + (r % 2 == 1 ? spacing * 0.5 : 0.0);
        final double y = r * spacing * 0.866; // Hexagonal vertical ratio
        row.add(Offset(x, y));
      }
      grid.add(row);
    }

    // Draw isometric connecting lines
    for (int r = 0; r < rows; r++) {
      for (int c = 0; c < cols; c++) {
        final Offset pt = grid[r][c];

        // Right connection
        if (c + 1 < cols) {
          canvas.drawLine(pt, grid[r][c + 1], linePaint);
        }
        // Down-right connection
        if (r + 1 < rows) {
          if (r % 2 == 0) {
            if (c < cols) canvas.drawLine(pt, grid[r + 1][c], linePaint);
            if (c - 1 >= 0) canvas.drawLine(pt, grid[r + 1][c - 1], linePaint);
          } else {
            if (c < cols) canvas.drawLine(pt, grid[r + 1][c], linePaint);
            if (c + 1 < cols) {
              canvas.drawLine(pt, grid[r + 1][c + 1], linePaint);
            }
          }
        }

        // Draw small node points at alternate intersections
        if ((r + c) % 3 == 0) {
          canvas.drawCircle(pt, 2.0, nodePaint);
        }
      }
    }

    // Border tick marks / scale indicators for technical feel
    final tickPaint = Paint()
      ..color = meshColor.withValues(alpha: (meshColor.a * 2.0).clamp(0.0, 1.0))
      ..strokeWidth = 1.2;

    const double tickLen = 6.0;
    for (double y = 40; y < size.height - 40; y += 40) {
      canvas.drawLine(Offset(0, y), Offset(tickLen, y), tickPaint);
      canvas.drawLine(
        Offset(size.width - tickLen, y),
        Offset(size.width, y),
        tickPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _NetworkTopologyMeshPainter oldDelegate) {
    return oldDelegate.meshColor != meshColor;
  }
}
