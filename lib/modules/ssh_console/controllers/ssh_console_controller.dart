// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xterm/xterm.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_persistent_session_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/services/service_factory.dart';
import 'package:yet_another_luci_app/utils/ssh_foreground_diagnostics.dart';
import '../models/saved_ssh_command.dart';
import '../models/ssh_command_risk.dart';
import '../models/ssh_profile_config.dart';
import '../services/saved_commands_service.dart';

typedef SshPassphrasePromptHandler =
    Future<String?> Function(String keySummary, bool Function() isAttemptValid);
typedef SshChallengePromptHandler =
    Future<List<String>?> Function(
      SSHUserInfoRequest request,
      bool Function() isAttemptValid,
    );

class SshTerminalState {
  final SshSessionStatus sessionStatus;
  final bool isSendingInput;
  final String routerId;
  final List<SavedSshCommand> savedCommands;
  final bool isLoadingSavedCommands;
  final int? activePort;
  final SshPortResolutionSource? portSource;
  final SshAuthMethod? authMethod;
  final String? lastErrorMessage;
  final SshTransportErrorType? lastErrorType;

  const SshTerminalState({
    this.sessionStatus = SshSessionStatus.disconnected,
    this.isSendingInput = false,
    required this.routerId,
    this.savedCommands = const [],
    this.isLoadingSavedCommands = false,
    this.activePort,
    this.portSource,
    this.authMethod,
    this.lastErrorMessage,
    this.lastErrorType,
  });

  bool get isLocalNetworkDenied =>
      lastErrorType == SshTransportErrorType.localNetworkDenied;

  bool get isVpnRoutingBlocked =>
      lastErrorType == SshTransportErrorType.vpnRoutingFailure;

  SshTerminalState copyWith({
    SshSessionStatus? sessionStatus,
    bool? isSendingInput,
    String? routerId,
    List<SavedSshCommand>? savedCommands,
    bool? isLoadingSavedCommands,
    int? activePort,
    bool clearActivePort = false,
    SshPortResolutionSource? portSource,
    bool clearPortSource = false,
    SshAuthMethod? authMethod,
    bool clearAuthMethod = false,
    String? lastErrorMessage,
    bool clearLastErrorMessage = false,
    SshTransportErrorType? lastErrorType,
    bool clearLastErrorType = false,
  }) {
    return SshTerminalState(
      sessionStatus: sessionStatus ?? this.sessionStatus,
      isSendingInput: isSendingInput ?? this.isSendingInput,
      routerId: routerId ?? this.routerId,
      savedCommands: savedCommands ?? this.savedCommands,
      isLoadingSavedCommands:
          isLoadingSavedCommands ?? this.isLoadingSavedCommands,
      activePort: clearActivePort ? null : (activePort ?? this.activePort),
      portSource: clearPortSource ? null : (portSource ?? this.portSource),
      authMethod: clearAuthMethod ? null : (authMethod ?? this.authMethod),
      lastErrorMessage: clearLastErrorMessage
          ? null
          : (lastErrorMessage ?? this.lastErrorMessage),
      lastErrorType: clearLastErrorType
          ? null
          : (lastErrorType ?? this.lastErrorType),
    );
  }
}

class SshConsoleController extends StateNotifier<SshTerminalState> {
  final Ref _ref;
  final String _routerId;
  final SavedCommandsService _savedCmdSvc;
  final Terminal terminal = Terminal(maxLines: 2000);
  ISshPersistentSession? _session;
  StreamSubscription<String>? _outputSub;
  final SshPromptCancelTrigger _sessionCancelSignal = SshPromptCancelTrigger();

  int _attemptEpoch = 0;
  bool _isDisposed = false;
  int _fullBufferSerializationCount = 0;

  @visibleForTesting
  int get fullBufferSerializationCountForTesting =>
      _fullBufferSerializationCount;

  SshPassphrasePromptHandler? _passphrasePromptHandler;
  SshChallengePromptHandler? _challengePromptHandler;
  VoidCallback? _onCancelPendingPrompts;

  SshConsoleController(this._ref, this._routerId, this._savedCmdSvc)
    : super(SshTerminalState(routerId: _routerId)) {
    loadSavedCommands();
    connect();
  }

