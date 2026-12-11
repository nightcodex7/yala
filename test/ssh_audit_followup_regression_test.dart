// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import 'package:yet_another_luci_app/modules/ssh_console/screens/ssh_config_screen.dart';
import 'package:yet_another_luci_app/modules/ssh_console/utils/ssh_key_file_importer.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_persistent_session_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/services/mock_biometric_auth_service.dart';
import 'package:yet_another_luci_app/services/mock_ssh_persistent_session.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/services/service_factory.dart';
import 'package:yet_another_luci_app/services/ssh_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/utils/app_lifecycle_coordinator.dart';
import 'package:yet_another_luci_app/utils/ssh_foreground_diagnostics.dart';
import 'package:yet_another_luci_app/utils/ssh_key_validator.dart';

import 'helpers/loopback_ssh_server.dart';

const String _regressionHostEd25519Pem = '''-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACDcsVOz6DZneKzuO1zxZ3dFzknaystztf/z9ov7MANFNAAAAJCCEeJHghHi
RwAAAAtzc2gtZWQyNTUxOQAAACDcsVOz6DZneKzuO1zxZ3dFzknaystztf/z9ov7MANFNA
AAAEAHTBETGbJscDqf6pHaYZsq66/ltg1g5XwwCjG6IozQiNyxU7PoNmd4rO47XPFnd0XO
SdrKy3O1//P2i/swA0U0AAAACXRlc3RAeWFsYQECAwQ=
-----END OPENSSH PRIVATE KEY-----''';

class _RegressionAuth implements IAuthService {
  @override
  String? sysauth = 'sid_audit';

  @override
  bool get isAuthenticated => sysauth != null && sysauth!.isNotEmpty;

  @override
  bool get useHttps => false;

  @override
  Future<void> logout() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RegressionApi implements IApiService {
  int dropbearPort = 22;
  int authCalls = 0;
  bool rpcVerifiedAfterRepair = false;

  @override
  Future<bool> autoFixPermissions(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async => false;

  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  }) async {
    if (object == 'uci' && method == 'get' && params?['config'] == 'dropbear') {
      return [
        0,
        {
          'values': {
            'cfg01': {
              '.type': 'dropbear',
              'enable': '1',
              'Port': '$dropbearPort',
            },
          },
        },
      ];
    }
    if (rpcVerifiedAfterRepair) {
      if (object == 'session' && method == 'access') {
        return [
          0,
          {
            'ubus': {
              'file': {
                'exec': ['/bin/sh'],
              },
              'uci': {
                'get': ['*'],
              },
              'system': {
                'info': ['*'],
              },
              'luci-rpc': {
                'getNetworkDevices': ['*'],
              },
            },
            'uci': {
              'read': ['*'],
            },
            'file': {
              '/bin/sh': ['exec'],
            },
            'yala': true,
          },
        ];
      }
      if (object == 'file' && method == 'exec') {
        return [
          0,
          {'code': 0, 'stdout': 'ok\n'},
        ];
      }
      return [
        0,
        {'values': {}},
      ];
    }
    if (object == 'file' && method == 'exec') {
      return [6];
    }
    return [6];
  }

