// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import '../utils/ssh_key_validator.dart';
import 'interfaces/ssh_service_interface.dart';

class MockSshService implements ISshAuthCapableService {
  bool shouldSucceed;
  int mockExitCode;
  String mockStdout;
  String mockStderr;
  String? mockError;
  SshTransportErrorType? mockErrorType;
  final List<
    ({
      String host,
      String username,
      String password,
      int port,
      String command,
      SshAuthOptions authOptions,
    })
  >
  recordedCalls = [];

  MockSshService({
    this.shouldSucceed = true,
    this.mockExitCode = 0,
    this.mockStdout = 'OK',
    this.mockStderr = '',
    this.mockError,
    this.mockErrorType,
  });

  @override
  Future<SshCommandResult> executeCommand({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    recordedCalls.add((
      host: host,
      username: username,
      password: password,
      port: port,
      command: command,
      authOptions: const SshAuthOptions.password(),
    ));
    if (!shouldSucceed) {
      return SshCommandResult(
        exitCode: mockExitCode != 0 ? mockExitCode : -1,
        stdout: mockStdout,
        stderr: mockStderr,
        success: false,
        errorMessage: mockError ?? 'Mock SSH connection failed',
        errorType: mockErrorType,
        executionOutcome: SshExecutionOutcome.preDispatchFailure,
      );
    }
    return SshCommandResult(
      exitCode: mockExitCode,
      stdout: mockStdout,
      stderr: mockStderr,
      success: mockExitCode == 0,
      executionOutcome: mockExitCode == 0
          ? SshExecutionOutcome.executedZero
          : SshExecutionOutcome.executedNonZero,
      commandDispatched: true,
      exitStatusConfirmed: true,
    );
  }

  @override
  Future<SshCommandResult> executeCommandWithAuth({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
    SshAuthOptions authOptions = const SshAuthOptions.password(),
  }) async {
    if (authOptions.authMethod == SshAuthMethod.keyboardInteractive &&
        (!authOptions.isForegroundInteractive ||
            authOptions.onKeyboardInteractive == null)) {
      return const SshCommandResult(
        exitCode: -1,
        stdout: '',
        stderr: '',
        success: false,
        errorMessage:
            'Keyboard-interactive authentication requires foreground user input.',
        errorType: SshTransportErrorType.interactiveInputRequired,
        executionOutcome: SshExecutionOutcome.preDispatchFailure,
      );
    }

    if (authOptions.authMethod == SshAuthMethod.publicKey ||
        authOptions.authMethod == SshAuthMethod.publicKeyWithPasswordFallback) {
      final pem = authOptions.privateKeyPem?.trim() ?? '';
      if (pem.isEmpty) {
        return const SshCommandResult(
          exitCode: -1,
          stdout: '',
          stderr: '',
          success: false,
          errorMessage: 'No SSH private key configured for this profile.',
          errorType: SshTransportErrorType.authenticationFailed,
          executionOutcome: SshExecutionOutcome.preDispatchFailure,
        );
      }
      final inspected = await SshKeyValidator.inspectPemAsync(
        pem,
        passphrase: authOptions.keyPassphrase,
        timeout: timeout,
        isCancelled: authOptions.isCancelled,
        cancelSignal: authOptions.cancelSignal,
      );
      if (!inspected.isValid) {
        return SshCommandResult(
          exitCode: -1,
          stdout: '',
          stderr: '',
          success: false,
          errorMessage: inspected.errorMessage,
          errorType:
              inspected.errorKind == SshKeyErrorKind.passphraseRequired &&
                  !authOptions.isForegroundInteractive
              ? SshTransportErrorType.interactiveInputRequired
              : SshTransportErrorType.authenticationFailed,
          executionOutcome: SshExecutionOutcome.preDispatchFailure,
        );
      }
    }

    recordedCalls.add((
      host: host,
      username: username,
      password: password,
      port: port,
      command: command,
      authOptions: authOptions,
    ));

    if (!shouldSucceed) {
      return SshCommandResult(
        exitCode: mockExitCode != 0 ? mockExitCode : -1,
        stdout: mockStdout,
        stderr: mockStderr,
        success: false,
        errorMessage: mockError ?? 'Mock SSH connection failed',
        errorType: mockErrorType,
        executionOutcome: SshExecutionOutcome.preDispatchFailure,
      );
    }
    return SshCommandResult(
      exitCode: mockExitCode,
      stdout: mockStdout,
      stderr: mockStderr,
      success: mockExitCode == 0,
      executionOutcome: mockExitCode == 0
          ? SshExecutionOutcome.executedZero
          : SshExecutionOutcome.executedNonZero,
      commandDispatched: true,
      exitStatusConfirmed: true,
    );
  }
}
