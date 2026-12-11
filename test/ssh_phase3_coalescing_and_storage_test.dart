// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/modules/advanced_reboot/services/advanced_reboot_detector.dart';
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import 'package:yet_another_luci_app/modules/ssh_console/screens/ssh_config_screen.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_persistent_session_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_biometric_auth_service.dart';
import 'package:yet_another_luci_app/services/mock_ssh_persistent_session.dart';
import 'package:yet_another_luci_app/services/mock_ssh_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/services/service_factory.dart';
import 'package:yet_another_luci_app/services/ssh_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/utils/ssh_key_validator.dart';

import 'helpers/loopback_ssh_server.dart';

const String _phase3PlainEdPem = '''-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACDcsVOz6DZneKzuO1zxZ3dFzknaystztf/z9ov7MANFNAAAAJCCEeJHghHi
RwAAAAtzc2gtZWQyNTUxOQAAACDcsVOz6DZneKzuO1zxZ3dFzknaystztf/z9ov7MANFNA
AAAEAHTBETGbJscDqf6pHaYZsq66/ltg1g5XwwCjG6IozQiNyxU7PoNmd4rO47XPFnd0XO
SdrKy3O1//P2i/swA0U0AAAACXRlc3RAeWFsYQECAwQ=
-----END OPENSSH PRIVATE KEY-----''';

class _Phase3TestAuth implements IAuthService {
  @override
  bool get isAuthenticated => true;

  @override
  String? get sysauth => 'phase3_sid';

  @override
  bool get useHttps => false;

  @override
  Future<void> logout() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Phase3DropbearApi implements IApiService {
  int dropbearCalls = 0;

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
      dropbearCalls++;
      return [
        0,
        {
          'values': {
            'cfg01': {'.type': 'dropbear', 'enable': '1', 'Port': '2244'},
          },
        },
      ];
    }
    return [6]; // Restricted for exec/file.read in detection tests
  }

  @override
  Future<AuthResult> authenticate(
    String ipAddress,
    String username,
    String password,
    bool useHttps,
  ) async => const AuthResult(status: AuthStatus.success, token: 'reauth_ok');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CountingSshService implements ISshAuthCapableService {
  int executeCalls = 0;
  Future<SshCommandResult> Function(int attempt, String host, String password)?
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
    executeCalls++;
    if (onExecute != null) {
      return onExecute!(executeCalls, host, password);
    }
    return const SshCommandResult(
      exitCode: 0,
      stdout: '',
      stderr: '',
      success: true,
      executionOutcome: SshExecutionOutcome.executedZero,
      commandDispatched: true,
      exitStatusConfirmed: true,
    );
  }
}

class _ConfigScreenFactory extends ProductionServiceFactory {
  final MockSshService mockSsh = MockSshService(mockStdout: 'root\n');

  @override
  ISshService createSshService() => mockSsh;

  @override
  ISshPersistentSession createSshPersistentSession() =>
      MockSshPersistentSession();

  @override
  IApiService createApiService() => _Phase3DropbearApi();

  @override
  IAuthService createAuthService() => _Phase3TestAuth();

