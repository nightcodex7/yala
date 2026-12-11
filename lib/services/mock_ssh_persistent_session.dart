// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'package:dartssh2/dartssh2.dart';
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import '../utils/ssh_key_validator.dart';
import 'interfaces/ssh_persistent_session_interface.dart';
import 'interfaces/ssh_service_interface.dart';

class MockSshPersistentSession
    implements ISshConfigurablePersistentSession, ISshLivenessCheckableSession {
  final StreamController<String> _ctrl = StreamController<String>.broadcast();
  SshSessionStatus _status = SshSessionStatus.disconnected;
  int lastPort = 22;
  SshAuthMethod lastAuthMethod = SshAuthMethod.password;

  @override
  Stream<String> get outputStream => _ctrl.stream;

  @override
  SshSessionStatus get status => _status;

  @override
  bool get isConnected => _status == SshSessionStatus.connected;

  @override
  Future<SshConnectResult> connect({
    required String host,
    required String username,
    required String password,
    int port = 22,
    Duration connectTimeout = const Duration(seconds: 15),
  }) async {
    lastPort = port;
    lastAuthMethod = SshAuthMethod.password;
    _status = SshSessionStatus.connected;
    _ctrl.add('[Mock SSH session — Reviewer Mode]\r\n');
    _ctrl.add(
      'BusyBox v1.36.1 (2023-11-01 12:00:00 UTC) built-in shell (ash)\r\n',
    );
    _ctrl.add('root@OpenWrt:~# ');
    return const SshConnectResult(status: SshSessionStatus.connected);
  }

  @override
  Future<SshConnectResult> connectWithConfig({
    required String host,
    required String username,
    required String password,
    int port = 22,
    Duration connectTimeout = const Duration(seconds: 15),
    SshAuthOptions authOptions = const SshAuthOptions.password(),
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() ?? false) {
      _status = SshSessionStatus.disconnected;
      return const SshConnectResult(status: SshSessionStatus.disconnected);
    }

    // Preserve subclass connect() overrides (e.g. test spies) for default password auth.
    if (authOptions.authMethod == SshAuthMethod.password) {
      return connect(
        host: host,
        username: username,
        password: password,
        port: port,
        connectTimeout: connectTimeout,
      );
    }

    lastPort = port;
    lastAuthMethod = authOptions.authMethod;

    if (authOptions.authMethod == SshAuthMethod.publicKey ||
        authOptions.authMethod == SshAuthMethod.publicKeyWithPasswordFallback) {
      final pem = authOptions.privateKeyPem?.trim() ?? '';
      if (pem.isEmpty) {
        _status = SshSessionStatus.authFailed;
        return const SshConnectResult(
          status: SshSessionStatus.authFailed,
          errorType: SshTransportErrorType.authenticationFailed,
          errorMessage: 'No SSH private key configured for this profile.',
        );
      }
      final inspected = await SshKeyValidator.inspectPemAsync(
        pem,
        passphrase: authOptions.keyPassphrase,
      );
      if (!inspected.isValid) {
        _status = SshSessionStatus.authFailed;
        return SshConnectResult(
          status: SshSessionStatus.authFailed,
          errorType: SshTransportErrorType.authenticationFailed,
          errorMessage: inspected.errorMessage,
        );
      }
    } else if (authOptions.authMethod == SshAuthMethod.keyboardInteractive) {
      if (!authOptions.isForegroundInteractive ||
          authOptions.onKeyboardInteractive == null) {
        _status = SshSessionStatus.authFailed;
        return const SshConnectResult(
          status: SshSessionStatus.authFailed,
          errorType: SshTransportErrorType.interactiveInputRequired,
          errorMessage: 'Keyboard-interactive prompt unavailable.',
        );
      }
      final answers = await authOptions.onKeyboardInteractive!(
        SSHUserInfoRequest(
          'Mock Challenge',
          'Enter simulated verification code:',
          [SSHUserInfoPrompt('Verification code: ', false)],
        ),
      );
      if (answers == null || answers.length != 1) {
        _status = SshSessionStatus.authFailed;
        return const SshConnectResult(
          status: SshSessionStatus.authFailed,
          errorType: SshTransportErrorType.authenticationFailed,
          errorMessage: 'Keyboard-interactive challenge cancelled.',
        );
      }
    }

    if (isCancelled?.call() ?? false) {
      _status = SshSessionStatus.disconnected;
      return const SshConnectResult(status: SshSessionStatus.disconnected);
    }

    _status = SshSessionStatus.connected;
    _ctrl.add('[Mock SSH session — Reviewer Mode (port $port)]\r\n');
    _ctrl.add(
      'BusyBox v1.36.1 (2023-11-01 12:00:00 UTC) built-in shell (ash)\r\n',
    );
    _ctrl.add('root@OpenWrt:~# ');
    return const SshConnectResult(status: SshSessionStatus.connected);
  }

  @override
  void sendInput(String input) {
    if (!isConnected) return;
    _ctrl.add('$input\r\n');
    final trimmed = input.trim();
    if (trimmed == 'uptime') {
      _ctrl.add(
        ' 12:34:56 up 3 days,  2:15,  load average: 0.01, 0.05, 0.02\r\n',
      );
    } else if (trimmed == 'uname -a') {
      _ctrl.add(
        'Linux OpenWrt 6.1.64 #0 SMP Wed Nov 1 12:00:00 2023 aarch64 GNU/Linux\r\n',
      );
    } else {
      _ctrl.add('(mock output for: $input)\r\n');
    }
    _ctrl.add('root@OpenWrt:~# ');
  }

  @override
  void sendBytes(List<int> bytes) {
    if (!isConnected) return;
    if (bytes.length == 1 && bytes[0] == 3) {
      _ctrl.add('^C\r\nroot@OpenWrt:~# ');
    }
  }

  @override
  void sendCtrlC() => sendBytes([3]);

  @override
  void sendCtrlZ() => sendBytes([0x1A]);

  @override
  void sendArrowUp() => sendBytes([0x1B, 0x5B, 0x41]);

  @override
  void sendArrowDown() => sendBytes([0x1B, 0x5B, 0x42]);

  @override
  void sendArrowRight() => sendBytes([0x1B, 0x5B, 0x43]);

  @override
  void sendArrowLeft() => sendBytes([0x1B, 0x5B, 0x44]);

  @override
  void sendNewline() => sendBytes([0x0D]);

  @override
  void sendRaw(String text) {
    if (!isConnected) return;
    _ctrl.add(text);
  }

  @override
  void sendBackspace() {
    if (!isConnected) return;
    _ctrl.add('\b \b');
  }

  @override
  void sendTab() => sendBytes([0x09]);

  @override
  void sendEscape() => sendBytes([0x1B]);

  @override
  void resizeTerminal(int width, int height) {}

  @override
  Future<bool> checkConnectionAlive() async => isConnected;

  @override
  Future<void> disconnect() async {
    _status = SshSessionStatus.disconnected;
  }
}
