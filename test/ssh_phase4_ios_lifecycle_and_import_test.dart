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
import 'package:yet_another_luci_app/modules/ssh_console/controllers/ssh_console_controller.dart';
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import 'package:yet_another_luci_app/modules/ssh_console/screens/ssh_config_screen.dart';
import 'package:yet_another_luci_app/modules/ssh_console/screens/ssh_console_screen.dart';
import 'package:yet_another_luci_app/modules/ssh_console/utils/ssh_key_file_importer.dart';
import 'package:yet_another_luci_app/screens/main_screen.dart';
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
import 'package:yet_another_luci_app/services/ssh_persistent_session.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/utils/app_lifecycle_coordinator.dart';
import 'package:yet_another_luci_app/utils/ssh_foreground_diagnostics.dart';

import 'helpers/loopback_ssh_server.dart';

const String _phase4Ed25519Pem = '''-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACDcsVOz6DZneKzuO1zxZ3dFzknaystztf/z9ov7MANFNAAAAJCCEeJHghHi
RwAAAAtzc2gtZWQyNTUxOQAAACDcsVOz6DZneKzuO1zxZ3dFzknaystztf/z9ov7MANFNA
AAAEAHTBETGbJscDqf6pHaYZsq66/ltg1g5XwwCjG6IozQiNyxU7PoNmd4rO47XPFnd0XO
SdrKy3O1//P2i/swA0U0AAAACXRlc3RAeWFsYQECAwQ=
-----END OPENSSH PRIVATE KEY-----''';

class _Phase4Auth implements IAuthService {
  @override
  String? sysauth = 'sid_phase4';

  @override
  bool get isAuthenticated => sysauth != null && sysauth!.isNotEmpty;

  @override
  bool get useHttps => false;

  @override
  Future<void> logout() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Phase4Api implements IApiService {
  int repairExecCalls = 0;
  Future<bool> Function()? onAutoFixPermissions;

  @override
  Future<bool> autoFixPermissions(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    repairExecCalls++;
    if (onAutoFixPermissions != null) {
      return await onAutoFixPermissions!();
    }
    return false;
  }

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
            'cfg01': {'.type': 'dropbear', 'enable': '1', 'Port': '22'},
          },
        },
      ];
    }
    if (object == 'file' && method == 'exec') {
      repairExecCalls++;
      return [6]; // Restricted -> forces SSH fallback
    }
    return [6];
  }

  @override
  Future<AuthResult> authenticate(
    String ipAddress,
    String username,
    String password,
    bool useHttps,
  ) async => const AuthResult(status: AuthStatus.success, token: 'sid_phase4');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Phase4SshService implements ISshAuthCapableService {
  int calls = 0;
  Future<SshCommandResult> Function(int attempt)? onExecute;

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
    calls++;
    if (onExecute != null) {
      return onExecute!(calls);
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
  }
}

class _ControlledPhase4Session
    implements ISshConfigurablePersistentSession, ISshLivenessCheckableSession {
  final StreamController<String> _ctrl = StreamController<String>.broadcast();
  SshSessionStatus _status = SshSessionStatus.disconnected;
  bool alive = true;
  int checkAliveCalls = 0;
  int disconnectCalls = 0;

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
    _status = SshSessionStatus.connected;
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
  }) => connect(
    host: host,
    username: username,
    password: password,
    port: port,
    connectTimeout: connectTimeout,
  );

  void emitOutput(String text) => _ctrl.add(text);

  @override
  Future<bool> checkConnectionAlive() async {
    checkAliveCalls++;
    return isConnected && alive;
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    _status = SshSessionStatus.disconnected;
  }

  @override
  void resizeTerminal(int width, int height) {}

  @override
  void sendArrowDown() {}

  @override
  void sendArrowLeft() {}

  @override
  void sendArrowRight() {}

  @override
  void sendArrowUp() {}

  @override
  void sendBackspace() {}

  @override
  void sendBytes(List<int> bytes) {}

  @override
  void sendCtrlC() {}

  @override
  void sendCtrlZ() {}

  @override
  void sendEscape() {}

  @override
  void sendInput(String input) {}

  @override
  void sendNewline() {}

  @override
  void sendRaw(String text) {}

  @override
  void sendTab() {}
}

