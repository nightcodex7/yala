// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/services/service_factory.dart';
import 'package:yet_another_luci_app/utils/app_lifecycle_coordinator.dart';
import 'package:yet_another_luci_app/utils/ssh_foreground_diagnostics.dart';
import 'package:yet_another_luci_app/utils/ssh_key_validator.dart';
import 'package:yet_another_luci_app/utils/ssh_target_helper.dart';
import 'package:yet_another_luci_app/widgets/biometric_gate_helper.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';
import '../models/ssh_profile_config.dart';
import '../utils/ssh_key_file_importer.dart';
import '../widgets/ssh_interactive_dialogs.dart';

enum _SecretDraftAction { keep, replace, clear }

/// Per-profile SSH port and authentication configuration screen.
///
/// Captures the target router profile on authorized entry, keeps edits isolated
/// in a local draft until Save, supports bounded read-only Test Connection,
/// and enforces strict biometric & scope validation.
class SshConfigScreen extends ConsumerStatefulWidget {
  final bool biometricallyVerified;
  final String? expectedRouterId;

  const SshConfigScreen({
    super.key,
    this.biometricallyVerified = false,
    this.expectedRouterId,
  });

  @override
  ConsumerState<SshConfigScreen> createState() => _SshConfigScreenState();
}

class _SshConfigScreenState extends ConsumerState<SshConfigScreen>
    with WidgetsBindingObserver {
  final _customPortController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordOverrideController = TextEditingController();
  final _passphraseController = TextEditingController();

  bool _isAuthorized = false;
  bool _isAuthorizing = false;
  bool _isLoading = true;
  bool _isSaving = false;
  bool _isTesting = false;
  bool _isRedetecting = false;
  bool _isImportingKey = false;
  bool _isScreenClosed = false;

  bool _obscurePassword = true;
  bool _obscurePassphrase = true;

  // Captured target profile identity & storage revision state
  String _capturedRouterId = '';
  String _capturedDisplayName = '';
  String _capturedHost = '';
  int _capturedRevision = 0;
  int _capturedStorageEpoch = 0;
  int _draftEpoch = 0;
  int _draftRevision = 0;
  bool _isCorruptRecord = false;
  bool _isStorageTemporarilyUnavailable = false;
  String? _corruptRecordError;

  // Draft values
  SshPortMode _portMode = SshPortMode.auto;
  SshAuthMethod _authMethod = SshAuthMethod.password;
  SshPortResolution? _lastAutoResolution;

  bool _hadStoredPasswordOverride = false;
  String? _existingStoredPasswordOverride;
  _SecretDraftAction _passwordAction = _SecretDraftAction.keep;

  bool _hadStoredKey = false;
  String? _existingStoredPem;
  String? _existingKeySummary;
  bool _existingKeyEncrypted = false;
  _SecretDraftAction _keyAction = _SecretDraftAction.keep;

  String? _draftPrivateKeyPem;
  String? _draftKeySummary;
  bool _draftKeyEncrypted = false;

  bool _hadStoredPassphrase = false;
  String? _existingStoredPassphrase;
  _SecretDraftAction _passphraseAction = _SecretDraftAction.keep;
  bool _rememberPassphrase = false;

  // Test Connection & validation status (distinct from Saved state)
  String? _testStatusMessage;
  bool? _testSucceeded;
  bool _testLocalNetworkDenied = false;
  int? _testResultRevision;
  String? _validationError;
  final SshPromptCancelTrigger _promptCancelTrigger = SshPromptCancelTrigger();
  final SshPromptCancelTrigger _importCancelTrigger = SshPromptCancelTrigger();

  void _markDraftChanged({bool clearValidationError = true}) {
    _draftRevision++;
    _testStatusMessage = null;
    _testSucceeded = null;
    _testLocalNetworkDenied = false;
    _testResultRevision = null;
    if (clearValidationError) {
      _validationError = null;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final appState = ref.read(appStateProvider);
    _isAuthorized =
        widget.biometricallyVerified ||
        !appState.biometricPreferences.requireForSsh;
    if (_isAuthorized) {
      unawaited(_initializeDraft());
    } else {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _authenticateDirectEntry(),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (_isScreenClosed) return;
    final appState = ref.read(appStateProvider);
    final disposition = AppLifecycleCoordinator.classify(
      state,
      isBiometricAuthenticating: BiometricGateHelper.isAuthenticating(appState),
    );
    if (disposition == AppLifecycleDisposition.trueBackgroundOrLock) {
      _promptCancelTrigger.cancel();
    } else if (disposition == AppLifecycleDisposition.resumed) {
      LocalNetworkPermissionService.notifyAppResumed();
      if (_isAuthorized &&
          _isStorageTemporarilyUnavailable &&
          !_isLoading &&
          !_isSaving) {
        unawaited(_initializeDraft());
      }
    }
  }

  @override
  void dispose() {
    _isScreenClosed = true;
    _draftEpoch++;
    WidgetsBinding.instance.removeObserver(this);
    _promptCancelTrigger.cancel();
    _promptCancelTrigger.dispose();
    _importCancelTrigger.cancel();
    _importCancelTrigger.dispose();
    _draftPrivateKeyPem = null;
    _existingStoredPem = null;
    _existingStoredPasswordOverride = null;
    _existingStoredPassphrase = null;
    _customPortController.dispose();
    _usernameController.dispose();
    _passwordOverrideController.clear();
    _passwordOverrideController.dispose();
    _passphraseController.clear();
    _passphraseController.dispose();
    super.dispose();
  }

  bool _isCurrentDraftValid([int? expectedDraftEpoch]) {
    if (_isScreenClosed || !mounted || !_isAuthorized) return false;
    if (expectedDraftEpoch != null && expectedDraftEpoch != _draftEpoch) {
      return false;
    }
    final appState = ref.read(appStateProvider);
    final current = appState.selectedRouter;
    if (current == null || current.id != _capturedRouterId) {
      return false;
    }
    return true;
  }

  Future<void> _authenticateDirectEntry() async {
    if (!mounted || _isAuthorized || _isAuthorizing) return;
    final appState = ref.read(appStateProvider);
    if (!appState.biometricPreferences.requireForSsh) {
      setState(() => _isAuthorized = true);
      await _initializeDraft();
      return;
    }

    setState(() => _isAuthorizing = true);
    try {
      final l10n = AppLocalizations.of(context);
      final gate = await BiometricGateHelper.verify(
        context,
        appState: appState,
        localizedReason:
            l10n?.sshConfigBiometricPrompt ??
            'Authenticate to configure SSH settings',
      );
      if (!mounted) return;
      if (gate.isVerified) {
        setState(() => _isAuthorized = true);
        await _initializeDraft();
      }
    } finally {
      if (mounted) {
        setState(() => _isAuthorizing = false);
      }
    }
  }

  Future<void> _initializeDraft() async {
    final appState = ref.read(appStateProvider);
    final router = appState.selectedRouter;
    final expectedId = widget.expectedRouterId;
    if (router == null ||
        (expectedId != null &&
            expectedId.isNotEmpty &&
            router.id != expectedId)) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _validationError = 'No matching router profile is currently active.';
        });
      }
      return;
    }

    _capturedRouterId = router.id;
    _capturedDisplayName = router.displayName;
    _capturedHost = appState.reviewerModeEnabled
        ? '192.168.1.1'
        : SshTargetHelper.extractHost(router.ipAddress);
    _capturedStorageEpoch = SecureStorageService.currentSshStorageEpoch;
    _importCancelTrigger.cancel();
    final draftEpoch = ++_draftEpoch;
    _isStorageTemporarilyUnavailable = false;

    final readRes = await appState.readSshProfileConfig(_capturedRouterId);
    if (!_isCurrentDraftValid(draftEpoch)) return;

    // Passive read of last Auto/Dropbear port resolution without firing extra probes
    // and without conflating a saved Custom override as an Auto-detected port.
    _lastAutoResolution = appState.getLastAutoSshPortResolution(
      _capturedRouterId,
    );

    if (readRes.isTemporarilyUnavailable) {
      setState(() {
        _isLoading = false;
        _isCorruptRecord = false;
        _isStorageTemporarilyUnavailable = true;
        _validationError =
            readRes.errorMessage ??
            'Secure storage is temporarily unavailable (device may be locked). Retry once unlocked.';
      });
      return;
    }

    if (readRes.isCorrupt) {
      setState(() {
        _isLoading = false;
        _isCorruptRecord = true;
        _isStorageTemporarilyUnavailable = false;
        _corruptRecordError = readRes.errorMessage;
        _portMode = SshPortMode.auto;
        _customPortController.clear();
        _draftRevision = 0;
        _testStatusMessage = null;
        _testSucceeded = null;
        _testResultRevision = null;
      });
      return;
    }

    final cfg = readRes.config ?? SshProfileConfig.defaults(_capturedRouterId);
    _capturedRevision = cfg.revision;

    // Resolve current port passively for Auto mode (uses session cache; probes once if Auto has no cache).
    if (cfg.portMode == SshPortMode.auto && _lastAutoResolution == null) {
      final res = await appState.resolveSshConnection(
        expectedRouterId: _capturedRouterId,
        includeCredentials: false,
      );
      if (!_isCurrentDraftValid(draftEpoch)) return;
      if (!res.isCancelled) {
        _lastAutoResolution = res.portResolution;
      }
    }

    setState(() {
      _isLoading = false;
      _isCorruptRecord = false;
      _corruptRecordError = null;
      _portMode = cfg.portMode;
      _authMethod = cfg.authMethod == SshAuthMethod.keyboardInteractive
          ? (cfg.hasPrivateKey
                ? SshAuthMethod.publicKey
                : SshAuthMethod.password)
          : cfg.authMethod;
      _customPortController.text = cfg.customPort != null
          ? '${cfg.customPort}'
          : '';
      _usernameController.text = cfg.sshUsernameOverride ?? '';

      _draftRevision = 0;
      _testStatusMessage = null;
      _testSucceeded = null;
      _testResultRevision = null;
      _validationError = null;

      _hadStoredPasswordOverride = cfg.hasPasswordOverride;
      _existingStoredPasswordOverride = cfg.sshPasswordOverride;
      _passwordAction = _SecretDraftAction.keep;
      _passwordOverrideController.clear();

      _hadStoredKey = cfg.hasPrivateKey;
      _existingStoredPem = cfg.privateKeyPem;
      _existingKeySummary = cfg.keyTypeSummary;
      _existingKeyEncrypted = cfg.isKeyEncrypted;
      _keyAction = _SecretDraftAction.keep;
      _draftPrivateKeyPem = null;
      _draftKeySummary = cfg.keyTypeSummary;
      _draftKeyEncrypted = cfg.isKeyEncrypted;

      _hadStoredPassphrase = cfg.hasStoredPassphrase;
      _existingStoredPassphrase = cfg.keyPassphrase;
      _passphraseAction = _SecretDraftAction.keep;
      _rememberPassphrase = cfg.rememberPassphrase;
      _passphraseController.clear();
    });
  }

  Future<void> _redetectPort() async {
    if (!_isCurrentDraftValid() || _isRedetecting) return;
    final appState = ref.read(appStateProvider);
    final draftEpoch = _draftEpoch;

    setState(() {
      _isRedetecting = true;
      _validationError = null;
    });

    try {
      final resolved = await appState.resolveSshConnection(
        expectedRouterId: _capturedRouterId,
        forceRefreshDiscovery: true,
        forceAutoDraftProbe: true,
        includeCredentials: false,
      );
      if (!_isCurrentDraftValid(draftEpoch)) return;
      if (!resolved.isCancelled) {
        setState(() {
          final prevPort = _lastAutoResolution?.port;
          _lastAutoResolution = resolved.portResolution;
          if (_portMode == SshPortMode.auto && prevPort != resolved.port) {
            _markDraftChanged(clearValidationError: false);
          }
        });
      }
    } finally {
      if (mounted && draftEpoch == _draftEpoch) {
        setState(() => _isRedetecting = false);
      }
    }
  }

  Future<void> _importKeyFile() async {
    if (!_isCurrentDraftValid() || _isImportingKey) return;
    final draftEpoch = _draftEpoch;

    setState(() {
      _isImportingKey = true;
      _validationError = null;
    });

    try {
      final result = await SshKeyFileImporter.pickAndReadPrivateKey(
        isScopeValid: () => _isCurrentDraftValid(draftEpoch),
        cancelSignal: _importCancelTrigger,
      );
      if (!_isCurrentDraftValid(draftEpoch) ||
          result.wasCancelled ||
          result.wasInvalidated) {
        return;
      }
      if (!result.isSuccess) {
        setState(() {
          _validationError =
              result.errorMessage ??
              'Selected private key file is empty or unreadable.';
        });
        return;
      }

      await _applyDraftPemText(result.content!, draftEpoch);
    } finally {
      if (mounted && draftEpoch == _draftEpoch) {
        setState(() => _isImportingKey = false);
      }
    }
  }

  Future<void> _showPasteKeyDialog() async {
    if (!_isCurrentDraftValid()) return;
    final draftEpoch = _draftEpoch;
    final pasted = await showDialog<String?>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _PastePrivateKeyDialog(),
    );
    if (!_isCurrentDraftValid(draftEpoch) || pasted == null) return;
    await _applyDraftPemText(pasted, draftEpoch);
  }

  Future<void> _applyDraftPemText(String rawPem, int draftEpoch) async {
    final trimmed = rawPem.trim();
    final maybeEncrypted = SshKeyValidator.tryDetectEncrypted(trimmed);
    final currentPassphrase = _passphraseController.text;

    final inspection = await SshKeyValidator.inspectPemAsync(
      trimmed,
      passphrase: currentPassphrase.isNotEmpty ? currentPassphrase : null,
    );
    if (!_isCurrentDraftValid(draftEpoch)) return;

    // If encrypted and passphrase wasn't entered yet, stage the key so user can enter passphrase.
    if (!inspection.isValid &&
        inspection.errorKind == SshKeyErrorKind.passphraseRequired) {
      setState(() {
        _markDraftChanged(clearValidationError: false);
        _keyAction = _SecretDraftAction.replace;
        _draftPrivateKeyPem = trimmed;
        _draftKeyEncrypted = true;
        _draftKeySummary = 'Encrypted Private Key';
        _passphraseAction = _SecretDraftAction.replace;
        _validationError =
            'Encrypted key loaded. Enter its passphrase to validate and save.';
      });
      return;
    }

    if (!inspection.isValid) {
      setState(() {
        _validationError = inspection.errorMessage;
      });
      return;
    }

    setState(() {
      _markDraftChanged();
      _keyAction = _SecretDraftAction.replace;
      _draftPrivateKeyPem = trimmed;
      _draftKeyEncrypted = inspection.isEncrypted || maybeEncrypted;
      _draftKeySummary = inspection.keyTypeSummary ?? 'Private Key';
    });
  }

  ({
    int? customPort,
    String? usernameOverride,
    String? passwordOverride,
    String? privateKeyPem,
    String? passphrase,
    bool hasKey,
    bool isKeyEncrypted,
    String? keySummary,
  })?
  _validateAndCollectDraftFields() {
    int? customPort;
    if (_portMode == SshPortMode.custom) {
      final parsed = int.tryParse(_customPortController.text.trim());
      if (!SshProfileConfig.isValidPort(parsed)) {
        setState(() {
          _validationError = 'Enter a valid SSH port between 1 and 65535.';
        });
        return null;
      }
      customPort = parsed!;
    }

    final rawUser = _usernameController.text.trim();
    final usernameOverride = rawUser.isEmpty ? null : rawUser;

    String? effectivePasswordOverride;
    if (_authMethod == SshAuthMethod.password ||
        _authMethod == SshAuthMethod.publicKeyWithPasswordFallback) {
      switch (_passwordAction) {
        case _SecretDraftAction.keep:
          effectivePasswordOverride = _existingStoredPasswordOverride;
          break;
        case _SecretDraftAction.replace:
          final typed = _passwordOverrideController.text;
          effectivePasswordOverride = typed.isEmpty ? null : typed;
          break;
        case _SecretDraftAction.clear:
          effectivePasswordOverride = null;
          break;
      }
    } else {
      // Clear inactive secrets when switching modes.
      effectivePasswordOverride = null;
    }

    String? effectivePem;
    var effectiveKeyEncrypted = false;
    String? effectiveKeySummary;
    String? effectivePassphrase;

    if (_authMethod == SshAuthMethod.publicKey ||
        _authMethod == SshAuthMethod.publicKeyWithPasswordFallback) {
      switch (_keyAction) {
        case _SecretDraftAction.keep:
          effectivePem = _existingStoredPem;
          effectiveKeyEncrypted = _existingKeyEncrypted;
          effectiveKeySummary = _existingKeySummary;
          break;
        case _SecretDraftAction.replace:
          effectivePem = _draftPrivateKeyPem;
          effectiveKeyEncrypted = _draftKeyEncrypted;
          effectiveKeySummary = _draftKeySummary;
          break;
        case _SecretDraftAction.clear:
          effectivePem = null;
          effectiveKeyEncrypted = false;
          effectiveKeySummary = null;
          break;
      }

      if (effectivePem == null || effectivePem.trim().isEmpty) {
        setState(() {
          _validationError =
              'Import or paste a private key for this authentication method.';
        });
        return null;
      }

      if (effectiveKeyEncrypted) {
        switch (_passphraseAction) {
          case _SecretDraftAction.keep:
            effectivePassphrase = _existingStoredPassphrase;
            break;
          case _SecretDraftAction.replace:
            effectivePassphrase = _passphraseController.text.isEmpty
                ? null
                : _passphraseController.text;
            break;
          case _SecretDraftAction.clear:
            effectivePassphrase = null;
            break;
        }
      }
    }

    return (
      customPort: customPort,
      usernameOverride: usernameOverride,
      passwordOverride: effectivePasswordOverride,
      privateKeyPem: effectivePem,
      passphrase: effectivePassphrase,
      hasKey: effectivePem != null && effectivePem.trim().isNotEmpty,
      isKeyEncrypted: effectiveKeyEncrypted,
      keySummary: effectiveKeySummary,
    );
  }

  Future<void> _testConnection() async {
    if (!_isCurrentDraftValid() || _isTesting || _isSaving) return;
    final appState = ref.read(appStateProvider);
    final router = appState.selectedRouter;
    if (router == null || router.id != _capturedRouterId) return;

    final draft = _validateAndCollectDraftFields();
    if (draft == null) return;

    final draftEpoch = _draftEpoch;
    final testDraftRevision = _draftRevision;
    final portModeAtStart = _portMode;
    final authMethodAtStart = _authMethod;
    final isReviewer = appState.reviewerModeEnabled;
    final host = isReviewer ? '192.168.1.1' : _capturedHost;
    final effectiveUser =
        draft.usernameOverride ??
        (router.username.trim().isNotEmpty ? router.username.trim() : 'root');
    final effectivePass =
        draft.passwordOverride ??
        (isReviewer && router.password.isEmpty
            ? 'mock_password'
            : router.password);

    bool isTestStillCurrent() =>
        _isCurrentDraftValid(draftEpoch) && _draftRevision == testDraftRevision;

    if (authMethodAtStart == SshAuthMethod.password && effectivePass.isEmpty) {
      setState(() {
        _validationError =
            'No password available. Enter an SSH password override or save a router password.';
      });
      return;
    }

    if (authMethodAtStart == SshAuthMethod.publicKeyWithPasswordFallback &&
        !draft.hasKey &&
        effectivePass.isEmpty) {
      setState(() {
        _validationError = 'Provide a private key or password before testing.';
      });
      return;
    }

    var testPassphrase = draft.passphrase;
    if (draft.hasKey &&
        draft.isKeyEncrypted &&
        (testPassphrase == null || testPassphrase.isEmpty)) {
      testPassphrase = await showSshPassphrasePromptDialog(
        context,
        keySummary: draft.keySummary ?? 'Encrypted Private Key',
        isStillValid: isTestStillCurrent,
        cancelTrigger: _promptCancelTrigger,
      );
      if (!isTestStillCurrent()) return;
      if (testPassphrase == null || testPassphrase.isEmpty) {
        setState(() {
          _testSucceeded = false;
          _testStatusMessage = 'Test cancelled — passphrase required.';
          _testResultRevision = testDraftRevision;
        });
        return;
      }
    }

    if (!isReviewer) {
      final hasPerm =
          await SshForegroundDiagnostics.ensureAndroidForegroundPermission(
            mounted ? context : null,
            host: host,
          );
      if (!isTestStillCurrent()) return;
      if (!hasPerm) {
        setState(() {
          _testSucceeded = false;
          _testLocalNetworkDenied = true;
          _testStatusMessage =
              'Local Network permission is required to test SSH.';
          _testResultRevision = testDraftRevision;
        });
        return;
      }
    }

    setState(() {
      _isTesting = true;
      _validationError = null;
      _testStatusMessage = null;
      _testSucceeded = null;
      _testLocalNetworkDenied = false;
      _testResultRevision = null;
    });

    try {
      final int targetPort;
      if (portModeAtStart == SshPortMode.custom) {
        // Custom draft tests the validated custom port with zero discovery calls.
        targetPort = draft.customPort!;
      } else {
        final resolvedPort = await appState.resolveSshConnection(
          expectedRouterId: _capturedRouterId,
          forceAutoDraftProbe: true,
          includeCredentials: false,
        );
        if (!isTestStillCurrent() || resolvedPort.isCancelled) {
          return;
        }
        targetPort = resolvedPort.port;
        setState(() {
          _lastAutoResolution = resolvedPort.portResolution;
        });
      }

      final sshService = ServiceContainer.instance.factory.createSshService();
      const testTimeout = Duration(seconds: 8);
      final res = await SshForegroundDiagnostics.executeCommandWithRecovery(
        host: host,
        port: targetPort,
        timeout: testTimeout,
        isScopeValid: isTestStillCurrent,
        cancelSignal: _promptCancelTrigger,
        allowRecoveryRetry: !isReviewer,
        runAttemptWithBudget: (budget) => executeSshCommandWithAuthFallback(
          sshService,
          host: host,
          username: effectiveUser,
          password: effectivePass,
          port: targetPort,
          command: 'id -u -n',
          timeout: budget,
          authOptions: SshAuthOptions(
            authMethod: authMethodAtStart,
            privateKeyPem: draft.privateKeyPem,
            keyPassphrase: testPassphrase,
            isForegroundInteractive: true,
            isCancelled: () => !isTestStillCurrent(),
            cancelSignal: _promptCancelTrigger,
            onCancelPendingPrompts: _promptCancelTrigger.cancel,
          ),
        ),
      );
      if (!isTestStillCurrent()) return;

      if (res.success && res.exitCode == 0) {
        final remoteUser = res.stdout.trim().isNotEmpty
            ? res.stdout.trim()
            : effectiveUser;
        setState(() {
          _testSucceeded = true;
          _testLocalNetworkDenied = false;
          _testStatusMessage =
              'Tested (not saved): authenticated as $remoteUser on $host:$targetPort';
          _testResultRevision = testDraftRevision;
        });
      } else if (res.isUncertainExecution) {
        setState(() {
          _testSucceeded = false;
          _testLocalNetworkDenied = false;
          _testStatusMessage =
              'Test command on $host:$targetPort started before the connection dropped or timed out; outcome is uncertain.';
          _testResultRevision = testDraftRevision;
        });
      } else {
        final isLocalKeyValidationFailure =
            res.executionOutcome == SshExecutionOutcome.preDispatchFailure &&
            res.errorType == SshTransportErrorType.authenticationFailed &&
            (res.errorMessage?.isNotEmpty ?? false);
        setState(() {
          _testSucceeded = false;
          _testLocalNetworkDenied =
              res.errorType == SshTransportErrorType.localNetworkDenied;
          _testStatusMessage =
              (isLocalKeyValidationFailure ||
                      res.errorType ==
                          SshTransportErrorType.localNetworkDenied ||
                      res.errorType ==
                          SshTransportErrorType.vpnRoutingFailure ||
                      res.errorType == SshTransportErrorType.handshakeFailed) &&
                  (res.errorMessage?.isNotEmpty ?? false)
              ? res.errorMessage
              : 'Test failed on $host:$targetPort: ${res.errorMessage ?? res.stderr}';
          _testResultRevision = testDraftRevision;
        });
      }
    } catch (e) {
      if (isTestStillCurrent()) {
        setState(() {
          _testSucceeded = false;
          _testLocalNetworkDenied = false;
          _testStatusMessage = 'Test failed: $e';
          _testResultRevision = testDraftRevision;
        });
      }
    } finally {
      if (mounted && draftEpoch == _draftEpoch) {
        setState(() => _isTesting = false);
      }
    }
  }

  Future<void> _saveSettings() async {
    if (!_isCurrentDraftValid() || _isSaving || _isTesting) return;
    if (_isStorageTemporarilyUnavailable) {
      setState(() {
        _validationError =
            'Secure storage is temporarily unavailable. Retry loading settings once unlocked before saving.';
      });
      return;
    }
    final appState = ref.read(appStateProvider);
    final draftEpoch = _draftEpoch;

    final draft = _validateAndCollectDraftFields();
    if (draft == null) return;

    setState(() {
      _isSaving = true;
      _validationError = null;
    });

    try {
      String? validatedSummary = draft.keySummary;
      var validatedEncrypted = draft.isKeyEncrypted;
      String? passphraseToStore;

      if (draft.hasKey) {
        var checkPassphrase = draft.passphrase;
        var promptedForPassphrase = false;
        if (draft.isKeyEncrypted &&
            (checkPassphrase == null || checkPassphrase.isEmpty)) {
          // Allow prompting for passphrase right at Save time when rememberPassphrase is false
          // or user just imported an encrypted key without entering passphrase yet.
          promptedForPassphrase = true;
          checkPassphrase = await showSshPassphrasePromptDialog(
            context,
            keySummary: draft.keySummary ?? 'Encrypted Private Key',
            isStillValid: () => _isCurrentDraftValid(draftEpoch),
            cancelTrigger: _promptCancelTrigger,
          );
          if (!_isCurrentDraftValid(draftEpoch)) return;
          if (checkPassphrase == null || checkPassphrase.isEmpty) {
            setState(() {
              _isSaving = false;
              _validationError =
                  'Passphrase is required to validate this encrypted private key before saving.';
            });
            return;
          }
        }

        final keyOrPassphraseChanged =
            _keyAction != _SecretDraftAction.keep ||
            _passphraseAction != _SecretDraftAction.keep ||
            promptedForPassphrase ||
            _isCorruptRecord ||
            validatedSummary == null ||
            validatedSummary.trim().isEmpty;

        if (keyOrPassphraseChanged) {
          final inspection = await SshKeyValidator.inspectPemAsync(
            draft.privateKeyPem!,
            passphrase: checkPassphrase,
            isCancelled: () => !_isCurrentDraftValid(draftEpoch),
            cancelSignal: _promptCancelTrigger,
          );
          if (!_isCurrentDraftValid(draftEpoch)) return;

          if (!inspection.isValid) {
            setState(() {
              _isSaving = false;
              _validationError = inspection.errorMessage;
            });
            return;
          }
          validatedSummary = inspection.keyTypeSummary;
          validatedEncrypted = inspection.isEncrypted;
        }
        if (validatedEncrypted && _rememberPassphrase) {
          passphraseToStore = checkPassphrase;
        }
      }

      if (_authMethod == SshAuthMethod.publicKeyWithPasswordFallback) {
        final router = appState.selectedRouter;
        final hasAnyPass =
            (draft.passwordOverride != null &&
                draft.passwordOverride!.isNotEmpty) ||
            (router != null && router.password.isNotEmpty);
        if (!hasAnyPass) {
          setState(() {
            _isSaving = false;
            _validationError =
                'Key + Password Fallback requires a router or SSH password.';
          });
          return;
        }
      }

      final nextConfig = SshProfileConfig(
        routerId: _capturedRouterId,
        portMode: _portMode,
        customPort: _portMode == SshPortMode.custom ? draft.customPort : null,
        authMethod: _authMethod,
        sshUsernameOverride: draft.usernameOverride,
        sshPasswordOverride: draft.passwordOverride,
        privateKeyPem: draft.privateKeyPem,
        keyPassphrase: passphraseToStore,
        rememberPassphrase: validatedEncrypted && _rememberPassphrase,
        keyTypeSummary: validatedSummary,
        isKeyEncrypted: validatedEncrypted,
        revision: _capturedRevision,
      );

      final writeRes = await appState.saveSshProfileConfig(
        nextConfig,
        expectedRevision: _capturedRevision,
        expectedStorageEpoch: _capturedStorageEpoch,
        allowOverwriteCorrupt: _isCorruptRecord,
      );

      if (!_isCurrentDraftValid(draftEpoch)) return;

      if (!writeRes.isOk) {
        setState(() {
          _isSaving = false;
          _validationError =
              writeRes.errorMessage ?? 'Failed to save SSH settings.';
        });
        return;
      }

      if (!mounted) return;
      LuciToastManager.showSuccess(
        context,
        'SSH configuration saved for $_capturedDisplayName',
      );
      Navigator.of(context).pop(true);
    } finally {
      if (mounted && draftEpoch == _draftEpoch) {
        setState(() => _isSaving = false);
      }
    }
  }

  Future<void> _confirmAndReset() async {
    if (!_isCurrentDraftValid() || _isSaving || _isTesting) return;
    final draftEpoch = _draftEpoch;
    final l10n = AppLocalizations.of(context);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n?.sshResetDialogTitle ?? 'Reset SSH Settings?'),
        content: Text(
          l10n?.sshResetDialogBody ??
              'This clears any custom SSH port, private key, passphrase, and username/password overrides saved for this router profile.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n?.actionCancel ?? 'Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n?.actionReset ?? 'Reset'),
          ),
        ],
      ),
    );

    if (confirmed != true || !_isCurrentDraftValid(draftEpoch)) return;

    setState(() => _isSaving = true);
    try {
      await ref.read(appStateProvider).resetSshProfileConfig(_capturedRouterId);
      if (!mounted) return;
      LuciToastManager.showSuccess(
        context,
        'SSH settings reset to defaults for $_capturedDisplayName',
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted && draftEpoch == _draftEpoch) {
        setState(() {
          _isSaving = false;
          _validationError = 'Failed to reset SSH settings: $e';
        });
      }
    }
  }

  String _portSourceLabel(SshPortResolution? resolution) {
    if (_portMode == SshPortMode.custom) {
      return 'Custom override (saved per profile)';
    }
    if (resolution == null) return 'Auto-detect (pending)';
    switch (resolution.source) {
      case SshPortResolutionSource.detected:
        return 'Auto-detected via UCI dropbear (${resolution.port})';
      case SshPortResolutionSource.confirmedAbsent:
        return 'No custom Dropbear listener — default 22';
      case SshPortResolutionSource.explicitlyDisabled:
        return 'Dropbear disabled in UCI — default 22';
      case SshPortResolutionSource.unavailable:
        return 'Discovery unavailable — fallback 22';
      case SshPortResolutionSource.mock:
        return 'Reviewer / Mock mode (22)';
      case SshPortResolutionSource.preLoginDefault:
        return 'Pre-login default (22)';
      case SshPortResolutionSource.custom:
        return 'Custom override (${resolution.port})';
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String>(
      appStateProvider.select((s) => s.selectedRouter?.id ?? ''),
      (prev, next) {
        if (prev != null && prev != next && _capturedRouterId.isNotEmpty) {
          _draftEpoch++;
          _promptCancelTrigger.cancel();
        }
      },
    );
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    if (!_isAuthorized) {
      return Scaffold(
        appBar: AppBar(
          title: Text(l10n?.sshConfigTitle ?? 'SSH Configuration'),
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock_outline_rounded, size: 48, color: cs.primary),
                const SizedBox(height: 16),
                Text(
                  l10n?.sshConfigTitle ?? 'SSH Configuration',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  l10n?.sshConfigBiometricPrompt ??
                      'Authenticate to view or modify SSH settings and private keys.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _isAuthorizing ? null : _authenticateDirectEntry,
                  icon: const Icon(Icons.lock_open_rounded),
                  label: Text(l10n?.biometricSshUnlockBtn ?? 'Unlock'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final router = ref.watch(appStateProvider.select((s) => s.selectedRouter));
    final profileMismatch =
        !_isLoading &&
        _capturedRouterId.isNotEmpty &&
        (router == null || router.id != _capturedRouterId);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n?.sshConfigTitle ?? 'SSH Configuration'),
        actions: [
          if (!_isLoading && !profileMismatch)
            TextButton(
              onPressed: (_isSaving || _isTesting) ? null : _saveSettings,
              child: Text(l10n?.actionSave ?? 'Save'),
            ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : profileMismatch
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.sync_problem_rounded, size: 48, color: cs.error),
                    const SizedBox(height: 12),
                    const Text(
                      'Active router profile changed while SSH settings were open.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => Navigator.of(context).pop(false),
                      child: const Text('Close'),
                    ),
                  ],
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                // Profile scope card
                Card(
                  child: ListTile(
                    leading: CircleAvatar(
                      backgroundColor: cs.primaryContainer,
                      child: Icon(Icons.router_rounded, color: cs.primary),
                    ),
                    title: Text(
                      _capturedDisplayName,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    subtitle: Text(
                      '$_capturedHost • Profile: $_capturedRouterId',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),

                if (_isCorruptRecord) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: cs.errorContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      _corruptRecordError ??
                          'Stored SSH settings for this profile are unreadable or from a newer version. Reset or save new settings to replace them.',
                      style: TextStyle(color: cs.onErrorContainer),
                    ),
                  ),
                ],

                if (_validationError != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: cs.errorContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          color: cs.onErrorContainer,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _validationError!,
                            style: TextStyle(color: cs.onErrorContainer),
                          ),
                        ),
                        if (_isStorageTemporarilyUnavailable) ...[
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed: _initializeDraft,
                            style: TextButton.styleFrom(
                              foregroundColor: cs.onErrorContainer,
                            ),
                            child: const Text('Retry'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],

                if (_testStatusMessage != null &&
                    _testResultRevision == _draftRevision) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: _testSucceeded == true
                          ? LuciStatusColors.successBg(context)
                          : cs.errorContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Icon(
                              _testSucceeded == true
                                  ? Icons.check_circle_outline_rounded
                                  : Icons.warning_amber_rounded,
                              color: _testSucceeded == true
                                  ? LuciStatusColors.successText(context)
                                  : cs.onErrorContainer,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _testStatusMessage!,
                                style: TextStyle(
                                  color: _testSucceeded == true
                                      ? LuciStatusColors.successText(context)
                                      : cs.onErrorContainer,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (_testSucceeded == false &&
                            _testLocalNetworkDenied) ...[
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton.icon(
                              onPressed: () => unawaited(
                                LocalNetworkPermissionService.openAppSettings(),
                              ),
                              icon: const Icon(
                                Icons.settings_rounded,
                                size: 16,
                              ),
                              label: const Text('Open Settings'),
                              style: TextButton.styleFrom(
                                foregroundColor: cs.onErrorContainer,
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 16),
                Text(
                  l10n?.sshPortSectionTitle ?? 'SSH Port',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            l10n?.sshAutoDetectPortLabel ??
                                'Auto-detect SSH port',
                          ),
                          subtitle: Text(
                            l10n?.sshAutoDetectPortSubtitle ??
                                'Reads Dropbear listener port via router RPC and caches for this session',
                          ),
                          value: _portMode == SshPortMode.auto,
                          onChanged: (_isSaving || _isTesting)
                              ? null
                              : (isAuto) {
                                  setState(() {
                                    _portMode = isAuto
                                        ? SshPortMode.auto
                                        : SshPortMode.custom;
                                    _markDraftChanged();
                                  });
                                },
                        ),
                        const SizedBox(height: 8),
                        if (_portMode == SshPortMode.auto)
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: cs.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: cs.outlineVariant,
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _lastAutoResolution != null
                                            ? 'Detected Port: ${_lastAutoResolution!.port}'
                                            : 'Auto-detected Port: Pending',
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        _portSourceLabel(_lastAutoResolution),
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: cs.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              OutlinedButton.icon(
                                onPressed:
                                    (_isRedetecting || _isSaving || _isTesting)
                                    ? null
                                    : _redetectPort,
                                icon: _isRedetecting
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.refresh_rounded,
                                        size: 16,
                                      ),
                                label: Text(
                                  l10n?.sshRedetectPortBtn ?? 'Re-detect',
                                ),
                              ),
                            ],
                          )
                        else
                          TextField(
                            controller: _customPortController,
                            enabled: !_isSaving && !_isTesting,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                              LengthLimitingTextInputFormatter(5),
                            ],
                            onChanged: (_) => setState(_markDraftChanged),
                            decoration: InputDecoration(
                              labelText:
                                  l10n?.sshPortFieldLabel ?? 'Port Number',
                              hintText: 'e.g. 2222',
                              helperText: _lastAutoResolution != null
                                  ? 'Custom override (saved per profile) • Auto-detected: ${_lastAutoResolution!.port}'
                                  : _portSourceLabel(_lastAutoResolution),
                              helperMaxLines: 2,
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 16),
                Text(
                  l10n?.sshAuthSectionTitle ?? 'Authentication Method',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        DropdownButtonFormField<SshAuthMethod>(
                          key: ValueKey(_authMethod),
                          initialValue: _authMethod,
                          decoration: const InputDecoration(
                            labelText: 'Authentication Mode',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          items: [
                            DropdownMenuItem(
                              value: SshAuthMethod.password,
                              child: Text(
                                l10n?.sshAuthMethodPassword ?? 'Password',
                              ),
                            ),
                            DropdownMenuItem(
                              value: SshAuthMethod.publicKey,
                              child: Text(
                                l10n?.sshAuthMethodPublicKey ??
                                    'Private Key (.pem)',
                              ),
                            ),
                            DropdownMenuItem(
                              value:
                                  SshAuthMethod.publicKeyWithPasswordFallback,
                              child: Text(
                                l10n?.sshAuthMethodKeyThenPassword ??
                                    'Key + Password Fallback',
                              ),
                            ),
                          ],
                          onChanged: (_isSaving || _isTesting)
                              ? null
                              : (method) {
                                  if (method == null) return;
                                  setState(() {
                                    _authMethod = method;
                                    _markDraftChanged();
                                  });
                                },
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _usernameController,
                          enabled: !_isSaving && !_isTesting,
                          onChanged: (_) => setState(_markDraftChanged),
                          decoration: InputDecoration(
                            labelText: 'SSH Username Override (Optional)',
                            hintText: 'Default: ${router?.username ?? 'root'}',
                            border: const OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                        if (_authMethod ==
                            SshAuthMethod.publicKeyWithPasswordFallback) ...[
                          const SizedBox(height: 8),
                          Text(
                            'Tries the private key first; falls back to password (or completes partial auth) if requested by the server.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                        if (_authMethod == SshAuthMethod.password ||
                            _authMethod ==
                                SshAuthMethod
                                    .publicKeyWithPasswordFallback) ...[
                          const SizedBox(height: 12),
                          if (_hadStoredPasswordOverride &&
                              _passwordAction == _SecretDraftAction.keep)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.password_rounded),
                              title: const Text(
                                'Saved SSH password override is active',
                              ),
                              subtitle: const Text(
                                'Hidden for security. Replace or clear to revert to router login password.',
                              ),
                              trailing: Wrap(
                                spacing: 4,
                                children: [
                                  TextButton(
                                    onPressed: () => setState(() {
                                      _passwordAction =
                                          _SecretDraftAction.replace;
                                      _markDraftChanged();
                                    }),
                                    child: const Text('Replace'),
                                  ),
                                  TextButton(
                                    onPressed: () => setState(() {
                                      _passwordAction =
                                          _SecretDraftAction.clear;
                                      _passwordOverrideController.clear();
                                      _markDraftChanged();
                                    }),
                                    child: const Text('Clear'),
                                  ),
                                ],
                              ),
                            )
                          else ...[
                            TextField(
                              controller: _passwordOverrideController,
                              enabled: !_isSaving && !_isTesting,
                              obscureText: _obscurePassword,
                              enableSuggestions: false,
                              autocorrect: false,
                              onChanged: (_) => setState(() {
                                _passwordAction = _SecretDraftAction.replace;
                                _markDraftChanged();
                              }),
                              decoration: InputDecoration(
                                labelText: 'SSH Password Override (Optional)',
                                hintText:
                                    _passwordAction == _SecretDraftAction.clear
                                    ? 'Cleared — will use router login password'
                                    : 'Leave blank to use router login password',
                                border: const OutlineInputBorder(),
                                isDense: true,
                                suffixIcon: IconButton(
                                  icon: Icon(
                                    _obscurePassword
                                        ? Icons.visibility_off_rounded
                                        : Icons.visibility_rounded,
                                  ),
                                  onPressed: () => setState(
                                    () => _obscurePassword = !_obscurePassword,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                        if (_authMethod == SshAuthMethod.publicKey ||
                            _authMethod ==
                                SshAuthMethod
                                    .publicKeyWithPasswordFallback) ...[
                          const SizedBox(height: 14),
                          _buildPrivateKeySection(theme, cs),
                        ],
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: (_isTesting || _isSaving)
                            ? null
                            : _testConnection,
                        icon: _isTesting
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.network_check_rounded),
                        label: Text(
                          l10n?.sshTestConnectionBtn ?? 'Test Connection',
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: (_isSaving || _isTesting)
                            ? null
                            : _saveSettings,
                        icon: _isSaving
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.save_outlined),
                        label: Text(l10n?.actionSave ?? 'Save'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Center(
                  child: TextButton.icon(
                    onPressed: (_isSaving || _isTesting)
                        ? null
                        : _confirmAndReset,
                    icon: Icon(Icons.restore_rounded, color: cs.error),
                    label: Text(
                      l10n?.sshResetSettingsBtn ?? 'Reset to Defaults',
                      style: TextStyle(color: cs.error),
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildPrivateKeySection(ThemeData theme, ColorScheme cs) {
    final hasActiveKey =
        (_keyAction == _SecretDraftAction.keep && _hadStoredKey) ||
        (_keyAction == _SecretDraftAction.replace &&
            _draftPrivateKeyPem != null);
    final keySummary = _keyAction == _SecretDraftAction.replace
        ? (_draftKeySummary ?? 'Private Key')
        : (_existingKeySummary ?? 'Private Key');
    final isEncrypted = _keyAction == _SecretDraftAction.replace
        ? _draftKeyEncrypted
        : _existingKeyEncrypted;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasActiveKey)
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Icon(Icons.vpn_key_rounded, color: cs.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _keyAction == _SecretDraftAction.replace
                            ? 'Staged Private Key ($keySummary)'
                            : 'Stored Private Key ($keySummary)',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Text(
                        isEncrypted
                            ? 'Encrypted (passphrase protected)'
                            : 'Unencrypted key',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Clear Key',
                  icon: Icon(Icons.delete_outline_rounded, color: cs.error),
                  onPressed: () => setState(() {
                    _keyAction = _SecretDraftAction.clear;
                    _draftPrivateKeyPem = null;
                    _draftKeySummary = null;
                    _draftKeyEncrypted = false;
                    _passphraseAction = _SecretDraftAction.clear;
                    _passphraseController.clear();
                    _rememberPassphrase = false;
                    _markDraftChanged();
                  }),
                ),
              ],
            ),
          )
        else
          Text(
            'No private key loaded.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: (_isSaving || _isTesting || _isImportingKey)
                  ? null
                  : _importKeyFile,
              icon: const Icon(Icons.upload_file_rounded, size: 18),
              label: Text(
                hasActiveKey ? 'Replace .pem File' : 'Import .pem File',
              ),
            ),
            OutlinedButton.icon(
              onPressed: (_isSaving || _isTesting) ? null : _showPasteKeyDialog,
              icon: const Icon(Icons.content_paste_rounded, size: 18),
              label: const Text('Paste Key'),
            ),
          ],
        ),
        if (hasActiveKey && isEncrypted) ...[
          const SizedBox(height: 12),
          if (_hadStoredPassphrase &&
              _passphraseAction == _SecretDraftAction.keep &&
              _keyAction == _SecretDraftAction.keep)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.lock_outline_rounded),
              title: const Text('Key passphrase is saved'),
              subtitle: const Text(
                'Allows unattended SSH for background tools.',
              ),
              trailing: Wrap(
                spacing: 4,
                children: [
                  TextButton(
                    onPressed: () => setState(() {
                      _passphraseAction = _SecretDraftAction.replace;
                      _markDraftChanged();
                    }),
                    child: const Text('Change'),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      _passphraseAction = _SecretDraftAction.clear;
                      _rememberPassphrase = false;
                      _passphraseController.clear();
                      _markDraftChanged();
                    }),
                    child: const Text('Forget'),
                  ),
                ],
              ),
            )
          else
            TextField(
              controller: _passphraseController,
              enabled: !_isSaving && !_isTesting,
              obscureText: _obscurePassphrase,
              enableSuggestions: false,
              autocorrect: false,
              onChanged: (_) => setState(() {
                _passphraseAction = _SecretDraftAction.replace;
                _markDraftChanged();
              }),
              decoration: InputDecoration(
                labelText: 'Key Passphrase',
                border: const OutlineInputBorder(),
                isDense: true,
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePassphrase
                        ? Icons.visibility_off_rounded
                        : Icons.visibility_rounded,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassphrase = !_obscurePassphrase),
                ),
              ),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Remember passphrase securely'),
            subtitle: const Text(
              'Enables unattended SSH (Dashboard, Advanced Reboot, Repair). Leave off to prompt each time.',
            ),
            value: _rememberPassphrase,
            onChanged: (_isSaving || _isTesting)
                ? null
                : (val) => setState(() => _rememberPassphrase = val),
          ),
        ],
      ],
    );
  }
}

class _PastePrivateKeyDialog extends StatefulWidget {
  const _PastePrivateKeyDialog();

  @override
  State<_PastePrivateKeyDialog> createState() => _PastePrivateKeyDialogState();
}

class _PastePrivateKeyDialogState extends State<_PastePrivateKeyDialog> {
  final TextEditingController _pasteController = TextEditingController();

  @override
  void dispose() {
    _pasteController.clear();
    _pasteController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Paste Private Key'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Supported formats: OpenSSH (Ed25519/RSA/ECDSA), PKCS#1 RSA, or unencrypted SEC1 EC.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _pasteController,
              minLines: 4,
              maxLines: 8,
              autocorrect: false,
              enableSuggestions: false,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              decoration: const InputDecoration(
                hintText: '-----BEGIN OPENSSH PRIVATE KEY-----',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: Text(AppLocalizations.of(context)?.actionCancel ?? 'Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_pasteController.text),
          child: const Text('Load Key'),
        ),
      ],
    );
  }
}