  @override
  IBiometricAuthService createBiometricAuthService() =>
      MockBiometricAuthService();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 3A: Dashboard SSH Fallback Coalescing & Scope Isolation', () {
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
      appState = AppState.instance;
      await appState.initializationFuture;
      await appState.logout();
      await appState.routerService?.clearAllRouters();
      await appState.setReviewerMode(false);
      appState.setBiometricPreferencesForTesting(const BiometricPreferences());
      appState.setApiServiceForTesting(_Phase3DropbearApi());
      appState.setAuthServiceForTesting(_Phase3TestAuth());
      appState.resetSshCachesForTesting();
    });

    tearDown(() async {
      appState.cancelThroughputTimer();
      appState.setSelectedRouterForTesting(null);
      ServiceContainer.configure(reviewerMode: false);
    });

    test(
      'concurrent calls share one execution; distinct profiles on same IP never share; late settings/switch completions do not poison cache',
      () async {
        final ssh = _CountingSshService();
        appState.setSshServiceForTesting(ssh);

        final routerHttp = model.Router(
          id: 'http://10.0.0.100-root',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'pw_http',
          useHttps: false,
        );
        final routerHttpsSameIp = model.Router(
          id: 'https://10.0.0.100-root',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'pw_https',
          useHttps: true,
        );
        appState.setSelectedRouterForTesting(routerHttp);
        appState.routerService?.setSelectedRouterInMemory(routerHttp);

        final firstStarted = Completer<void>();
        final firstGate = Completer<SshCommandResult>();
        ssh.onExecute = (attempt, host, password) {
          if (attempt == 1) {
            if (!firstStarted.isCompleted) firstStarted.complete();
            return firstGate.future;
          }
          return Future.value(
            SshCommandResult(
              exitCode: 0,
              stdout:
                  "config nextdns 'main'\n\toption enabled '1'\n\toption profile '${attempt}_$password'\n"
                  '===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n',
              stderr: '',
              success: true,
              executionOutcome: SshExecutionOutcome.executedZero,
              commandDispatched: true,
              exitStatusConfirmed: true,
            ),
          );
        };

        // 1. Two simultaneous requests for exact same profile/session/revision coalesce
        final f1 = appState.dashboardControllerForTesting
            .fetchUciConfigsViaSshForTesting('10.0.0.100');
        final f2 = appState.dashboardControllerForTesting
            .fetchUciConfigsViaSshForTesting('10.0.0.100');
        expect(identical(f1, f2), isTrue);
        await firstStarted.future;
        expect(ssh.executeCalls, 1);

        // 2. While first is STILL in-flight, user changes SSH settings!
        // Late completion of f1 must NOT populate cache and must NOT clear newer request!
        await appState.saveSshProfileConfig(
          SshProfileConfig(
            routerId: routerHttp.id,
            portMode: SshPortMode.custom,
            customPort: 2299,
          ),
        );

        final newStarted = Completer<void>();
        final newGate = Completer<SshCommandResult>();
        ssh.onExecute = (attempt, host, password) {
          if (!newStarted.isCompleted) newStarted.complete();
          return newGate.future;
        };

        final fNew = appState.dashboardControllerForTesting
            .fetchUciConfigsViaSshForTesting('10.0.0.100');
        final fNewJoined = appState.dashboardControllerForTesting
            .fetchUciConfigsViaSshForTesting('10.0.0.100');
        expect(identical(fNew, fNewJoined), isTrue);
        await newStarted.future;
        expect(ssh.executeCalls, 2);

        // Complete old stale f1 while fNew is still in-flight!
        firstGate.complete(
          const SshCommandResult(
            exitCode: 0,
            stdout:
                "config nextdns 'main'\n\toption enabled '1'\n\toption profile 'STALE'\n"
                '===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n',
            stderr: '',
            success: true,
            executionOutcome: SshExecutionOutcome.executedZero,
            commandDispatched: true,
            exitStatusConfirmed: true,
          ),
        );
        final staleRes = await f1;
        expect(staleRes, isEmpty);

        // A third caller after f1 finished must STILL join fNew (not evicted by f1!)
        final fNewStillPresent = appState.dashboardControllerForTesting
            .fetchUciConfigsViaSshForTesting('10.0.0.100');
        expect(identical(fNewStillPresent, fNew), isTrue);
        expect(ssh.executeCalls, 2);

        // Now complete fNew cleanly -> cached for current revision
        newGate.complete(
          const SshCommandResult(
            exitCode: 0,
            stdout:
                "config nextdns 'main'\n\toption enabled '1'\n\toption profile 'FRESH_HTTP'\n"
                '===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n',
            stderr: '',
            success: true,
            executionOutcome: SshExecutionOutcome.executedZero,
            commandDispatched: true,
            exitStatusConfirmed: true,
          ),
        );
        final freshRes = await fNew;
        expect(freshRes['nextdns']['values']['main']['profile'], 'FRESH_HTTP');

        // Cached hit for same profile does 0 extra SSH calls
        final cachedHit = await appState.dashboardControllerForTesting
            .fetchUciConfigsViaSshForTesting('10.0.0.100');
        expect(cachedHit['nextdns']['values']['main']['profile'], 'FRESH_HTTP');
        expect(ssh.executeCalls, 2);

        // 3. Distinct profile on exact SAME IP NEVER shares completed cache!
        ssh.onExecute = (attempt, host, password) async => const SshCommandResult(
          exitCode: 0,
          stdout:
              "config nextdns 'main'\n\toption enabled '1'\n\toption profile 'HTTPS_DISTINCT'\n"
              '===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n',
          stderr: '',
          success: true,
          executionOutcome: SshExecutionOutcome.executedZero,
          commandDispatched: true,
          exitStatusConfirmed: true,
        );
        appState.setSelectedRouterForTesting(routerHttpsSameIp);
        appState.routerService?.setSelectedRouterInMemory(routerHttpsSameIp);

        final httpsRes = await appState.dashboardControllerForTesting
            .fetchUciConfigsViaSshForTesting('10.0.0.100');
        expect(
          httpsRes['nextdns']['values']['main']['profile'],
          'HTTPS_DISTINCT',
        );
        expect(ssh.executeCalls, 3);

        // 4. Switch A -> B -> A while in-flight discards late completion
        final switchStarted = Completer<void>();
        final switchGate = Completer<SshCommandResult>();
        ssh.onExecute = (attempt, host, password) {
          if (!switchStarted.isCompleted) switchStarted.complete();
          return switchGate.future;
        };
        final switchedOutFuture = appState.dashboardControllerForTesting
            .fetchUciConfigsViaSshForTesting('10.0.0.100', force: true);
        await switchStarted.future;
        appState.setSelectedRouterForTesting(routerHttp);
        appState.setSelectedRouterForTesting(routerHttpsSameIp);
        switchGate.complete(
          const SshCommandResult(
            exitCode: 0,
            stdout:
                "config nextdns 'main'\n\toption enabled '1'\n\toption profile 'LATE_AFTER_SWITCH'\n"
                '===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n',
            stderr: '',
            success: true,
            executionOutcome: SshExecutionOutcome.executedZero,
            commandDispatched: true,
            exitStatusConfirmed: true,
          ),
        );
        expect(await switchedOutFuture, isEmpty);
      },
    );
  });

  group(
    'Phase 3B: Single Key Decode, Worker Cancel/Timeout & Conditional Save Validation',
    () {
      late _ConfigScreenFactory factory;
      late AppState appState;
      late model.Router router;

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
        SshKeyValidator.resetTestCounters();

        appState = AppState.instance;
        await appState.initializationFuture;
        await appState.logout();
        await appState.routerService?.clearAllRouters();
        await appState.setReviewerMode(false);

        factory = _ConfigScreenFactory();
        ServiceContainer.instance.setFactory(factory);
        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(),
        );
        appState.setApiServiceForTesting(_Phase3DropbearApi());
        appState.setAuthServiceForTesting(_Phase3TestAuth());
        appState.setSshServiceForTesting(factory.mockSsh);
        appState.setBiometricAuthServiceForTesting(MockBiometricAuthService());
        appState.resetSshCachesForTesting();

        router = model.Router(
          id: 'router_key_once',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'pw',
          useHttps: false,
          lastKnownHostname: 'KeyRouter',
        );
        await appState.saveSshProfileConfig(
          SshProfileConfig(
            routerId: router.id,
            portMode: SshPortMode.custom,
            customPort: 2222,
            authMethod: SshAuthMethod.publicKey,
            privateKeyPem: _phase3PlainEdPem,
            keyTypeSummary: 'ssh-ed25519',
            isKeyEncrypted: false,
          ),
        );
        appState.setSelectedRouterForTesting(router);
        appState.routerService?.setSelectedRouterInMemory(router);
      });

      tearDown(() async {
        SshKeyValidator.resetTestCounters();
        appState.cancelThroughputTimer();
        appState.setSelectedRouterForTesting(null);
        ServiceContainer.configure(reviewerMode: false);
      });

      test(
        'cancellation and timeout kill spawned worker isolate immediately and abort caller wait',
        () async {
          SshKeyValidator.artificialWorkerDelayForTesting = const Duration(
            seconds: 5,
          );

          final timeoutSw = Stopwatch()..start();
          final timedOut = await SshKeyValidator.inspectPemAsync(
            _phase3PlainEdPem,
            timeout: const Duration(milliseconds: 60),
          );
          timeoutSw.stop();
          expect(timedOut.isValid, isFalse);
          expect(timedOut.errorMessage, contains('timed out'));
          expect(timeoutSw.elapsed, lessThan(const Duration(seconds: 2)));
          expect(SshKeyValidator.killedWorkersForTesting, 1);

          final cancelSignal = ValueNotifier<int>(0);
          final cancelSw = Stopwatch()..start();
          Timer(const Duration(milliseconds: 50), () => cancelSignal.value++);
          await expectLater(
            SshKeyValidator.decodeKeyPairsAsync(
              _phase3PlainEdPem,
              timeout: const Duration(seconds: 5),
              cancelSignal: cancelSignal,
            ),
            throwsA(isA<SshKeyCancelledException>()),
          );
          cancelSw.stop();
          cancelSignal.dispose();
          expect(cancelSw.elapsed, lessThan(const Duration(seconds: 2)));
          expect(SshKeyValidator.killedWorkersForTesting, 2);
        },
      );

      testWidgets(
        'Test Connection performs 1 decode only and Save skips re-decode when key and passphrase are unchanged',
        (tester) async {
          tester.view.physicalSize = const Size(540, 1400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: SshConfigScreen(
                  biometricallyVerified: true,
                  expectedRouterId: router.id,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          SshKeyValidator.resetTestCounters();

          await tester.scrollUntilVisible(
            find.text('Test Connection'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('Test Connection'));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 120)),
          );
          await tester.pumpAndSettle();

          expect(
            find.textContaining('Tested (not saved): authenticated as root'),
            findsOneWidget,
          );
          expect(
            SshKeyValidator.inspectCallsForTesting +
                SshKeyValidator.decodeCallsForTesting,
            1,
          );

          // Edit custom port only (key & passphrase unchanged) -> Save runs 0 extra decodes
          SshKeyValidator.resetTestCounters();
          await tester.scrollUntilVisible(
            find.widgetWithText(TextField, 'Port Number'),
            -200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.enterText(
            find.widgetWithText(TextField, 'Port Number'),
            '2233',
          );
          await tester.pumpAndSettle();

          await tester.scrollUntilVisible(
            find.widgetWithText(FilledButton, 'Save'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.widgetWithText(FilledButton, 'Save'));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 120)),
          );
          await tester.pumpAndSettle();

          expect(
            SshKeyValidator.inspectCallsForTesting +
                SshKeyValidator.decodeCallsForTesting,
            0,
          );
          final saved = await appState.readSshProfileConfig(router.id);
          expect(saved.config?.customPort, 2233);
        },
      );
    },
  );

  group('Phase 3C: Advanced Reboot Detection Single Scoped Handshake Reuse', () {
    test(
      'reuses 1 loopback SSH handshake for sequential read-only detection queries, preserves exit-1 handling, and closes on finish',
      () async {
        final hostKey =
            SSHKeyPair.fromPem(_phase3PlainEdPem).first
                as OpenSSHEd25519KeyPair;
        final server = await LoopbackSshServer.start(hostKey: hostKey);
        server.onExec = (cmd) {
          if (cmd.contains('/proc/mtd')) {
            return 'dev: size erasesize name\nmtd5: 00600000 00020000 "kernel"\nmtd6: 02800000 00020000 "rootfs"\nmtd7: 00600000 00020000 "alt_kernel"\nmtd8: 02800000 00020000 "alt_rootfs"\n';
          }
          if (cmd == 'fw_printenv -n boot_part') {
            return '1\n';
          }
          if (cmd == 'which fw_setenv') {
            return '/usr/sbin/fw_setenv\n';
          }
          if (cmd.startsWith('sh -c')) {
            return 'PRETTY_NAME="OpenWrt 23.05.5"\n';
          }
          if (cmd.contains('/etc/os-release')) {
            return 'PRETTY_NAME="OpenWrt 24.10.0"\n';
          }
          return '';
        };
        addTearDown(() => server.close());

        final detector = AdvancedRebootDetector(
          apiService: _Phase3DropbearApi(),
          sshService: RealSshService(),
        );

        final caps = await detector.detect(
          routerId: 'adv_loopback',
          ipAddress: '127.0.0.1',
          sysauth: 'sid_1',
          useHttps: false,
          sshUsername: 'root',
          sshPassword: 'password',
          sshPort: server.port,
        );

        expect(server.acceptedCount, 1);
        expect(server.recordedCommands.length, greaterThanOrEqualTo(7));
        expect(caps.environment.mtdPartitions.length, 4);
        expect(caps.environment.activeSlot, '1');
        expect(caps.environment.alternateSlot, '2');
        expect(caps.environment.alternateOs, 'OpenWrt 23.05.5');

        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(server.closedSocketCount, greaterThanOrEqualTo(1));
      },
    );

    test(
      'rechecks scope before every query and stops immediately on scope change or connection loss',
      () async {
        final ssh = _CountingSshService();
        var scopeValid = true;
        ssh.onExecute = (attempt, host, password) async {
          if (attempt == 1) {
            scopeValid = false; // Scope invalidated right after first query
            return const SshCommandResult(
              exitCode: 0,
              stdout:
                  'dev: size erasesize name\nmtd0: 00100000 00010000 "u-boot"\n',
              stderr: '',
              success: true,
              executionOutcome: SshExecutionOutcome.executedZero,
              commandDispatched: true,
              exitStatusConfirmed: true,
            );
          }
          return const SshCommandResult(
            exitCode: 0,
            stdout: 'should_not_run\n',
            stderr: '',
            success: true,
          );
        };

        final detector = AdvancedRebootDetector(
          apiService: _Phase3DropbearApi(),
          sshService: ssh,
        );

        final caps = await detector.detect(
          routerId: 'adv_cancel',
          ipAddress: '10.0.0.100',
          sysauth: 'sid_1',
          useHttps: false,
          sshUsername: 'root',
          sshPassword: 'pw',
          isScopeCurrent: () => scopeValid,
        );

        expect(ssh.executeCalls, 1);
        expect(caps.detectionError, isNotNull);

        // Connection loss on query #1 stops remaining SSH queries in detect()
        final sshDrop = _CountingSshService()
          ..onExecute = (_, _, _) async => const SshCommandResult(
            exitCode: -1,
            stdout: '',
            stderr: '',
            success: false,
            errorType: SshTransportErrorType.connectionTimeout,
            executionOutcome: SshExecutionOutcome.preDispatchFailure,
            commandDispatched: false,
            exitStatusConfirmed: false,
          );
        final detectorDrop = AdvancedRebootDetector(
          apiService: _Phase3DropbearApi(),
          sshService: sshDrop,
        );
        await detectorDrop.detect(
          routerId: 'adv_drop',
          ipAddress: '10.0.0.100',
          sysauth: 'sid_1',
          useHttps: false,
          sshUsername: 'root',
          sshPassword: 'pw',
        );
        expect(sshDrop.executeCalls, 1);
      },
    );
  });

  group('Phase 3D: Narrow Secure Storage Reads & Retryable Locked Vault Handling', () {
    late Map<String, String> backingVault;
    late List<String> opsLog;
    late _SpyFlutterSecureStorage spyStorage;

    setUp(() {
      SecureStorageService.resetSshStorageStateForTesting();
      backingVault = <String, String>{};
      opsLog = <String>[];
      spyStorage = _SpyFlutterSecureStorage(
        backingVault: backingVault,
        opsLog: opsLog,
      );
      SecureStorageService.storageOverrideForTesting = spyStorage;
    });

    tearDown(() {
      SecureStorageService.storageOverrideForTesting = null;
    });

    test(
      'readSshProfileConfig reads live key first (1 read) and getCredentialsForHost uses zero readAll calls with legacy fallback',
      () async {
        final storage = SecureStorageService();
        const routerId = 'http://10.0.0.100-root';
        final cfg = SshProfileConfig(
          routerId: routerId,
          portMode: SshPortMode.custom,
          customPort: 2244,
        );
        await storage.saveSshProfileConfig(cfg);
        opsLog.clear();

        final readRes = await storage.readSshProfileConfig(routerId);
        expect(readRes.exists, isTrue);
        expect(readRes.config?.customPort, 2244);
        expect(opsLog, [
          'read:${SecureStorageService.sshProfileConfigKey(routerId)}',
        ]);

        // Targeted lookup on saved routers uses 0 readAll calls and honors https preference
        final routerHttp = model.Router(
          id: 'http://10.0.0.100-root',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'pw_http',
          useHttps: false,
        );
        final routerHttps = model.Router(
          id: 'https://10.0.0.100-root',
          ipAddress: '10.0.0.100',
          username: 'admin_tls',
          password: 'pw_https',
          useHttps: true,
        );
        await storage.saveRouters([routerHttp, routerHttps]);
        await storage.saveSelectedRouterId(routerHttp.id);
        opsLog.clear();

        final credsHttps = await storage.getCredentialsForHost(
          '10.0.0.100',
          true,
        );
        expect(credsHttps['password'], 'pw_https');
        expect(credsHttps['username'], 'admin_tls');
        expect(opsLog.where((op) => op.startsWith('readAll:')), isEmpty);
        expect(opsLog, ['read:routers', 'read:selectedRouterId']);

        // Legacy fallback without readAll when routers list is empty
        backingVault.remove('routers');
        await storage.saveCredentials(
          ipAddress: '10.0.0.150',
          username: 'legacy_user',
          password: 'legacy_password',
          useHttps: false,
        );
        opsLog.clear();

        final legacy = await storage.getCredentialsForHost('10.0.0.150', false);
        expect(legacy['username'], 'legacy_user');
        expect(legacy['password'], 'legacy_password');
        expect(opsLog.where((op) => op.startsWith('readAll:')), isEmpty);
      },
    );

    test(
      'temporarily unavailable vault returns retryable non-corrupt result, blocks overwrite, and recovers cleanly',
      () async {
        final storage = SecureStorageService();
        const routerId = 'http://10.0.0.100-root';
        final cfg = SshProfileConfig(
          routerId: routerId,
          portMode: SshPortMode.custom,
          customPort: 2244,
        );
        await storage.saveSshProfileConfig(cfg);
        await storage.saveRouters([
          model.Router(
            id: routerId,
            ipAddress: '10.0.0.100',
            username: 'root',
            password: 'pw_locked_safe',
            useHttps: false,
          ),
        ]);

        // Vault locked -> retryable error, NEVER corrupt!
        spyStorage.simulateLockedVault = true;
        final lockedRead = await storage.readSshProfileConfig(routerId);
        expect(lockedRead.isTemporarilyUnavailable, isTrue);
        expect(lockedRead.isRetryable, isTrue);
        expect(lockedRead.isCorrupt, isFalse);

        final lockedWrite = await storage.saveSshProfileConfig(
          SshProfileConfig(routerId: routerId, portMode: SshPortMode.auto),
          allowOverwriteCorrupt: true,
        );
        expect(lockedWrite.isOk, isFalse);
        expect(lockedWrite.isRetryable, isTrue);

        final lockedCreds = await storage.lookupCredentialsForHost(
          '10.0.0.100',
          false,
        );
        expect(lockedCreds.isTemporarilyUnavailable, isTrue);
        expect(lockedCreds.isRetryable, isTrue);

        // Vault unlocks -> retry immediately succeeds with intact original settings!
        spyStorage.simulateLockedVault = false;
        final recoveredRead = await storage.readSshProfileConfig(routerId);
        expect(recoveredRead.isTemporarilyUnavailable, isFalse);
        expect(recoveredRead.isCorrupt, isFalse);
        expect(recoveredRead.config?.customPort, 2244);

        final recoveredCreds = await storage.lookupCredentialsForHost(
          '10.0.0.100',
          false,
        );
        expect(recoveredCreds.isTemporarilyUnavailable, isFalse);
        expect(recoveredCreds.credentials['password'], 'pw_locked_safe');
      },
    );
  });
}

class _SpyFlutterSecureStorage extends FlutterSecureStorage {
  final Map<String, String> backingVault;
  final List<String> opsLog;
  bool simulateLockedVault = false;

  _SpyFlutterSecureStorage({required this.backingVault, required this.opsLog});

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
    opsLog.add('read:$key');
    if (simulateLockedVault) {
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
    opsLog.add('write:$key');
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
    opsLog.add('delete:$key');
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
    opsLog.add('readAll:*');
    if (simulateLockedVault) {
      throw PlatformException(
        code: 'errSecInteractionNotAllowed',
        message: 'User interaction is not allowed.',
      );
    }
    return Map<String, String>.of(backingVault);
  }
}