  /// Registers foreground UI handlers owned by the active [SshConsoleScreen] route.
  void attachForegroundHandlers({
    required SshPassphrasePromptHandler onPassphrasePrompt,
    required SshChallengePromptHandler onKeyboardInteractive,
    VoidCallback? onCancelPendingPrompts,
  }) {
    _passphrasePromptHandler = onPassphrasePrompt;
    _challengePromptHandler = onKeyboardInteractive;
    _onCancelPendingPrompts = onCancelPendingPrompts;
  }

  void detachForegroundHandlers() {
    _passphrasePromptHandler = null;
    _challengePromptHandler = null;
    _onCancelPendingPrompts = null;
  }

  void _notifySessionCancel() {
    if (!_isDisposed) {
      _sessionCancelSignal.cancel();
    }
    _onCancelPendingPrompts?.call();
  }

  /// Handles true backgrounding / lock by retiring any pending interactive SSH
  /// prompts and cancelling in-flight handshakes without erasing scrollback.
  void handleAppBackground() {
    if (_isDisposed || !mounted) return;
    _notifySessionCancel();
    if (state.sessionStatus == SshSessionStatus.connecting) {
      _attemptEpoch++;
      unawaited(_retireTransport());
      state = state.copyWith(
        sessionStatus: SshSessionStatus.disconnected,
        lastErrorMessage: 'Connection cancelled when app moved to background.',
        lastErrorType: SshTransportErrorType.authenticationAborted,
      );
    }
  }

  /// Handles returning from lock/background: clears cached denial state,
  /// checks whether a previously connected socket died while suspended (keeping
  /// scrollback intact), and marks dead sockets cleanly disconnected.
  Future<void> handleAppResume() async {
    LocalNetworkPermissionService.notifyAppResumed();
    if (_isDisposed || !mounted) return;
    final sess = _session;
    if (state.sessionStatus != SshSessionStatus.connected || sess == null) {
      return;
    }
    final resumeEpoch = _attemptEpoch;
    final alive = await checkPersistentSessionAlive(sess);
    if (_isDisposed || !mounted || resumeEpoch != _attemptEpoch) {
      return;
    }
    if (!alive && identical(_session, sess)) {
      final retireFuture = _retireTransport();
      state = state.copyWith(
        sessionStatus: SshSessionStatus.disconnected,
        lastErrorMessage:
            'SSH session disconnected while in background. Tap Reconnect.',
        clearLastErrorType: true,
      );
      _appendSystem(
        '\r\n[Session disconnected while in background — scrollback preserved. Tap Reconnect to start a new session.]\r\n',
      );
      await retireFuture;
    }
  }

  /// Cancels any active connection/challenge attempt without destroying saved commands.
  Future<void> retireActiveSession() async {
    _attemptEpoch++;
    _notifySessionCancel();
    await _retireTransport();
  }

  Future<void> _retireTransport() async {
    final sub = _outputSub;
    _outputSub = null;
    terminal.onOutput = null;
    terminal.onResize = null;
    final sess = _session;
    _session = null;
    if (sub != null) {
      await sub.cancel();
    }
    if (sess != null) {
      await sess.disconnect();
    }
  }