class _Phase4Factory extends ProductionServiceFactory {
  final ISshService ssh;
  final ISshPersistentSession Function()? sessionBuilder;
  final IBiometricAuthService biometric = MockBiometricAuthService();

  _Phase4Factory({required this.ssh, this.sessionBuilder});

  @override
  ISshService createSshService() => ssh;

  @override
  ISshPersistentSession createSshPersistentSession() =>
      sessionBuilder != null ? sessionBuilder!() : MockSshPersistentSession();

  @override
  IApiService createApiService() => _Phase4Api();

  @override
  IAuthService createAuthService() => _Phase4Auth();

  @override
  IBiometricAuthService createBiometricAuthService() => biometric;
}

class _SpyLockedVaultStorage extends FlutterSecureStorage {
  final Map<String, String> backingVault;
  bool simulateLockedVault = true;
  int readAttempts = 0;

  _SpyLockedVaultStorage(this.backingVault);

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    readAttempts++;
    if (simulateLockedVault &&
        key.startsWith(SecureStorageService.sshProfileConfigPrefix)) {
      throw PlatformException(
        code: 'errSecInteractionNotAllowed',
        message: 'User interaction is not allowed.',
      );
    }
    return backingVault[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      backingVault.remove(key);
    } else {
      backingVault[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    backingVault.remove(key);
  }

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    return Map<String, String>.of(backingVault);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void ensureLifecycleResumed(WidgetTester tester) {
    final current = WidgetsBinding.instance.lifecycleState;
    if (current == AppLifecycleState.paused) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    } else if (current == AppLifecycleState.hidden) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    } else if (current == AppLifecycleState.inactive) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
  }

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
    SshKeyFileImporter.pickDocumentOverrideForTesting = null;
    SshKeyFileImporter.tempDirectoryOverrideForTesting = null;

    appState = AppState.instance;
    await appState.initializationFuture;
    await appState.logout();
    await appState.routerService?.clearAllRouters();
    await appState.setReviewerMode(false);
    appState.setBiometricPreferencesForTesting(const BiometricPreferences());
    appState.setApiServiceForTesting(_Phase4Api());
    appState.setAuthServiceForTesting(_Phase4Auth());
    appState.resetSshCachesForTesting();
  });

  tearDown(() async {
    appState.cancelThroughputTimer();
    appState.setSelectedRouterForTesting(null);
    LocalNetworkPermissionService.resetDiagnosticsForTesting();
    AppLifecycleCoordinator.resetForTesting();
    SshKeyFileImporter.pickDocumentOverrideForTesting = null;
    SshKeyFileImporter.tempDirectoryOverrideForTesting = null;
    SecureStorageService.resetSshStorageStateForTesting();
    ServiceContainer.configure(reviewerMode: false);
  });

  group('Phase 4A: iOS Local Network Path Diagnostics, Recovery & Distinct Failures', () {
    test(
      'native TN3179 map parser and SshTransportErrorTypeX distinguish denial, VPN, refused, timeout, handshake failure, and auth failure',
      () {
        final denied =
            LocalNetworkPermissionService.parseNativeDiagnosticMapForTesting({
              'status': 'denied',
              'unsatisfiedReason': 'localNetworkDenied',
              'isVpnActive': false,
            });
        expect(denied.isConfirmedDenial, isTrue);
        expect(denied.unsatisfiedReason, 'localNetworkDenied');

        final vpn =
            LocalNetworkPermissionService.parseNativeDiagnosticMapForTesting({
              'status': 'vpnRoutingFailure',
              'isVpnActive': true,
              'posixErrno': 65,
            });
        expect(vpn.status, LocalNetworkDiagnosticStatus.vpnRoutingFailure);
        expect(vpn.isConfirmedDenial, isFalse);

        final refused =
            LocalNetworkPermissionService.parseNativeDiagnosticMapForTesting({
              'status': 'connectionRefused',
              'posixErrno': 61,
            });
        expect(refused.status, LocalNetworkDiagnosticStatus.connectionRefused);

        // Handshake negotiation errors are strictly distinct from credential rejection
        expect(
          SshTransportErrorTypeX.fromException(
            SSHHandshakeError('No matching KEX algorithms'),
          ),
          SshTransportErrorType.handshakeFailed,
        );
        expect(
          SshTransportErrorTypeX.fromException(
            SSHSocketError(
              const SocketException(
                'Operation not permitted',
                osError: OSError('Operation not permitted', 1),
              ),
            ),
          ),
          SshTransportErrorType.permissionDenied,
        );
        expect(
          SshTransportErrorTypeX.fromException(
            SSHAuthFailError('Bad password'),
          ),
          SshTransportErrorType.authenticationFailed,
        );
      },
    );

    test(
      'zero extra permission probes on SSH success, auth failure, handshake failure, or connection refused; bounded single retry recovers when first-run prompt is accepted',
      () async {
        int probeCount = 0;
        LocalNetworkPermissionService.diagnoseTargetOverrideForTesting =
            (host, port, {bool isFirstForegroundAttempt = false}) async {
              probeCount++;
              return const LocalNetworkDiagnosticResult(
                status: LocalNetworkDiagnosticStatus.allowed,
              );
            };

        // 1. Success -> 0 probes
        final okRes = await SshForegroundDiagnostics.executeCommandWithRecovery(
          host: '10.0.0.100',
          port: 22,
          runAttempt: () async => const SshCommandResult(
            exitCode: 0,
            stdout: 'root\n',
            stderr: '',
            success: true,
          ),
        );
        expect(okRes.success, isTrue);
        expect(probeCount, 0);

        // 2. Auth failure / handshake failure / connection refused -> 0 probes
        for (final type in const [
          SshTransportErrorType.authenticationFailed,
          SshTransportErrorType.handshakeFailed,
          SshTransportErrorType.connectionRefused,
        ]) {
          final failRes =
              await SshForegroundDiagnostics.executeCommandWithRecovery(
                host: '10.0.0.100',
                port: 22,
                runAttempt: () async => SshCommandResult(
                  exitCode: -1,
                  stdout: '',
                  stderr: '',
                  success: false,
                  errorType: type,
                  errorMessage: 'Err $type',
                ),
              );
          expect(failRes.errorType, type);
        }
        expect(probeCount, 0);

        // 3. First foreground attempt fails with EPERM while OS prompt was just accepted -> bounded 1 retry succeeds!
        int attempt = 0;
        bool? sawFirstForegroundFlag;
        LocalNetworkPermissionService.diagnoseTargetOverrideForTesting =
            (host, port, {bool isFirstForegroundAttempt = false}) async {
              probeCount++;
              sawFirstForegroundFlag = isFirstForegroundAttempt;
              return const LocalNetworkDiagnosticResult(
                status: LocalNetworkDiagnosticStatus.allowed,
              );
            };

        final recovered =
            await SshForegroundDiagnostics.executeCommandWithRecovery(
              host: '10.0.0.100',
              port: 22,
              runAttempt: () async {
                attempt++;
                if (attempt == 1) {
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
                );
              },
            );
        expect(recovered.success, isTrue);
        expect(attempt, 2);
        expect(probeCount, 1);
        expect(sawFirstForegroundFlag, isTrue);
      },
    );

    testWidgets(
      'SshConfigScreen Test Connection shows Open Settings on confirmed denial and keeps VPN / timeout / refused distinct',
      (tester) async {
        final ssh = _Phase4SshService();
        ServiceContainer.instance.setFactory(_Phase4Factory(ssh: ssh));
        final router = model.Router(
          id: 'http://10.0.0.100-root',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'pw',
          useHttps: false,
        );
        appState.setSelectedRouterForTesting(router);
        appState.routerService?.setSelectedRouterInMemory(router);

        var openSettingsCalls = 0;
        LocalNetworkPermissionService.openAppSettingsOverrideForTesting =
            () async {
              openSettingsCalls++;
              return true;
            };

        var currentDiag = const LocalNetworkDiagnosticResult(
          status: LocalNetworkDiagnosticStatus.denied,
          unsatisfiedReason: 'localNetworkDenied',
        );
        LocalNetworkPermissionService.diagnoseTargetOverrideForTesting =
            (host, port, {bool isFirstForegroundAttempt = false}) async =>
                currentDiag;

        ssh.onExecute = (_) async => const SshCommandResult(
          exitCode: -1,
          stdout: '',
          stderr: '',
          success: false,
          errorType: SshTransportErrorType.permissionDenied,
          errorMessage: 'EPERM',
        );

        tester.view.physicalSize = const Size(540, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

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

        await tester.scrollUntilVisible(
          find.text('Test Connection'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.text('Test Connection'));
        await tester.tap(find.text('Test Connection'));
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Local Network permission is denied'),
          findsOneWidget,
        );
        await tester.ensureVisible(find.text('Open Settings'));
        expect(find.text('Open Settings'), findsOneWidget);
        await tester.tap(find.text('Open Settings'));
        await tester.pump();
        expect(openSettingsCalls, 1);

        // Now simulate VPN routing failure (distinct, no Local Network Open Settings button)
        LocalNetworkPermissionService.notifyAppResumed();
        currentDiag = const LocalNetworkDiagnosticResult(
          status: LocalNetworkDiagnosticStatus.vpnRoutingFailure,
          isVpnActive: true,
        );
        await tester.ensureVisible(find.text('Test Connection'));
        await tester.tap(find.text('Test Connection'));
        await tester.pumpAndSettle();

        expect(find.textContaining('Active VPN'), findsOneWidget);
        expect(find.text('Open Settings'), findsNothing);
      },
    );
  });

  group('Phase 4B: Lock, Backgrounding & Resume Lifecycle', () {
    test(
      'AppLifecycleCoordinator distinguishes transient inactive UI (Files/Face ID) from true background/lock',
      () async {
        expect(
          AppLifecycleCoordinator.classify(AppLifecycleState.inactive),
          AppLifecycleDisposition.transientInactive,
        );
        expect(
          AppLifecycleCoordinator.classify(
            AppLifecycleState.hidden,
            isBiometricAuthenticating: true,
          ),
          AppLifecycleDisposition.transientInactive,
        );
        expect(
          AppLifecycleCoordinator.classify(AppLifecycleState.hidden),
          AppLifecycleDisposition.trueBackgroundOrLock,
        );
        expect(
          AppLifecycleCoordinator.classify(AppLifecycleState.paused),
          AppLifecycleDisposition.trueBackgroundOrLock,
        );

        await AppLifecycleCoordinator.runWithTransientUi(
          TransientSystemUiKind.filePicker,
          () async {
            expect(
              AppLifecycleCoordinator.classify(AppLifecycleState.hidden),
              AppLifecycleDisposition.transientInactive,
            );
            expect(
              AppLifecycleCoordinator.classify(AppLifecycleState.paused),
              AppLifecycleDisposition.trueBackgroundOrLock,
            );
          },
        );
      },
    );

    testWidgets(
      'SshConsoleScreen retains pending KB-interactive prompt during inactive Files/Face ID and retires prompt on true background',
      (tester) async {
        ensureLifecycleResumed(tester);
        addTearDown(() => ensureLifecycleResumed(tester));
        final realKey =
            SSHKeyPair.fromPem(_phase4Ed25519Pem).first
                as OpenSSHEd25519KeyPair;
        final server = await LoopbackSshServer.start(hostKey: realKey);
        server.allowPassword = false;
        server.keyboardInteractiveRounds = [
          LoopbackKbRound(
            name: 'Router 2FA',
            instruction: 'Enter one-time token',
            prompts: [SSHUserInfoPrompt('Token:', false)],
            validate: (responses) =>
                responses.length == 1 && responses.first == '999999',
          ),
        ];
        addTearDown(() => server.close());

        ServiceContainer.instance.setFactory(
          _Phase4Factory(
            ssh: _Phase4SshService(),
            sessionBuilder: () => RealSshPersistentSession(),
          ),
        );

        final router = model.Router(
          id: 'http://127.0.0.1-root',
          ipAddress: '127.0.0.1',
          username: 'root',
          password: '',
          useHttps: false,
        );
        final storage = SecureStorageService();
        await storage.saveSshProfileConfig(
          SshProfileConfig(
            routerId: router.id,
            portMode: SshPortMode.custom,
            customPort: server.port,
            authMethod: SshAuthMethod.keyboardInteractive,
          ),
        );
        appState.setSelectedRouterForTesting(router);
        appState.routerService?.setSelectedRouterInMemory(router);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [appStateProvider.overrideWith((ref) => appState)],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SshConsoleScreen(key: ValueKey('console_a')),
            ),
          ),
        );
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
          if (find.text('Router 2FA').evaluate().isNotEmpty) break;
        }

        expect(find.text('Router 2FA'), findsOneWidget);

        // Transient inactive (e.g. Face ID / Files) must NOT retire the prompt
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(find.text('Router 2FA'), findsOneWidget);

        // True backgrounding (`hidden -> paused`) MUST retire pending SSH prompt & close transport
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Router 2FA'), findsNothing);

        final ctrlA = ProviderScope.containerOf(
          tester.element(find.byType(SshConsoleScreen)),
        ).read(sshConsoleControllerProvider(router.id).notifier);
        await tester.runAsync(() => ctrlA.retireActiveSession());
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    test(
      'RealSshPersistentSession + SshConsoleController preserve scrollback and detect dead loopback socket on resume',
      () async {
        final realKey =
            SSHKeyPair.fromPem(_phase4Ed25519Pem).first
                as OpenSSHEd25519KeyPair;
        final server2 = await LoopbackSshServer.start(hostKey: realKey);
        server2.allowPassword = true;
        server2.expectedPassword = 'good_password';
        server2.shellWelcome = 'OPENWRT_SCROLLBACK_LINE_42\r\nroot@OpenWrt:~# ';
        addTearDown(() => server2.close());

        ServiceContainer.instance.setFactory(
          _Phase4Factory(
            ssh: _Phase4SshService(),
            sessionBuilder: () => RealSshPersistentSession(),
          ),
        );

        final router2 = model.Router(
          id: 'http://127.0.0.1:2-root',
          ipAddress: '127.0.0.1',
          username: 'root',
          password: 'good_password',
          useHttps: false,
        );
        await SecureStorageService().saveSshProfileConfig(
          SshProfileConfig(
            routerId: router2.id,
            portMode: SshPortMode.custom,
            customPort: server2.port,
            authMethod: SshAuthMethod.password,
          ),
        );
        appState.setSelectedRouterForTesting(router2);
        appState.routerService?.setSelectedRouterInMemory(router2);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final sub = container.listen(
          sshConsoleControllerProvider(router2.id),
          (prev, next) {},
        );
        addTearDown(sub.close);
        final ctrl = container.read(
          sshConsoleControllerProvider(router2.id).notifier,
        );

        for (var i = 0; i < 40; i++) {
          if (ctrl.state.sessionStatus == SshSessionStatus.connected &&
              ctrl.getAllText().contains('OPENWRT_SCROLLBACK_LINE_42')) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }

        expect(ctrl.state.sessionStatus, SshSessionStatus.connected);
        expect(ctrl.getAllText(), contains('OPENWRT_SCROLLBACK_LINE_42'));

        // Simulate app background + TCP connection loss while suspended
        ctrl.handleAppBackground();
        await server2.close();
        await Future<void>.delayed(const Duration(milliseconds: 40));

        await ctrl.handleAppResume();
        expect(ctrl.state.sessionStatus, SshSessionStatus.disconnected);
        expect(ctrl.getAllText(), contains('OPENWRT_SCROLLBACK_LINE_42'));
        await ctrl.retireActiveSession();
      },
    );

    testWidgets(
      'SshConsoleScreen preserves scrollback and marks half-open dead socket disconnected on resume',
      (tester) async {
        ensureLifecycleResumed(tester);
        addTearDown(() => ensureLifecycleResumed(tester));
        final controlled = _ControlledPhase4Session();

        ServiceContainer.instance.setFactory(
          _Phase4Factory(
            ssh: _Phase4SshService(),
            sessionBuilder: () => controlled,
          ),
        );

        final router2 = model.Router(
          id: 'http://10.0.0.100:22-root',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'good_password',
          useHttps: false,
        );
        await SecureStorageService().saveSshProfileConfig(
          SshProfileConfig(
            routerId: router2.id,
            portMode: SshPortMode.custom,
            customPort: 22,
            authMethod: SshAuthMethod.password,
          ),
        );
        appState.setSelectedRouterForTesting(router2);
        appState.routerService?.setSelectedRouterInMemory(router2);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [appStateProvider.overrideWith((ref) => appState)],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SshConsoleScreen(key: ValueKey('console_b')),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        controlled.emitOutput(
          'OPENWRT_WIDGET_SCROLLBACK_99\r\nroot@OpenWrt:~# ',
        );
        await tester.pump();

        expect(find.textContaining('Connected'), findsOneWidget);
        final ctrl = ProviderScope.containerOf(
          tester.element(find.byType(SshConsoleScreen)),
        ).read(sshConsoleControllerProvider(router2.id).notifier);
        expect(ctrl.getAllText(), contains('OPENWRT_WIDGET_SCROLLBACK_99'));

        // App backgrounds (`inactive -> hidden -> paused`) & OS silently drops socket while suspended
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        controlled.alive = false;
        await tester.pump();

        // App resumes (`hidden -> inactive -> resumed`) -> liveness probe sees dead socket,
        // disconnects cleanly AND preserves scrollback!
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (ctrl.state.sessionStatus == SshSessionStatus.disconnected &&
              controlled.disconnectCalls > 0) {
            break;
          }
        }

        expect(
          ctrl.state.sessionStatus,
          SshSessionStatus.disconnected,
          reason:
              'checkAliveCalls=${controlled.checkAliveCalls} disconnectCalls=${controlled.disconnectCalls} sessionStatus=${ctrl.state.sessionStatus} lifecycle=${WidgetsBinding.instance.lifecycleState}',
        );
        expect(controlled.disconnectCalls, 1);
        expect(ctrl.getAllText(), contains('OPENWRT_WIDGET_SCROLLBACK_99'));
        expect(find.text('Reconnect'), findsWidgets);

        await ctrl.retireActiveSession();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'SshConfigScreen recovers locked Keychain read on AppLifecycleState.resumed and AppState never replays pre-suspension SSH mutations',
      (tester) async {
        ensureLifecycleResumed(tester);
        addTearDown(() => ensureLifecycleResumed(tester));
        final backingVault = <String, String>{};
        final spyStorage = _SpyLockedVaultStorage(backingVault)
          ..simulateLockedVault = false;
        SecureStorageService.storageOverrideForTesting = spyStorage;

        final router = model.Router(
          id: 'http://10.0.0.100-root',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'pw',
          useHttps: false,
        );
        await SecureStorageService().saveSshProfileConfig(
          SshProfileConfig(
            routerId: router.id,
            portMode: SshPortMode.custom,
            customPort: 2299,
          ),
        );
        appState.setSelectedRouterForTesting(router);
        appState.routerService?.setSelectedRouterInMemory(router);

        // Open SshConfigScreen while vault is locked -> retryable error shown
        spyStorage.simulateLockedVault = true;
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
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
          if (find
              .textContaining('temporarily unavailable')
              .evaluate()
              .isNotEmpty) {
            break;
          }
        }
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.textContaining('temporarily unavailable'), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);

        // Background before resume, then unlock vault & resume app -> eligible read-only config load resumes automatically!
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();

        spyStorage.simulateLockedVault = false;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
          if (find
              .widgetWithText(TextField, 'Port Number')
              .evaluate()
              .isNotEmpty) {
            break;
          }
        }
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.textContaining('temporarily unavailable'), findsNothing);
        expect(find.widgetWithText(TextField, 'Port Number'), findsOneWidget);
        final portField = tester.widget<TextField>(
          find.widgetWithText(TextField, 'Port Number'),
        );
        expect(portField.controller?.text, '2299');

        // Verify AppState never replays a pre-suspension mutating command after backgrounding
        final ssh = _Phase4SshService();
        appState.setSshServiceForTesting(ssh);
        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(),
        );
        final blockedApi = _Phase4Api()
          ..onAutoFixPermissions = () async {
            // Simulate app moving to background before pre-dispatch SSH fallback runs
            appState.handleAppBackground();
            return false;
          };
        appState.setApiServiceForTesting(blockedApi);

        final repairRes = await tester.runAsync(
          () => appState.autoFixPermissionsDetailed(forceRepair: true),
        );
        expect(repairRes?.success, isFalse);
        expect(ssh.calls, 0);

        await appState.handleAppResume();
        expect(ssh.calls, 0);
        await tester.pump(const Duration(milliseconds: 250));
        appState.cancelThroughputTimer();
      },
    );

    testWidgets(
      'MainScreen preserves biometric scoped grant on transient inactive (Files/Face ID) and clears on true background (paused)',
      (tester) async {
        ensureLifecycleResumed(tester);
        addTearDown(() => ensureLifecycleResumed(tester));

        final bio = MockBiometricAuthService();
        appState.setBiometricAuthServiceForTesting(bio);
        final router = model.Router(
          id: 'http://10.0.0.100-root',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'pw',
          useHttps: false,
        );
        appState.setSelectedRouterForTesting(router);
        appState.routerService?.setSelectedRouterInMemory(router);

        bio.issueScopedGrant(
          routerId: router.id,
          operation: BiometricScopedOperation.profileLogin,
        );
        final startBgEpoch = appState.lifecycleBackgroundEpoch;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [appStateProvider.overrideWith((ref) => appState)],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: MainScreen(initialTab: 4),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        // Simulate transient `inactive` while Files / system dialog is open
        await AppLifecycleCoordinator.runWithTransientUi(
          TransientSystemUiKind.filePicker,
          () async {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            await tester.pump();
          },
        );
        expect(appState.lifecycleBackgroundEpoch, startBgEpoch);
        expect(
          bio.consumeScopedGrant(
            routerId: router.id,
            operation: BiometricScopedOperation.profileLogin,
          ),
          isTrue,
        );

        // Re-grant and verify true backgrounding (`hidden -> paused`) clears grant & advances epoch
        bio.issueScopedGrant(
          routerId: router.id,
          operation: BiometricScopedOperation.profileLogin,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();

        expect(appState.lifecycleBackgroundEpoch, startBgEpoch + 2);
        expect(
          bio.consumeScopedGrant(
            routerId: router.id,
            operation: BiometricScopedOperation.profileLogin,
          ),
          isFalse,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        appState.cancelThroughputTimer();
      },
    );
  });

  group(
    'Phase 4C: Extensionless Private Keys in Files, Bounded Reads & Scoped Temp Cleanup',
    () {
      late Directory testRoot;
      late Directory appTempDir;
      late Directory userDocsDir;

      setUp(() {
        testRoot = Directory.systemTemp.createTempSync('yala_phase4_import_');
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
        'imports extensionless id_ed25519 key via SshConfigScreen, enforces 256 KB limit without size metadata, and cleans up ONLY its own temp copy',
        () async {
          final ssh = _Phase4SshService();
          ServiceContainer.instance.setFactory(_Phase4Factory(ssh: ssh));
          final router = model.Router(
            id: 'http://10.0.0.100-root',
            ipAddress: '10.0.0.100',
            username: 'root',
            password: 'pw',
            useHttps: false,
          );
          appState.setSelectedRouterForTesting(router);
          appState.routerService?.setSelectedRouterInMemory(router);

          // Unrelated file in app temp dir MUST survive all imports
          final unrelatedTemp = File('${appTempDir.path}/keep_unrelated.txt')
            ..writeAsStringSync('keep-me');
          // Source file outside temp dir MUST survive all imports
          final sourceDoc = File('${userDocsDir.path}/id_ed25519')
            ..writeAsStringSync(_phase4Ed25519Pem);

          // 1. Extensionless file copied into appTempDir by picker, metadata omits size (length returns 0)
          final importCopy1 = File('${appTempDir.path}/id_ed25519')
            ..writeAsStringSync(_phase4Ed25519Pem);

          SshKeyFileImporter.pickDocumentOverrideForTesting = () async {
            return SshKeyPickedDocument(
              path: importCopy1.path,
              readReportedLength: () async => 0,
              openByteStream: () => Stream.fromIterable([
                utf8.encode(_phase4Ed25519Pem.substring(0, 20)),
                utf8.encode(_phase4Ed25519Pem.substring(20)),
              ]),
            );
          };

          final okImport = await SshKeyFileImporter.pickAndReadPrivateKey(
            isScopeValid: () => true,
          );
          expect(okImport.isSuccess, isTrue);
          expect(okImport.content, _phase4Ed25519Pem);
          expect(importCopy1.existsSync(), isFalse);
          expect(unrelatedTemp.existsSync(), isTrue);
          expect(sourceDoc.existsSync(), isTrue);

          // 2. Oversized stream with omitted metadata aborts early & cleans up its temp copy
          final importCopy2 = File('${appTempDir.path}/id_rsa')
            ..writeAsStringSync('huge');
          var emittedChunks = 0;
          SshKeyFileImporter.pickDocumentOverrideForTesting = () async {
            return SshKeyPickedDocument(
              path: importCopy2.path,
              readReportedLength: () async => throw StateError('no metadata'),
              openByteStream: () async* {
                for (var i = 0; i < 40; i++) {
                  emittedChunks++;
                  yield List<int>.filled(16 * 1024, 65);
                }
              },
            );
          };

          final bigImport = await SshKeyFileImporter.pickAndReadPrivateKey(
            isScopeValid: () => true,
          );
          expect(bigImport.isSuccess, isFalse);
          expect(bigImport.errorMessage, contains('256 KB'));
          expect(emittedChunks, lessThan(20));
          expect(importCopy2.existsSync(), isFalse);
          expect(unrelatedTemp.existsSync(), isTrue);

          // 3. Router switch while picker is open STILL cleans up the app temp copy
          final importCopy3 = File('${appTempDir.path}/id_ecdsa')
            ..writeAsStringSync(_phase4Ed25519Pem);
          var scopeValid = true;
          SshKeyFileImporter.pickDocumentOverrideForTesting = () async {
            scopeValid = false; // Router switched while picker was open
            return SshKeyPickedDocument(path: importCopy3.path);
          };
          final switched = await SshKeyFileImporter.pickAndReadPrivateKey(
            isScopeValid: () => scopeValid,
          );
          expect(switched.wasInvalidated, isTrue);
          expect(importCopy3.existsSync(), isFalse);
          expect(unrelatedTemp.existsSync(), isTrue);

          // 4. Source document outside temp dir is NEVER deleted even if path returned directly
          SshKeyFileImporter.pickDocumentOverrideForTesting = () async {
            return SshKeyPickedDocument(path: sourceDoc.path);
          };
          final directSource = await SshKeyFileImporter.pickAndReadPrivateKey(
            isScopeValid: () => true,
          );
          expect(directSource.isSuccess, isTrue);
          expect(sourceDoc.existsSync(), isTrue);
          expect(unrelatedTemp.existsSync(), isTrue);

          // 5. Sibling directory sharing temp prefix must NEVER match app temp root
          final siblingDir = Directory('${testRoot.path}/app_tmp_sibling')
            ..createSync();
          final siblingFile = File('${siblingDir.path}/id_ed25519')
            ..writeAsStringSync(_phase4Ed25519Pem);
          expect(
            SshKeyFileImporter.isPathWithinTempRoot(
              siblingFile.path,
              appTempDir.path,
            ),
            isFalse,
          );
        },
      );

      testWidgets(
        'SshConfigScreen imports extensionless id_ed25519 via UI Import File and validates by content',
        (tester) async {
          final ssh = _Phase4SshService();
          ServiceContainer.instance.setFactory(_Phase4Factory(ssh: ssh));
          final router = model.Router(
            id: 'http://10.0.0.100-root',
            ipAddress: '10.0.0.100',
            username: 'root',
            password: 'pw',
            useHttps: false,
          );
          appState.setSelectedRouterForTesting(router);
          appState.routerService?.setSelectedRouterInMemory(router);

          final importCopy = File('${appTempDir.path}/id_ed25519')
            ..writeAsStringSync(_phase4Ed25519Pem);
          SshKeyFileImporter.pickDocumentOverrideForTesting = () async =>
              SshKeyPickedDocument(path: importCopy.path);

          tester.view.physicalSize = const Size(540, 1400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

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
          await tester.pumpAndSettle();

          expect(importCopy.existsSync(), isFalse);
          expect(find.textContaining('ssh-ed25519'), findsOneWidget);
        },
      );
    },
  );
}