  @override
  Future<AuthResult> authenticate(
    String ipAddress,
    String username,
    String password,
    bool useHttps,
  ) async {
    authCalls++;
    return const AuthResult(
      status: AuthStatus.success,
      token: 'sid_audit_post',
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LegacyNoEvidenceSshService implements ISshService {
  int calls = 0;
  final SshTransportErrorType errorType;

  _LegacyNoEvidenceSshService(this.errorType);

  @override
  Future<SshCommandResult> executeCommand({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    calls++;
    // Intentionally omits `executionOutcome` (dispatch evidence absent).
    return SshCommandResult(
      exitCode: -1,
      stdout: '',
      stderr: '',
      success: false,
      errorType: errorType,
      errorMessage: 'Legacy error $errorType',
    );
  }
}

class _ScriptedRepairSshService implements ISshAuthCapableService {
  final List<int> ports = [];
  final List<Duration> timeouts = [];
  Future<SshCommandResult> Function(int attempt, int port, Duration timeout)?
  onExecute;

  @override
  Future<SshCommandResult> executeCommand({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
  }) => executeCommandWithAuth(
    host: host,
    username: username,
    password: password,
    command: command,
    port: port,
    timeout: timeout,
  );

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
    ports.add(port);
    timeouts.add(timeout);
    if (onExecute != null) {
      return await onExecute!(ports.length, port, timeout);
    }
    return const SshCommandResult(
      exitCode: 0,
      stdout: 'OK\n',
      stderr: '',
      success: true,
      executionOutcome: SshExecutionOutcome.executedZero,
      commandDispatched: true,
      exitStatusConfirmed: true,
    );
  }
}

class _RegressionFactory extends ProductionServiceFactory {
  final ISshService ssh;
  final IBiometricAuthService biometric = MockBiometricAuthService();

  _RegressionFactory(this.ssh);

  @override
  ISshService createSshService() => ssh;

  @override
  ISshPersistentSession createSshPersistentSession() =>
      MockSshPersistentSession();

  @override
  IApiService createApiService() => _RegressionApi();

  @override
  IAuthService createAuthService() => _RegressionAuth();

  @override
  IBiometricAuthService createBiometricAuthService() => biometric;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const localNetChannel = MethodChannel(
    'com.nightcode.luci/local_network_permission',
  );
  const sshKeyImportChannel = MethodChannel(
    'com.nightcode.luci/ssh_key_import',
  );

  late AppState appState;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'YALA',
      packageName: 'com.nightcode.yala',
      version: '2.2.5',
      buildNumber: '220',
      buildSignature: '',
    );
    SecureStorageService.resetSshStorageStateForTesting();
    LocalNetworkPermissionService.resetDiagnosticsForTesting();
    AppLifecycleCoordinator.resetForTesting();
    SshKeyFileImporter.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(localNetChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(sshKeyImportChannel, null);

    appState = AppState.instance;
    await appState.initializationFuture;
    await appState.logout();
    await appState.routerService?.clearAllRouters();
    await appState.setReviewerMode(false);
    appState.setBiometricPreferencesForTesting(const BiometricPreferences());
    appState.setApiServiceForTesting(_RegressionApi());
    appState.setAuthServiceForTesting(_RegressionAuth());
    appState.resetSshCachesForTesting();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(localNetChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(sshKeyImportChannel, null);
    appState.cancelThroughputTimer();
    appState.setSelectedRouterForTesting(null);
    LocalNetworkPermissionService.resetDiagnosticsForTesting();
    AppLifecycleCoordinator.resetForTesting();
    SshKeyFileImporter.resetForTesting();
    SecureStorageService.resetSshStorageStateForTesting();
    ServiceContainer.configure(reviewerMode: false);
  });

  group('Step 1 Regression: Prevent SSH recovery from replaying commands', () {
    late OpenSSHEd25519KeyPair hostKey;

    setUpAll(() {
      hostKey =
          SSHKeyPair.fromPem(_regressionHostEd25519Pem).first
              as OpenSSHEd25519KeyPair;
    });

    test(
      'RealSshService classifies disconnect before exec vs lost exec ack vs disconnect after dispatch accurately',
      () async {
        final server = await LoopbackSshServer.start(hostKey: hostKey);
        server.allowPassword = true;
        server.expectedPassword = 'pw';
        addTearDown(() => server.close());

        final ssh = RealSshService();

        // 1. Disconnect BEFORE exec -> confirmed pre-dispatch failure
        server.dropBeforeAuthCompletes = true;
        final preExec = await ssh.executeCommandWithAuth(
          host: '127.0.0.1',
          username: 'root',
          password: 'pw',
          port: server.port,
          command: 'uci commit',
          timeout: const Duration(seconds: 4),
        );
        expect(preExec.success, isFalse);
        expect(preExec.commandDispatched, isFalse);
        expect(
          preExec.executionOutcome,
          SshExecutionOutcome.preDispatchFailure,
        );
        expect(preExec.isConfirmedPreExecFailure, isTrue);
        expect(preExec.isUncertainExecution, isFalse);
        expect(server.recordedCommands, isEmpty);

        // 2. Disconnect AFTER calling client.execute during channel-open (lost channel ack)
        server.dropBeforeAuthCompletes = false;
        server.dropOnChannelOpenWithoutAck = true;
        final lostChannelAck = await ssh.executeCommandWithAuth(
          host: '127.0.0.1',
          username: 'root',
          password: 'pw',
          port: server.port,
          command: 'uci commit',
          timeout: const Duration(seconds: 4),
        );
        expect(lostChannelAck.success, isFalse);
        expect(lostChannelAck.commandDispatched, isTrue);
        expect(
          lostChannelAck.executionOutcome,
          SshExecutionOutcome.disconnectedUncertain,
        );
        expect(lostChannelAck.isConfirmedPreExecFailure, isFalse);
        expect(lostChannelAck.isUncertainExecution, isTrue);

        // 3. Lost exec request ack (`exec` received by server, no SSH_MSG_CHANNEL_SUCCESS)
        server.dropOnChannelOpenWithoutAck = false;
        server.dropOnExecWithoutAck = true;
        final lostExecAck = await ssh.executeCommandWithAuth(
          host: '127.0.0.1',
          username: 'root',
          password: 'pw',
          port: server.port,
          command: 'fix_acl_once',
          timeout: const Duration(seconds: 4),
        );
        expect(lostExecAck.success, isFalse);
        expect(lostExecAck.commandDispatched, isTrue);
        expect(
          lostExecAck.executionOutcome,
          SshExecutionOutcome.disconnectedUncertain,
        );
        expect(lostExecAck.isConfirmedPreExecFailure, isFalse);
        expect(server.recordedCommands, ['fix_acl_once']);

        // 4. Disconnect after dispatch (`SSH_MSG_CHANNEL_SUCCESS` sent, no exit-status/EOF) using full repair script
        server.dropOnExecWithoutAck = false;
        server.dropAfterExecDispatch = true;
        final fullFixCmd =
            "sh -c '${'x' * 2800}'"; // > 2.8 KB script packet like repair script
        final afterDispatch = await ssh.executeCommandWithAuth(
          host: '127.0.0.1',
          username: 'root',
          password: 'pw',
          port: server.port,
          command: fullFixCmd,
          timeout: const Duration(seconds: 4),
        );
        expect(afterDispatch.success, isFalse);
        expect(afterDispatch.commandDispatched, isTrue);
        expect(afterDispatch.exitStatusConfirmed, isFalse);
        expect(
          afterDispatch.executionOutcome,
          SshExecutionOutcome.disconnectedUncertain,
        );
        expect(server.recordedCommands, ['fix_acl_once', fullFixCmd]);
      },
    );

    testWidgets(
      'Promoted Reproduction #1: autoFixPermissionsDetailed and installUhttpdModUbusViaSsh NEVER replay after dispatch/lost-ack and report uncertain outcome',
      (tester) async {
        final server = (await tester.runAsync(
          () => LoopbackSshServer.start(hostKey: hostKey),
        ))!;
        server.allowPassword = true;
        server.expectedPassword = 'secret';
        server.dropOnExecWithoutAck = true;
        addTearDown(() => server.close());

        final realSsh = RealSshService();
        final api = _RegressionApi()..dropbearPort = server.port;
        appState.setSshServiceForTesting(realSsh);
        appState.setApiServiceForTesting(api);

        final router = model.Router(
          id: 'http://127.0.0.1-root',
          ipAddress: '127.0.0.1',
          username: 'root',
          password: 'secret',
          useHttps: false,
        );
        appState.setSelectedRouterForTesting(router);
        appState.routerService?.setSelectedRouterInMemory(router);

        var diagCalls = 0;
        LocalNetworkPermissionService.diagnoseTargetOverrideForTesting =
            (host, port, {bool isFirstForegroundAttempt = false}) async {
              diagCalls++;
              return const LocalNetworkDiagnosticResult(
                status: LocalNetworkDiagnosticStatus.allowed,
              );
            };

        late BuildContext capturedCtx;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (ctx) {
                capturedCtx = ctx;
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        // 1. RPC repair hits lost exec acknowledgement -> MUST run ONCE and NEVER retry on Auto/port 22 or Local Network recovery!
        final repairRes = await tester.runAsync(
          () => appState.autoFixPermissionsDetailed(
            context: capturedCtx,
            forceRepair: true,
          ),
        );
        expect(repairRes?.success, isFalse);
        expect(
          repairRes?.failureReason,
          RpcRepairFailureReason.sshUncertainOutcome,
        );
        expect(server.recordedCommands, hasLength(1));
        expect(diagCalls, 0);
        expect(api.authCalls, 0);

        // 2. Even on disconnect AFTER dispatch (`SSH_MSG_CHANNEL_SUCCESS` then drop), pre-login setup executes ONCE cleanly!
        server.recordedCommands.clear();
        server.dropOnExecWithoutAck = false;
        server.dropAfterExecDispatch = true;
        final setupRes = await tester.runAsync(
          () => appState.installUhttpdModUbusViaSsh(
            ipAddress: '127.0.0.1',
            username: 'root',
            password: 'secret',
            useHttps: false,
            includeFullPermissionsAndPackages: false,
            sshPort: server.port,
            context: capturedCtx,
          ),
        );
        expect(setupRes?.success, isFalse);
        expect(
          setupRes?.failureReason,
          RpcRepairFailureReason.sshUncertainOutcome,
        );
        expect(server.recordedCommands, hasLength(1));
        expect(diagCalls, 0);
        expect(api.authCalls, 0);
      },
    );

    test(
      'Unified retry gate rejects legacy transports lacking dispatch evidence, enforces remaining deadline, cancels on router switch/background, and preserves Auto/Custom port rules',
      () async {
        // 1. Legacy transport without dispatch evidence -> 0 retries even when diagnostic returns allowed
        var diagCalls = 0;
        LocalNetworkPermissionService.diagnoseTargetOverrideForTesting =
            (host, port, {bool isFirstForegroundAttempt = false}) async {
              diagCalls++;
              return const LocalNetworkDiagnosticResult(
                status: LocalNetworkDiagnosticStatus.allowed,
              );
            };

        final legacy = _LegacyNoEvidenceSshService(
          SshTransportErrorType.connectionTimeout,
        );
        final legacyRes =
            await SshForegroundDiagnostics.executeCommandWithRecovery(
              host: '10.0.0.100',
              port: 22,
              runAttemptWithBudget: (budget) => legacy.executeCommand(
                host: '10.0.0.100',
                username: 'root',
                password: 'pw',
                command: 'id',
                timeout: budget,
              ),
            );
        expect(legacyRes.success, isFalse);
        expect(legacy.calls, 1);
        expect(diagCalls, 1);

        // 2. Genuine pre-exec EPERM failure passes shrunk remaining deadline into the single retry
        LocalNetworkPermissionService.resetDiagnosticsForTesting();
        LocalNetworkPermissionService.diagnoseTargetOverrideForTesting =
            (host, port, {bool isFirstForegroundAttempt = false}) async {
              await Future<void>.delayed(const Duration(milliseconds: 60));
              return const LocalNetworkDiagnosticResult(
                status: LocalNetworkDiagnosticStatus.allowed,
              );
            };

        final seenBudgets = <Duration>[];
        final preExecRecover =
            await SshForegroundDiagnostics.executeCommandWithRecovery(
              host: '10.0.0.100',
              port: 22,
              timeout: const Duration(milliseconds: 400),
              minRetryBudget: const Duration(milliseconds: 50),
              runAttemptWithBudget: (budget) async {
                seenBudgets.add(budget);
                if (seenBudgets.length == 1) {
                  return const SshCommandResult(
                    exitCode: -1,
                    stdout: '',
                    stderr: '',
                    success: false,
                    errorType: SshTransportErrorType.permissionDenied,
                    errorMessage: 'EPERM',
                    executionOutcome: SshExecutionOutcome.preDispatchFailure,
                    commandDispatched: false,
                  );
                }
                return const SshCommandResult(
                  exitCode: 0,
                  stdout: 'ok',
                  stderr: '',
                  success: true,
                  executionOutcome: SshExecutionOutcome.executedZero,
                  commandDispatched: true,
                  exitStatusConfirmed: true,
                );
              },
            );
        expect(preExecRecover.success, isTrue);
        expect(seenBudgets, hasLength(2));
        expect(seenBudgets[1], lessThan(seenBudgets[0]));

        // 3. Budget exhausted after diagnostic wait -> NO retry even when diagnostic returns allowed
        LocalNetworkPermissionService.resetDiagnosticsForTesting();
        LocalNetworkPermissionService.diagnoseTargetOverrideForTesting =
            (host, port, {bool isFirstForegroundAttempt = false}) async {
              await Future<void>.delayed(const Duration(milliseconds: 80));
              return const LocalNetworkDiagnosticResult(
                status: LocalNetworkDiagnosticStatus.allowed,
              );
            };
        var budgetExhaustAttempts = 0;
        final expiredRes =
            await SshForegroundDiagnostics.executeCommandWithRecovery(
              host: '10.0.0.100',
              port: 22,
              timeout: const Duration(milliseconds: 60),
              minRetryBudget: const Duration(milliseconds: 10),
              runAttemptWithBudget: (_) async {
                budgetExhaustAttempts++;
                return const SshCommandResult(
                  exitCode: -1,
                  stdout: '',
                  stderr: '',
                  success: false,
                  errorType: SshTransportErrorType.permissionDenied,
                  errorMessage: 'EPERM',
                  executionOutcome: SshExecutionOutcome.preDispatchFailure,
                  commandDispatched: false,
                );
              },
            );
        expect(expiredRes.success, isFalse);
        expect(budgetExhaustAttempts, 1);

        // 4. Shared eligibility cancels retry when scope invalidates (router switch or app backgrounding)
        expect(
          SshForegroundDiagnostics.canRetryCommandFailure(
            const SshCommandResult(
              exitCode: -1,
              stdout: '',
              stderr: '',
              success: false,
              errorType: SshTransportErrorType.connectionRefused,
              executionOutcome: SshExecutionOutcome.preDispatchFailure,
              commandDispatched: false,
            ),
            isScopeValid: false,
            remainingBudget: const Duration(seconds: 30),
          ),
          isFalse,
        );

        // Retry cancellation when app backgrounds during pending diagnostic before retry
        LocalNetworkPermissionService.resetDiagnosticsForTesting();
        final routerA = model.Router(
          id: 'router_a',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'pw',
          useHttps: false,
        );
        appState.setSelectedRouterForTesting(routerA);
        appState.routerService?.setSelectedRouterInMemory(routerA);
        final startBgEpoch = appState.lifecycleBackgroundEpoch;

        final diagCompleter = Completer<LocalNetworkDiagnosticResult>();
        LocalNetworkPermissionService.diagnoseTargetOverrideForTesting =
            (_, _, {bool isFirstForegroundAttempt = false}) =>
                diagCompleter.future;

        var bgRetryCalls = 0;
        final bgFuture = SshForegroundDiagnostics.executeCommandWithRecovery(
          host: '10.0.0.100',
          port: 22,
          isScopeValid: () =>
              appState.selectedRouter?.id == 'router_a' &&
              appState.lifecycleBackgroundEpoch == startBgEpoch,
          runAttemptWithBudget: (_) async {
            bgRetryCalls++;
            return const SshCommandResult(
              exitCode: -1,
              stdout: '',
              stderr: '',
              success: false,
              errorType: SshTransportErrorType.permissionDenied,
              errorMessage: 'EPERM',
              executionOutcome: SshExecutionOutcome.preDispatchFailure,
              commandDispatched: false,
            );
          },
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        appState.handleAppBackground();
        diagCompleter.complete(
          const LocalNetworkDiagnosticResult(
            status: LocalNetworkDiagnosticStatus.allowed,
          ),
        );
        final bgRes = await bgFuture;
        expect(bgRes.success, isFalse);
        expect(bgRetryCalls, 1);

        // 5. Auto-port 22 fallback retries pre-exec connectionRefused once, never retries legacy/dispatched,
        // and Custom port never probes Dropbear or falls back to 22.
        await appState.handleAppResume();
        final repairSsh = _ScriptedRepairSshService();
        final api = _RegressionApi()..dropbearPort = 2444;
        appState.setSshServiceForTesting(repairSsh);
        appState.setApiServiceForTesting(api);

        // Pre-exec refusal on Auto 2444 -> falls back once to 22
        repairSsh.onExecute = (attempt, port, budget) async {
          if (port == 2444) {
            return const SshCommandResult(
              exitCode: -1,
              stdout: '',
              stderr: '',
              success: false,
              errorType: SshTransportErrorType.connectionRefused,
              executionOutcome: SshExecutionOutcome.preDispatchFailure,
              commandDispatched: false,
            );
          }
          api.rpcVerifiedAfterRepair = true;
          return const SshCommandResult(
            exitCode: 0,
            stdout: 'YALA_PERMISSIONS_OK\n',
            stderr: '',
            success: true,
            executionOutcome: SshExecutionOutcome.executedZero,
            commandDispatched: true,
            exitStatusConfirmed: true,
          );
        };
        final autoRecovered = await appState.autoFixPermissionsDetailed(
          forceRepair: true,
        );
        expect(autoRecovered.success, isTrue);
        expect(repairSsh.ports, [2444, 22]);

        // Custom port 2345 refusal -> zero Dropbear RPCs & stays [2345]
        repairSsh.ports.clear();
        await appState.saveSshProfileConfig(
          SshProfileConfig(
            routerId: routerA.id,
            portMode: SshPortMode.custom,
            customPort: 2345,
          ),
        );
        repairSsh.onExecute = (_, _, _) async => const SshCommandResult(
          exitCode: -1,
          stdout: '',
          stderr: '',
          success: false,
          errorType: SshTransportErrorType.connectionRefused,
          executionOutcome: SshExecutionOutcome.preDispatchFailure,
          commandDispatched: false,
        );
        final customFail = await appState.autoFixPermissionsDetailed(
          forceRepair: true,
        );
        expect(customFail.success, isFalse);
        expect(repairSsh.ports, [2345]);
      },
    );
  });

  group('Step 2 Regression: Bounded, Cancellable Key Import', () {
    late Directory testRoot;
    late Directory appTempDir;
    late Directory userDocsDir;

    setUp(() {
      testRoot = Directory.systemTemp.createTempSync('yala_audit_import_');
      appTempDir = Directory('${testRoot.path}/app_tmp')..createSync();
      userDocsDir = Directory('${testRoot.path}/docs')..createSync();
      SshKeyFileImporter.tempDirectoryOverrideForTesting = () async =>
          appTempDir;
    });

    tearDown(() {
      if (testRoot.existsSync()) {
        testRoot.deleteSync(recursive: true);
      }
    });

    test(
      'iOS dedicated security-scoped channel supports extensionless/pem files, overflow detection, and immediate cancellation on stalled read without temp copies',
      () async {
        SshKeyFileImporter.simulateIosChannelForTesting = true;

        final invokedMethods = <String>[];
        String? cancelledAttemptId;
        final stalledImportPending = Completer<dynamic>();

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(sshKeyImportChannel, (call) async {
              invokedMethods.add(call.method);
              final args = Map<Object?, Object?>.from(
                call.arguments as Map<Object?, Object?>,
              );
              if (call.method == 'pickAndReadPrivateKey') {
                final attemptId = args['attemptId'] as String;
                if (attemptId == 'cancel_stalled_case' ||
                    invokedMethods
                            .where((m) => m == 'pickAndReadPrivateKey')
                            .length ==
                        3) {
                  return stalledImportPending.future;
                }
                if (invokedMethods
                        .where((m) => m == 'pickAndReadPrivateKey')
                        .length ==
                    2) {
                  return <String, Object>{'status': 'tooLarge'};
                }
                return <String, Object>{
                  'status': 'success',
                  'bytes': Uint8List.fromList(
                    utf8.encode(_regressionHostEd25519Pem),
                  ),
                };
              }
              if (call.method == 'cancelImport') {
                cancelledAttemptId = args['attemptId'] as String?;
                return true;
              }
              return null;
            });

        // 1. Success without temp file creation
        final okRes = await SshKeyFileImporter.pickAndReadPrivateKey(
          isScopeValid: () => true,
        );
        expect(okRes.isSuccess, isTrue);
        expect(okRes.content, _regressionHostEd25519Pem);

        // 2. Oversized reported by bounded coordinated read
        final bigRes = await SshKeyFileImporter.pickAndReadPrivateKey(
          isScopeValid: () => true,
        );
        expect(bigRes.isSuccess, isFalse);
        expect(bigRes.errorMessage, contains('256 KB'));

        // 3. Promoted Reproduction #2: stalled iOS coordinated read cancels immediately on router switch / close
        final cancelTrigger = SshPromptCancelTrigger();
        var scopeValid = true;
        final lateFuture = SshKeyFileImporter.pickAndReadPrivateKey(
          isScopeValid: () => scopeValid,
          cancelSignal: cancelTrigger,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        scopeValid = false;
        cancelTrigger.cancel();
        cancelTrigger.dispose();

        final invalidated = await lateFuture.timeout(
          const Duration(milliseconds: 250),
        );
        expect(invalidated.wasInvalidated, isTrue);
        expect(cancelledAttemptId, isNotNull);

        // Late completion of stalled native read is harmlessly ignored
        stalledImportPending.complete(<String, Object>{
          'status': 'success',
          'bytes': Uint8List.fromList(utf8.encode(_regressionHostEd25519Pem)),
        });
      },
    );

    test(
      'Platform picker accepts exact 256 KiB limit, rejects 256 KiB + 1 with omitted size metadata, cancels stalled stream immediately, and cleans ONLY owned staging copy',
      () async {
        final unrelatedTemp = File('${appTempDir.path}/keep_unrelated.txt')
          ..writeAsStringSync('neighbor-temp');
        final sourceDoc = File('${userDocsDir.path}/id_ed25519')
          ..writeAsStringSync(_regressionHostEd25519Pem);

        // 1. Exact 256 KiB limit (`maxPemBytes`) succeeds when size metadata is omitted
        const exactPaddingNeeded =
            SshKeyValidator.maxPemBytes - _regressionHostEd25519Pem.length;
        final exactLimitPem =
            '$_regressionHostEd25519Pem${' ' * exactPaddingNeeded}';
        expect(utf8.encode(exactLimitPem).length, SshKeyValidator.maxPemBytes);

        final exactCopy = File('${appTempDir.path}/exact_key')
          ..writeAsStringSync('placeholder');
        SshKeyFileImporter.pickDocumentOverrideForTesting = () async =>
            SshKeyPickedDocument(
              path: exactCopy.path,
              readReportedLength: () => 0,
              openByteStream: () => Stream.fromIterable([
                utf8.encode(exactLimitPem.substring(0, 100000)),
                utf8.encode(exactLimitPem.substring(100000)),
              ]),
            );
        final exactRes = await SshKeyFileImporter.pickAndReadPrivateKey(
          isScopeValid: () => true,
        );
        expect(exactRes.isSuccess, isTrue);
        expect(exactRes.content!.length, SshKeyValidator.maxPemBytes);
        expect(exactCopy.existsSync(), isFalse);
        expect(unrelatedTemp.existsSync(), isTrue);

        // 2. Exact limit + 1 byte overflows without reading beyond limit + 1
        final overLimitBytes = Uint8List.fromList([
          ...utf8.encode(exactLimitPem),
          0x20, // byte 262,145
        ]);
        final overflowCopy = File('${appTempDir.path}/over_key')
          ..writeAsStringSync('over');
        SshKeyFileImporter.pickDocumentOverrideForTesting = () async =>
            SshKeyPickedDocument(
              path: overflowCopy.path,
              readReportedLength: () => null,
              openByteStream: () => Stream.fromIterable([
                overLimitBytes.sublist(0, 200000),
                overLimitBytes.sublist(200000), // pushes over limit -> rejects!
              ]),
            );
        final overRes = await SshKeyFileImporter.pickAndReadPrivateKey(
          isScopeValid: () => true,
        );
        expect(overRes.isSuccess, isFalse);
        expect(overRes.errorMessage, contains('256 KB'));
        expect(overflowCopy.existsSync(), isFalse);
        expect(unrelatedTemp.existsSync(), isTrue);

        // 3. Stalled stream returns invalidated immediately on cancel & cleans ONLY owned staging copy
        final stalledCopy = File('${appTempDir.path}/stalled_id_rsa')
          ..writeAsStringSync('stalled');
        final cancelHangingCompleter = Completer<void>();
        final stalledController = StreamController<List<int>>(
          onCancel: () => cancelHangingCompleter.future,
        );
        addTearDown(() async {
          if (!cancelHangingCompleter.isCompleted) {
            cancelHangingCompleter.complete();
          }
          await stalledController.close();
        });

        SshKeyFileImporter.pickDocumentOverrideForTesting = () async =>
            SshKeyPickedDocument(
              path: stalledCopy.path,
              openByteStream: () => stalledController.stream,
            );

        final cancelTrigger = SshPromptCancelTrigger();
        var scopeValid = true;
        final stalledFuture = SshKeyFileImporter.pickAndReadPrivateKey(
          isScopeValid: () => scopeValid,
          cancelSignal: cancelTrigger,
        );
        stalledController.add(utf8.encode('-----BEGIN OPENSSH'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        scopeValid = false;
        cancelTrigger.cancel();
        cancelTrigger.dispose();

        final stalledRes = await stalledFuture.timeout(
          const Duration(milliseconds: 250),
        );
        expect(stalledRes.wasInvalidated, isTrue);
        expect(stalledCopy.existsSync(), isFalse);
        expect(unrelatedTemp.existsSync(), isTrue);
        expect(sourceDoc.existsSync(), isTrue);

        // 4. Document marked isOwnedTempCopy: false is NEVER deleted even if inside temp dir
        final nonOwnedCopy = File('${appTempDir.path}/user_kept_key')
          ..writeAsStringSync(_regressionHostEd25519Pem);
        SshKeyFileImporter.pickDocumentOverrideForTesting = () async =>
            SshKeyPickedDocument(
              path: nonOwnedCopy.path,
              isOwnedTempCopy: false,
            );
        final keepRes = await SshKeyFileImporter.pickAndReadPrivateKey(
          isScopeValid: () => true,
        );
        expect(keepRes.isSuccess, isTrue);
        expect(nonOwnedCopy.existsSync(), isTrue);

        // 5. Binary / non-UTF8 invalid content rejects and deletes owned temp copy
        final badBinaryCopy = File('${appTempDir.path}/bad_bin')
          ..writeAsBytesSync(const [0x2d, 0x00, 0xff]);
        SshKeyFileImporter.pickDocumentOverrideForTesting = () async =>
            SshKeyPickedDocument(path: badBinaryCopy.path);
        final badRes = await SshKeyFileImporter.pickAndReadPrivateKey(
          isScopeValid: () => true,
        );
        expect(badRes.isSuccess, isFalse);
        expect(badRes.errorMessage, contains('binary'));
        expect(badBinaryCopy.existsSync(), isFalse);

        // 6. Cancellation during picker selection returns wasCancelled
        SshKeyFileImporter.pickDocumentOverrideForTesting = () async => null;
        final cancelPickRes = await SshKeyFileImporter.pickAndReadPrivateKey(
          isScopeValid: () => true,
        );
        expect(cancelPickRes.wasCancelled, isTrue);
        expect(cancelPickRes.wasInvalidated, isFalse);
      },
    );

    testWidgets(
      'SshConfigScreen transient Files sheet leaves import active, validates and saves imported key, and leaving Configure during stalled read cancels cleanly',
      (tester) async {
        final ssh = _ScriptedRepairSshService();
        ServiceContainer.instance.setFactory(_RegressionFactory(ssh));
        final router = model.Router(
          id: 'http://10.0.0.100-root',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'pw',
          useHttps: false,
        );
        appState.setSelectedRouterForTesting(router);
        appState.routerService?.setSelectedRouterInMemory(router);

        // Phase 1: Transient Files sheet (`inactive` during picker) succeeds, stages key, and saves cleanly
        final importCopy = File('${appTempDir.path}/id_ed25519')
          ..writeAsStringSync(_regressionHostEd25519Pem);
        SshKeyFileImporter.pickDocumentOverrideForTesting = () async {
          expect(
            AppLifecycleCoordinator.isKindActive(
              TransientSystemUiKind.filePicker,
            ),
            isTrue,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          return SshKeyPickedDocument(path: importCopy.path);
        };

        tester.view.physicalSize = const Size(540, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [appStateProvider.overrideWith((ref) => appState)],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SshConfigScreen(
                biometricallyVerified: true,
                expectedRouterId: 'http://10.0.0.100-root',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byType(DropdownButtonFormField<SshAuthMethod>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Private Key (.pem)').last);
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('Import .pem File'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.text('Import .pem File'));
        await tester.tap(find.text('Import .pem File'));
        for (var i = 0; i < 30; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
          if (!importCopy.existsSync() &&
              find.textContaining('ssh-ed25519').evaluate().isNotEmpty) {
            break;
          }
        }
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(importCopy.existsSync(), isFalse);
        expect(find.textContaining('ssh-ed25519'), findsOneWidget);

        // Reject invalid non-key UTF-8 content via SshKeyValidator on import
        final badKeyTextCopy = File('${appTempDir.path}/id_bad')
          ..writeAsStringSync('not a valid openssh private key');
        SshKeyFileImporter.pickDocumentOverrideForTesting = () async =>
            SshKeyPickedDocument(path: badKeyTextCopy.path);
        await tester.ensureVisible(find.text('Replace .pem File'));
        await tester.tap(find.text('Replace .pem File'));
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
          if (!badKeyTextCopy.existsSync() &&
              find.textContaining('Unsupported').evaluate().isNotEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();
        expect(badKeyTextCopy.existsSync(), isFalse);
        expect(find.textContaining('ssh-ed25519'), findsOneWidget);

        // Save flows through cleanly for the imported extensionless key
        final saveBtn = find.widgetWithText(FilledButton, 'Save').first;
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
          final stored = await appState.readSshProfileConfig(router.id);
          if (stored.config?.hasPrivateKey == true) {
            break;
          }
        }
        final savedCfg = await appState.readSshProfileConfig(router.id);
        expect(savedCfg.config?.hasPrivateKey, isTrue);
        expect(savedCfg.config?.keyTypeSummary, 'ssh-ed25519');

        // Phase 2: Leaving Configure while a second import stream is stalled cancels cleanly
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appStateProvider.overrideWith((ref) => appState)],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SshConfigScreen(
                biometricallyVerified: true,
                expectedRouterId: 'http://10.0.0.100-root',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final stalledCopy = File('${appTempDir.path}/id_rsa_stalled')
          ..writeAsStringSync('stalled');
        final stalledController = StreamController<List<int>>.broadcast();
        addTearDown(stalledController.close);
        SshKeyFileImporter.pickDocumentOverrideForTesting = () async =>
            SshKeyPickedDocument(
              path: stalledCopy.path,
              openByteStream: () => stalledController.stream,
            );

        await tester.scrollUntilVisible(
          find.text('Replace .pem File'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.text('Replace .pem File'));
        await tester.tap(find.text('Replace .pem File'));
        await tester.pump();
        stalledController.add(utf8.encode('-----BEGIN'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );

        // Dispose Configure mid-stalled-read -> must cancel & delete staging copy cleanly without exception
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump();
        expect(stalledCopy.existsSync(), isFalse);
      },
    );
  });

  group('Step 3 Regression: Definitive iOS Network Diagnostic', () {
    test(
      'distinguishes .satisfied+refusal, .satisfied+timeout, temporary denial->.ready, persistent denial, generic EPERM, inconclusive errors, and cancellation while pending',
      () async {
        LocalNetworkPermissionService.simulateIosChannelForTesting = true;

        String? activeDiagProbeId;
        String? cancelledDiagProbeId;
        late Map<String, Object> nextNativeDiagResponse;
        var holdDiagPending = false;
        Completer<dynamic>? pendingDiagCompleter;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(localNetChannel, (call) async {
              final args = Map<Object?, Object?>.from(
                call.arguments as Map<Object?, Object?>,
              );
              if (call.method == 'diagnoseLocalNetworkAccess') {
                activeDiagProbeId = args['probeId'] as String?;
                if (holdDiagPending) {
                  pendingDiagCompleter = Completer<dynamic>();
                  return pendingDiagCompleter!.future;
                }
                return nextNativeDiagResponse;
              }
              if (call.method == 'cancelLocalNetworkDiagnostic') {
                cancelledDiagProbeId = args['probeId'] as String?;
                return true;
              }
              return null;
            });

        // 0. SSH success -> 0 diagnostic probes
        activeDiagProbeId = null;
        final okRes = await SshForegroundDiagnostics.executeCommandWithRecovery(
          host: '10.0.0.100',
          port: 22,
          runAttemptWithBudget: (_) async => const SshCommandResult(
            exitCode: 0,
            stdout: 'root\n',
            stderr: '',
            success: true,
            executionOutcome: SshExecutionOutcome.executedZero,
            commandDispatched: true,
            exitStatusConfirmed: true,
          ),
        );
        expect(okRes.success, isTrue);
        expect(activeDiagProbeId, isNull);

        // 1. `.satisfied` followed by connection refusal -> maps to connectionRefused, 0 retries, NOT localNetworkDenied
        nextNativeDiagResponse = <String, Object>{
          'status': 'connectionRefused',
          'posixErrno': 61,
          'isVpnActive': false,
        };
        var refusedCalls = 0;
        final refusedRes =
            await SshForegroundDiagnostics.executeCommandWithRecovery(
              host: '10.0.0.100',
              port: 2222,
              runAttemptWithBudget: (_) async {
                refusedCalls++;
                return const SshCommandResult(
                  exitCode: -1,
                  stdout: '',
                  stderr: '',
                  success: false,
                  errorType: SshTransportErrorType.hostUnreachable,
                  errorMessage: 'Unreachable',
                  executionOutcome: SshExecutionOutcome.preDispatchFailure,
                  commandDispatched: false,
                );
              },
            );
        expect(refusedCalls, 1);
        expect(refusedRes.errorType, SshTransportErrorType.connectionRefused);

        // 2. `.satisfied` followed by silent timeout -> maps to connectionTimeout, 0 retries
        nextNativeDiagResponse = <String, Object>{
          'status': 'timeout',
          'isVpnActive': false,
        };
        var timedOutCalls = 0;
        final timeoutRes =
            await SshForegroundDiagnostics.executeCommandWithRecovery(
              host: '10.0.0.100',
              port: 22,
              runAttemptWithBudget: (_) async {
                timedOutCalls++;
                return const SshCommandResult(
                  exitCode: -1,
                  stdout: '',
                  stderr: '',
                  success: false,
                  errorType: SshTransportErrorType.permissionDenied,
                  errorMessage: 'EPERM',
                  executionOutcome: SshExecutionOutcome.preDispatchFailure,
                  commandDispatched: false,
                );
              },
            );
        expect(timedOutCalls, 1);
        expect(timeoutRes.errorType, SshTransportErrorType.connectionTimeout);

        // 3. Generic socket EPERM WITHOUT `.localNetworkDenied` does NOT become localNetworkDenied
        nextNativeDiagResponse = <String, Object>{
          'status': 'permissionDenied',
          'posixErrno': 1,
          'isVpnActive': false,
        };
        final genericPermRes =
            await SshForegroundDiagnostics.executeCommandWithRecovery(
              host: '10.0.0.100',
              port: 22,
              runAttemptWithBudget: (_) async => const SshCommandResult(
                exitCode: -1,
                stdout: '',
                stderr: '',
                success: false,
                errorType: SshTransportErrorType.permissionDenied,
                errorMessage: 'Socket EPERM',
                executionOutcome: SshExecutionOutcome.preDispatchFailure,
                commandDispatched: false,
              ),
            );
        expect(
          genericPermRes.errorType,
          SshTransportErrorType.permissionDenied,
        );
        expect(genericPermRes.errorMessage, 'Socket EPERM');
        expect(
          LocalNetworkPermissionService.isLocalNetworkDeniedThisSession,
          isFalse,
        );

        // 4. Persistent `.localNetworkDenied` -> localNetworkDenied, consumes first recovery
        nextNativeDiagResponse = <String, Object>{
          'status': 'denied',
          'unsatisfiedReason': 'localNetworkDenied',
          'isVpnActive': false,
        };
        final deniedRes =
            await SshForegroundDiagnostics.executeCommandWithRecovery(
              host: '10.0.0.100',
              port: 22,
              runAttemptWithBudget: (_) async => const SshCommandResult(
                exitCode: -1,
                stdout: '',
                stderr: '',
                success: false,
                errorType: SshTransportErrorType.permissionDenied,
                errorMessage: 'EPERM',
                executionOutcome: SshExecutionOutcome.preDispatchFailure,
                commandDispatched: false,
              ),
            );
        expect(deniedRes.errorType, SshTransportErrorType.localNetworkDenied);
        expect(
          LocalNetworkPermissionService.isLocalNetworkDeniedThisSession,
          isTrue,
        );

        // 5. Temporary denial followed by `.ready` (`allowed`) -> retries ONCE only on confirmed pre-exec!
        LocalNetworkPermissionService.resetDiagnosticsForTesting();
        LocalNetworkPermissionService.simulateIosChannelForTesting = true;
        nextNativeDiagResponse = <String, Object>{
          'status': 'allowed',
          'isVpnActive': false,
        };
        var recoverAttempts = 0;
        final recoveredRes =
            await SshForegroundDiagnostics.executeCommandWithRecovery(
              host: '10.0.0.100',
              port: 22,
              runAttemptWithBudget: (_) async {
                recoverAttempts++;
                if (recoverAttempts == 1) {
                  return const SshCommandResult(
                    exitCode: -1,
                    stdout: '',
                    stderr: '',
                    success: false,
                    errorType: SshTransportErrorType.permissionDenied,
                    errorMessage: 'EPERM',
                    executionOutcome: SshExecutionOutcome.preDispatchFailure,
                    commandDispatched: false,
                  );
                }
                return const SshCommandResult(
                  exitCode: 0,
                  stdout: 'root\n',
                  stderr: '',
                  success: true,
                  executionOutcome: SshExecutionOutcome.executedZero,
                  commandDispatched: true,
                  exitStatusConfirmed: true,
                );
              },
            );
        expect(recoverAttempts, 2);
        expect(recoveredRes.success, isTrue);

        // 6. Cancellation while diagnostics are pending cancels native probe immediately & preserves original error
        LocalNetworkPermissionService.resetDiagnosticsForTesting();
        LocalNetworkPermissionService.simulateIosChannelForTesting = true;
        holdDiagPending = true;
        activeDiagProbeId = null;
        cancelledDiagProbeId = null;

        var scopeValid = true;
        final cancelFuture =
            SshForegroundDiagnostics.executeCommandWithRecovery(
              host: '10.0.0.100',
              port: 22,
              isScopeValid: () => scopeValid,
              runAttemptWithBudget: (_) async => const SshCommandResult(
                exitCode: -1,
                stdout: '',
                stderr: '',
                success: false,
                errorType: SshTransportErrorType.hostUnreachable,
                errorMessage: 'Original unreachable',
                executionOutcome: SshExecutionOutcome.preDispatchFailure,
                commandDispatched: false,
              ),
            );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(activeDiagProbeId, isNotNull);
        scopeValid = false;

        final cancelledRes = await cancelFuture.timeout(
          const Duration(milliseconds: 250),
        );
        expect(cancelledDiagProbeId, activeDiagProbeId);
        expect(cancelledRes.errorType, SshTransportErrorType.hostUnreachable);
        expect(cancelledRes.errorMessage, 'Original unreachable');
        if (pendingDiagCompleter != null &&
            !pendingDiagCompleter!.isCompleted) {
          pendingDiagCompleter!.complete(<String, Object>{
            'status': 'unknown',
            'cancelled': true,
          });
        }

        // 7. Inconclusive diagnostic (`unknown` even with `isVpnActive: true`) preserves original error
        holdDiagPending = false;
        nextNativeDiagResponse = <String, Object>{
          'status': 'unknown',
          'isVpnActive': true,
        };
        final inconclusiveRes =
            await SshForegroundDiagnostics.executeCommandWithRecovery(
              host: '10.0.0.100',
              port: 22,
              runAttemptWithBudget: (_) async => const SshCommandResult(
                exitCode: -1,
                stdout: '',
                stderr: '',
                success: false,
                errorType: SshTransportErrorType.hostUnreachable,
                errorMessage: 'Original host error',
                executionOutcome: SshExecutionOutcome.preDispatchFailure,
                commandDispatched: false,
              ),
            );
        expect(
          inconclusiveRes.errorType,
          SshTransportErrorType.hostUnreachable,
        );
        expect(inconclusiveRes.errorMessage, 'Original host error');
      },
    );
  });
}