  Future<void> connect() async {
    final attemptEpoch = ++_attemptEpoch;
    _onCancelPendingPrompts?.call();
    if (_session != null || _outputSub != null) {
      await _retireTransport();
    } else {
      terminal.onOutput = null;
      terminal.onResize = null;
    }

    bool isAttemptValid() =>
        !_isDisposed && mounted && attemptEpoch == _attemptEpoch;

    if (!isAttemptValid()) return;

    final appState = _ref.read(appStateProvider);
    final isReviewer = appState.reviewerModeEnabled;
    final router = appState.selectedRouter;

    if (!isReviewer && (router == null || router.id != _routerId)) {
      _appendSystem('\r\n[No SSH credentials stored for this router]\r\n');
      state = state.copyWith(
        sessionStatus: SshSessionStatus.authFailed,
        lastErrorMessage: 'No active router profile matches this console.',
      );
      return;
    }

    final scope = appState.captureSshScope(expectedRouterId: _routerId);
    if (scope == null) {
      _appendSystem('\r\n[No SSH credentials stored for this router]\r\n');
      state = state.copyWith(
        sessionStatus: SshSessionStatus.authFailed,
        lastErrorMessage: 'Router session unavailable.',
      );
      return;
    }

    state = state.copyWith(
      sessionStatus: SshSessionStatus.connecting,
      clearLastErrorMessage: true,
      clearLastErrorType: true,
    );

    final resolved = await appState.resolveSshConnection(
      expectedRouterId: _routerId,
      explicitScope: scope,
    );

    if (!isAttemptValid() ||
        resolved.isCancelled ||
        !appState.isSshScopeCurrent(scope)) {
      return;
    }

    if (!resolved.hasValidSettings) {
      final err =
          resolved.errorMessage ??
          'Stored SSH settings for this profile are unreadable. Open Configure to reset them.';
      _appendSystem('\r\n[$err]\r\n');
      state = state.copyWith(
        sessionStatus: SshSessionStatus.authFailed,
        activePort: resolved.port,
        portSource: resolved.portSource,
        authMethod: resolved.metadata.authMethod,
        lastErrorMessage: err,
      );
      return;
    }

    final cfg =
        resolved.takeCredentialsSnapshot() ??
        SshProfileConfig.defaults(_routerId);
    final host = isReviewer ? '192.168.1.1' : resolved.normalizedHost;
    final username = isReviewer
        ? (cfg.sshUsernameOverride ?? 'root')
        : cfg.effectiveUsername(router);
    final password = isReviewer
        ? (cfg.hasPasswordOverride
              ? cfg.effectivePassword(router)
              : 'mock_password')
        : cfg.effectivePassword(router);

    if (host.isEmpty) {
      const msg = 'Router host address is empty or invalid.';
      _appendSystem('\r\n[$msg]\r\n');
      state = state.copyWith(
        sessionStatus: SshSessionStatus.connectionFailed,
        lastErrorMessage: msg,
      );
      return;
    }

    // Validate usable credentials per auth method before opening any socket.
    if (cfg.authMethod == SshAuthMethod.password && password.isEmpty) {
      _appendSystem('\r\n[No SSH credentials stored for this router]\r\n');
      state = state.copyWith(
        sessionStatus: SshSessionStatus.authFailed,
        activePort: resolved.port,
        portSource: resolved.portSource,
        authMethod: cfg.authMethod,
        lastErrorMessage: 'No SSH password stored for this profile.',
      );
      return;
    }

    if ((cfg.authMethod == SshAuthMethod.publicKey ||
            cfg.authMethod == SshAuthMethod.publicKeyWithPasswordFallback) &&
        !cfg.hasPrivateKey &&
        (cfg.authMethod == SshAuthMethod.publicKey || password.isEmpty)) {
      const msg = 'No SSH private key configured for this profile.';
      _appendSystem('\r\n[$msg]\r\n');
      state = state.copyWith(
        sessionStatus: SshSessionStatus.authFailed,
        activePort: resolved.port,
        portSource: resolved.portSource,
        authMethod: cfg.authMethod,
        lastErrorMessage: msg,
      );
      return;
    }

    String? effectivePassphrase = cfg.keyPassphrase;
    final needsForegroundPassphrase =
        (cfg.authMethod == SshAuthMethod.publicKey ||
            cfg.authMethod == SshAuthMethod.publicKeyWithPasswordFallback) &&
        cfg.hasPrivateKey &&
        cfg.isKeyEncrypted &&
        !cfg.hasStoredPassphrase;

    if (needsForegroundPassphrase) {
      final promptFn = _passphrasePromptHandler;
      if (promptFn == null) {
        const msg = 'Private key passphrase is required to connect.';
        _appendSystem('\r\n[$msg]\r\n');
        state = state.copyWith(
          sessionStatus: SshSessionStatus.authFailed,
          activePort: resolved.port,
          portSource: resolved.portSource,
          authMethod: cfg.authMethod,
          lastErrorMessage: msg,
        );
        return;
      }
      final entered = await promptFn(
        cfg.keyTypeSummary ?? 'Encrypted private key',
        () => isAttemptValid() && appState.isSshScopeCurrent(scope),
      );
      if (!isAttemptValid() || !appState.isSshScopeCurrent(scope)) return;
      if (entered == null || entered.isEmpty) {
        if (cfg.authMethod == SshAuthMethod.publicKey || password.isEmpty) {
          const msg = 'Passphrase entry cancelled.';
          _appendSystem('\r\n[$msg]\r\n');
          state = state.copyWith(
            sessionStatus: SshSessionStatus.authFailed,
            activePort: resolved.port,
            portSource: resolved.portSource,
            authMethod: cfg.authMethod,
            lastErrorMessage: msg,
          );
          return;
        }
      } else {
        effectivePassphrase = entered;
      }
    }

    if (cfg.authMethod == SshAuthMethod.keyboardInteractive &&
        _challengePromptHandler == null) {
      const msg = 'Keyboard-interactive prompt handler is unavailable.';
      _appendSystem('\r\n[$msg]\r\n');
      state = state.copyWith(
        sessionStatus: SshSessionStatus.authFailed,
        activePort: resolved.port,
        portSource: resolved.portSource,
        authMethod: cfg.authMethod,
        lastErrorMessage: msg,
      );
      return;
    }

    final factory = ServiceContainer.instance.factory;
    final session = factory.createSshPersistentSession();
    _session = session;

    state = state.copyWith(
      sessionStatus: SshSessionStatus.connecting,
      activePort: resolved.port,
      portSource: resolved.portSource,
      authMethod: cfg.authMethod,
      clearLastErrorMessage: true,
    );
    _appendSystem('Connecting to $host:${resolved.port}...\r\n');

    final authOptions = SshAuthOptions(
      authMethod: cfg.authMethod,
      privateKeyPem: cfg.privateKeyPem,
      keyPassphrase: effectivePassphrase,
      isForegroundInteractive: true,
      cancelSignal: _sessionCancelSignal,
      onCancelPendingPrompts: _onCancelPendingPrompts,
      onKeyboardInteractive: cfg.authMethod == SshAuthMethod.keyboardInteractive
          ? (req) async {
              if (!isAttemptValid() || !appState.isSshScopeCurrent(scope)) {
                return null;
              }
              return await _challengePromptHandler!(
                req,
                () => isAttemptValid() && appState.isSshScopeCurrent(scope),
              );
            }
          : null,
    );

    int connectTries = 0;
    final result = await SshForegroundDiagnostics.connectPersistentWithRecovery(
      host: host,
      port: resolved.port,
      timeout: const Duration(seconds: 15),
      isScopeValid: () =>
          isAttemptValid() &&
          identical(_session, session) &&
          appState.isSshScopeCurrent(scope),
      cancelSignal: _sessionCancelSignal,
      allowRecoveryRetry: !isReviewer,
      runAttemptWithBudget: (budget) async {
        if (connectTries > 0) {
          await session.disconnect();
        }
        connectTries++;
        return await connectSshSessionWithConfig(
          session,
          host: host,
          username: username,
          password: password,
          port: resolved.port,
          connectTimeout: budget,
          authOptions: authOptions,
          isCancelled: () =>
              !isAttemptValid() || !appState.isSshScopeCurrent(scope),
        );
      },
    );

    if (!isAttemptValid() ||
        !identical(_session, session) ||
        !appState.isSshScopeCurrent(scope)) {
      await session.disconnect();
      return;
    }

    if (result.status == SshSessionStatus.connected) {
      _outputSub = session.outputStream.listen((chunk) {
        if (!isAttemptValid() || !identical(_session, session)) return;
        terminal.write(chunk);
        final currentStatus = session.status;
        if (currentStatus != state.sessionStatus) {
          state = state.copyWith(sessionStatus: currentStatus);
        }
      });
      terminal.onOutput = (data) {
        if (isAttemptValid() && identical(_session, session)) {
          session.sendRaw(data);
        }
      };
      terminal.onResize = (w, h, pw, ph) {
        if (isAttemptValid() && identical(_session, session)) {
          session.resizeTerminal(w, h);
        }
      };
      state = state.copyWith(
        sessionStatus: SshSessionStatus.connected,
        activePort: resolved.port,
        portSource: resolved.portSource,
        authMethod: cfg.authMethod,
        clearLastErrorMessage: true,
        clearLastErrorType: true,
      );
    } else {
      await session.disconnect();
      if (identical(_session, session)) {
        _session = null;
      }
      final errMsg = result.errorMessage ?? 'Connection failed';
      state = state.copyWith(
        sessionStatus: result.status,
        activePort: resolved.port,
        portSource: resolved.portSource,
        authMethod: cfg.authMethod,
        lastErrorMessage: errMsg,
        lastErrorType: result.errorType,
      );
      _appendSystem('\r\n[$errMsg]\r\n');
    }
  }

  String getAllText() {
    _fullBufferSerializationCount++;
    try {
      final buffer = StringBuffer();
      final lines = terminal.buffer.lines;
      for (var i = 0; i < lines.length; i++) {
        buffer.writeln(lines[i].toString());
      }
      return buffer.toString().trimRight();
    } catch (_) {
      return '';
    }
  }

  void _appendSystem(String message) {
    terminal.write(message);
  }

  SshCommandRisk classifyCommand(String command) =>
      SshCommandClassifier.classify(command);

  void sendCommand(String command) {
    final trimmed = command.trim();
    if (trimmed.isEmpty) return;
    if (!state.sessionStatus.isConnected || _session == null) return;
    _session!.sendInput(trimmed);
  }

  void sendCtrlC() {
    _session?.sendCtrlC();
  }

  void sendCtrlZ() {
    _session?.sendCtrlZ();
  }

  void sendArrowUp() => terminal.keyInput(TerminalKey.arrowUp);

  void sendArrowDown() => terminal.keyInput(TerminalKey.arrowDown);

  void sendArrowLeft() => terminal.keyInput(TerminalKey.arrowLeft);

  void sendArrowRight() => terminal.keyInput(TerminalKey.arrowRight);

  void sendNewline() => terminal.keyInput(TerminalKey.enter);

  void sendRaw(String text) {
    if (!state.sessionStatus.isConnected || _session == null) return;
    _session!.sendRaw(text);
  }

  void sendBackspace() => terminal.keyInput(TerminalKey.backspace);

  void sendTab() => terminal.keyInput(TerminalKey.tab);

  void sendEscape() => terminal.keyInput(TerminalKey.escape);

  void resizeTerminal(int width, int height) {
    _session?.resizeTerminal(width, height);
  }

  void clearBuffer() {
    terminal.eraseDisplay();
    terminal.setCursor(0, 0);
  }

  Future<void> reconnect() async {
    _attemptEpoch++;
    _notifySessionCancel();
    await _retireTransport();
    clearBuffer();
    state = state.copyWith(
      sessionStatus: SshSessionStatus.disconnected,
      clearLastErrorMessage: true,
      clearLastErrorType: true,
    );
    await connect();
  }

  Future<void> loadSavedCommands() async {
    state = state.copyWith(isLoadingSavedCommands: true);
    final cmds = await _savedCmdSvc.getAll(_routerId);
    if (_isDisposed || !mounted) return;
    state = state.copyWith(savedCommands: cmds, isLoadingSavedCommands: false);
  }

  Future<SaveResult> saveCommand(String name, String command) async {
    final cmd = SavedSshCommand(
      id: SavedSshCommand.generateId(_routerId),
      routerId: _routerId,
      name: name.trim(),
      command: command.trim(),
      createdAt: DateTime.now(),
    );
    final result = await _savedCmdSvc.save(_routerId, cmd);
    if (result == SaveResult.ok) {
      await loadSavedCommands();
    }
    return result;
  }

  Future<void> deleteSavedCommand(String id) async {
    await _savedCmdSvc.delete(_routerId, id);
    await loadSavedCommands();
  }

  Future<void> runSavedCommand(SavedSshCommand cmd) async {
    sendCommand(cmd.command);
    await _savedCmdSvc.updateLastRun(_routerId, cmd.id);
    await loadSavedCommands();
  }

  Future<int> importCommands(String jsonContent) async {
    final count = await _savedCmdSvc.importFromJson(_routerId, jsonContent);
    if (count > 0) {
      await loadSavedCommands();
    }
    return count;
  }

  @override
  void dispose() {
    _isDisposed = true;
    _attemptEpoch++;
    _notifySessionCancel();
    _sessionCancelSignal.dispose();
    _outputSub?.cancel();
    _outputSub = null;
    terminal.onOutput = null;
    terminal.onResize = null;
    _session?.disconnect();
    _session = null;
    super.dispose();
  }
}

extension SshSessionStatusX on SshSessionStatus {
  bool get isConnected => this == SshSessionStatus.connected;
}

typedef VoidCallback = void Function();

final sshConsoleControllerProvider = StateNotifierProvider.autoDispose
    .family<SshConsoleController, SshTerminalState, String>((ref, routerId) {
      final savedCmdSvc = ref.read(savedCommandsServiceProvider);
      return SshConsoleController(ref, routerId, savedCmdSvc);
    });
